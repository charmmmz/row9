"""Isolated browser requests, real SQLite claims and hard links. Never call a real client."""
import inspect
import json
import tempfile
from concurrent.futures import ThreadPoolExecutor
from threading import Barrier
from pathlib import Path
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock, patch

from bencode import bencode
from sqlalchemy import create_engine
from sqlalchemy.orm import scoped_session, sessionmaker

from app.activity import ActivityLog, Task
from app.activity_monitor import confirm_library, monitor_activity
from app.confirmed_download import finish_order, managed_path, ordinary_jobs
from app.db.models import Base, DownloadOrder, DOWNLOADMEDIAIDENTITY, SEARCHRESULTINFO, TRANSFERHISTORY
from app.downloader import Downloader
from app.helper import DbHelper
from app.downloader.client._base import _IDownloadClient
from app.filetransfer import FileTransfer
from app.utils.types import DownloaderType, MediaServerType, MediaType, RmtMode, SyncType
from web.backend.download_confirmation import Confirmation, ReviewError
from web.backend.user import User
from web.main import App


class ConfirmationTest(TestCase):
    def mock(self, target, **kwargs):
        obj = patch(target, **kwargs)
        self.addCleanup(obj.stop)
        return obj.start()

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.disk = self.root / 'downloads'
        self.shelf = self.root / 'library'
        self.disk.mkdir()
        self.shelf.mkdir()
        self.dest = self.shelf / "Example (2014)" / "Example (2014)"
        self.engine = create_engine("sqlite:///" + str(self.root / "user.db"))
        self.addCleanup(self.engine.dispose)
        Base.metadata.create_all(self.engine)
        self.db = scoped_session(sessionmaker(bind=self.engine, expire_on_commit=False))
        self.addCleanup(self.db.remove)
        self.mock("app.db.main_db._Session", new=self.db)
        self.mock("app.activity._Engine", new=self.engine)
        self.store = ActivityLog(self.engine)
        self.user = User({"id": 23, "name": "viewer", "account_key": "viewer",
                          "pris": "资源搜索,下载管理,媒体整理,我的媒体库"})
        self.mock("web.main.User").return_value.get.return_value = self.user
        self.web = App.test_client()
        with self.web.session_transaction() as s:
            s["_user_id"], s["account_key"], s["_ui_csrf"] = 23, "viewer", "test"
        self.digest = "a" * 40
        self.row = SEARCHRESULTINFO(OWNER_KEY="viewer", SEARCH_ID="abc", TYPE="MOV", TITLE="Example",
                                    YEAR="2014", TMDBID="2", TORRENT_NAME="Example.2014.2160p.BluRay.Test",
                                    SITE="Site", SIZE="1.5G", ENCLOSURE="magnet:?xt=urn:btih:"+self.digest,
                                    PAGEURL="https://example.invalid/private", SEEDERS=10)
        self.db.add(self.row)
        self.db.commit()
        self.base = {"search": "abc", "id": self.row.ID}
        self.mock("web.backend.download_confirmation.Config").return_value.get_config.return_value = {
            "qbhost": "mock", "trhost": "mock"}
        self.space = self.mock("web.backend.download_confirmation.disk_usage",
                               return_value=SimpleNamespace(total=10*1024**3, used=4*1024**3, free=5*1024**3))
        self.dl = object.__new__(inspect.getclosurevars(Downloader).nonlocals["cls"])
        self.dl._default_client_type = DownloaderType.QB
        self.dl._pt_monitor_only = False
        self.dl._pt_rmt_mode = RmtMode.MOVE
        self.dl._downloaddir = [{"save_path": str(self.disk)}]
        self.dl._download_setting = {"-1": {"name": "默认", "is_paused": 0, "downloader": "Qbittorrent"},
                                     "2": {"name": "备用", "is_paused": 1, "downloader": "Transmission"}}
        self.dl.get_default_download_setting = Mock(return_value="-1")
        self.dl.sites = Mock()
        self.dl.sites.get_site_download_setting.return_value = None
        self.dl.dbhelper = Mock()
        self.dl.message = Mock()
        self.dl.media = Mock()
        self.dl.media.get_tmdb_info.return_value = {
            "media_type": MediaType.MOVIE, "id": 2, "title": "Example", "release_date": "2014-01-01"}
        self.client = Mock()
        self.client.get_torrents.return_value = ([], False)
        self.client.get_replace_path.side_effect = lambda x: x
        self.client.add_torrent.return_value = True
        self.dl.clients = {k.value: self.client for k in (DownloaderType.QB, DownloaderType.TR)}
        self.dl.filetransfer = Mock()
        self.dl.filetransfer.download_destination.return_value = str(self.shelf), str(self.dest)
        self.dl.filetransfer.is_below_minimum_size.return_value = False
        self.dl.filetransfer.check_ignore.side_effect = lambda files: (files, "")
        self.dl.filetransfer.media = self.dl.media
        self.mock("web.ui.Downloader", return_value=self.dl)

    def post(self, operation, data, expected=200):
        r = self.web.post("/api/web/downloads/confirm/"+operation, json=data, headers={"X-UI-CSRF": "test"})
        self.assertEqual(r.status_code, expected, r.text[:200])
        self.assertNotIn("magnet:", r.text)
        self.assertNotIn("example.invalid", r.text)
        self.assertNotIn(self.digest, r.text)
        return r.json

    def preview(self, **extra):
        return self.post("preview", {**self.base, **extra})

    def test_queue_disk_usage_respects_reserved_space_and_directory_permissions(self):
        self.user.pris = "下载管理"

        def choice():
            response = self.web.post("/api/web/downloads/manager/choices", json={"category": "MOV"},
                                     headers={"X-UI-CSRF": "test"})
            self.assertEqual(response.status_code, 200, response.text)
            self.assertNotIn(str(self.disk), response.text)
            disk, = response.json["disks"]
            self.assertEqual(disk["label"], "下载盘 1")
            return disk["total"], disk["used"], disk["free"]

        self.assertEqual(choice(), (10*1024**3, 4*1024**3, 5*1024**3))
        self.space.assert_called_once_with(str(self.disk))
        self.space.side_effect = OSError("unavailable")
        self.assertEqual(choice(), (None, None, None))
        self.client.get_replace_path.side_effect = lambda _: ""
        self.space.reset_mock()
        self.assertEqual(choice(), (None, None, None))
        self.space.assert_not_called()

    def submit(self, p, expected=200, **extra):
        options = {key:p[key] for key in ("setting","disk","method","rename","ticket")}
        return self.post("submit", {**self.base, **options, **extra}, expected)

    def test_mobile_review_uses_only_its_own_account_and_ticket(self):
        self.mock("web.security.token_user", side_effect=lambda token: self.user if token in ("one", "two") else None)
        self.mock("web.security.is_api_key_authorized", side_effect=lambda token: token == "shared")
        mobile = App.test_client()
        prefix = "/api/v1/mobile/companion/downloads/confirm/"

        def send(op, payload, token="one"):
            return mobile.post(prefix + op, json=payload, headers={"Authorization": token})

        self.assertEqual(send("preview", self.base, "shared").status_code, 401)
        self.assertEqual(send("preview", dict(self.base, search="other")).status_code, 404)
        self.assertEqual(send("preview", dict(self.base, path="/tmp")).status_code, 400)
        p = send("preview", self.base).json
        payload = dict(self.base, **{k: p[k] for k in ("ticket", "disk", "setting", "method", "rename")})
        self.assertEqual(send("submit", payload, "two").status_code, 409)
        self.post("submit", payload, 409)
        self.client.add_torrent.assert_not_called()
        task = send("submit", payload).json["task"]
        self.assertEqual(send("submit", payload).json["task"]["id"], task["id"])
        self.client.add_torrent.assert_called_once()
        self.assertEqual(send("status", {"reference": p["reference"]}).json["task"]["id"], task["id"])
        self.user.pris = "资源搜索"
        self.assertEqual(send("preview", self.base).status_code, 403)

    def test_mobile_ticket_follows_rotation_but_not_another_device(self):
        from web import mobile_sessions

        self.user.password_hash = "test-password-hash"
        self.mock("web.mobile_sessions.User").return_value.get_user.return_value = self.user
        first = mobile_sessions.issue(self.user, True)
        other = mobile_sessions.issue(self.user, True)
        mobile = App.test_client()

        def send(operation, payload, credentials):
            return mobile.post("/api/v1/mobile/companion/downloads/confirm/" + operation,
                               json=payload, headers={"Authorization": credentials["token"]})

        preview = send("preview", self.base, first).json
        payload = dict(self.base, **{k: preview[k] for k in ("ticket", "disk", "setting", "method", "rename")})
        rotated = mobile_sessions.exchange(first["refresh_token"], "1" * 32)
        self.assertEqual(send("submit", payload, other).status_code, 409)
        self.client.add_torrent.assert_not_called()
        self.assertEqual(send("submit", payload, rotated).status_code, 200)
        self.client.add_torrent.assert_called_once()

    def test_mobile_review_uses_web_preferences_and_scoped_results(self):
        self.mock("web.security.token_user", return_value=self.user)
        client = App.test_client()
        headers = {"Authorization": "test-personal"}
        prefix = "/api/v1/mobile/companion/"
        self.assertTrue(client.get(prefix + "capabilities", headers=headers).json["resourceReview"])
        path = prefix + "resource-preferences"
        self.assertEqual(client.post(path, headers=headers, json={"weight": 9}).status_code, 400)
        self.assertEqual(client.post(path, headers=headers, json={"weight": 10}).json["weight"], 10)
        self.assertEqual(self.web.get("/api/web/resource-preferences").json["weight"], 10)
        self.assertEqual(client.get(path, headers=headers).json["weight"], 10)
        self.assertEqual(client.post(prefix + "searches", headers=headers, json={}).status_code, 400)
        result = client.get(prefix + "searches/abc", headers=headers)
        self.assertEqual(result.status_code, 200)
        self.assertEqual([row["id"] for row in result.json["items"]], [self.base["id"]])
        self.assertNotIn("example.invalid", result.text)
        self.assertNotIn("magnet:", result.text)

    def test_rights_session_and_ownership(self):
        self.assertEqual(self.web.post("/api/web/downloads/confirm/preview", json=self.base).status_code, 403)
        self.post("preview", dict(self.base, path="/user-chosen"), 400)
        self.post("preview", dict(self.base, id=True), 400)
        self.post("preview", dict(self.base, search="different"), 404)
        self.post("preview", dict(self.base, disk="/tmp"), 409)
        p = self.preview()
        self.assertEqual(p["size"], 1610612736)
        self.assertEqual(p["destination"], str(self.dest))
        self.client.add_torrent.assert_not_called()
        self.user.pris = "资源搜索,下载管理"
        self.submit(p, 403)
        limited = self.preview()
        self.assertEqual(limited["method"], "save")
        self.assertNotIn(str(self.root), str(limited))
        self.user.pris = "资源搜索"
        self.submit(p, 403)
        self.user.pris = "下载管理"
        self.post("preview", self.base, 403)
        self.client.add_torrent.assert_not_called()

    def test_preview_keeps_saved_fanart_and_reuses_only_the_verified_tmdb_still(self):
        self.row.IMAGE = "https://assets.fanart.tv/fanart/example.jpg"
        self.db.commit()
        info = self.dl.media.get_tmdb_info.return_value
        info["backdrop_path"] = "/scene.jpg"
        preview = self.preview()
        self.assertEqual(preview["backdrop"], self.row.IMAGE)
        self.assertEqual(preview["tmdbBackdrop"], "https://image.tmdb.org/t/p/w1280/scene.jpg")
        self.dl.media.get_tmdb_info.assert_called_once()
        self.assertNotIn("tmdbBackdrop", self.preview(method="save"))
        self.dl.media.get_tmdb_info.assert_called_once()
        info["id"] = 3
        self.assertNotIn("tmdbBackdrop", self.preview())
        info.update(id=2, backdrop_path="/bad.jpg?token=private")
        self.assertNotIn("tmdbBackdrop", self.preview())

    def test_revalidation(self):
        p = self.preview()
        for change in ({"method":"save"}, {"ticket":"bad"}, {"setting":"2"}, {"rename":True}):
            self.submit(p,409,**change)
        self.space.return_value.free = 5
        self.assertNotIn("ticket",self.preview())
        self.submit(p,409)
        self.space.return_value.free = 5*1024**3
        self.row.ENCLOSURE = "magnet:?xt=urn:btih:"+"f"*40
        self.db.commit()
        self.submit(p,409)
        self.db.delete(self.row)
        self.db.commit()
        self.submit(p,404)
        self.client.add_torrent.assert_not_called()

    def test_duplicate_and_completion(self):
        p = self.preview()
        task = self.submit(p)["task"]
        self.assertEqual(task["state"], "submitted")
        self.assertEqual(self.submit(p)["task"]["id"],task["id"])
        self.client.add_torrent.assert_called_once()
        self.assertEqual(self.db.query(Task).count(),1)
        self.assertEqual(self.db.query(DownloadOrder).count(),1)
        self.assertTrue(managed_path(p["download"]))
        self.assertEqual(self.client.add_torrent.call_args.kwargs["download_dir"],p["download"])
        source = Path(p["download"])/"Film.mkv"
        source.parent.mkdir()
        source.write_bytes(b"sample file")
        source.with_suffix(".srt").write_text("example")
        self.client.get_torrents.return_value = ([{"hash":self.digest,"content_path":str(source),
                                                   "progress":1,"state":"uploading"}], False)
        result = self.post("status",{"reference":p["reference"]})
        self.assertEqual(result["task"]["state"],"complete")
        self.db.expire_all()
        current = self.db.get(Task,task["id"])
        self.assertTrue(finish_order(self.store,current,self.dl.filetransfer))
        self.assertTrue(source.samefile(str(self.dest)+".mkv"))
        self.assertTrue(source.with_suffix(".srt").samefile(str(self.dest)+".srt"))
        notice = self.dl.filetransfer.mediaserver.refresh_library_by_items.call_args.args[0]
        self.assertEqual([i["directory"] for i in notice], [str(self.dest.parent)])
        self.assertEqual([i["filename"] for i in notice], [self.dest.name + ".mkv"])
        self.db.expire_all()
        self.assertEqual(current.state,"sorted")

    def test_conflict_and_late_collision(self):
        p = self.preview()
        self.dest.parent.mkdir()
        old = Path(str(self.dest)+".mp4")
        old.write_bytes(b"old")
        self.submit(p,409)
        self.assertNotIn("ticket",self.preview())
        new = self.preview(rename=True)
        self.assertNotEqual(new["destination"],p["destination"])
        t = self.submit(new)["task"]
        source = Path(new["download"])/"Film.mkv"
        source.parent.mkdir()
        source.write_bytes(b"new")
        other = Path(new["destination"]+".mkv")
        other.write_bytes(b"do not replace")
        self.store.observe(t["id"],"complete",str(source))
        finish_order(self.store,self.db.get(Task,t["id"]),self.dl.filetransfer)
        self.db.expire_all()
        self.assertEqual(self.db.get(Task,t["id"]).state,"conflict")
        self.assertEqual(old.read_bytes(),b"old")
        self.assertEqual(other.read_bytes(),b"do not replace")
        self.dl.filetransfer.mediaserver.refresh_library_by_items.assert_not_called()

    def test_jellyfin_notified_of_committed_link_even_when_tmdb_is_offline(self):
        preview = self.preview()
        task = self.submit(preview)["task"]
        source = Path(preview["download"]) / "Movie.mkv"
        source.parent.mkdir()
        source.write_bytes(b"movie")
        self.store.observe(task["id"], "complete", str(source))
        transfer = self.dl.filetransfer
        transfer._refresh_mediaserver = True
        transfer.mediaserver.get_type.return_value = MediaServerType.JELLYFIN
        transfer.media.get_tmdb_info.side_effect = TimeoutError()
        finish_order(self.store, self.db.get(Task, task["id"]), transfer)
        self.assertTrue(source.samefile(self.dest.with_suffix(".mkv")))
        transfer.mediaserver.refresh_library_by_items.assert_called_once_with([{
            "target_path": str(self.shelf), "directory": str(self.dest.parent),
            "filename": self.dest.with_suffix(".mkv").name,
        }])

    def test_existing_client_task_never_adopted(self):
        self.client.get_torrents.return_value = ([{"hash": self.digest,"state":"checkingUP"}],False)
        self.submit(self.preview(),409)
        self.client.add_torrent.assert_not_called()
        self.assertFalse(self.db.query(Task).count())

    def test_ambiguous_submission_does_not_resend(self):
        self.client.add_torrent.return_value = False
        p = self.preview(method="save")
        self.assertEqual(self.submit(p)["task"]["state"],"manual")
        self.submit(p)
        self.client.add_torrent.assert_called_once()
        self.client.get_torrents.return_value = ([{"hash":self.digest,"state":"downloading",
            "content_path":p["download"]+"/Example.mkv","progress":.36}],False)
        task=self.post("status",{"reference":p["reference"]})["task"]
        self.assertEqual(task["live"]["progress"],36)
        self.assertEqual(task["state"],"running")
        self.row.OWNER_KEY="other"
        self.db.commit()
        self.post("preview",self.base,404)

    def test_download_only_is_excluded_from_transfer_even_in_move_mode(self):
        p=self.preview(method="save")
        t=self.submit(p)["task"]
        self.assertFalse(self.db.query(DownloadOrder).first().stem)
        self.client.get_transfer_task.return_value=[{"path":p["download"]+"/file.mkv","id":self.digest}]
        self.dl.transfer()
        self.dl.filetransfer.transfer_media.assert_not_called()
        self.client.delete_torrents.assert_not_called()
        self.assertEqual(ordinary_jobs("Qbittorrent", [{"id":self.digest, "path":"/changed/job"}]), [])
        self.assertTrue(finish_order(self.store,self.db.get(Task,t["id"]),self.dl.filetransfer))

    def test_transmission_and_pause(self):
        p=self.preview(setting="2",method="save")
        self.client.add_torrent.return_value=SimpleNamespace(id=20)
        self.assertEqual(self.submit(p)["task"]["client"],"Transmission")
        self.assertTrue(self.client.add_torrent.call_args.kwargs["is_paused"])
        payload = self.dl.dbhelper.upsert_download_media_identity.call_args.args[0]
        self.assertEqual((payload["download_id"], payload["tmdbid"]), (self.digest, "2"))

    def test_confirmed_qb_download_preserves_selected_id_and_poster_with_boolean_ack(self):
        self.row.POSTER = "/selected.jpg"
        self.db.commit()
        self.dl.dbhelper.upsert_download_media_identity.side_effect = DbHelper().upsert_download_media_identity
        self.submit(self.preview(method="save"))
        saved = self.db.query(DOWNLOADMEDIAIDENTITY).one()
        self.assertEqual((saved.DOWNLOAD_ID, saved.TMDBID, saved.SEARCH_ID), (self.digest, "2", "abc"))
        item = self.store.inbox("viewer", False)["items"][0]
        self.assertEqual(item["tmdbid"], "2")
        self.assertTrue(item["image"].endswith("/selected.jpg"))

    def test_parallel_claims_have_one_winner(self):
        attempts = [Confirmation(self.dl, "viewer", True, self.base) for _ in range(2)]
        barrier = Barrier(2)

        def run(check):
            barrier.wait(timeout=4)
            try:
                check.reserve(self.client, self.row.ENCLOSURE, check.attrs, check.download_dir)
                return True
            except ReviewError:
                return False

        with ThreadPoolExecutor(2) as pool:
            self.assertEqual(sum(pool.map(run, attempts)), 1)
        self.assertEqual(self.db.query(DownloadOrder).count(), 1)
        self.assertEqual(self.db.query(Task).count(), 1)

    def test_mapped_disks_keep_matching_subdirectory_without_switching_defaults(self):
        first, second = (self.root / name for name in ("one", "two"))
        for path in (first, second):
            (path / "Movie").mkdir(parents=True)
        values = {"qbittorrent": {"qbhost": "fake", "download_disks": {
            "盘一": {"qb": "/dl", "nas": str(first)}, "盘二": {"qb": "/dl2", "nas": str(second)}}},
            "downloaddir": [{"save_path":"/dl/Movie", "type":"电影"}]}
        self.mock("web.backend.download_confirmation.Config").return_value.get_config.side_effect = values.get
        self.dl._downloaddir = values["downloaddir"]
        self.client.get_replace_path.side_effect = lambda path: str(
            (second if path.startswith("/dl2/") else first) / path.split("/", 2)[2])
        p = self.preview(method="save")
        self.assertEqual([d["label"] for d in p["disks"]], ["盘一", "盘二"])
        q = self.preview(disk=p["disks"][1]["id"], method="save")
        self.assertTrue(q["download"].startswith("/dl2/Movie/"))
        self.assertEqual(self.dl._downloaddir[0]["save_path"], "/dl/Movie")
        self.submit(q)
        self.assertEqual(self.db.query(DownloadOrder).first().directory,
                         self.client.get_replace_path(q["download"]))

    def test_mapping_requires_directory_boundary_and_longest_match(self):
        self.mock("app.downloader.client._base.Config").return_value.get_config.return_value = [
            {"save_path":"/dl","container_path":"/data"},
            {"save_path":"/dl/Movie","container_path":"/movies"}]
        self.assertEqual(_IDownloadClient.get_replace_path("/dl2/movie"), "/dl2/movie")
        self.assertEqual(_IDownloadClient.get_replace_path("/dl/Movie/dl/media"), "/movies/dl/media")

    def test_higher_actual_size_and_offline_client_block_add(self):
        check = Confirmation(self.dl, "viewer", True, self.base)
        large = bencode({"info":{"name":"test.mkv","length":6*1024**3,"pieces":bytes(range(20))}})
        with self.assertRaisesRegex(ReviewError, "空间"):
            check.reserve(self.client, large, check.attrs, check.download_dir)
        self.client.get_torrents.return_value = [], True
        self.submit(self.preview(), 409)
        self.client.add_torrent.assert_not_called()

    def test_scheduler_recovers_interrupted_client_reply_without_browser(self):
        self.client.add_torrent.return_value = False
        p = self.preview()
        item = self.submit(p)["task"]
        source = Path(p["download"]) / "Example.mkv"
        source.parent.mkdir()
        source.write_bytes(b"one")
        self.client.get_torrents.return_value = ([{"hash":self.digest, "content_path":str(source),
                                                   "progress":1, "state":"uploading"}], False)
        self.mock("app.downloader.Downloader", return_value=self.dl)
        monitor_activity()
        monitor_activity()
        self.db.expire_all()
        self.assertEqual(self.db.get(Task,item["id"]).state, "sorted")
        self.assertTrue(source.samefile(str(self.dest)+".mkv"))
        self.client.add_torrent.assert_called_once()

    def test_wrong_client_path_cannot_be_linked_or_controlled(self):
        p = self.preview()
        self.submit(p)
        self.client.get_torrents.return_value = ([{"hash":self.digest, "content_path":"/other/movie.mkv",
                                                   "progress":.3, "state":"downloading"}], False)
        item = self.post("status", {"reference":p["reference"]})["task"]
        self.assertEqual(item["state"], "unlinked")

    def test_independent_sync_and_multi_file_guard(self):
        p = self.preview()
        item = self.submit(p)["task"]
        directory = Path(p["download"]) / "Files"
        directory.mkdir(parents=True)
        for n in ("a", "b"):
            (directory / (n+".mkv")).write_bytes(b"new")
        self.assertTrue(FileTransfer.transfer_media(Mock(), SyncType.MON, str(directory))[0])
        self.store.observe(item["id"], "complete", str(directory))
        finish_order(self.store, self.db.get(Task,item["id"]),self.dl.filetransfer)
        self.assertEqual(list(self.shelf.iterdir()), [])
        self.assertEqual(len(list(directory.iterdir())), 2)

    def season(self, scope="S04", total=3):
        self.row.TYPE, self.row.ES_STRING = "TV", scope
        self.row.TITLE, self.row.YEAR = "Hacks", "2021"
        self.row.TORRENT_NAME = f"Hacks.{scope}.2160p.WEB-DL"
        self.db.commit()
        self.dl.media.get_tmdb_info.return_value = dict(
            media_type=MediaType.TV, id=2, name="Hacks", original_name="Hacks", first_air_date="2021-01-01",
            seasons=[dict(season_number=4, episode_count=total)])
        self.mock("app.filetransfer.Media").return_value.get_tmdb_en_title.return_value = "Hacks"
        self.dl.media.get_episode_title.return_value = ""
        transfer = self.dl.filetransfer = object.__new__(FileTransfer)
        transfer.media = self.dl.media
        transfer.dbhelper = DbHelper()
        self.dl.dbhelper.upsert_download_media_identity.side_effect = transfer.dbhelper.upsert_download_media_identity
        transfer._min_filesize = 0
        transfer._tv_path = [str(self.shelf)]
        transfer._tv_category_flag = False
        transfer._tv_dir_rmt_format = "{title} ({year})"
        transfer._tv_season_rmt_format = "Season {season}"
        transfer._tv_file_rmt_format = "{title} - {season_episode}"
        transfer._refresh_mediaserver = True
        transfer.mediaserver = Mock()
        transfer.mediaserver.get_type.return_value = MediaServerType.JELLYFIN
        self.target = self.shelf / "Hacks (2021)" / "Season 4"
        return transfer

    def submit_pack(self, **options):
        p = self.preview(**options)
        self.assertFalse(p["issue"])
        task = self.submit(p)["task"]
        source = Path(self.db.query(DownloadOrder).filter_by(task_id=task["id"]).one().directory) / "Hacks.S04"
        source.mkdir(parents=True)
        return task["id"], source

    def finish_pack(self, key, source):
        self.store.observe(key, "complete", str(source))
        self.db.expire_all()
        task = self.db.get(Task, key)
        self.assertTrue(finish_order(self.store, task, self.dl.filetransfer))
        self.db.expire_all()
        return task

    def test_pack_links_only_after_completion_and_verifies_all_library_files(self):
        transfer = self.season()
        p = self.preview()
        self.assertTrue(p["episodePack"])
        self.assertEqual(p["libraryRoot"], str(self.shelf))
        self.assertIsNone(p["destination"])
        task = self.submit(p)["task"]
        self.assertTrue(task["options"]["episodePack"])
        saved = self.db.query(DOWNLOADMEDIAIDENTITY).one()
        self.assertEqual((saved.DOWNLOAD_ID, saved.TYPE, saved.TMDBID), (self.digest, "TV", "2"))
        source = Path(p["download"]) / "Hacks.S04"
        source.mkdir(parents=True)
        names = ["Hacks.S04E01.2160p.mkv", "E02.mkv", "03.mkv"]
        for name in names + ["Hacks.S04E01.2160p.zh.srt", "Hacks.S04E02.sample.mkv"]:
            (source / name).write_text(name)
        job = dict(hash=self.digest, content_path=str(source), progress=0.8, state="downloading")
        self.client.get_torrents.return_value = ([job], False)
        self.mock("app.downloader.Downloader", return_value=self.dl)
        self.mock("app.activity_monitor._check_sorted")
        monitor_activity()
        self.assertFalse(self.target.exists())
        job.update(progress=1, state="uploading")
        monitor_activity()
        monitor_activity()
        self.db.expire_all()
        current = self.db.get(Task, task["id"])
        self.assertEqual(current.state, "sorted")
        self.assertEqual(json.loads(current.media)["episode"], "S04")
        paths = [self.target / f"Hacks - S04E0{n}.mkv" for n in range(1, 4)]
        self.assertCountEqual(json.loads(current.files), list(map(str, paths)))
        for path, name in zip(paths, names):
            self.assertTrue(path.samefile(source / name))
        self.assertTrue(paths[0].with_suffix(".zh.srt").samefile(source / "Hacks.S04E01.2160p.zh.srt"))
        self.assertEqual(self.db.query(TRANSFERHISTORY).count(), 3)
        transfer.mediaserver.refresh_library_by_items.assert_called_once()
        refresh = transfer.mediaserver.refresh_library_by_items.call_args.args[0]
        self.assertCountEqual([Path(i["directory"]) / i["filename"] for i in refresh], paths)
        server = Mock(server_type="Jellyfin")
        items = [dict(id="show", tmdbid="2", type="Series")]
        server.activity_episodes.return_value = list(map(str, paths[:2]))
        self.assertFalse(confirm_library(self.store, current, server, items))
        server.activity_episodes.return_value = list(map(str, paths))
        self.assertTrue(confirm_library(self.store, current, server, items))
        self.db.expire_all()
        self.assertEqual(current.state, "ready")

    def test_mobile_pack_with_bounded_range_and_combined_file(self):
        self.season("S04 E02-E03")
        self.mock("web.security.token_user", return_value=self.user)
        mobile = App.test_client()
        prefix = "/api/v1/mobile/companion/downloads/confirm/"
        headers = {"Authorization": "one"}
        p = mobile.post(prefix + "preview", json=self.base, headers=headers).json
        self.assertTrue(p["episodePack"])
        self.assertEqual(p["libraryRoot"], str(self.shelf))
        payload = dict(self.base, **{k: p[k] for k in ("ticket", "disk", "setting", "method", "rename")})
        item = mobile.post(prefix + "submit", json=payload, headers=headers).json["task"]
        self.assertTrue(item["options"]["episodePack"])
        source = Path(p["download"]) / "Hacks.S04E02-E03.mkv"
        source.parent.mkdir()
        source.write_bytes(b"combined")
        task = self.finish_pack(item["id"], source)
        self.assertEqual(task.state, "sorted")
        self.assertTrue(source.samefile(self.target / "Hacks - S04E02E03.mkv"))

    def test_pack_without_subfolder_uses_only_the_reserved_directory(self):
        self.season("S04 E01-E02")
        p = self.preview()
        task = self.submit(p)["task"]
        source = Path(p["download"])
        source.mkdir()
        for name in ("S04E01.mkv", "S04E02.mkv"):
            (source / name).write_bytes(b"show")
        (self.disk / "S04E02.mkv").write_bytes(b"unrelated")
        self.client.get_torrents.return_value = ([dict(hash=self.digest, content_path=str(source),
                                                        progress=1, state="uploading")], False)
        self.mock("app.downloader.Downloader", return_value=self.dl)
        self.mock("app.activity_monitor._check_sorted")
        monitor_activity()
        self.assertEqual(self.db.get(Task, task["id"]).state, "sorted")
        self.assertTrue((self.target / "Hacks - S04E02.mkv").samefile(source / "S04E02.mkv"))

    def test_single_episode_keeps_its_explicit_file_preview(self):
        self.season("S04 E02")
        p = self.preview()
        self.assertNotIn("episodePack", p)
        self.assertEqual(p["destination"], str(self.target / "Hacks - S04E02"))
        self.assertIn("ticket", p)

    def test_pack_keeps_ambiguous_out_of_scope_and_occupied_files_for_review(self):
        transfer = self.season("S04 E02-E05", 6)
        key, source = self.submit_pack()
        self.target.mkdir(parents=True)
        existing = self.target / "Hacks - S04E05.mp4"
        existing.write_bytes(b"existing")
        for name in ["S04E01.mkv", "S04E02.mkv", "S04E03.mkv", "S04E03.alt.mkv", "S05E04.mkv",
                     "S04E05.mkv", "S04E06.mkv", "unidentified.mkv", "Season 5/E04.mkv"]:
            file = source / name
            file.parent.mkdir(exist_ok=True)
            file.write_bytes(b"new")
        task = self.finish_pack(key, source)
        self.assertEqual(task.state, "transfer_error")
        good = self.target / "Hacks - S04E02.mkv"
        self.assertEqual(json.loads(task.files), [str(good)])
        self.assertTrue(good.samefile(source / "S04E02.mkv"))
        self.assertCountEqual(list(self.target.iterdir()), [existing, good])
        self.assertEqual(existing.read_bytes(), b"existing")
        self.assertEqual(len(list(source.rglob("*.mkv"))), 9)
        self.assertEqual(len(transfer.mediaserver.refresh_library_by_items.call_args.args[0]), 1)

    def test_pack_refuses_changed_target_or_identity(self):
        transfer = self.season()
        p = self.preview()
        transfer._tv_path = [str(self.root)]
        self.submit(p, 409)
        self.client.add_torrent.assert_not_called()
        transfer._tv_path = [str(self.shelf)]
        key, source = self.submit_pack()
        (source / "S04E01.mkv").write_bytes(b"one")
        self.db.query(DOWNLOADMEDIAIDENTITY).one().TMDBID = "42"
        self.db.commit()
        self.assertEqual(self.finish_pack(key, source).state, "transfer_error")
        self.assertFalse(self.target.exists())
        transfer.mediaserver.refresh_library_by_items.assert_not_called()

    def test_pack_never_guesses_a_discontinuous_range_or_links_an_unrelated_episode(self):
        self.season()
        key, source = self.submit_pack()
        for name in ["S04E01E03.mkv", "S04E99.mkv", "S04E02.S03E03.mkv", "Hacks.4x02.mkv"]:
            (source / name).write_bytes(b"video")
        task = self.finish_pack(key, source)
        self.assertEqual(task.state, "transfer_error")
        self.assertEqual(json.loads(task.files), [str(self.target / "Hacks - S04E02.mkv")])

    def test_pack_can_resume_after_interrupted_link_but_flags_missing_episodes(self):
        self.season()
        key, source = self.submit_pack()
        self.target.mkdir(parents=True)
        video = source / "Hacks.S04E01E02.mkv"
        video.write_bytes(b"video")
        link = self.target / "Hacks - S04E01E02.mkv"
        link.hardlink_to(video)
        task = self.finish_pack(key, source)
        self.assertEqual(task.state, "transfer_error")
        self.assertEqual(json.loads(task.files), [str(link)])
        self.assertEqual(self.db.query(TRANSFERHISTORY).one().SEASON_EPISODE, "S04 E01-E02")
        item = self.store.inbox("viewer", False)["items"][0]
        self.assertIn("未识别到 E03", item["events"][0]["detail"])

    def test_pack_rechecks_root_and_rejects_escaping_symlink(self):
        transfer = self.season()
        key, source = self.submit_pack()
        (source / "S04E01.mkv").write_bytes(b"video")
        outside = self.root / "elsewhere"
        outside.mkdir()
        self.target.parent.symlink_to(outside, target_is_directory=True)
        task = self.finish_pack(key, source)
        self.assertEqual(task.state, "transfer_error")
        self.assertFalse(task.files)
        self.assertFalse(list(outside.iterdir()))
        transfer.mediaserver.refresh_library_by_items.assert_not_called()

    def test_pack_requires_a_single_season_and_organization_permission(self):
        self.season()
        self.post("preview", dict(self.base, episodePack=True, libraryRoot="/tmp"), 400)
        for value in ["S04-S05", "E01-E03", "S04 E05-E01"]:
            self.row.ES_STRING = value
            self.db.commit()
            self.assertTrue(self.preview()["linkUnavailable"])
            self.assertIn("ticket", self.preview(method="save"))
        self.row.ES_STRING = "S04"
        self.db.commit()
        self.assertNotIn("ticket", self.preview(rename=True))
        self.user.pris = "资源搜索,下载管理"
        self.post("preview", dict(self.base, method="link"), 403)
        p = self.preview()
        self.assertEqual(p["method"], "save")
        self.assertNotIn("libraryRoot", p)
        self.assertNotIn("episodePack", p)
        key, source = self.submit_pack()
        (source / "S04E01.mkv").write_bytes(b"one")
        self.assertEqual(self.finish_pack(key, source).state, "complete")
        self.assertFalse(self.target.exists())

    def test_deleted_while_resolving_source(self):
        check = Confirmation(self.dl, "viewer", True, self.base)
        with self.engine.begin() as conn:
            conn.execute(SEARCHRESULTINFO.__table__.delete())
        with self.assertRaisesRegex(ReviewError,"搜索结果"):
            check.reserve(self.client, self.row.ENCLOSURE, check.attrs, check.download_dir)
        self.assertEqual(self.db.query(Task).count(), 0)
