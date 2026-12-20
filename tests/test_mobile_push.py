# -*- coding: utf-8 -*-

from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import patch

from sqlalchemy import create_engine
from sqlalchemy.orm import Session

from app.db.models import MOBILEDEVICE, MOBILELIVEACTIVITY
from app.mobile_push import (
    build_device_registration_response,
    build_live_activity_payload,
    build_live_activity_registration_response,
    build_push_availability,
    normalize_apns_token,
    resolve_mobile_push_config,
)
from app.mobile_apns import APNsClient, APNsResponse
from app.mobile_download_monitor import MobileDownloadMonitor
from app.mobile_event_notifier import MobileEventNotifier
from app.mobile_push_store import MobilePushStore


class MobilePushTest(TestCase):
    def registration_store(self):
        engine = create_engine("sqlite://")
        self.addCleanup(engine.dispose)
        MOBILEDEVICE.__table__.create(engine)
        MOBILELIVEACTIVITY.__table__.create(engine)
        session = Session(engine)
        self.addCleanup(session.close)
        db = SimpleNamespace(query=session.query, insert=session.add, commit=session.commit)
        return MobilePushStore(db=db)

    def test_normalize_token_strips_wrappers_whitespace_and_lowercases(self):
        self.assertEqual(normalize_apns_token("<AA bb 00>"), "aabb00")
        self.assertEqual(normalize_apns_token(" 0A FF 10 "), "0aff10")
        self.assertEqual(normalize_apns_token(None), "")

    def test_device_registration_keeps_latest_token_for_same_device(self):
        store = self.registration_store()

        store.register_device(
            device_id="phone-1",
            user_name="admin",
            device_token="aaa",
            bundle_id="com.charm.row9",
            environment="development",
            app_version="0.1",
        )
        store.register_device(
            device_id="phone-1",
            user_name="admin",
            device_token="bbb",
            bundle_id="com.charm.row9",
            environment="development",
            app_version="0.2",
        )

        device, = store.list_enabled_devices()
        self.assertEqual(device["device_id"], "phone-1")
        self.assertEqual(device["device_token"], "bbb")
        self.assertEqual(device["app_version"], "0.2")
        self.assertEqual(device["user_name"], "admin")

    def test_live_activity_registration_replaces_rotated_token(self):
        store = self.registration_store()

        store.register_live_activity(
            device_id="phone-1",
            activity_id="activity-1",
            download_id="hash-1",
            push_token="old",
            environment="development",
            title="Movie",
            state="Downloading",
            progress=12,
            speed="down 1MB/s",
        )
        store.register_live_activity(
            device_id="phone-1",
            activity_id="activity-1",
            download_id="hash-1",
            push_token="new",
            environment="development",
            title="Movie",
            state="Downloading",
            progress=18,
            speed="down 2MB/s",
        )

        activity, = store.list_active_activities()
        self.assertEqual((activity["device_id"], activity["activity_id"]), ("phone-1", "activity-1"))
        self.assertEqual(activity["push_token"], "new")
        self.assertEqual(activity["progress"], 18)
        self.assertEqual(activity["speed"], "down 2MB/s")
        self.assertFalse(activity["ended"])

    def test_live_activity_update_payload_matches_activitykit_shape(self):
        payload = build_live_activity_payload(
            event="update",
            title="Movie",
            speed="down 1MB/s",
            state="Downloading",
            progress=42,
            media_info_text="2026 · 2160p · WEB-DL · HEVC · Atmos TrueHD 7.1",
            poster_url="https://image.example/poster.jpg",
        )

        self.assertEqual(payload["aps"]["event"], "update")
        self.assertEqual(payload["aps"]["content-state"]["title"], "Movie")
        self.assertEqual(payload["aps"]["content-state"]["speedText"], "down 1MB/s")
        self.assertEqual(payload["aps"]["content-state"]["state"], "Downloading")
        self.assertEqual(payload["aps"]["content-state"]["progress"], 42)
        self.assertEqual(
            payload["aps"]["content-state"]["mediaInfoText"],
            "2026 · 2160p · WEB-DL · HEVC · Atmos TrueHD 7.1"
        )
        self.assertEqual(payload["aps"]["content-state"]["posterURLString"], "https://image.example/poster.jpg")
        self.assertIn("timestamp", payload["aps"])

    def test_live_activity_end_payload_uses_final_content_state(self):
        payload = build_live_activity_payload(
            event="end",
            title="Movie",
            speed="",
            state="Finished",
            progress=100,
        )

        self.assertEqual(payload["aps"]["event"], "end")
        self.assertEqual(payload["aps"]["content-state"]["state"], "Finished")
        self.assertEqual(payload["aps"]["content-state"]["progress"], 100)

    def test_push_availability_hides_private_key_material(self):
        availability = build_push_availability({
            "enabled": True,
            "team_id": "TEAM",
            "key_id": "KEY",
            "bundle_id": "com.charm.row9",
            "environment": "development",
            "private_key": "secret",
        })

        self.assertTrue(availability["push_available"])
        self.assertNotIn("private_key", availability)
        self.assertEqual(availability["environment"], "development")

    def test_mobile_push_channels_default_to_soft_disabled(self):
        availability = build_push_availability({
            "enabled": True,
            "team_id": "TEAM",
            "key_id": "KEY",
            "bundle_id": "com.charm.row9",
            "environment": "production",
            "private_key": "secret",
        })

        self.assertTrue(availability["push_available"])
        self.assertFalse(availability["completion_notifications_enabled"])
        self.assertFalse(availability["live_activity_updates_enabled"])

    def test_mobile_push_config_reads_private_key_file_from_environment(self):
        with TemporaryDirectory() as temp_dir:
            key_path = Path(temp_dir) / "AuthKey_TEST.p8"
            key_path.write_text(
                "-----BEGIN PRIVATE KEY-----\nsecret\n-----END PRIVATE KEY-----\n",
                encoding="utf-8"
            )

            config = resolve_mobile_push_config({}, environ={
                "NASTOOL_MOBILE_PUSH_ENABLED": "true",
                "NASTOOL_MOBILE_PUSH_TEAM_ID": "TEAM",
                "NASTOOL_MOBILE_PUSH_KEY_ID": "KEY",
                "NASTOOL_MOBILE_PUSH_BUNDLE_ID": "com.charm.row9",
                "NASTOOL_MOBILE_PUSH_ENVIRONMENT": "development",
                "NASTOOL_MOBILE_PUSH_PRIVATE_KEY_FILE": str(key_path),
                "NASTOOL_MOBILE_PUSH_POLL_INTERVAL_SECONDS": "30",
            })

        self.assertTrue(config["enabled"])
        self.assertEqual(config["team_id"], "TEAM")
        self.assertEqual(config["key_id"], "KEY")
        self.assertEqual(config["private_key"], "-----BEGIN PRIVATE KEY-----\nsecret\n-----END PRIVATE KEY-----")
        self.assertEqual(config["poll_interval_seconds"], 30)

    def test_mobile_push_environment_overrides_database_config(self):
        config = resolve_mobile_push_config({
            "enabled": False,
            "team_id": "OLDTEAM",
            "key_id": "OLDKEY",
            "bundle_id": "old.bundle",
            "environment": "production",
            "private_key": "old-secret",
            "live_activity_updates_enabled": False,
            "completion_notifications_enabled": False,
        }, environ={
            "NASTOOL_MOBILE_PUSH_ENABLED": "1",
            "NASTOOL_MOBILE_PUSH_TEAM_ID": "NEWTEAM",
            "NASTOOL_MOBILE_PUSH_KEY_ID": "NEWKEY",
            "NASTOOL_MOBILE_PUSH_BUNDLE_ID": "com.charm.row9",
            "NASTOOL_MOBILE_PUSH_ENVIRONMENT": "development",
            "NASTOOL_MOBILE_PUSH_PRIVATE_KEY": "line1\\nline2",
            "NASTOOL_MOBILE_PUSH_LIVE_ACTIVITY_UPDATES_ENABLED": "true",
            "NASTOOL_MOBILE_PUSH_COMPLETION_NOTIFICATIONS_ENABLED": "true",
        })

        self.assertTrue(config["enabled"])
        self.assertEqual(config["team_id"], "NEWTEAM")
        self.assertEqual(config["key_id"], "NEWKEY")
        self.assertEqual(config["bundle_id"], "com.charm.row9")
        self.assertEqual(config["environment"], "development")
        self.assertEqual(config["private_key"], "line1\nline2")
        self.assertFalse(config["live_activity_updates_enabled"])
        self.assertFalse(config["completion_notifications_enabled"])

    def test_device_registration_response_reports_push_availability(self):
        response = build_device_registration_response(
            registered=True,
            config={
                "enabled": False,
                "bundle_id": "com.charm.row9",
                "environment": "development",
            }
        )

        self.assertEqual(response["code"], 0)
        self.assertTrue(response["success"])
        self.assertTrue(response["data"]["device_registered"])
        self.assertFalse(response["data"]["push_available"])

    def test_live_activity_registration_response_reports_registration_state(self):
        response = build_live_activity_registration_response(
            registered=True,
            config={
                "enabled": True,
                "team_id": "TEAM",
                "key_id": "KEY",
                "bundle_id": "com.charm.row9",
                "environment": "development",
                "private_key": "secret",
            }
        )

        self.assertEqual(response["code"], 0)
        self.assertTrue(response["data"]["activity_registered"])
        self.assertTrue(response["data"]["push_available"])

    def test_mobile_push_models_define_expected_tables_and_columns(self):
        models_path = Path(__file__).resolve().parents[1] / "app" / "db" / "models.py"
        source = models_path.read_text(encoding="utf-8")

        self.assertIn("class MOBILEDEVICE(Base):", source)
        self.assertIn("__tablename__ = 'MOBILE_DEVICE'", source)
        self.assertIn("DEVICE_ID = Column(Text", source)
        self.assertIn("DEVICE_TOKEN = Column(Text", source)
        self.assertIn("class MOBILELIVEACTIVITY(Base):", source)
        self.assertIn("__tablename__ = 'MOBILE_LIVE_ACTIVITY'", source)
        self.assertIn("ACTIVITY_ID = Column(Text", source)
        self.assertIn("DOWNLOAD_ID = Column(Text", source)
        self.assertIn("PUSH_TOKEN = Column(Text", source)
        self.assertIn("ENDED = Column(Integer", source)
        self.assertIn("class MOBILENOTIFICATIONEVENT(Base):", source)
        self.assertIn("__tablename__ = 'MOBILE_NOTIFICATION_EVENT'", source)
        self.assertIn("EVENT_TYPE = Column(Text", source)
        self.assertIn("EVENT_KEY = Column(Text", source)

    def test_system_config_contains_mobile_push_defaults(self):
        config_path = Path(__file__).resolve().parents[1] / "app" / "conf" / "systemconfig.py"
        config_source = config_path.read_text(encoding="utf-8")
        push_source = (Path(__file__).resolve().parents[1] / "app" / "mobile_push.py").read_text(encoding="utf-8")

        self.assertIn('"MobilePush": DEFAULT_MOBILE_PUSH_CONFIG', config_source)
        self.assertIn('"bundle_id": "com.charm.row9"', push_source)
        self.assertIn('"poll_interval_seconds": 15', push_source)

    def test_scheduler_registers_mobile_download_monitor(self):
        scheduler_path = Path(__file__).resolve().parents[1] / "app" / "scheduler.py"
        source = scheduler_path.read_text(encoding="utf-8")

        self.assertEqual(source.count("add_job(run_mobile_download_monitor,"), 1)
        self.assertNotIn("run_mobile_download_completion_monitor", source)
        self.assertIn("poll_interval_seconds", source)

    def test_apns_client_uses_environment_host_and_topics(self):
        client = APNsClient({
            "team_id": "TEAM",
            "key_id": "KEY",
            "bundle_id": "com.charm.row9",
            "environment": "development",
            "private_key": "-----BEGIN PRIVATE KEY-----\\nkey\\n-----END PRIVATE KEY-----",
        }, jwt_factory=lambda: "jwt-token")

        self.assertEqual(client.base_url, "https://api.sandbox.push.apple.com")
        alert_headers = client.build_headers(push_type="alert")
        live_headers = client.build_headers(push_type="liveactivity")
        self.assertEqual(alert_headers["authorization"], "bearer jwt-token")
        self.assertEqual(alert_headers["apns-topic"], "com.charm.row9")
        self.assertEqual(live_headers["apns-topic"], "com.charm.row9.push-type.liveactivity")

    def test_apns_response_marks_permanent_token_errors(self):
        response = APNsResponse(status_code=410, reason="Unregistered")

        self.assertTrue(response.permanent_token_error)

    def test_download_monitor_pushes_update_when_payload_changes(self):
        store = FakeActivityStore([
            activity_record(download_id="hash-1", last_payload="")
        ])
        downloader = FakeDownloader([
            download_task(id="hash-1", title="Movie", progress=35, state="Downloading", speed="down 1MB/s")
        ])
        sender = FakeAPNsSender()

        MobileDownloadMonitor(store=store, downloader=downloader, sender=sender).run_once()

        self.assertEqual(sender.live_activity_events, ["update"])
        self.assertEqual(store.updated_activity_ids, ["activity-1"])
        self.assertEqual(sender.alert_titles, [])

    def test_download_monitor_uses_recognized_title_and_media_info_for_live_activity(self):
        store = FakeActivityStore([
            activity_record(download_id="hash-1", last_payload="")
        ])
        downloader = FakeDownloader([
            {
                "id": "hash-1",
                "name": "Raw.File.Name.2026.2160p.WEB-DL.mkv",
                "title": "",
                "year": "2026",
                "progress": 35,
                "state": "Downloading",
                "speed": "down 1MB/s",
                "respix": "2160p",
                "restype": "WEB-DL",
                "video_codec": "HEVC",
                "audio_codec": "Atmos TrueHD 7.1",
                "image": "https://image.example/poster.jpg",
            }
        ])
        sender = FakeAPNsSender()

        MobileDownloadMonitor(store=store, downloader=downloader, sender=sender).run_once()

        content_state = sender.live_activity_payloads[0]["aps"]["content-state"]
        self.assertEqual(content_state["title"], "Row 9 下载")
        self.assertNotIn("Raw.File.Name", content_state["title"])
        self.assertEqual(content_state["mediaInfoText"], "2026 · 2160p · WEB-DL · Atmos TrueHD 7.1")
        self.assertEqual(content_state["posterURLString"], "https://image.example/poster.jpg")

    def test_download_monitor_merges_saved_identity_before_live_activity_update(self):
        store = FakeActivityStore([
            activity_record(download_id="hash-1", last_payload="")
        ])
        downloader = FakeDownloader([
            {
                "id": "hash-1",
                "name": "The.Bank.Job.2008.1080p.BDRip.x265.mkv",
                "progress": 50,
                "state": "Downloading",
                "speed": "↓0B/s ↑0B/s 100天",
            }
        ])
        sender = FakeAPNsSender()
        monitor = MobileDownloadMonitor(store=store, downloader=downloader, sender=sender)
        monitor.dbhelper = FakeDownloadIdentityDb([
            SimpleNamespace(
                DOWNLOAD_ID="hash-1",
                TORRENT_NAME="The.Bank.Job.2008.1080p.BDRip.x265.mkv",
                TMDBID="8848",
                TYPE="MOV",
                TITLE="The Bank Job",
                YEAR="2008",
                POSTER="https://image.tmdb.org/t/p/w500/bfXjFTytfFTdo9WeO7lYqzkHG7g.jpg",
                IMAGE="",
                OVERVIEW="",
                RESPIX="1080p",
                RESTYPE="BDRip",
                EFFECT="",
                VIDEO_CODEC="x265",
                AUDIO_CODEC="EAC3 5.1",
            )
        ])

        monitor.run_once()

        content_state = sender.live_activity_payloads[0]["aps"]["content-state"]
        self.assertEqual(content_state["title"], "The Bank Job (2008)")
        self.assertEqual(
            content_state["posterURLString"],
            "https://image.tmdb.org/t/p/w500/bfXjFTytfFTdo9WeO7lYqzkHG7g.jpg"
        )
        self.assertEqual(content_state["mediaInfoText"], "2008 · 1080p · BDRip · EAC3 5.1")

    def test_download_monitor_falls_back_to_media_recognition_for_live_activity_update(self):
        store = FakeActivityStore([
            activity_record(download_id="hash-1", last_payload="")
        ])
        downloader = FakeDownloader([
            {
                "id": "hash-1",
                "name": "The Bank Job (2008) (1080p BDRip x265 10bit EAC3 5.1).mkv",
                "progress": 50,
                "state": "Downloading",
                "speed": "↓0B/s ↑0B/s 100天",
            }
        ])
        sender = FakeAPNsSender()
        monitor = MobileDownloadMonitor(store=store, downloader=downloader, sender=sender)
        monitor.dbhelper = FakeDownloadIdentityDb([])
        monitor.media_handler = FakeMediaHandler(FakeMediaInfo())

        monitor.run_once()

        content_state = sender.live_activity_payloads[0]["aps"]["content-state"]
        self.assertEqual(content_state["title"], "The Bank Job (2008)")
        self.assertEqual(
            content_state["posterURLString"],
            "https://image.tmdb.org/t/p/w500/bfXjFTytfFTdo9WeO7lYqzkHG7g.jpg"
        )
        self.assertEqual(content_state["mediaInfoText"], "2008 · 1080p · BDRip")

    def test_download_monitor_honors_disabled_live_activity_updates(self):
        store = FakeActivityStore([
            activity_record(download_id="hash-1", last_payload="")
        ])
        downloader = FakeDownloader([
            download_task(id="hash-1", title="Movie", progress=35, state="Downloading", speed="down 1MB/s")
        ])
        sender = FakeAPNsSender()

        MobileDownloadMonitor(
            store=store,
            downloader=downloader,
            sender=sender,
            config={"enabled": True, "live_activity_updates_enabled": False}
        ).run_once()

        self.assertEqual(sender.live_activity_events, [])
        self.assertEqual(store.updated_activity_ids, [])
        self.assertEqual(downloader.reads, 0)

    def test_one_snapshot_for_two_devices_never_broadcasts_unowned_downloads(self):
        store = FakeActivityStore([activity_record(), dict(activity_record(), device_id="phone-2",
                                                           activity_id="activity-2")])
        downloader = FakeDownloader([
            download_task("hash-1", "Movie", 100, "Finished", ""),
            download_task("hash-2", "Second", 100, "Finished", ""),
            download_task("hash-3", "Third", 20, "Downloading", ""),
        ])
        sender = FakeAPNsSender()
        config = {"enabled": True, "live_activity_updates_enabled": True,
                  "completion_notifications_enabled": True}
        events = FakeNotificationStore([{"device_id": "phone-1", "device_token": "test"}])
        notifier = MobileEventNotifier(store=events, sender=sender, config=config)
        monitor = MobileDownloadMonitor(store=store, downloader=downloader, sender=sender,
                                        event_notifier=notifier, config=config)
        monitor.run_once()
        self.assertEqual(downloader.reads, 1)
        self.assertEqual(sender.live_activity_events, ["end", "end"])
        self.assertEqual(store.ended_activity_ids, ["activity-1", "activity-2"])
        self.assertEqual(events.notified_events, [])
        self.assertEqual(sender.alert_payloads, [])
        store.active = []
        monitor.run_once()
        self.assertEqual(downloader.reads, 1)

    def test_live_activity_failure_does_not_suppress_completion_alerts(self):
        downloader = FakeDownloader([download_task("hash-1", "Movie", 100, "Finished", "")])
        store = FakeActivityStore([activity_record()])
        sender = FakeAPNsSender()
        notifier = FakeMobileEventNotifier()
        with patch.object(sender, "send_live_activity", side_effect=TimeoutError), \
                patch("app.mobile_download_monitor.ExceptionUtils.exception_traceback") as report:
            MobileDownloadMonitor(
                downloader=downloader, store=store, sender=sender, event_notifier=notifier,
                config={"enabled": True, "live_activity_updates_enabled": True,
                        "completion_notifications_enabled": True}
            ).run_once()
        report.assert_called_once()
        self.assertEqual(downloader.reads, 1)
        self.assertEqual(store.ended_activity_ids, [])
        self.assertEqual(notifier.dispatches, 1)

    def test_no_poll_without_a_live_activity_or_a_completion_subscription(self):
        downloader = FakeDownloader([])
        MobileDownloadMonitor(
            downloader=downloader, store=FakeActivityStore([]), sender=FakeAPNsSender(),
            config={"enabled": True, "live_activity_updates_enabled": True}
        ).run_once()
        self.assertEqual(downloader.reads, 0)

    def test_live_only_ends_the_activity_without_notifying(self):
        downloader = FakeDownloader([download_task("hash-1", "Movie", 100, "Finished", "")])
        sender = FakeAPNsSender()
        notifier = FakeMobileEventNotifier()
        MobileDownloadMonitor(
            downloader=downloader, store=FakeActivityStore([activity_record()]),
            sender=sender, event_notifier=notifier,
            config={"enabled": True, "live_activity_updates_enabled": True}
        ).run_once()
        self.assertEqual(downloader.reads, 1)
        self.assertEqual(sender.live_activity_events, ["end"])
        self.assertEqual(notifier.events, [])

    def test_unbound_download_ends_without_an_unverified_notification(self):
        store = FakeActivityStore([
            activity_record(download_id="hash-1", device_token="device-token")
        ])
        downloader = FakeDownloader([
            download_task(id="hash-1", title="Movie", progress=100, state="Finished", speed="")
        ])
        sender = FakeAPNsSender()
        notifier = FakeMobileEventNotifier()

        MobileDownloadMonitor(
            store=store,
            downloader=downloader,
            sender=sender,
            event_notifier=notifier,
            config={
                "enabled": True,
                "live_activity_updates_enabled": True,
                "completion_notifications_enabled": True
            }
        ).run_once()

        self.assertEqual(sender.live_activity_events, ["end"])
        self.assertEqual(sender.alert_titles, [])
        self.assertEqual(notifier.events, [])
        self.assertEqual(notifier.dispatches, 1)
        self.assertEqual(store.ended_activity_ids, ["activity-1"])

    def test_missing_nearly_finished_activity_never_claims_success(self):
        store = FakeActivityStore([
            activity_record(
                download_id="hash-1",
                device_token="device-token",
                progress=98,
                title="Movie"
            )
        ])
        downloader = FakeDownloader([])
        sender = FakeAPNsSender()
        notifier = FakeMobileEventNotifier()

        MobileDownloadMonitor(
            store=store,
            downloader=downloader,
            sender=sender,
            event_notifier=notifier,
            config={
                "enabled": True,
                "live_activity_updates_enabled": True,
                "completion_notifications_enabled": True
            }
        ).run_once()

        self.assertEqual(sender.live_activity_events, ["end"])
        self.assertEqual(sender.alert_titles, [])
        self.assertEqual(notifier.events, [])
        self.assertEqual(notifier.dispatches, 1)
        self.assertEqual(store.ended_reasons, ["removed"])
        self.assertEqual(sender.live_activity_payloads[0]["aps"]["content-state"]["state"], "Removed")

    def test_push_migration_skips_other_app_tokens_without_disabling_them(self):
        devices = [{"device_token": "previous", "bundle_id": "com.charm.nastool.mobile"},
                   {"device_token": "current", "bundle_id": "com.charm.row9"}]
        for topic, token in [(None, "current"), ("com.charm.nastool.mobile", "previous")]:
            sender = FakeAPNsSender()
            notifier = MobileEventNotifier(store=FakeNotificationStore(devices), sender=sender,
                                           config={"enabled": True, "bundle_id": topic})
            notifier.notify("download_completed", "hash", "下载完成")
            self.assertEqual(sender.alert_tokens, [token])

    def test_live_activities_for_previous_app_are_not_sent_or_ended(self):
        store = FakeActivityStore([{**activity_record(), "bundle_id": "com.charm.nastool.mobile"}])
        sender = FakeAPNsSender()
        MobileDownloadMonitor(store=store, sender=sender, downloader=FakeDownloader([])).run_once()
        self.assertEqual(sender.live_activity_events, [])
        self.assertEqual(store.ended_activity_ids, [])

    def test_mobile_event_notifier_sends_alert_to_registered_devices_once(self):
        store = FakeNotificationStore([
            {"device_id": "phone-1", "device_token": "device-token-1"},
            {"device_id": "phone-2", "device_token": "device-token-2"},
        ])
        sender = FakeAPNsSender()

        result = MobileEventNotifier(
            store=store,
            sender=sender,
            config={"enabled": True}
        ).notify(
            event_type="download_completed",
            event_key="hash-1",
            title="下载完成",
            body="Movie 已完成下载",
            target="downloads"
        )

        self.assertEqual(result["sent"], 2)
        self.assertEqual(sender.alert_titles, ["下载完成", "下载完成"])
        self.assertEqual(sender.alert_tokens, ["device-token-1", "device-token-2"])
        self.assertEqual(store.notified_events, [("download_completed", "hash-1", "下载完成")])

    def test_mobile_event_notifier_skips_duplicate_events(self):
        store = FakeNotificationStore(
            [{"device_id": "phone-1", "device_token": "device-token-1"}],
            existing={("download_completed", "hash-1")}
        )
        sender = FakeAPNsSender()

        result = MobileEventNotifier(
            store=store,
            sender=sender,
            config={"enabled": True}
        ).notify(
            event_type="download_completed",
            event_key="hash-1",
            title="下载完成",
            body="Movie 已完成下载",
            target="downloads"
        )

        self.assertEqual(result["sent"], 0)
        self.assertEqual(result["skipped"], "duplicate")
        self.assertEqual(sender.alert_titles, [])
        self.assertEqual(store.notified_events, [])

    def test_without_live_activity_only_the_scoped_inbox_is_polled(self):
        downloader = FakeDownloader([
            download_task(id="hash-1", title="Movie", progress=100, state="Finished", speed="")
        ])
        notifier = FakeMobileEventNotifier()

        MobileDownloadMonitor(
            downloader=downloader,
            store=FakeActivityStore([]), sender=FakeAPNsSender(), event_notifier=notifier,
            config={"enabled": True, "completion_notifications_enabled": True}
        ).run_once()

        self.assertEqual(downloader.reads, 0)
        self.assertEqual(notifier.dispatches, 1)
        self.assertEqual(notifier.events, [])

    def test_download_completion_monitor_honors_disabled_completion_notifications(self):
        downloader = FakeDownloader([
            download_task(id="hash-1", title="Movie", progress=100, state="Finished", speed="")
        ])
        notifier = FakeMobileEventNotifier()

        MobileDownloadMonitor(
            downloader=downloader,
            store=FakeActivityStore([]), sender=FakeAPNsSender(), event_notifier=notifier,
            config={"enabled": True, "completion_notifications_enabled": False}
        ).run_once()

        self.assertEqual(downloader.reads, 0)
        self.assertEqual(notifier.events, [])


