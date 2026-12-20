"""Offline integration checks for import notifications, library runs and both admin routes."""

import tempfile
import threading
import time
from collections import OrderedDict
from datetime import datetime, timezone
from pathlib import Path
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock, patch

from app import subtitle_automation as auto, subtitle_sync as sync
from app.filetransfer import _subtitles_after_import
from app.mediaserver.webhook_event import WebhookEvent
from app.subtitle_files import SubtitleError
from web.backend.user import User
from web.main import App


class SubtitleAutomationTests(TestCase):
    def mock(self, name, **kwargs):
        p = patch(name, **kwargs)
        self.addCleanup(p.stop)
        return p.start()

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.library = self.root / "library" / "movies"
        self.library.mkdir(parents=True)
        self.config = {
            "media": {"media_server": "jellyfin", "movie_path": [str(self.library)], "tv_path": str(self.library)},
            "jellyfin": {"host": "fixture", "api_key": "never-forward"},
            "emby": {"host": "second", "api_key": "never-forward"},
        }
        cfg = Mock(get_config_path=Mock(return_value=str(self.root)), get_config=Mock(side_effect=self.config.get))
        for module in ("app.subtitle_automation", "app.subtitle_files", "app.subtitle_sync"):
            self.mock(module + ".Config", return_value=cfg)
        self.mock("app.subtitle_automation._batch", new=None)
        self.mock("app.subtitle_automation._importing", new=None)
        self.mock("app.subtitle_sync._recent", new=OrderedDict())
        self.available = self.mock("app.subtitle_sync.available", return_value=True)
        self.run_job = self.mock("app.subtitle_sync._run", return_value={"state": "aligned"})
        self.refresh = self.mock("app.subtitle_sync._refresh")
        self.client = Mock()
        self.server = self.mock("app.mediaserver.MediaServer").return_value
        self.server.get_type.return_value.value = "Jellyfin"
        self.server.server = self.client
        self.rows = []
        self.client.library_tracks.side_effect = self.page
        self.addCleanup(self.finish)

    def finish(self):
        auto.stop()
        self.wait()

    def wait(self):
        until = time.monotonic() + 6
        while time.monotonic() < until:
            with auto._lock:
                if not auto._importing and (not auto._batch or auto._batch.stats["state"] not in ("scanning", "running")):
                    return
            time.sleep(.01)
        self.fail("background worker did not finish")

    def page(self, params):
        items = [row for row in self.rows if row["Type"] in params["IncludeItemTypes"]
                 and ("Ids" not in params or row["Id"] in params["Ids"].split(","))]
        start = params["StartIndex"]
        return {"Items": items[start:start + params["Limit"]], "TotalRecordCount": len(items)}

    def make(self, name="Film", kind="Movie", suffix=".zh-CN.srt"):
        video = self.library / (name + ".mkv")
        video.write_bytes(b"test")
        sub = video.with_suffix(suffix)
        sub.write_bytes(b"source")
        self.rows.append({"Type": kind, "Id": str(len(self.rows) + 1), "Path": str(video),
                          "DateCreated": datetime.now(timezone.utc).isoformat()})
        return video, sub

    def flush(self, attempt=0):
        with auto._store() as db:
            db.execute("UPDATE imports SET due=0,attempt=?", (attempt,))
        auto.tick()
        self.wait()

    def batch(self, scope="all"):
        auto.start(scope)
        self.wait()
        return auto.status()["batch"]

    def test_transfer_enqueues_exact_output_only_after_subtitle_download(self):
        self.make("Wrong")
        video, sub = self.make("Right")
        sub.unlink()
        with patch("app.filetransfer.Subtitle") as provider:
            provider.return_value.download_subtitle.side_effect = lambda _: sub.write_bytes(b"downloaded")
            _subtitles_after_import([{}], [str(video)])
        self.assertTrue(auto.status()["enabled"])
        self.assertEqual(auto.status()["pending"], 1)
        self.client.library_tracks.assert_not_called()
        auto.tick()
        self.run_job.assert_not_called()
        self.flush()
        self.run_job.assert_called_once()
        job = self.run_job.call_args.args[0]
        self.assertEqual((job.video, job.subtitle, job.item_id), (video, sub, "2"))
        self.assertEqual(auto.status()["pending"], 0)
        self.assertNotIn(str(video).encode(), auto._path().read_bytes())

    def test_retry_waits_for_index_and_ignores_a_replaced_video(self):
        video, _ = self.make()
        auto.transferred([str(video)] * 2)
        rows, self.rows = self.rows, []
        self.flush()
        self.assertEqual(auto.status()["pending"], 1)
        self.rows = rows
        video.write_bytes(b"replacement")
        self.flush(attempt=len(auto._RETRY))
        self.run_job.assert_not_called()
        self.assertEqual(auto.status()["pending"], 0)
        auto.transferred([video])
        self.flush()
        self.run_job.assert_called_once()

    def test_webhooks_recheck_item_id_ignore_wrong_server_and_deletions(self):
        handler = object.__new__(WebhookEvent)
        self.make()
        self.make("Episode", "Episode")
        with patch.object(handler, "_WebhookEvent__schedule_library_sync"):
            handler.jellyfin_action(dict(NotificationType="ItemDeleted", ItemId="1"))
            handler.jellyfin_action(dict(NotificationType="ItemAdded", ItemId="../library"))
            handler.jellyfin_action(dict(NotificationType="ItemAdded", ItemId="1", ItemType="Series"))
            handler.emby_action({"Event": "library.new", "Item": {"Type": "Movie", "Id": "1"}})
            self.assertEqual(auto.status()["pending"], 0)
            handler.jellyfin_action(dict(NotificationType="ItemAdded", ItemId="2", Path="/never/use.mkv"))
            # The service may ignore a filter. Do not let the response expand the scope.
            self.client.library_tracks.side_effect = lambda _: dict(Items=self.rows, TotalRecordCount=2)
            self.flush()
            self.assertEqual(self.run_job.call_args.args[0].item_id, "2")
            self.config["media"]["media_server"] = "emby"
            self.server.get_type.return_value.value = "Emby"
            handler.emby_action({"Event": "library.new", "Item": {"Type": "Movie", "Id": 1}})
            self.flush()
            self.assertEqual(self.run_job.call_args.args[0].server, "Emby")
            self.assertEqual(self.run_job.call_args.args[0].item_id, "1")

    def test_old_or_undated_webhook_cannot_turn_into_a_backfill(self):
        video, _ = self.make()
        self.make("MissingDate")
        self.rows[0]["DateCreated"] = "2001-01-02T00:00:00.1234567Z"
        del self.rows[1]["DateCreated"]
        for key in ("1", "2"):
            auto.added("jellyfin", key)
        self.flush()
        self.run_job.assert_not_called()
        self.assertEqual(auto.status()["pending"], 0)
        # A real transfer can carry an old creation date.
        auto.transferred([video])
        self.flush()
        self.run_job.assert_called_once()

    def test_opt_out_survives_late_events_and_global_disable_discards_imports(self):
        video, sub = self.make()
        auto.transferred([video])
        auto.declined(video, sub)
        auto.added("jellyfin", "1")
        self.flush()
        self.run_job.assert_not_called()
        auto.transferred([video])
        auto.set_enabled(False)
        auto.added("jellyfin", "1")
        self.assertEqual(auto.status()["pending"], 0)
        self.assertFalse(auto.status()["enabled"])
        self.assertEqual(self.batch()["aligned"], 1)
        auto.set_enabled(True)
        self.assertEqual(self.batch()["skipped"], 1)

    def test_multi_version_ownership_skip_unsupported_and_dont_touch_originals(self):
        main, first = self.make()
        second, other = self.make("Film.4K", suffix=".cht.ass")
        item = self.rows.pop()
        self.rows[0]["MediaSources"] = [{"Path": str(main)}, {"Path": item["Path"]}]
        for ext in (".en.srt", ".zh.vtt", ".校时版.zh.srt", ".und.ass"):
            main.with_suffix(ext).touch()
        main.with_suffix(".zh.ssa").symlink_to(first)
        self.make("Episode", "Episode")
        self.make("Ambiguous")[0].with_suffix(".mp4").touch()
        self.rows.append({"Type": "Movie", "Id": "http", "Path": "https://fixture/movies/Film.mkv"})
        stats = self.batch("movies")
        self.assertEqual((stats["state"], stats["aligned"], stats["unavailable"]), ("done", 2, 1))
        self.assertEqual([(c.args[0].video, c.args[0].subtitle, c.args[0].item_id)
                          for c in self.run_job.call_args_list], [(main, first, "1"), (second, other, "1")])
        self.assertEqual(self.batch("episodes")["aligned"], 1)
        self.assertEqual(first.read_bytes(), b"source")
        self.refresh.assert_not_called()

    def test_real_episode_stream_language_and_unknown_tracks(self):
        video, sub = self.make("Series.S01E03", "Episode", ".ssa")
        self.rows[0].update(SeriesId="not-the-episode", MediaStreams=[
            {"Type": "Subtitle", "IsExternal": True, "Path": str(sub), "Language": "chi"}])
        self.make("Unknown", "Episode", ".srt")
        self.run_job.return_value = {"state": "review"}
        self.assertEqual(self.batch()["review"], 1)
        self.assertEqual(self.batch()["skipped"], 1)
        self.assertEqual(self.run_job.call_args.args[0].video, video)
        self.assertEqual(self.run_job.call_args.args[0].item_id, "1")

    def test_scan_is_paged_and_never_overflows_interactive_queue(self):
        for i in range(105):
            self.make(f"File{i}")
        stats = self.batch()
        self.assertEqual(self.client.library_tracks.call_count, 2)
        self.assertEqual((stats["scanned"], stats["aligned"], stats["failed"]), (105, 105, 0))
        self.assertEqual(self.batch()["skipped"], 105)

    def test_stop_finishes_only_in_flight_pair_and_preserves_manual_priority(self):
        self.make()
        self.make("Next")
        manual, sub = self.make("Manual", "Episode")
        entered, release = threading.Event(), threading.Event()
        def hold(job):
            entered.set()
            release.wait(3)
            return {"state": "aligned"}
        self.run_job.side_effect = hold
        auto.start("movies")
        try:
            self.assertTrue(entered.wait(3))
            with self.assertRaises(SubtitleError):
                auto.start("movies")
            self.assertEqual(sync.submit(manual, sub, item_id="3", server="Jellyfin")["state"], "queued")
            auto.stop()
            self.assertEqual(auto.status()["batch"]["state"], "stopping")
        finally:
            release.set()
        self.wait()
        self.assertEqual(auto.status()["batch"]["state"], "stopped")
        self.assertEqual([c.args[0].item_id for c in self.run_job.call_args_list], ["1", "3"])

    def test_no_writes_on_partial_scan_or_changed_file(self):
        self.make()
        _, sub = self.make("Other")
        self.client.library_tracks.side_effect = [
            {"Items": self.rows[:1], "TotalRecordCount": 2}, {"Items": [], "TotalRecordCount": 2}]
        self.assertEqual(self.batch()["state"], "failed")
        self.run_job.assert_not_called()
        self.client.library_tracks.side_effect = self.page
        def replace(job):
            sub.write_bytes(b"changed during batch")
            return {"state": "aligned"}
        self.run_job.side_effect = replace
        self.assertEqual(self.batch()["skipped"], 1)
        self.run_job.assert_called_once()

    def test_admin_only_no_client_paths_csrf_confirmation_and_personal_mobile(self):
        web = App.test_client()
        user = User(dict(id=0, account_key="admin", name="test", pris="我的媒体库,下载管理"))
        users = self.mock("web.main.User").return_value
        users.get.return_value = users.get_user.return_value = user
        with web.session_transaction() as session:
            session["_user_id"] = "0"
            session["account_key"] = user.account_key
            session["_ui_csrf"] = "csrf"
        path = "/api/web/library/subtitle-automation"
        csrf = {"X-UI-CSRF": "csrf"}
        self.assertEqual(web.get(path).status_code, 200)
        self.assertEqual(web.post(path, json={"enabled": False}).status_code, 403)
        for data in ({"enabled": 1}, {"action": "start", "scope": "all"},
                     {"action": "start", "scope": "../bad", "confirmed": True},
                     {"action": "start", "scope": "all", "confirmed": True, "path": "/tmp"}):
            self.assertEqual(web.post(path, headers=csrf, json=data).status_code, 400)
        self.client.library_tracks.assert_not_called()
        user.id = 8
        self.assertEqual(web.get(path).status_code, 403)
        user.id = 0
        native = "/api/v1/mobile/companion/library/subtitle-automation"
        self.mock("web.security.is_api_key_authorized").return_value = False
        self.mock("web.security.token_user").return_value = user
        request = dict(action="start", scope="episodes", confirmed=True)
        res = web.post(native, json=request, headers={"Authorization": "personal"})
        self.assertEqual(res.status_code, 200)
        self.assertEqual(res.json["batch"]["scope"], "episodes")
        self.assertNotIn("never-forward", res.text)
        self.wait()
        self.assertEqual(web.get(path).json["batch"]["state"], "done")
        user.pris = "我的媒体库"
        self.assertEqual(web.post(native, json=request, headers={"Authorization": "personal"}).status_code, 403)
        self.available.return_value = False
        with self.assertRaises(SubtitleError):
            auto.start("all")
