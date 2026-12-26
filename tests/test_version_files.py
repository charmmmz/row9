"""One confirmed library file, exercised through both client authentication paths."""

import tempfile
import time
from pathlib import Path
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import patch

from sqlalchemy import create_engine
from sqlalchemy.orm import Session

from app.activity import Task
from app.db.models import TRANSFERHISTORY
from app.mediaserver.client.jellyfin import Jellyfin
from web.backend import download_manager as manager
from app.subtitle_files import SubtitleError
from web.backend.film_detail import version_sources
from web.backend.user import User
from web.backend.version_files import _library_video
from web.main import App


class VersionFilesTest(TestCase):
    def mock(self, name):
        stub = patch(name)
        self.addCleanup(stub.stop)
        return stub.start()

    def setUp(self):
        self.client = App.test_client()
        self.user = User({"id": 0, "name": "admin", "pris": "我的媒体库,媒体整理"})
        self.user.mobile_session_id = "iphone"
        users = self.mock("web.main.User").return_value
        users.get.return_value = users.get_user.return_value = self.user
        self.mock("web.security.is_api_key_authorized").return_value = False
        self.mock("web.security.token_user").return_value = self.user
        with self.client.session_transaction() as session:
            session["_user_id"] = self.user.id
            session["account_key"] = self.user.account_key
            session["_ui_csrf"] = "csrf"
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.library = self.root / "library"
        self.library.mkdir()
        self.good = self.library / "Film.2160p.mkv"
        self.good.write_bytes(b"better")
        self.old = self.library / "Film.1080p.mkv"
        self.old.write_bytes(b"old")
        self.download = self.root / "download.mkv"
        self.download.hardlink_to(self.old)
        self.subs = self.old.with_suffix(".srt")
        self.subs.write_text("keep")
        self.mock("web.backend.version_files.ActivityLog")
        self.mock("web.backend.version_files.FileTransfer")
        self.sources = {}
        self.mock("web.backend.version_files.roots").return_value = (
            self.sources, {"MOV": {"a": self.library}, "TV": {"a": self.library}, "ANIME": {}})
        self.changed = self.mock("app.subtitle_index.modified")
        self.row = SimpleNamespace(ITEM_ID="owner", SERVER="Jellyfin", PATH=str(self.old))
        self.mock("web.backend.subtitles.MediaDb").return_value.film_rows.return_value = [self.row]
        self.media = self.mock("web.backend.subtitles.MediaServer").return_value
        self.media.get_type.return_value.value = "Jellyfin"
        self.source = {"Id": "second", "Path": str(self.old), "Size": 3}
        self.info = {"Id": "owner", "MediaSources": [{"Id": "first", "Path": str(self.good)}, self.source]}
        self.media.get_iteminfo.return_value = self.info
        self.fields = dict(kind="MOV", mid="12", item="owner", season=0, episode=0, server="jellyfin")
        self.rekey()

    def rekey(self):
        self.fields["key"] = next(k for k, source, _, _ in version_sources(self.info, self.row.PATH)
                                  if source is self.source)

    def call(self, op="preview", expected=200, *, native=False, csrf="csrf", **changes):
        prefix = "/api/v1/mobile/companion" if native else "/api/web"
        headers = {"Authorization": "personal"} if native else {"X-UI-CSRF": csrf}
        response = self.client.post(prefix + "/library/versions/" + op, json={**self.fields, **changes}, headers=headers)
        self.assertEqual(response.status_code, expected, response.text[:180])
        if expected != 200:
            self.assertNotIn(str(self.root), response.text)
        return response.json

    def connect_download(self):
        self.user.pris += ",下载管理"
        downloads = self.root / "downloads"
        downloads.mkdir()
        self.sources["dl"] = downloads
        self.download = self.download.rename(downloads / "original.mkv")
        self.engine = create_engine("sqlite://")
        self.addCleanup(self.engine.dispose)
        for model in (TRANSFERHISTORY, Task):
            model.__table__.create(self.engine)
        with Session(self.engine) as db, db.begin():
            db.add(TRANSFERHISTORY(SOURCE_PATH=str(downloads), SOURCE_FILENAME=self.download.name,
                                   DEST_PATH=str(self.library), DEST_FILENAME=self.old.name,
                                   MODE="硬链接", TYPE="电影", TMDBID=12))
        engine = patch("app.subtitle_origin._Engine", self.engine)
        engine.start()
        self.addCleanup(engine.stop)
        self.mock("web.backend.version_download.ActivityLog").return_value.engine = self.engine
        self.mock("web.backend.version_download.Config").return_value.get_config.return_value = {}
        self.clients = self.mock("web.backend.download_manager.clients")
        self.clients.return_value = [manager.QB]
        self.record = self.mock("web.backend.download_manager.record_removal")
        self.downloader = self.mock("web.backend.version_download.Downloader").return_value
        self.qb = self.downloader.activity_client.return_value
        self.job = dict(hash="c" * 40, name="original", save_path="/downloads",
                        content_path="/downloads/original.mkv", state="stalledUP",
                        added_on=123456, size=3, progress=1.0)
        self.jobs = [self.job]
        self.qb.get_torrents.side_effect = lambda: (self.jobs.copy(), False)
        self.qb.get_replace_path.side_effect = lambda p: str(self.root / p.lstrip("/"))
        self.qb.get_files.return_value = [dict(name=self.download.name, size=3)]

    def test_full_removal_requires_separate_ticket_and_verified_task_disappearance(self):
        self.connect_download()
        preview = self.call(native=True)
        full = preview["download"]
        self.assertEqual((full["path"], full["client"], full["name"]),
                         (str(self.download), "qBittorrent", "original"))
        self.call("remove", 409, native=True, ticket=preview["ticket"], confirmed=True, scope="full")
        self.call("remove", 409, native=True, ticket=full["ticket"], confirmed=True)
        self.call("remove", 409, ticket=full["ticket"], confirmed=True, scope="full")
        self.qb.delete_torrents.assert_not_called()
        self.qb.delete_torrents.side_effect = lambda **kw: self.jobs.clear()
        result = self.call("remove", native=True, ticket=full["ticket"], confirmed=True, scope="full")
        self.assertTrue(result["removed"])
        self.qb.delete_torrents.assert_called_once_with(ids="c" * 40, delete_file=False)
        self.record.assert_called_once()
        self.assertFalse(self.old.exists() or self.download.exists())
        self.assertTrue(self.good.exists() and self.subs.exists())
        self.media.server.notify_removed.assert_called_once_with(str(self.old))

    def test_shared_pack_or_ambiguous_source_only_permits_library_removal(self):
        self.connect_download()
        ticket = self.call()["download"]["ticket"]
        self.qb.get_files.return_value.append(dict(name="another-episode.mkv", size=4))
        blocked = self.call()["download"]
        self.assertIn("多个文件", blocked["blocked"])
        self.assertEqual(blocked["path"], str(self.download))
        self.assertNotIn("ticket", blocked)
        self.call("remove", 409, ticket=ticket, confirmed=True, scope="full")
        self.qb.get_files.return_value.pop()
        self.jobs.append(dict(self.job, hash="d" * 40))
        self.assertNotIn("ticket", self.call()["download"])
        self.jobs.pop()
        self.job["added_on"] += 1
        self.call("remove", 409, ticket=ticket, confirmed=True, scope="full")
        self.job["added_on"] -= 1
        extra = self.library / "other.mkv"
        extra.hardlink_to(self.old)
        self.call("remove", 409, ticket=ticket, confirmed=True, scope="full")
        preview = self.call()
        self.assertIn("其他硬链接", preview["download"]["blocked"])
        self.call("remove", ticket=preview["ticket"], confirmed=True)
        self.assertFalse(self.old.exists())
        self.assertTrue(extra.exists() and self.download.exists())
        self.qb.delete_torrents.assert_not_called()

    def test_full_delete_rechecks_permission_source_and_downloader(self):
        self.connect_download()
        args = dict(ticket=self.call()["download"]["ticket"], confirmed=True, scope="full")
        self.user.pris = "我的媒体库,媒体整理"
        self.assertNotIn("download", self.call())
        self.call("remove", 403, **args)
        self.user.pris += ",下载管理"
        self.job.update(progress=.9, state="downloading")
        self.call("remove", 409, **args)
        self.job.update(progress=1, state="stalledUP")
        self.qb.delete_torrents.assert_not_called()
        self.qb.delete_torrents.return_value = False
        self.call("remove", 503, **args)
        self.qb.delete_torrents.return_value = True
        with patch("web.backend.version_download.time.sleep"):
            self.call("remove", 409, **args)
        self.assertTrue(self.old.exists() and self.download.exists())
        self.record.assert_not_called()
        self.qb.delete_torrents.reset_mock()
        self.download.unlink()
        self.download.write_bytes(b"old")
        (self.root / "other.mkv").hardlink_to(self.old)
        self.call("remove", 409, **args)
        self.qb.delete_torrents.assert_not_called()

    def test_transmission_uses_exact_member_and_hash_not_recycled_rpc_id(self):
        self.connect_download()
        self.clients.return_value = [manager.TR]
        digest = "4" * 40
        self.jobs[:] = [dict(id=7, hashString=digest, name="original", downloadDir="/downloads",
                             status=6, addedDate=123456, totalSize=3, percentDone=1)]
        self.qb.trc.get_torrent.return_value = {
            "hashString": digest, "files": [{"name": self.download.name, "length": 3}]}
        self.qb.delete_torrents.side_effect = lambda **kw: self.jobs.clear()
        full = self.call()["download"]
        self.assertEqual(full["client"], "Transmission")
        self.call("remove", ticket=full["ticket"], confirmed=True, scope="full")
        self.qb.delete_torrents.assert_called_once_with(ids=digest, delete_file=False)
        self.assertFalse(self.old.exists() or self.download.exists())
        self.assertTrue(self.good.exists() and self.subs.exists())

    def test_other_account_and_reassigned_task_cannot_remove_files(self):
        self.connect_download()
        with Session(self.engine) as db, db.begin():
            db.add(Task(owner="another", client=manager.QB.value, digest=self.job["hash"],
                        state="ready", media="{}", created=self.job["added_on"]))
        self.assertNotIn("ticket", self.call()["download"])
        self.qb.delete_torrents.assert_not_called()
        with Session(self.engine) as db, db.begin():
            db.query(Task).update({Task.owner: self.user.account_key})
        ticket = self.call()["download"]["ticket"]
        def reassign(**kwargs):
            self.jobs[:] = [dict(self.job, hash="e" * 40)]
            return True
        self.qb.delete_torrents.side_effect = reassign
        self.call("remove", 409, ticket=ticket, confirmed=True, scope="full")
        self.assertTrue(self.old.exists() and self.download.exists())
        self.record.assert_not_called()

    def test_exact_second_copy_after_reordering_retains_other_files_and_links(self):
        preview = self.call()
        self.assertEqual((preview["path"], preview["size"], preview["links"]), (str(self.old), 3, 2))
        self.info["MediaSources"].reverse()
        args = dict(confirmed=True, ticket=preview["ticket"])
        self.assertEqual(self.call("remove", **args), {"removed": True, "refreshed": True})
        self.assertFalse(self.old.exists())
        self.assertEqual(self.good.read_bytes(), b"better")
        self.assertEqual(self.download.read_bytes(), b"old")
        self.assertEqual(self.subs.read_text(), "keep")
        self.changed.assert_called_once_with(self.old)
        self.media.server.notify_removed.assert_called_once_with(str(self.old))
        self.call("remove", 409, **args)

    def test_permissions_csrf_and_capability(self):
        self.call(expected=403, csrf="")
        holdings = self.mock("web.ui.holdings")
        holdings.side_effect = lambda *a, **kw: {"server": "jellyfin"}
        url = "/api/web/films/MOV/12/library"
        self.assertTrue(self.client.get(url).json["can_delete_versions"])
        self.user.pris = "我的媒体库"
        self.call(expected=403)
        self.assertNotIn("can_delete_versions", self.client.get(url).json)
        self.user.pris = "我的媒体库,媒体整理"
        self.user.id = 44
        self.call(expected=403, native=True)
        self.assertFalse(self.media.get_iteminfo.called)

    def test_confirm_cannot_change_account_session_file_or_supply_paths(self):
        self.call(expected=400, path=str(self.good))
        self.call(expected=409, server="emby")
        self.call(expected=409, item="different")
        ticket = self.call()["ticket"]
        self.call("remove", 400, ticket=ticket, confirmed=1)
        self.call("remove", 409, ticket=ticket, confirmed=True, native=True)
        self.call("remove", 409, ticket=ticket, confirmed=True, key=next(version_sources(self.info, ""))[0])
        mobile = self.call(native=True)["ticket"]
        self.user.mobile_session_id = "ipad"
        self.call("remove", 409, ticket=mobile, confirmed=True, native=True)
        self.assertTrue(self.old.exists() and self.good.exists())

    def test_replacement_or_link_count_change_invalidates_preview(self):
        ticket = self.call()["ticket"]
        self.download.unlink()
        self.call("remove", 409, ticket=ticket, confirmed=True)
        ticket = self.call()["ticket"]
        self.old.unlink()
        self.old.write_bytes(b"new")
        self.call("remove", 409, ticket=ticket, confirmed=True)
        self.assertEqual(self.old.read_bytes(), b"new")

    def test_reject_symlink_untrusted_mapping_and_download_root(self):
        self.sources["x"] = self.library
        self.call(expected=409)
        self.sources.clear()
        self.old.unlink()
        self.old.symlink_to(self.download)
        self.call(expected=409)
        self.source["Path"] = str(self.download)
        self.rekey()
        self.call(expected=409)
        self.source["Path"] = "/other/library/Film.2160p.mkv"
        self.rekey()
        self.call(expected=409)
        self.assertTrue(self.download.exists() and self.good.exists())

    def test_native_single_episode_refuses_combined_file_and_handles_refresh_failure(self):
        self.fields.update(kind="TV", season=2, episode=4)
        self.info.update(Id="episode", SeriesId="owner", ParentIndexNumber=2, IndexNumber=4, IndexNumberEnd=5)
        self.media.server.film_episodes.return_value = {"Items": [self.info]}
        self.rekey()
        self.call(expected=409, native=True)
        self.info.pop("IndexNumberEnd")
        self.download.unlink()
        preview = self.call(native=True)
        self.assertEqual(preview["links"], 1)
        self.media.server.notify_removed.side_effect = TimeoutError
        result = self.call("remove", native=True, ticket=preview["ticket"], confirmed=True)
        self.assertEqual(result, {"removed": True, "refreshed": False})
        self.assertFalse(self.old.exists())
        self.assertTrue(self.good.exists())

    def test_emby_last_movie_version_only_refreshes_that_item(self):
        self.info["MediaSources"] = [self.source]
        self.row.SERVER = self.media.get_type.return_value.value = "Emby"
        self.fields["server"] = "emby"
        preview = self.call()
        self.call("remove", ticket=preview["ticket"], confirmed=True)
        self.media.server.refresh_item.assert_called_once_with("owner")
        self.assertFalse(self.old.exists())
        self.assertTrue(self.download.exists())

    def test_token_expiry_and_no_fallback_to_saved_location(self):
        ticket = self.call()["ticket"]
        with patch("itsdangerous.timed.TimestampSigner.get_timestamp", return_value=int(time.time()) + 181):
            self.call("remove", 409, ticket=ticket, confirmed=True)
        self.info["MediaSources"] = [self.source]
        del self.source["Path"]
        self.rekey()
        self.call(expected=409)
        self.assertTrue(self.old.exists())

    def test_jellyfin_notification_only_reports_the_remote_path(self):
        client = object.__new__(Jellyfin)
        client._host, client._apikey = "https://example.invalid/", "test"
        remote = "/media-02/movies/Film.mkv"
        with patch.object(client, "_request") as request:
            post = request.return_value.post_res
            post.return_value.status_code = 204
            self.assertTrue(client.notify_removed(remote))
            post.assert_called_once_with(client._host + "Library/Media/Updated",
                                         json={"Updates": [{"Path": remote, "UpdateType": "Deleted"}]},
                                         allow_redirects=False)

    def test_server_mount_must_match_one_library_on_the_same_volume(self):
        remote = Path("/media-02/movies/Film.mkv")
        library = Path("/media-02/library/movies")
        mapped = library / remote.name
        movies = {"allowed": library, "elsewhere": Path("/media-01/library/movies")}
        with patch("web.backend.version_files.roots", return_value=({}, {"MOV": movies})), \
                patch.object(Path, "resolve", lambda p: p), patch.object(Path, "is_file", return_value=True):
            self.assertEqual(_library_video(str(remote), "MOV"), mapped)
            with self.assertRaises(SubtitleError):
                _library_video("/media-03/movies/Film.mkv", "MOV")
            movies["ambiguous"] = remote.parent
            with self.assertRaises(SubtitleError):
                _library_video(str(remote), "MOV")