def activity_record(download_id="hash-1", last_payload="", device_token="", progress=0, title="Old"):
    return {
        "device_id": "phone-1",
        "activity_id": "activity-1",
        "download_id": download_id,
        "push_token": "activity-token",
        "device_token": device_token,
        "environment": "development",
        "title": title,
        "state": "Downloading",
        "progress": progress,
        "speed": "",
        "last_payload": last_payload,
        "ended": False
    }


def download_task(id, title, progress, state, speed):
    return {
        "id": id,
        "title": title,
        "name": title,
        "progress": progress,
        "state": state,
        "speed": speed
    }


class FakeDownloader:
    def __init__(self, tasks):
        self.tasks = tasks
        self.reads = 0

    def get_downloading_progress(self):
        self.reads += 1
        return self.tasks


class FakeDownloadIdentityDb:
    def __init__(self, records):
        self.records = records
        self.queries = []

    def get_download_media_identities(self, download_ids=None, torrent_names=None):
        self.queries.append((download_ids, torrent_names))
        return self.records


class FakeMediaInfo:
    tmdb_info = {"id": 8848}
    tmdb_id = "8848"
    type = "MOV"
    year = "2008"
    resource_pix = "1080p"
    resource_type = "BDRip"
    resource_effect = ""
    video_encode = "X265 10bit"
    audio_encode = ""

    def get_name(self):
        return "The Bank Job"

    def get_title_string(self):
        return "The Bank Job (2008)"

    def get_season_episode_string(self):
        return ""

    def get_poster_image(self):
        return "https://image.tmdb.org/t/p/w500/bfXjFTytfFTdo9WeO7lYqzkHG7g.jpg"


