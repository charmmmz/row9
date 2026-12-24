"""Exercise the inbox from legacy queue to publication with isolated media."""
import json
import os
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Barrier
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock, patch

from sqlalchemy import create_engine
from sqlalchemy.orm import Session

from app.activity import ActivityLog, Task
from app.activity_monitor import confirm_library, conflict_info, transferred
from app.activity_review import reconcile
from app.db.models import Base, CONFIGSYNCPATHS, DOWNLOADMEDIAIDENTITY, TRANSFERHISTORY, TRANSFERUNKNOWN
from app.filetransfer import FileTransfer
from app.utils.types import MediaType
from web.backend.user import User
from web.main import App


class ReviewFixture(TestCase):
    def mock(self, name):
        p = patch(name)
        self.addCleanup(p.stop)
        return p.start()

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.library, self.download = self.root / "movies", self.root / "video"
        self.library.mkdir()
        self.download.mkdir()
        self.source = self.download / "Arrival.2160p.mkv"
        self.source.write_bytes(b"movie")
        self.side = self.source.with_suffix(".zh-CN.srt")
        self.side.write_bytes(b"sub")
        self.target = self.library / "Arrival (2016)" / "Arrival (2016).mkv"
        self.engine = create_engine("sqlite:///" + str(self.root / "db"))
        self.addCleanup(self.engine.dispose)
        Base.metadata.create_all(self.engine)
        self.store = ActivityLog(self.engine)
        with self.store.writer() as db:
            db.add(CONFIGSYNCPATHS(SOURCE=str(self.download), DEST=str(self.library), MODE="link", ENABLED=1))
            db.add(TRANSFERUNKNOWN(PATH=str(self.source), DEST=str(self.library), STATE="N", MODE="硬链接"))
        self.user = User({"id": 0, "name": "review-test", "pris": "资源搜索,媒体整理,我的媒体库"})
        engine = patch("app.activity._Engine", self.engine)
        engine.start()
        self.addCleanup(engine.stop)
        users = self.mock("web.main.User").return_value
        users.get.return_value = users.get_user.return_value = self.user
        self.mock("app.media.meta.metainfo.WordsHelper").return_value.process.side_effect = lambda title: (title, [], {})
        self.mock("app.filetransfer.Media").return_value.get_tmdb_en_title.return_value = "Arrival"
        self.mock("web.backend.activity_review.MediaDb").return_value.film_rows.return_value = []
        self.transfer = object.__new__(FileTransfer)
        self.transfer._movie_path = [str(self.library)]
        self.transfer._movie_dir_rmt_format = self.transfer._movie_file_rmt_format = "{title} ({year})"
        self.transfer._refresh_mediaserver = True
        self.transfer.mediaserver = Mock()
        self.transfer._min_filesize = 0
        self.transfer.media = Mock()
        self.transfer.media.get_episode_title.return_value = ""
        self.transfer.media.get_tmdb_info.return_value = {
            "id": 42, "title": "Arrival", "original_title": "Arrival",
            "release_date": "2016-10-01", "media_type": MediaType.MOVIE,
        }
        self.mock("web.backend.activity_review.FileTransfer").return_value = self.transfer
        self.client = App.test_client()
        with self.client.session_transaction() as sess:
            sess["_user_id"], sess["account_key"], sess["_ui_csrf"] = self.user.id, self.user.account_key, "test"

