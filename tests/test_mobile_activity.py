"""Exercise the actual inbox, installation cursors and APNs serialization without a network."""
import json
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import patch

from sqlalchemy import create_engine
from sqlalchemy.orm import Session

from app.activity import ActivityLog, Task, SHARED
from app.db.models import Base
from app.mobile_activity import MobileActivityFeed
from app.mobile_apns import APNsResponse
from app.mobile_download_monitor import MobileDownloadMonitor
from app.mobile_event_notifier import MobileEventNotifier
from app.mobile_push_store import MobilePushStore
from app.utils.types import DownloaderType
from tests.test_mobile_push import FakeDownloader, FakeAPNsSender


class MobileActivityTest(TestCase):
    def setUp(self):
        engine = create_engine("sqlite://")
        self.addCleanup(engine.dispose)
        Base.metadata.create_all(engine)
        self.log = ActivityLog(engine)
        self.user = SimpleNamespace(username="a", account_key="owner", id=1, pris="下载管理,我的媒体库,探索")
        self.feed = MobileActivityFeed(engine, lambda name: self.user)
        session = Session(engine)
        self.addCleanup(session.close)
        self.store = MobilePushStore(SimpleNamespace(query=session.query, insert=session.add, commit=session.commit,
                                                     rollback=session.rollback))
        self.sender = FakeAPNsSender()
        self.downloader = FakeDownloader([])
        self.config = {"enabled": True, "completion_notifications_enabled": True, "live_activity_updates_enabled": True}
        self.alert = MobileEventNotifier(self.store, self.sender, self.config)
        self.monitor = MobileDownloadMonitor(store=self.store, sender=self.sender, config=self.config,
                                             event_notifier=self.alert, downloader=self.downloader,
                                             activity_feed=self.feed)
        self.register("a1")

    def register(self, token):
        self.store.register_device(token, "a", token, "com.charm.row9", "development", "1",
                                   account="owner", scope="scope")

    def start(self, key="1", owner="owner", **overrides):
        media = dict(title="星际穿越", type="MOV", year="2014", subscription=False, tmdbid="157336",
                     resolution="2160p", backdrop="https://image.tmdb.org/t/p/original/abcd.jpg")
        task = self.log.create(owner, dict(media, **overrides))
        self.log.bind(task, DownloaderType.QB.value, key * 40)
        self.log.submitted(task, True)
        self.log.observe(task, "running", live={"progress": 72, "speed": 2000})
        return task

    def ready(self, task, path="/nas/film.mkv"):
        self.log.transfer(task, [path])
        with Session(self.log.engine) as db:
            rev = db.get(Task, task).latest
        self.assertTrue(self.log.ready(task, rev, "Jellyfin", [path], "exact"))

    def track(self, task):
        self.store.register_live_activity("a1", "live1", "1"*40, "dd", "development", "星际穿越",
                                          "Downloading", 72, "", binding=self.feed.bind(self.user, task))

    def test_wait_for_import_and_exact_completion(self):
        task = self.start(delivery="link")
        self.track(task)
        with Session(self.log.engine) as db:
            version = db.get(Task, task).latest
        self.log.ready(task, version, "Jellyfin", ["/nas/film.mkv"], "early")
        self.monitor.run_once()
        self.assertEqual(self.sender.live_activity_payloads[-1]["aps"]["content-state"]["progress"], 72)
        self.log.observe(task, "complete")
        self.monitor.run_once()
        self.monitor.run_once()
        self.assertEqual(self.sender.live_activity_events, ["update", "update"])
        self.assertEqual(self.sender.live_activity_payloads[-1]["aps"]["content-state"]["state"], "Importing")
        self.assertEqual(self.sender.alert_payloads, [])
        self.ready(task)
        def specs(items, destinations):
            self.assertEqual(destinations, {task: ["/nas/film.mkv"]})
            items[0]["formats"] = {"resolution": "4K", "effect": "hdr", "sound": "ma"}
        with patch("app.mobile_activity.library_formats", specs):
            self.monitor.run_once()
            self.monitor.run_once()
        self.assertEqual(self.sender.live_activity_events, ["update", "update", "end"])
        self.assertEqual(self.sender.live_activity_payloads[-1]["aps"]["content-state"]["state"], "Ready")
        payload, = self.sender.alert_payloads
        self.assertEqual(payload["aps"]["category"], "ROW9_WATCH")
        self.assertEqual(payload["aps"]["mutable-content"], 1)
        self.assertEqual(payload["aps"]["alert"], {"title": "星际穿越", "body": "4K HDR 版已可观看"})
        self.assertEqual(payload["row9"]["task"], task)
        self.assertEqual(payload["row9"]["art"], "abcd.jpg")
        self.assertNotIn("/nas/", json.dumps(payload))

    def test_save_only_without_tracking_private_and_no_backfill(self):
        self.log.observe(self.start(delivery="save"), "complete")
        self.register("b2")
        self.log.observe(self.start("2", owner="other", delivery="save"), "complete")
        self.log.observe(self.start("3", owner=SHARED, delivery="save"), "complete")
        self.monitor.run_once()
        self.assertEqual(self.sender.alert_tokens, ["a1"])
        self.assertEqual(self.sender.alert_payloads[0]["row9"]["status"], "下载完成")
        self.assertEqual(self.sender.alert_payloads[0]["aps"]["category"], "ROW9_TASK")
        self.assertEqual(self.downloader.reads, 0)
        self.user.account_key = "other"
        self.log.observe(self.start("4", owner="other", delivery="save"), "complete")
        self.monitor.run_once()
        self.assertEqual(self.sender.alert_tokens, ["a1"])

    def test_review_redacts_file_and_retries_only_the_failed_phone(self):
        self.register("b2")
        task = self.start(title="Private.Release.mkv", backdrop="https://nas.invalid/secret")
        self.log.observe(task, "complete")
        with self.log.writer() as db:
            self.log.append(db, db.get(Task, task), "identify", "private path")
        send = self.sender.send_alert
        with patch.object(self.sender, "send_alert",
                          side_effect=lambda token, payload: APNsResponse(503) if token == "a1" else send(token, payload)):
            self.monitor.run_once()
        self.monitor.run_once()
        self.monitor.run_once()
        self.assertCountEqual(self.sender.alert_tokens, ["a1", "b2"])
        for payload in self.sender.alert_payloads:
            self.assertEqual(payload["aps"]["category"], "ROW9_REVIEW")
            self.assertNotIn("mutable-content", payload["aps"])
            self.assertNotIn("private", json.dumps(payload).lower())

    def test_episode_and_conflict_are_separate_actions(self):
        task = self.start(type="TV", episode="S02E01", title="人生切割术")
        self.log.observe(task, "complete")
        self.ready(task)
        other = self.start("2")
        self.log.observe(other, "complete")
        self.log.transfer(other, conflict={"old": "secret", "new": "new"})
        with patch("app.mobile_activity.library_formats"):
            self.monitor.run_once()
        show, conflict = self.sender.alert_payloads
        self.assertEqual(show["row9"]["body"], "第 2 季第 1 集已可观看")
        self.assertEqual(show["row9"]["subtitle"], "S02E01")
        self.assertEqual(conflict["aps"]["category"], "ROW9_REVIEW")
        self.assertNotIn("secret", json.dumps(conflict))

    def test_device_switch_and_wrong_apns_environment_stop_updates(self):
        task = self.start()
        self.track(task)
        self.config["environment"] = "production"
        self.monitor.run_once()
        self.assertEqual(self.sender.live_activity_events, [])
        self.config["environment"] = "development"
        self.assertTrue(self.store.register_device("a1", "b", "a1", "com.charm.row9", "development", "1",
                                                   account="other", scope="other"))
        self.log.observe(task, "complete")
        self.ready(task)
        self.monitor.run_once()
        self.assertEqual(self.store.list_active_activities(), [])
        self.assertEqual(self.sender.live_activity_events, [])
        self.assertEqual(self.sender.alert_tokens, [])

    def test_duplicate_import_does_not_notify_again_but_new_version_does(self):
        for path in ("/library/film.mkv", "/library/film.mkv", "/library/film-extended.mkv"):
            task = self.start()
            self.log.observe(task, "complete")
            self.ready(task, path)
        with patch("app.mobile_activity.library_formats"):
            self.monitor.run_once()
            self.monitor.run_once()
        self.assertEqual(self.sender.alert_tokens, ["a1", "a1"])
        self.assertEqual(self.sender.alert_payloads[-1]["row9"]["task"], task)

    def test_no_backdrop_or_unconfirmed_filename_uses_text_only(self):
        task = self.start(delivery="save", title="Private.Release.mkv",
                          image="/vertical.jpg", backdrop="https://nas.invalid/token")
        self.log.observe(task, "complete")
        self.monitor.run_once()
        payload, = self.sender.alert_payloads
        self.assertEqual(payload["row9"]["title"], "下载任务")
        self.assertNotIn("art", payload["row9"])
        self.assertNotIn("mutable-content", payload["aps"])

    def test_reenabling_alerts_does_not_replay_muted_events_on_other_phones(self):
        self.register("b2")
        self.log.observe(self.start(delivery="save"), "complete")
        self.store.skip_muted_notifications()
        self.monitor.run_once()
        self.assertEqual(self.sender.alert_payloads, [])
        current = self.start("2", delivery="save")
        self.log.observe(current, "complete")
        self.monitor.run_once()
        self.assertCountEqual(self.sender.alert_tokens, ["a1", "b2"])
        self.assertTrue(all(p["row9"]["task"] == current for p in self.sender.alert_payloads))