class FakeMediaHandler:
    def __init__(self, media_info):
        self.media_info = media_info
        self.titles = []

    def get_media_info(self, title):
        self.titles.append(title)
        return self.media_info


class FakeAPNsSender:
    def __init__(self):
        self.live_activity_events = []
        self.live_activity_payloads = []
        self.alert_titles = []
        self.alert_payloads = []
        self.alert_tokens = []

    def send_live_activity(self, activity_token, payload):
        self.live_activity_events.append(payload["aps"]["event"])
        self.live_activity_payloads.append(payload)
        return APNsResponse(status_code=200)

    def send_alert(self, device_token, payload):
        self.alert_payloads.append(payload)
        self.alert_tokens.append(device_token)
        self.alert_titles.append(payload["aps"]["alert"]["title"])
        return APNsResponse(status_code=200)


class FakeActivityStore:
    def __init__(self, active):
        self.active = active
        self.updated_activity_ids = []
        self.ended_activity_ids = []
        self.ended_reasons = []

    def list_active_activities(self):
        return self.active

    def update_activity_push_state(self, device_id, activity_id, payload, pushed_at):
        self.updated_activity_ids.append(activity_id)
        return True

    def mark_activity_ended(self, device_id, activity_id, reason="finished"):
        self.ended_activity_ids.append(activity_id)
        self.ended_reasons.append(reason)
        return True


class FakeNotificationStore:
    def __init__(self, devices=None, existing=None):
        self.devices = devices or []
        self.existing = set(existing or [])
        self.notified_events = []
        self.disabled_device_ids = []

    def list_enabled_devices(self):
        return self.devices

    def notification_event_exists(self, event_type, event_key):
        return (event_type, event_key) in self.existing

    def mark_notification_event_sent(self, event_type, event_key, title, note=""):
        self.existing.add((event_type, event_key))
        self.notified_events.append((event_type, event_key, title))
        return True

    def disable_device(self, device_id):
        self.disabled_device_ids.append(device_id)
        return True


class FakeMobileEventNotifier:
    dispatches = 0

    def dispatch(self, feed):
        self.dispatches += 1

    def __init__(self):
        self.events = []

    def notify(self, event_type, event_key, title, body="", target=""):
        self.events.append({
            "event_type": event_type,
            "event_key": event_key,
            "title": title,
            "body": body,
            "target": target
        })
        return {"sent": 1, "failed": 0, "skipped": ""}