class ReviewTest(ReviewFixture):
    def feed(self, tab="issues"):
        r = self.client.get("/api/web/activity?tab=" + tab)
        self.assertEqual(r.status_code, 200)
        self.assertNotIn("_unknown", r.text)
        self.assertNotIn(str(self.root), r.text)
        return r.json

    def call(self, action, expected=200, **kw):
        result = self.client.post("/api/web/activity/review/" + action, json={**self.keys, **kw},
                                  headers={"X-UI-CSRF": "test"})
        self.assertEqual(result.status_code, expected, result.text[:200])
        return result.json

    def begin(self):
        reconcile(self.store)
        reconcile(self.store)
        inbox = self.feed()
        self.assertEqual(inbox["issues"], 1)
        item = inbox["items"][0]
        self.keys = {key: item[key] for key in ("id", "revision")}
        return item

    def preview(self):
        self.begin()
        return self.call("preview", tmdbid="42")

    def test_unmatched_files_require_admin_and_organize_permission(self):
        files = self.mock("web.ui.WebAction")
        with patch("web.ui.is_admin", return_value=False):
            self.assertEqual(self.client.get("/api/web/activity/unmatched").json, {"items": []})
        with patch("web.ui.permissions", return_value={"下载管理"}):
            self.assertEqual(self.client.get("/api/web/activity/unmatched").status_code, 403)
        files.assert_not_called()

    def test_mobile_file_review_is_scoped_and_not_listed_twice(self):
        self.begin()
        self.mock("web.security.token_user").return_value = self.user
        self.mock("web.ui.WebAction").return_value.get_unknown_list.return_value = {
            "code": 0, "items": [{"id": 1}, {"id": 2}]}
        headers = {"Authorization": "personal"}
        url = "/api/v1/mobile/companion/activity/"
        self.assertEqual(self.client.get(url+"unmatched", headers=headers).json["items"], [{"id": 2}])
        self.assertEqual(self.client.get("/api/web/activity/unmatched").json["items"], [{"id": 2}])
        self.assertEqual(self.client.get("/api/web/unknown").json["items"], [{"id": 1}, {"id": 2}])
        preview = self.client.post(url+"review/preview", headers=headers, json=dict(self.keys, tmdbid="42"))
        self.assertEqual(preview.status_code, 200, preview.text)
        fields = dict(self.keys, ticket=preview.json["ticket"], method="link", subtitles=True, decision="import")
        other = self.client.post(url+"review/commit", headers={"Authorization": "other"}, json=fields)
        self.assertEqual(other.status_code, 409)
        self.assertFalse(self.target.exists())
        result = self.client.post(url+"review/commit", headers=headers, json=fields)
        self.assertEqual(result.status_code, 200, result.text)
        self.assertTrue(self.source.samefile(self.target))

    def submit(self, plan, expected=200, decision="import", method="link", include=True):
        return self.call("commit", expected, decision=decision, ticket=plan["ticket"], method=method, subtitles=include)

    def test_read_is_not_resolve_and_confirmed_links_reach_library(self):
        self.source.with_name("Arrival.2160p.Extended.mkv").touch()
        self.source.with_name("Arrival.2160p.Extended.zh.srt").touch()
        item = self.begin()
        self.assertTrue(item["directory"])
        self.assertEqual(item["review"], "identify")
        self.assertEqual(self.client.post("/api/web/activity/read", json={**self.keys, "operation": "read"},
                                          headers={"X-UI-CSRF": "test"}).status_code, 200)
        self.assertEqual(self.feed()["unread"], 0)
        self.assertEqual(self.feed()["issues"], 1)
        info = self.call("inspect")
        self.assertEqual(info["source"]["spec"]["resolution"], "4K")
        p = self.call("preview", tmdbid="42")
        self.assertEqual(p["subtitles"], ["Arrival (2016).zh-CN.srt"])
        self.assertEqual(p["method"], "link")
        self.assertFalse(self.target.parent.exists())
        self.submit(p)
        self.assertTrue(self.source.samefile(self.target))
        self.assertTrue(self.side.samefile(self.target.with_suffix(".zh-CN.srt")))
        self.submit(p, 409)
        reconcile(self.store)
        self.assertEqual(self.feed()["issues"], 0)
        with Session(self.engine) as db:
            self.assertEqual(db.query(TRANSFERUNKNOWN).one().STATE, "Y")
            self.assertEqual(db.query(TRANSFERHISTORY).one().DEST_FILENAME, self.target.name)
            task = db.get(Task, item["id"])
            self.assertEqual(task.state, "sorted")
        self.transfer.mediaserver.refresh_library_by_items.assert_called_once()
        notice = self.transfer.mediaserver.refresh_library_by_items.call_args.args[0]
        self.assertEqual([i["directory"] for i in notice], [str(self.target.parent)])
        self.assertEqual([i["filename"] for i in notice], [self.target.name])
        server = Mock(server_type="Jellyfin")
        self.assertTrue(confirm_library(self.store, task, server, [
            {"tmdbid": "42", "type": "Movie", "path": str(self.target)}]))
        self.assertEqual(self.feed("all")["items"][0]["state"], "ready")

    def test_only_admin_sees_orphans_and_search_and_session_are_required(self):
        plan = self.preview()
        self.user.pris = "媒体整理"
        self.call("inspect", 403)
        self.user.pris = "资源搜索,我的媒体库,下载管理"
        self.assertFalse(self.feed()["items"])
        self.call("inspect", 403)
        self.user.pris = "资源搜索,媒体整理"
        self.user.id = 7
        self.assertFalse(self.feed()["items"])
        self.call("inspect", 409)
        self.user.id = 0
        self.assertEqual(self.client.post("/api/web/activity/review/inspect", json=self.keys).status_code, 403)
        self.call("preview", 400, path=str(self.source), tmdbid="42")
        self.call("preview", 400, tmdbid="../42")
        self.submit({**plan, "ticket": "invalid"}, 409)
        with patch("itsdangerous.timed.TimestampSigner.get_timestamp", return_value=int(time.time()) + 301):
            self.submit(plan, 409)
        self.assertFalse(self.target.exists())

    def test_directory_watcher_reports_the_actual_movie_directory(self):
        from app.media.meta import MetaInfo
        from app.utils.types import RmtMode, SyncType

        movie = MetaInfo(title=self.source.name, mtype=MediaType.MOVIE)
        movie.set_tmdb_info(self.transfer.media.get_tmdb_info.return_value)
        self.transfer.media.get_media_info_on_files.return_value = {str(self.source): movie}
        self.transfer.dbhelper = Mock()
        self.transfer.threadhelper = Mock()
        self.transfer.progress = Mock()
        self.transfer.message = Mock()
        self.transfer._scraper_flag = False
        with patch("app.filetransfer.Subtitle"):
            self.transfer.transfer_media(SyncType.MON, str(self.source), RmtMode.LINK, target_dir=str(self.library))
        self.assertTrue(self.source.samefile(self.target))
        row, = self.feed("all")["items"]
        self.assertEqual((row["state"], row["tmdbid"], row["files"]), ("sorted", "42", [self.target.name]))
        self.assertTrue(row["directory"])
        self.assertFalse(row["watchable"])
        notice = self.transfer.mediaserver.refresh_library_by_items.call_args.args[0]
        self.assertEqual([i["directory"] for i in notice], [str(self.target.parent)])
        self.assertEqual([i["filename"] for i in notice], [self.target.name])

    def test_known_series_and_disc_files_stay_in_classic_review(self):
        shows = self.root / "tv"
        with self.store.writer() as db:
            for name, dest in [("Show.S02E01.mkv", ""), ("Disc.iso", ""), ("BDMV/STREAM/00001.m2ts", ""),
                               ("Unrecognized.mkv", str(shows / "new"))]:
                db.add(TRANSFERUNKNOWN(PATH=str(self.download / name), DEST=dest, STATE="N", MODE="硬链接"))
        with patch("app.activity_review.Config") as config:
            config.return_value.get_config.return_value = {"tv_path": str(shows), "movie_path": [str(self.library)]}
            self.assertEqual(self.begin()["title"], self.source.name)
        with Session(self.engine) as db:
            self.assertEqual(db.query(TRANSFERUNKNOWN).filter_by(STATE="N").count(), 5)

    def test_personal_failure_preserves_task_and_other_accounts_cannot_claim_it(self):
        i = self.store.create("personal", {"subscription": False, "type": "MOV", "title": "Arrival"})
        self.store.observe(i, "complete", str(self.source))
        self.store.transfer(i, failure="未匹配")
        reconcile(self.store)
        self.assertFalse(self.feed()["items"])
        self.assertEqual(self.store.inbox("personal", False, files=True)["items"][0]["review"], "identify")
        with Session(self.engine) as db:
            self.assertEqual(db.query(Task).count(), 1)
        with self.store.writer() as db:
            db.query(TRANSFERUNKNOWN).one().STATE = "Y"
        reconcile(self.store)
        self.assertEqual(self.store.inbox("personal", False)["issues"], 0)

    def test_stale_source_and_legacy_changes_fail_closed(self):
        p = self.preview()
        self.source.write_bytes(b"different")
        self.submit(p, 409)
        p = self.preview()
        with self.store.writer() as db:
            db.query(CONFIGSYNCPATHS).one().MODE = "copy"
        self.submit(p, 409)
        p = self.preview()
        self.assertEqual(p["method"], "copy")
        with self.store.writer() as db:
            db.query(TRANSFERUNKNOWN).one().STATE = "Y"
        self.submit(p, 409)
        self.assertFalse(self.target.exists())

    def test_review_uses_the_hash_link_instead_of_a_filename_search(self):
        task = self.store.create(self.user.account_key, dict(type="MOV", tmdbid="", title="opaque", subscription=False))
        self.store.bind(task, "Qbittorrent", "a" * 40)
        self.store.observe(task, "complete", str(self.source))
        initial = self.begin()
        self.assertEqual(initial["tmdbid"], "")
        self.store.mark(self.user.account_key, True, "read", initial["revision"], task, directory=True)
        with self.store.writer() as db:
            db.add(DOWNLOADMEDIAIDENTITY(DOWNLOAD_ID="a" * 40, TITLE="Arrival", TYPE="MOV", TMDBID="42",
                                         POSTER="/arrival.jpg", TORRENT_NAME="different"))
        item = self.begin()
        self.assertEqual(item["revision"], initial["revision"])
        self.assertFalse(item["unread"])
        self.assertEqual((item["id"], item["tmdbid"], item["title"]), (task, "42", "Arrival"))
        self.assertTrue(item["image"].endswith("/arrival.jpg"))
        with patch("web.backend.activity_review.MetaInfo") as parse:
            self.assertEqual(self.call("inspect")["query"], "42")
            parse.assert_not_called()
        self.assertFalse(self.target.exists())

    def test_watcher_retry_does_not_realert_or_duplicate_a_review(self):
        item = self.begin()
        self.store.mark(self.user.account_key, True, "read", item["revision"], item["id"], directory=True)
        transferred(str(self.source), [], [], True)
        reconcile(self.store)
        inbox = self.feed()
        self.assertEqual(inbox["unread"], 0)
        self.assertEqual(inbox["items"][0]["revision"], item["revision"])
        transferred(str(self.source), [str(self.target)], [], False)
        reconcile(self.store)
        self.assertFalse(self.feed()["items"])
        with Session(self.engine) as db:
            self.assertEqual(db.query(TRANSFERUNKNOWN).one().STATE, "Y")
            self.assertEqual(db.query(Task).one().state, "sorted")

    def test_collision_uses_alternate_name_and_never_truncates(self):
        p = self.preview()
        self.target.parent.mkdir()
        self.target.write_bytes(b"original")
        self.submit(p, 409)
        p = self.preview()
        self.assertEqual(p["old"]["bytes"], 8)
        self.assertEqual(p["target"]["name"], "Arrival (2016) - 2160p.mkv")
        self.submit(p, 409)
        self.target.write_bytes(b"updated")
        self.submit(p, 409, "both")
        p = self.preview()
        self.submit(p, decision="both")
        self.assertTrue(self.source.samefile(self.target.parent / p["target"]["name"]))
        self.assertEqual(self.target.read_bytes(), b"updated")

    def test_skip_after_identifying_keeps_movie_name_and_protects_both_editions(self):
        self.target.parent.mkdir()
        self.target.write_bytes(b"old")
        existing = self.target.with_name("Arrival (2016) - 2160p.mkv")
        existing.write_bytes(b"another")
        plan = self.preview()
        self.assertEqual(plan["target"]["name"], "Arrival (2016) - 2160p (2).mkv")
        self.submit(plan, decision="skip")
        self.transfer.mediaserver.refresh_library_by_items.assert_not_called()
        reconcile(self.store)
        self.assertEqual(self.feed()["issues"], 0)
        self.assertEqual(self.feed("all")["items"][0]["title"], "Arrival")
        self.assertEqual(existing.read_bytes(), b"another")
        self.assertEqual(self.target.read_bytes(), b"old")
        self.assertFalse((existing.parent / plan["target"]["name"]).exists())

    def test_existing_download_conflict_can_skip_without_touching_files(self):
        self.target.parent.mkdir()
        self.target.write_bytes(b"old")
        i = self.store.create(self.user.account_key, {"title": "Arrival", "type": "MOV", "tmdbid": "42",
                                                    "resolution": "4K", "subscription": False})
        self.store.observe(i, "complete", str(self.source))
        self.store.transfer(i, conflict=conflict_info(self.source, self.target, "4K"))
        with self.store.writer() as db:
            db.query(TRANSFERUNKNOWN).delete()
        self.assertEqual(self.begin()["review"], "conflict")
        p = self.call("inspect")
        self.submit(p, decision="skip")
        self.assertEqual(self.feed()["issues"], 0)
        self.assertEqual(self.feed("all")["items"][0]["state"], "skipped")
        self.assertEqual(self.target.read_bytes(), b"old")
        self.assertEqual(self.source.read_bytes(), b"movie")
        self.assertFalse((self.target.parent / p["target"]["name"]).exists())

    def test_directory_conflict_survives_rescan_and_drops_old_resolution(self):
        self.target.parent.mkdir()
        old = self.target.with_suffix(".1080p.mkv")
        old.write_bytes(b"previous edition")
        with self.store.writer() as db:
            db.query(TRANSFERUNKNOWN).delete()
        movie = SimpleNamespace(type=MediaType.MOVIE, title="Arrival", year=2016,
                                tmdb_id=42, resource_pix="2160p")
        for _ in range(2):
            transferred(str(self.download), [], [(self.source, old)], False, directory_movie=movie)
        self.assertEqual(self.begin()["review"], "conflict")
        p = self.call("inspect")
        self.assertEqual(p["target"]["name"], "Arrival (2016) - 2160p.mkv")
        self.submit(p, decision="both")
        self.assertTrue(self.source.samefile(old.parent / p["target"]["name"]))
        self.assertEqual(old.read_bytes(), b"previous edition")
        transferred(str(self.download), [], [(self.source, old)], False, directory_movie=movie)
        self.assertFalse(self.feed()["items"])

    def test_two_confirmations_share_one_outcome(self):
        p = self.preview()
        first = self.client
        other = App.test_client()
        with other.session_transaction() as sess:
            sess["_user_id"], sess["account_key"], sess["_ui_csrf"] = self.user.id, self.user.account_key, "test"
        barrier = Barrier(2)

        def submit(client):
            barrier.wait(timeout=5)
            return client.post("/api/web/activity/review/commit", headers={"X-UI-CSRF": "test"},
                               json={**self.keys, "ticket": p["ticket"], "decision": "import",
                                     "method": "link", "subtitles": True}).status_code

        with ThreadPoolExecutor(max_workers=2) as pool:
            self.assertEqual(sorted(pool.map(submit, [first, other])), [200, 409])
        self.assertTrue(self.target.samefile(self.source))
        self.assertTrue(self.target.with_suffix(".zh-CN.srt").samefile(self.side))
        with Session(self.engine) as db:
            self.assertEqual(db.query(TRANSFERHISTORY).count(), 1)

    def test_no_import_from_ambiguous_owners_or_another_users_torrent_folder(self):
        for owner in ("a", "b"):
            i = self.store.create(owner, {"type": "MOV", "subscription": False})
            self.store.observe(i, "complete", str(self.source))
        reconcile(self.store)
        self.assertEqual(self.feed()["issues"], 0)
        with self.store.writer() as db:
            db.query(Task).update({Task.source: str(self.download)})
        reconcile(self.store)
        self.assertEqual(self.feed()["issues"], 0)

    def test_ticket_does_not_survive_session_rotation(self):
        plan = self.preview()
        with self.client.session_transaction() as sess:
            sess["_ui_csrf"] = "another-session"
        result = self.client.post("/api/web/activity/review/commit",
                                  headers={"X-UI-CSRF": "another-session"},
                                  json={**self.keys, "ticket": plan["ticket"], "decision": "import",
                                        "method": "link", "subtitles": False})
        self.assertEqual(result.status_code, 409)
        self.assertFalse(self.target.parent.exists())

    def test_occupied_subtitle_and_changed_subtitle_protect_the_movie(self):
        p = self.preview()
        self.side.write_bytes(b"changed")
        self.submit(p, 409)
        p = self.preview()
        self.target.parent.mkdir()
        existing = self.target.with_suffix(".zh-CN.srt")
        existing.write_bytes(b"already here")
        self.submit(p, 409)
        self.assertFalse(self.target.exists())
        self.submit(p, include=False)
        self.assertEqual(existing.read_bytes(), b"already here")

    def test_publish_failure_rolls_back_only_this_attempt(self):
        p = self.preview()
        link = os.link

        def link_first(src, dst, **kw):
            if dst == self.target.name:
                raise FileExistsError
            link(src, dst, **kw)

        with patch("web.backend.activity_review.os.link", side_effect=link_first):
            self.submit(p, 409)
        self.assertEqual(list(self.target.parent.iterdir()), [])
        self.assertEqual(self.feed()["issues"], 1)

    def test_directory_changed_to_symlink_never_escapes_library(self):
        p = self.preview()
        self.target.parent.symlink_to(self.download, target_is_directory=True)
        self.submit(p, 422)
        self.assertFalse((self.download / self.target.name).exists())

    def test_copy_is_asynchronous_and_does_not_change_rules(self):
        p = self.preview()
        worker = self.mock("web.backend.activity_review.ThreadHelper").return_value.start_thread
        self.submit(p, 202, method="copy", include=False)
        self.assertEqual(self.feed("active")["items"][0]["state"], "copying")
        self.submit(p, 409, method="copy")
        fn, args = worker.call_args.args
        fn(*args)
        self.assertFalse(self.target.samefile(self.source))
        self.assertEqual(self.target.read_bytes(), b"movie")
        self.assertEqual(list(self.target.parent.iterdir()), [self.target])
        with Session(self.engine) as db:
            self.assertEqual(db.query(CONFIGSYNCPATHS).one().MODE, "link")
            self.assertEqual(db.query(TRANSFERHISTORY).one().MODE, "复制")

    def test_copy_write_error_cleans_staged_files_and_can_retry(self):
        plan = self.preview()
        worker = self.mock("web.backend.activity_review.ThreadHelper").return_value.start_thread
        self.submit(plan, 202, method="copy")
        fn, args = worker.call_args.args
        with patch("web.backend.activity_review.os.fsync", side_effect=OSError("disk full")):
            fn(*args)
        self.assertEqual(list(self.target.parent.iterdir()), [])
        self.assertEqual(self.feed()["items"][0]["review"], "identify")
        self.assertTrue(self.feed()["items"][0]["unread"])
        self.submit(plan, 409)
        self.submit(self.preview())
        self.assertTrue(self.target.samefile(self.source))

    def test_interrupted_copy_recovers_and_old_worker_cannot_finish(self):
        p = self.preview()
        worker = self.mock("web.backend.activity_review.ThreadHelper").return_value.start_thread
        self.submit(p, 202, method="copy")
        fn, args = worker.call_args.args
        with self.store.writer() as db:
            task = db.query(Task).one()
            attrs = json.loads(task.media)
            attrs["_copy"]["at"] = 0
            task.media = json.dumps(attrs)
        reconcile(self.store)
        self.assertEqual(self.feed()["issues"], 1)
        fn(*args)
        self.assertFalse(self.target.exists())
        self.assertEqual(list(self.target.parent.iterdir()), [])
