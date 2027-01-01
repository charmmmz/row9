"""Account boundaries exercised through the actual Flask routes and a temporary SQLite DB."""
import hashlib
import json
import sqlite3
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Barrier
from unittest import TestCase
from unittest.mock import Mock, patch

from sqlalchemy import create_engine
from sqlalchemy.orm import Session, scoped_session, sessionmaker
from werkzeug.security import generate_password_hash

from app.db import ensure_account_schema
from app.db.models import ApiSession, Base, CONFIGUSERS, MobileSession, SEARCHRESULTINFO, TVLoginGrant
from app.db.models import ReleaseAlertPreference, ReleaseAlertRead
from app.helper import DbHelper
from app.helper.progress_helper import ProgressHelper, search_progress_for
from app.media.for_you import ForYouService, ForYouStore
from app.mobile_push_store import MobilePushStore
from app.search_result_scope import ensure_search_result_scope_schema, finish_search_task, start_search_task
from app.utils.types import MediaServerType
from app.viewing_profiles import ViewingProfiles
from config import Config
from tests.test_for_you import FakeMedia, FakeRanker, MemoryDict, movie
from web.backend.user import User
from web.main import App


class AccountIsolation(TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.engine = create_engine("sqlite:///" + str(self.root / "user.db"))
        self.addCleanup(self.engine.dispose)
        Base.metadata.create_all(self.engine)
        self.sessions = scoped_session(sessionmaker(bind=self.engine, expire_on_commit=False))
        self.addCleanup(self.sessions.remove)
        self.replace(patch("app.db.main_db._Session", self.sessions))
        self.replace(patch("app.viewing_profiles._Engine", self.engine))
        self.password = generate_password_hash("demo")
        self.shared = "demo-service-key" * 3
        self.config = {
            "app": {"login_user": "admin", "login_password": "{HASH}" + self.password},
            "security": {"api_key": self.shared},
            "media": {"media_server": "jellyfin"},
            "jellyfin": {"host": "http://media.invalid", "api_key": "demo", "recommendation_user_id": "a"},
        }
        self.replace(patch.object(Config(), "_config", self.config))
        self.db = DbHelper()
        for name in ("viewer", "guest"):
            self.add_user(name)
        self.a = User().get(0)
        self.b = User().get_user("viewer")
        self.guest = User().get_user("guest")
        self.server = Mock()
        self.server.get_type.return_value = MediaServerType.JELLYFIN
        self.server.get_users.return_value = [{"id": "a", "name": "Alice"}, {"id": "b", "name": "Bob"}]
        self.server.get_library_recommendation_data.side_effect = self.library
        self.server.get_web_item_url.return_value = ""
        self.replace(patch("app.viewing_profiles.MediaServer", return_value=self.server))
        self.replace(patch("web.action.MediaServer", return_value=self.server))
        service = ForYouService(media_server=self.server, media=FakeMedia(), ranker=FakeRanker(),
                                store=ForYouStore(dict_helper=MemoryDict()))
        self.replace(patch("web.action.ForYouService", return_value=service))
        self.profiles = ViewingProfiles()
        self.admin = self.client(self.a)
        self.viewer = self.client(self.b)
        self.anonymous = self.client(self.guest)

    def replace(self, mock):
        mock.start()
        self.addCleanup(mock.stop)

    def add_user(self, name):
        self.assertTrue(self.db.insert_user(name, self.password, "我的媒体库,探索,资源搜索,系统设置"))

    @staticmethod
    def library(user_id=None, history_limit=50):
        film = movie(900, played=user_id == "a", playback_position_ticks=36000000000 if user_id == "b" else 0)
        return {"candidates": [film, movie(1), movie(2)], "history": []}

    @staticmethod
    def client(user):
        client = App.test_client()
        with client.session_transaction() as session:
            session["_user_id"] = user.id
            session["account_key"] = user.account_key
            session["_ui_csrf"] = "csrf"
        return client

    def token(self, username):
        response = self.admin.post("/api/v1/user/login", data={"username": username, "password": "demo"})
        self.assertEqual(response.json["code"], 0)
        data = response.json["data"]
        if username != "admin":
            self.assertFalse(data["apikey"])
        return data["token"]

    def capabilities(self, token):
        return App.test_client().get("/api/v1/mobile/companion/capabilities",
                                     headers={"Authorization": token})

    def test_mobile_activity_registration_only_binds_a_visible_task(self):
        from app.activity import ActivityLog
        from app.utils.types import DownloaderType

        self.replace(patch("app.activity._Engine", self.engine))
        config = dict(enabled=True, team_id="team", key_id="key", private_key="demo",
                      bundle_id="com.charm.row9", completion_notifications_enabled=True,
                      live_activity_updates_enabled=True, environment="development")
        self.replace(patch("web.apiv1._mobile_push_config", return_value=config))
        log = ActivityLog(self.engine)
        item = log.create(self.a.account_key, dict(title="Film", subscription=False))
        log.bind(item, DownloaderType.QB.value, "f" * 40)
        admin = self.token("admin")
        guest = self.token("guest")
        registration = self.mobile("mobile/device/register", admin, device_id="test", device_token="abc",
                                   scope="workspace")
        self.assertTrue(registration["data"]["device_registered"])
        store = MobilePushStore()
        device, = store.list_enabled_devices()
        self.assertEqual(device["binding"]["account"], self.a.account_key)
        self.assertEqual(device["binding"]["scope"], "workspace")
        fields = dict(activity_id="activity", download_id="f" * 40, task_id=str(item), push_token="abc")
        blocked = self.mobile("mobile/live-activity/register", guest, device_id="other", **fields)
        self.assertFalse(blocked["data"]["activity_registered"])
        allowed = self.mobile("mobile/live-activity/register", admin, device_id="test", **fields)
        self.assertTrue(allowed["data"]["activity_registered"])
        active, = store.list_active_activities()
        self.assertEqual(active["binding"]["task"], item)

    def test_device_push_pause_survives_registration_and_only_affects_its_owner(self):
        token = self.token("viewer")
        other = self.token("guest")
        store = MobilePushStore()
        for device in ("phone", "pad"):
            store.register_device(device, "viewer", "aabb", "com.charm.row9", "development", "1")
            store.register_live_activity(device, "a", "job", "bbcc", "development", "Film", "downloading", 5, "")

        def toggle(user, value):
            return self.mobile("mobile/device/push", user, device_id="phone", allowed=value)["success"]

        self.assertFalse(toggle(other, "0"))
        self.assertFalse(toggle(token, "invalid"))
        self.assertTrue(toggle(token, "0"))
        self.sessions.remove()
        self.assertFalse(store.register_device("phone", "viewer", "ccdd", "com.charm.row9", "development", "2"))
        self.assertFalse(store.register_device("phone", "guest", "1122", "com.charm.row9", "development", "2"))
        store.disable_device("phone")
        self.assertEqual([d["device_id"] for d in store.list_enabled_devices()], ["pad"])
        self.assertEqual([a["device_id"] for a in store.list_active_activities()], ["pad"])
        with patch("web.apiv1.WebAction") as action:
            action.return_value.api_action.return_value = {
                "code": 0, "success": True, "data": {"mobile_push": {"completion_notifications_enabled": True}}
            }
            push = self.mobile("mobile/settings", token, device_id="phone")["data"]["mobile_push"]
            self.assertIs(push["device_allowed"], False)
            self.assertIs(push["completion_notifications_enabled"], True)
        self.assertFalse(toggle(other, "1"))
        self.assertTrue(toggle(token, "1"))
        self.assertEqual(len(store.list_active_activities()), 2)
        self.assertTrue(store.register_device("phone", "viewer", "ccdd", "com.charm.row9", "development", "2"))
        self.assertEqual(len(store.list_enabled_devices()), 2)

    def test_personal_session_survives_reopening_database_and_logout_is_per_device(self):
        first = self.token("viewer")
        other = self.token("viewer")
        self.assertNotEqual(first, other)
        self.assertEqual(self.sessions.query(ApiSession).count(), 2)
        for row in self.sessions.query(ApiSession):
            self.assertRegex(row.DIGEST, r"^[0-9a-f]{64}$")
        self.sessions.remove()
        self.engine.dispose()
        self.assertIn("资源搜索", self.capabilities(first).json["permissions"])
        self.assertEqual(self.mobile("system/logout", first)["code"], 0)
        self.sessions.remove()
        self.assertEqual(self.capabilities(first).json["code"], 403)
        self.assertIn("我的媒体库", self.capabilities(other).json["permissions"])

    def test_personal_session_renewal_and_timeout(self):
        with patch("web.security.time") as clock:
            clock.time.return_value = 100
            token = self.token("viewer")
            clock.time.return_value += 2 * 3600 + 1
            self.assertIn("permissions", self.capabilities(token).json)
            clock.time.return_value += 2 * 3600 + 1
            self.assertIn("permissions", self.capabilities(token).json)
            clock.time.return_value += 4 * 3600
            self.assertEqual(self.capabilities(token).json["code"], 403)
            self.token("viewer")
            self.assertEqual(self.sessions.query(ApiSession).count(), 1)

    def device_login(self, remember=True, username="viewer"):
        result = App.test_client().post("/api/v1/user/login", data={
            "username": username, "password": "demo", "remember": "1" if remember else "0"})
        self.assertTrue(result.cache_control.no_store)
        self.assertEqual(result.json["data"]["apikey"], "")
        return result.json["data"]

    def exchange(self, refresh, attempt="1" * 32, action="refresh"):
        return App.test_client().post("/api/v1/user/" + action, data={"request_id": attempt},
                                      headers={"Authorization": "Bearer " + refresh})

    def tv_ticket(self, phone, verifier="a" * 64, remember="1"):
        response = self.admin.post("/api/v1/user/tv/authorize", headers={"Authorization": phone},
                                   data={"challenge": hashlib.sha256(verifier.encode()).hexdigest(),
                                         "remember": remember})
        self.assertEqual(response.status_code, 200)
        self.assertTrue(response.cache_control.no_store)
        ticket = response.json["data"]["ticket"]
        self.assertRegex(ticket, r"^[0-9a-f]{64}$")
        self.assertEqual(response.json, {"code": 0, "success": True,
                                         "data": {"ticket": ticket, "expires_in": 120}})
        return ticket

    def tv_redeem(self, ticket, verifier="a" * 64):
        response = App.test_client().post("/api/v1/user/tv/redeem", data={"ticket": ticket, "verifier": verifier})
        self.assertTrue(response.cache_control.no_store)
        return response

    def test_tv_grant_uses_only_personal_mobile_access_and_strict_forms(self):
        phone = self.device_login()
        path = "/api/v1/user/tv/authorize"
        data = {"challenge": "a" * 64, "remember": "1"}
        for token in ("", " ", self.shared, self.token("admin"), phone["refresh_token"], "Basic " + phone["token"]):
            result = self.admin.post(path, headers={"Authorization": token}, data=data)
            self.assertEqual(result.status_code, 401)
            self.assertEqual(result.json["error"], "invalid_session")
            self.assertTrue(result.cache_control.no_store)
        headers = {"Authorization": phone["token"]}
        redeem = "/api/v1/user/tv/redeem"
        for route, fields in ((path, data), (redeem, {"ticket": "b" * 64, "verifier": "c" * 64})):
            self.assertNotEqual(self.admin.get(route, headers=headers).status_code, 200)
            self.assertEqual(self.admin.post(route, headers=headers, query_string=fields).status_code, 400)
            self.assertEqual(self.admin.post(route, headers=headers, json=fields).status_code, 400)
        for value in ("", "a" * 63, "b" * 65, "A" * 64, "g" * 64, "字" * 64, "a" * 64 + "\n"):
            for result in (self.admin.post(path, headers=headers, data=dict(data, challenge=value)),
                           self.tv_redeem(value), self.tv_redeem("a" * 64, value)):
                self.assertEqual(result.status_code, 400)
                self.assertEqual(result.json["error"], "invalid_request")
        for remember in ("", None, "true", "2", ["1", "0"]):
            result = self.admin.post(path, headers=headers, data=dict(data, remember=remember))
            self.assertEqual(result.status_code, 400)
        self.assertEqual(self.sessions.query(MobileSession).count(), 1)

    def test_tv_redeem_requires_proof_and_issues_an_independent_login(self):
        phone = self.device_login()
        ticket = self.tv_ticket("Bearer " + phone["token"])
        self.sessions.remove()
        self.engine.dispose()
        storage = (self.root / "user.db").read_bytes()
        for secret in (phone["token"].split(".")[-1], ticket, "a" * 64):
            self.assertNotIn(secret.encode(), storage)
        for response in (self.tv_redeem(ticket, "b" * 64), self.tv_redeem("b" * 64)):
            self.assertEqual(response.status_code, 400)
            self.assertEqual(response.json["error"], "invalid_expired")
        result = self.tv_redeem(ticket)
        self.assertEqual(result.status_code, 200)
        tv = result.json["data"]
        self.assertEqual(tv["userinfo"], phone["userinfo"])
        self.assertEqual(tv["apikey"], "")
        self.assertEqual(tv["expires_in"], 7200)
        self.assertNotEqual(tv["token"].split(".")[1], phone["token"].split(".")[1])
        self.assertEqual(self.tv_redeem(ticket).json["error"], "invalid_expired")
        self.exchange(phone["refresh_token"], action="revoke")
        self.assertIn("permissions", self.capabilities(tv["token"]).json)
        rotated = self.exchange(tv["refresh_token"]).json["data"]
        self.assertEqual(self.mobile("system/logout", rotated["token"])["code"], 0)
        self.assertEqual(self.exchange(rotated["refresh_token"]).status_code, 401)

    def test_tv_temporary_grant_cannot_extend_phone_access_or_enable_renewal(self):
        with patch("web.mobile_sessions.time") as clock:
            clock.time.return_value = 100
            phone = self.device_login(False, "admin")
            result = self.admin.post("/api/v1/user/tv/authorize", headers={"Authorization": phone["token"]},
                                     data={"challenge": "a" * 64, "remember": "1"})
            self.assertEqual(result.status_code, 403)
            self.assertEqual(result.json["error"], "remember_unavailable")
            clock.time.return_value += 7150
            ticket = self.tv_ticket(phone["token"], remember="0")
            clock.time.return_value += 25
            other = self.device_login(True, "admin")
            with patch("web.mobile_sessions.DEVICE_LIMIT", 2):
                tv = self.tv_redeem(ticket).json["data"]
            self.assertEqual(self.capabilities(other["token"]).json["error"], "invalid_session")
            self.assertNotIn("refresh_token", tv)
            self.assertEqual(tv["apikey"], "")
            self.assertEqual(tv["expires_in"], 25)
            self.assertEqual(self.mobile("system/logout", tv["token"])["code"], 0)
            ticket = self.tv_ticket(phone["token"], remember="0")
            clock.time.return_value += 25
            self.assertEqual(self.tv_redeem(ticket).json["error"], "invalid_expired")

    def test_tv_grant_replaced_expired_rotated_or_revoked(self):
        with patch("web.mobile_sessions.time") as clock:
            clock.time.return_value = 100
            phone = self.device_login()
            first = self.tv_ticket(phone["token"])
            second = self.tv_ticket(phone["token"])
            self.assertNotEqual(first, second)
            self.assertEqual(self.tv_redeem(first).json["error"], "invalid_expired")
            clock.time.return_value += 120
            self.assertEqual(self.tv_redeem(second).json["error"], "invalid_expired")
            ticket = self.tv_ticket(phone["token"])
            current = self.exchange(phone["refresh_token"]).json["data"]
            self.assertEqual(self.tv_redeem(ticket).json["error"], "invalid_expired")
            ticket = self.tv_ticket(current["token"])
            self.exchange(current["refresh_token"], action="revoke")
            self.assertEqual(self.tv_redeem(ticket).json["error"], "invalid_expired")
            self.assertEqual(self.sessions.query(MobileSession).count(), 0)

    def test_tv_grant_rechecks_account_password_and_server_key(self):
        phone = self.device_login()
        ticket = self.tv_ticket(phone["token"])
        self.db.delete_user("viewer")
        self.add_user("viewer")
        self.assertEqual(self.tv_redeem(ticket).json["error"], "invalid_expired")
        admin = self.device_login(username="admin")
        ticket = self.tv_ticket(admin["token"])
        with patch.dict(self.config["security"], api_key="changed"):
            self.assertEqual(self.tv_redeem(ticket).json["error"], "invalid_expired")
        ticket = self.tv_ticket(admin["token"])
        self.config["app"]["login_password"] = "{HASH}" + generate_password_hash("changed")
        self.assertEqual(self.tv_redeem(ticket).json["error"], "invalid_expired")

    def test_tv_grant_uses_current_account_even_if_another_request_changed_it(self):
        phone = self.device_login()
        ticket = self.tv_ticket(phone["token"])
        cached = self.sessions.query(CONFIGUSERS).filter_by(NAME="viewer").one()
        with Session(self.engine) as db, db.begin():
            db.query(CONFIGUSERS).filter_by(ID=cached.ID).update({"PRIS": "我的媒体库"})
        tv = self.tv_redeem(ticket).json["data"]
        self.assertEqual(tv["userinfo"]["userpris"], ["我的媒体库"])
        self.assertNotIn("资源搜索", self.capabilities(tv["token"]).json["permissions"])
        ticket = self.tv_ticket(phone["token"])
        with Session(self.engine) as db, db.begin():
            db.query(CONFIGUSERS).filter_by(ID=cached.ID).update({"PASSWORD": generate_password_hash("changed")})
        self.assertEqual(self.tv_redeem(ticket).json["error"], "invalid_expired")
        self.assertEqual(self.capabilities(tv["token"]).json["error"], "invalid_session")
        result = self.admin.post("/api/v1/user/tv/authorize", headers={"Authorization": phone["token"]},
                                 data={"challenge": "a" * 64, "remember": "1"})
        self.assertEqual(result.status_code, 401)

    def test_tv_pending_grants_pruned_on_new_approval(self):
        with patch("web.mobile_sessions.time") as clock:
            clock.time.return_value = 100
            first, second = self.device_login(), self.device_login()
            self.tv_ticket(first["token"])
            clock.time.return_value += 60
            self.tv_ticket(second["token"])
            self.assertEqual(self.sessions.query(TVLoginGrant).count(), 2)
            self.exchange(second["refresh_token"], action="revoke")
            clock.time.return_value += 60
            phone = self.device_login()
            self.tv_ticket(phone["token"])
            self.assertEqual(self.sessions.query(TVLoginGrant).one().SESSION_ID, phone["token"].split(".")[1])

    def test_tv_simultaneous_redemption_issues_only_one_session(self):
        phone = self.device_login()
        ticket = self.tv_ticket(phone["token"], remember="0")
        barrier = Barrier(2)

        def redeem(_):
            try:
                barrier.wait(timeout=5)
                return self.tv_redeem(ticket)
            finally:
                self.sessions.remove()

        with ThreadPoolExecutor(max_workers=2) as workers:
            replies = list(workers.map(redeem, range(2)))
        self.assertCountEqual([response.status_code for response in replies], [200, 400])
        tv = next(reply.json["data"] for reply in replies if reply.status_code == 200)
        self.assertNotIn("refresh_token", tv)
        self.assertIn("permissions", self.capabilities(tv["token"]).json)
        self.assertEqual(self.sessions.query(MobileSession).count(), 2)

    def test_tv_failed_session_insert_rolls_back_grant_claim(self):
        from web import mobile_sessions

        ticket = self.tv_ticket(self.device_login()["token"])
        with patch("web.mobile_sessions._issue", side_effect=RuntimeError), self.assertRaises(RuntimeError):
            mobile_sessions.redeem_tv(ticket, "a" * 64)
        self.assertEqual(self.sessions.query(MobileSession).count(), 1)
        self.assertEqual(self.tv_redeem(ticket).status_code, 200)

    def test_device_access_expires_even_when_used_and_only_opt_in_can_refresh(self):
        with patch("web.mobile_sessions.time") as clock:
            clock.time.return_value = 100
            short = self.device_login(False, "admin")
            saved = self.device_login()
            self.assertNotIn("refresh_token", short)
            self.assertEqual(saved["expires_in"], 7200)
            self.assertEqual(self.capabilities(saved["refresh_token"]).json["error"], "invalid_session")
            for invalid in (short["token"], saved["token"], self.shared, self.token("viewer")):
                self.assertEqual(self.exchange(invalid).status_code, 401)
            clock.time.return_value += 7199
            for login in (short, saved):
                self.assertIn("permissions", self.capabilities(login["token"]).json)
            clock.time.return_value += 1
            for login in (short, saved):
                self.assertEqual(self.capabilities(login["token"]).json["error"], "invalid_session")
            self.sessions.remove()
            self.engine.dispose()
            clock.time.return_value += 86400
            result = self.exchange(saved["refresh_token"])
            self.assertTrue(result.cache_control.no_store)
            self.assertIn("permissions", self.capabilities(result.json["data"]["token"]).json)

    def test_rotation_recovers_lost_reply_without_reusing_old_grant_or_extending_retry(self):
        with patch("web.mobile_sessions.time") as clock:
            clock.time.return_value = 100
            login = self.device_login()
            old = login["refresh_token"]
            self.assertEqual(self.exchange(old, "").status_code, 401)
            clock.time.return_value += 89 * 86400
            new = self.exchange(old).json["data"]
            self.assertNotEqual(new["refresh_token"], old)
            self.assertEqual(self.capabilities(login["token"]).json["error"], "invalid_session")
            self.assertEqual(self.exchange(old, "2" * 32).status_code, 401)
            self.sessions.remove()
            self.engine.dispose()
            clock.time.return_value += 60
            self.assertEqual(self.exchange(old).json["data"], dict(new, expires_in=7140))
            row = self.sessions.query(MobileSession).one()
            for secret in (old, new["token"], new["refresh_token"]):
                self.assertNotIn(secret.split(".")[-1], str(vars(row)))
            clock.time.return_value += 90 * 86400 - 60
            self.assertEqual(self.exchange(new["refresh_token"]).status_code, 401)
            self.assertEqual(self.exchange(old).status_code, 401)

    def test_simultaneous_device_rotations_cannot_create_two_successors(self):
        from web import mobile_sessions

        refresh = self.device_login()["refresh_token"]
        barrier = Barrier(2)

        def exchange(attempt):
            try:
                barrier.wait(timeout=5)
                return mobile_sessions.exchange(refresh, attempt)
            finally:
                self.sessions.remove()

        with ThreadPoolExecutor(max_workers=2) as workers:
            replies = list(workers.map(exchange, ["a" * 32, "b" * 32]))
        self.assertEqual(replies.count(None), 1)
        active = next(pair for pair in replies if pair)
        self.assertIn("permissions", self.capabilities(active["token"]).json)
        self.assertEqual(self.sessions.query(MobileSession).count(), 1)

    def test_open_download_stream_stops_after_session_revocation(self):
        from inspect import unwrap
        from web import mobile_sessions, mobile_ws

        if not mobile_ws.sock:
            self.skipTest("Flask-Sock unavailable")
        rule = next(r for r in App.url_map.iter_rules() if r.rule == mobile_ws.DOWNLOADS_WS_PATH)
        stream = unwrap(App.view_functions[rule.endpoint])
        device = self.device_login()
        socket = Mock()
        with App.test_request_context(rule.rule, headers={"Authorization": device["token"]}), \
                patch("web.mobile_ws.time") as clock, \
                patch("web.mobile_ws.build_downloads_snapshot", return_value={"type": "downloads.snapshot"}) as snapshot:
            clock.monotonic.side_effect = (1, 1 + mobile_ws.HEARTBEAT_INTERVAL)
            clock.sleep.side_effect = lambda _: mobile_sessions.exchange(device["refresh_token"], "a" * 32, revoke=True)
            stream(socket)
        snapshot.assert_called_once()
        socket.close.assert_called_once()
        self.assertEqual(json.loads(socket.send.call_args.args[0])["error"], "invalid_session")

    def test_revoke_and_credential_changes_invalidate_only_the_matching_device(self):
        first = self.device_login()
        second = self.device_login()
        renewed = self.exchange(first["refresh_token"]).json["data"]
        self.assertEqual(self.capabilities(first["token"]).json["error"], "invalid_session")
        self.assertIn("permissions", self.capabilities(renewed["token"]).json)
        self.exchange(first["refresh_token"], action="revoke")
        self.assertEqual(self.capabilities(renewed["token"]).json["error"], "invalid_session")
        self.assertEqual(self.exchange(renewed["refresh_token"]).status_code, 401)
        self.assertEqual(self.exchange(first["refresh_token"]).status_code, 401)
        self.assertEqual(self.mobile("system/logout", second["token"])["code"], 0)
        self.assertEqual(self.exchange(second["refresh_token"]).status_code, 401)
        admin = self.device_login(username="admin")
        with patch.dict(self.config["security"], api_key="different-key"):
            self.assertEqual(self.exchange(admin["refresh_token"]).status_code, 401)
            self.assertEqual(self.capabilities(admin["token"]).json["error"], "invalid_session")
        self.config["app"]["login_password"] = "{HASH}" + generate_password_hash("changed")
        self.assertEqual(self.exchange(admin["refresh_token"]).status_code, 401)
        self.assertEqual(self.capabilities(admin["token"]).json["error"], "invalid_session")

    def test_missing_registration_or_changed_credentials_cannot_restore_session(self):
        from web.security import generate_access_token

        unregistered = generate_access_token("admin", account=self.a.account_key)
        self.assertEqual(self.capabilities(unregistered).json["code"], 403)
        token = self.token("admin")
        with patch.dict(self.config["security"], api_key="different-key"):
            self.assertEqual(self.capabilities(token).json["code"], 403)
        self.config["app"]["login_password"] = "{HASH}" + generate_password_hash("changed")
        self.assertEqual(self.capabilities(token).json["code"], 403)
        self.assertEqual(self.capabilities(self.shared).status_code, 401)

    def mobile(self, path, token, **data):
        # Even if an admin cookie accompanies the request, only the API credential counts.
        response = self.admin.post("/api/v1/" + path, data=data,
                                   headers={"Authorization": "Bearer " + token})
        self.assertEqual(response.status_code, 200)
        return response.json

    @staticmethod
    def classic(client, cmd, **data):
        response = client.post("/do", data={"cmd": cmd, "data": json.dumps(data)})
        assert response.status_code == 200, response.status_code
        return response.json

    @staticmethod
    def post(client, path, **data):
        return client.post("/api/web/" + path, json=data, headers={"X-UI-CSRF": "csrf"})

    def bind(self):
        self.profiles.assign(self.a.account_key, "a")
        self.profiles.assign(self.b.account_key, "b")

    def test_delete_user_removes_only_their_release_alert_settings_and_reads(self):
        with Session(self.engine) as db, db.begin():
            for owner in (self.b.account_key, self.guest.account_key):
                db.add(ReleaseAlertPreference(ACCOUNT=owner, TV="2026-12-01"))
                db.add(ReleaseAlertRead(ACCOUNT=owner, RELEASE="TV:12:3"))
        self.assertTrue(self.db.delete_user("viewer"))
        for model in (ReleaseAlertPreference, ReleaseAlertRead):
            self.assertEqual(self.sessions.query(model.ACCOUNT).all(), [(self.guest.account_key,)])

    def test_resource_titles_follow_account_and_layout_independently(self):
        path = "/api/web/resource-titles"
        defaults = {"desktop": "release", "mobile": "specs"}
        self.assertEqual(self.admin.get(path).json, defaults)
        self.assertEqual(self.viewer.get(path).json, defaults)
        self.assertEqual(self.post(self.viewer, "resource-titles", layout="mobile", mode="release").status_code, 200)
        other_session = self.client(self.b)
        self.assertEqual(other_session.get(path).json, {"desktop": "release", "mobile": "release"})
        self.assertEqual(self.post(other_session, "resource-titles", layout="desktop", mode="specs").status_code, 200)
        self.bind()
        self.profiles.set_enabled(self.b.account_key, False)
        response = self.viewer.get(path)
        self.assertTrue(response.cache_control.no_store)
        self.assertEqual(response.json, {"desktop": "specs", "mobile": "release"})
        self.assertEqual(self.admin.get(path).json, defaults)
        self.assertEqual(self.post(self.viewer, "resource-titles", layout="mobile", mode="specs").status_code, 200)
        self.assertEqual(other_session.get(path).json, {"desktop": "specs", "mobile": "specs"})
        self.assertTrue(self.db.delete_user("viewer"))
        self.assertEqual(self.db.resource_titles(self.b.account_key), {})
        self.add_user("viewer")
        self.assertEqual(self.client(User().get_user("viewer")).get(path).json, defaults)

    def test_resource_title_writes_reject_bad_input_and_stale_sessions(self):
        path = "/api/web/resource-titles"
        body = {"layout": "desktop", "mode": "specs"}
        self.assertEqual(App.test_client().get(path).status_code, 401)
        self.assertEqual(self.viewer.post(path, json=body).status_code, 403)
        for invalid in ({}, dict(body, layout=[]), dict(body, mode="A"), dict(body, layout="all"),
                        dict(body, account=self.a.account_key)):
            self.assertEqual(self.post(self.viewer, "resource-titles", **invalid).status_code, 400)
        with patch.object(DbHelper, "set_resource_title", return_value=False):
            self.assertEqual(self.post(self.viewer, "resource-titles", **body).status_code, 503)
        self.assertFalse(self.db.resource_titles(self.b.account_key))

    def test_resource_score_preferences_are_private_and_independent(self):
        path = "/api/web/resource-preferences"
        defaults = {"weight": 15, "profile": None}
        settings = dict(device="Apple TV", player="Infuse", dv=True, truehd=True, dtsx=False)
        self.assertEqual(self.viewer.get(path).json, defaults)
        self.assertEqual(self.post(self.viewer, "resource-preferences", profile=settings).json,
                         dict(defaults, profile=settings))
        other = self.client(self.b)
        response = self.post(other, "resource-preferences", weight=20)
        self.assertEqual(response.json, {"weight": 20, "profile": settings})
        self.assertEqual(self.viewer.get(path).json, response.json)
        self.assertTrue(response.cache_control.no_store)
        self.assertEqual(self.admin.get(path).json, defaults)
        self.assertTrue(self.db.delete_user("viewer"))
        self.assertEqual(self.db.resource_preferences(self.b.account_key), defaults)
        self.add_user("viewer")
        self.assertEqual(self.client(User().get_user("viewer")).get(path).json, defaults)

    def test_release_preference_is_personal_and_does_not_replace_weight_or_device(self):
        path = "resource-preferences"
        self.assertEqual(self.post(self.viewer, path, weight=10).status_code, 200)
        config = {"fourKAtmos": True, "groups": [" BTM ", "btm", "My.Group+1"]}
        expected = {"fourKAtmos": True, "groups": ["BTM", "My.Group+1"]}
        self.assertEqual(self.post(self.viewer, path, release=config).json,
                         dict(weight=10, profile=None, release=expected))
        self.assertNotIn("release", self.admin.get("/api/web/" + path).json)
        self.assertEqual(self.post(self.viewer, path, weight=15).json["release"], expected)
        for invalid in (None, dict(config, owner="someone"), dict(config, fourKAtmos=1),
                        dict(config, groups="BTM"), dict(config, groups=[".*"]), dict(config, groups=["x"] * 11)):
            self.assertEqual(self.post(self.viewer, path, release=invalid).status_code, 400)
        self.assertEqual(self.db.resource_preferences(self.b.account_key)["release"], expected)
        self.assertTrue(self.db.delete_user("viewer"))
        self.assertIsNone(self.db.release_preference(self.b.account_key))

    def test_search_priority_is_personal_without_hidden_results_or_group_list(self):
        name = "Example.2026.2160p.WEB-DL.DDP5.1.H265-BTM"
        for owner in (self.b.account_key, self.a.account_key):
            for title in (name, name.replace("2160p", "1080p"), name.replace("DDP5.1", "DDPA.5.1")):
                self.sessions.add(SEARCHRESULTINFO(OWNER_KEY=owner, SEARCH_ID="policy", TITLE="Example",
                                  TYPE="MOV", TMDBID="42", TORRENT_NAME=title, SITE="A", ENCLOSURE="hidden",
                                  SIZE="5 GB", SEEDERS=100, RES_TYPE="{}"))
        self.sessions.commit()
        self.post(self.viewer, "resource-preferences", release=dict(fourKAtmos=True, groups=["BTM","Another"]))
        path = "/api/web/searches/policy"
        results = self.viewer.get(path)
        self.assertNotIn("Another", results.text)
        self.assertEqual(sorted((x["preference"]["tier"],x["preference"]["group"])
                                for x in results.json["items"]), [(0,2),(1,2),(2,2)])
        self.assertTrue(all("preference" not in x for x in self.admin.get(path).json["items"]))

    def test_resource_preferences_check_csrf_and_values(self):
        path = "/api/web/resource-preferences"
        self.assertEqual(App.test_client().get(path).status_code, 401)
        self.assertEqual(self.viewer.post(path, json={"weight": 20}).status_code, 403)
        settings = dict(device="Apple TV", player="Infuse", dv=True, truehd=True, dtsx=False)
        for invalid in ({}, {"weight": 25}, {"weight": 5.0}, {"profile": []}, {"profile": {}},
                        {"weight": 10, "account": "someone"}, {"profile": dict(settings, dv=1)},
                        {"profile": dict(settings, player="unknown")}, {"profile": dict(settings, url="x")}):
            self.assertEqual(self.post(self.viewer, "resource-preferences", **invalid).status_code, 400)
        with patch.object(DbHelper, "set_resource_preferences", return_value=False):
            self.assertEqual(self.post(self.viewer, "resource-preferences", weight=10).status_code, 503)
        self.assertEqual(self.post(self.viewer, "resource-preferences", weight=5).json,
                         {"weight": 5, "profile": None})

    def test_resource_comparison_uses_row_identity_for_shared_titles(self):
        for name, kind, mid, episode in (("film", "MOV", "18", ""), ("show", "TV", "18", "S02 E06"),
                                         ("remake", "MOV", "36", "")):
            self.sessions.add(SEARCHRESULTINFO(OWNER_KEY=self.b.account_key, SEARCH_ID="versions",
                                               TITLE="Example", TYPE=kind, ES_STRING=episode,
                                               TORRENT_NAME=name, TMDBID=mid, YEAR="2026"))
        self.sessions.commit()
        with patch("web.action.MediaServer") as media:
            items = self.viewer.get("/api/web/searches/versions").json["items"]
        media.assert_not_called()
        self.assertEqual({r["torrent_name"]: (r["kind"], r["tmdbid"], r["episode"]) for r in items},
                         {"film": ("MOV", "18", ""), "remake": ("MOV", "36", ""), "show": ("TV", "18", "S02 E06")})

    def test_resource_rows_keep_full_name_and_hide_download_credentials(self):
        key = "title-test"
        owner = self.b.account_key
        name = 'Example.2026.2160p.WEB-DL.HDR10.DDP5.1-"Test"<group>'
        self.sessions.add_all([
            SEARCHRESULTINFO(OWNER_KEY=owner, SEARCH_ID=key, TITLE="Example", TYPE="TV", ES_STRING="S01 E03",
                             TORRENT_NAME=name, SITE="One", ENCLOSURE="private-link", PAGEURL="private-site",
                             RES_TYPE=json.dumps({"respix": "2160p", "restype": "WEB-DL", "reseffect": "HDR10"}),
                             OTHERINFO='"Test"<group>', SEEDERS=18, SIZE="3 GB", TMDBID="456"),
            SEARCHRESULTINFO(OWNER_KEY=owner, SEARCH_ID=key, TITLE="Example", TORRENT_NAME="No.Metadata",
                             OTHERINFO="team", RES_TYPE="invalid json"),
            SEARCHRESULTINFO(OWNER_KEY=self.a.account_key, SEARCH_ID=key, TITLE="Private", TORRENT_NAME="other"),
        ])
        self.sessions.commit()
        history = self.viewer.get("/api/web/searches").json["items"]
        self.assertEqual(len(history), 1)
        self.assertEqual(history[0]["torrent_count"], 2)
        result = self.viewer.get("/api/web/searches/" + key)
        self.assertEqual(result.status_code, 200)
        self.assertNotIn("private-", result.text)
        self.assertNotIn("other", result.text)
        rows = {row["torrent_name"]: row for row in result.json["items"]}
        self.assertEqual(rows[name]["spec_title"], '2160p WEB-DL "Test"<group>')
        self.assertEqual(rows[name]["episode"], "S01 E03")
        self.assertEqual((rows[name]["kind"], rows[name]["tmdbid"], rows[name]["restype"]),
                         ("TV", "456", "WEB-DL"))
        self.assertEqual(rows["No.Metadata"]["tmdbid"], "")
        self.assertEqual(rows["No.Metadata"]["spec_title"], "No.Metadata")
        self.assertEqual(self.anonymous.get("/api/web/searches/" + key).json["items"], [])
        with patch("web.ui.ui_assets", return_value={"file": "main.js", "css": ["main.css"]}):
            link = self.viewer.get(f"/resources/{key}?view=download&pick={rows[name]['id']}")
        self.assertEqual(link.status_code, 200)
        self.assertIn("data-session", link.text)
        self.assertNotIn("<group>", link.text)

    @patch("web.action.ThreadHelper")
    def test_resource_search_task_is_session_scoped(self, threads):
        query = {"title": "Example", "type": "MOV", "id": "123"}
        self.assertEqual(self.post(self.viewer, "searches", **dict(query, id="bad")).status_code, 400)
        response = self.post(self.viewer, "searches", **query, owner=self.a.account_key, search_id="forged")
        self.assertEqual(response.status_code, 200)
        key = response.json["search_id"]
        self.assertNotEqual(key, "forged")
        self.assertEqual(threads.return_value.start_thread.call_args.args[1][-1], self.b.account_key)
        self.assertTrue(self.viewer.get("/api/web/searches/" + key).json["running"])
        self.assertFalse(self.admin.get("/api/web/searches/" + key).json["running"])

    def test_assign_permissions_conflict_old_setting_and_server_rotation(self):
        self.assertFalse(self.admin.get("/api/web/viewing").json["bound"])
        self.assertEqual(self.admin.get("/users").status_code, 404)
        self.assertIn("Alice", self.admin.get("/api/web/manage/users").text)
        self.assertEqual(self.viewer.get("/api/web/manage/users").status_code, 403)
        data = dict(server=self.profiles.server, account=self.a.account_key, media_user="a")
        self.assertEqual(self.admin.post("/api/web/viewing/assign", json=data).status_code, 403)
        self.assertEqual(self.post(self.viewer, "viewing/assign", **data).status_code, 403)
        self.assertEqual(self.post(self.admin, "viewing/assign", **data).status_code, 200)
        data["account"] = self.b.account_key
        self.assertEqual(self.post(self.admin, "viewing/assign", **data).status_code, 409)
        self.assertFalse(self.viewer.get("/api/web/viewing").json["bound"])
        self.assertNotIn("Alice", self.viewer.get("/api/web/viewing").text)
        self.assertIn("Alice", self.admin.get("/api/web/viewing").text)
        self.config["jellyfin"]["host"] = "http://another.invalid"
        self.assertEqual(self.post(self.admin, "viewing/assign", **data).status_code, 409)
        self.assertFalse(self.admin.get("/api/web/viewing").json["bound"])

    def test_all_clients_resolve_only_their_own_viewer(self):
        self.bind()
        for user, client, kind in [(self.a, self.admin, "a"), (self.b, self.viewer, "b"),
                                   (self.guest, self.anonymous, None)]:
            token = self.token(user.username)
            for page in (self.classic(client, "get_for_you", user_id="a"),
                         client.get("/api/web/discover?user_id=a").json,
                         self.mobile("mobile/for-you", token, user_id="a")["data"]):
                self.check_page(page, kind)
        self.check_page(self.mobile("mobile/for-you", self.shared, user_id="a")["data"], None)
        self.assertEqual(self.mobile("mobile/viewing", self.shared, enabled="0")["code"], 403)
        self.assertEqual(self.mobile("mobile/for-you/hide", self.shared, section="recent",
                                     item_key="local:1")["code"], 403)

    def check_page(self, page, kind):
        self.assertNotIn("scope", page)
        self.assertEqual(page["personalized"], bool(kind))
        sections = {s["id"]: s["items"] for s in page["sections"]}
        self.assertEqual("continue" in sections, kind == "b")
        if kind == "b":
            self.assertEqual(sections["continue"][0]["progress_percent"], 50)
        if kind == "a":
            self.assertNotIn("900", [str(i["tmdbid"]) for items in sections.values() for i in items])
        if not kind:
            self.assertIn("900", [str(i["tmdbid"]) for items in sections.values() for i in items])

    def test_toggle_revoke_and_feedback(self):
        self.bind()
        before = self.viewer.get("/api/web/account-version").json
        hide = self.post(self.viewer, "discover/hide", key="local:1", section="recent")
        token = hide.json["undo_token"]
        self.assertNotEqual(self.post(self.admin, "discover/undo", token=token).status_code, 200)
        self.assertEqual(self.post(self.viewer, "discover/undo", token=token).status_code, 200)
        self.assertFalse(self.post(self.viewer, "viewing", enabled=False, account=self.a.account_key).json["personalized"])
        self.assertTrue(self.admin.get("/api/web/viewing").json["personalized"])
        self.assertNotEqual(before, self.viewer.get("/api/web/account-version").json)
        self.check_page(self.viewer.get("/api/web/discover").json, None)
        self.assertEqual(self.post(self.anonymous, "viewing", enabled=True).status_code, 400)
        self.assertTrue(self.mobile("mobile/viewing", self.token("viewer"), enabled="1")["data"]["personalized"])
        self.server.get_users.return_value = []
        self.check_page(self.viewer.get("/api/web/discover").json, None)
        self.profiles.assign(self.b.account_key, "")
        self.assertFalse(self.viewer.get("/api/web/viewing").json["bound"])

    def test_featured_cache_scope_and_undo_change_on_rebinding(self):
        self.bind()
        with patch("web.action.LibraryRecommendationService") as factory:
            featured = factory.return_value.get_featured_movie
            featured.return_value = {"code": 0, "personalized": True, "data": {}}
            self.classic(self.admin, "get_library_featured_movie", user_id="b")
            admin_scope = featured.call_args.kwargs["scope"]
            self.assertEqual(featured.call_args.kwargs["user_id"], "a")
            self.mobile("mobile/home/featured", self.token("viewer"))
            viewer_scope = featured.call_args.kwargs["scope"]
            self.assertNotEqual(admin_scope, viewer_scope)
            self.assertEqual(featured.call_args.kwargs["user_id"], "b")
            token = self.post(self.viewer, "discover/hide", key="local:1", section="recent").json["undo_token"]
            self.profiles.assign(self.b.account_key, "")
            self.profiles.assign(self.b.account_key, "b")
            self.classic(self.viewer, "get_library_featured_movie")
            self.assertNotEqual(viewer_scope, featured.call_args.kwargs["scope"])
            self.assertNotEqual(self.post(self.viewer, "discover/undo", token=token).status_code, 200)
            self.classic(self.anonymous, "get_library_featured_movie", user_id="a")
            self.assertFalse(featured.call_args.kwargs["user_id"])
            self.assertNotIn(featured.call_args.kwargs["scope"], {admin_scope, viewer_scope})

    def test_form_login_rotates_session_and_old_tab_cannot_update_new_user(self):
        self.bind()
        client = self.admin
        previous = client.get("/api/web/account-version").json
        self.classic(client, "logout")
        self.assertEqual(client.get("/api/web/viewing").status_code, 401)
        login = client.post("/login", data={"username": "viewer", "password": "demo", "next": "/library"})
        self.assertEqual(login.status_code, 302)
        self.assertNotEqual(previous, client.get("/api/web/account-version").json)
        self.assertEqual(self.post(client, "viewing", enabled=False).status_code, 403)
        self.assertEqual(self.post(client, "resource-titles", layout="mobile", mode="release").status_code, 403)
        profile = client.get("/api/web/viewing").json
        self.assertTrue(profile["enabled"])
        self.assertEqual(profile["name"], "Bob")

    def test_new_account_with_reused_name_and_id_has_no_old_session_or_binding(self):
        self.bind()
        old = self.token("viewer")
        self.db.insert_search_history_marker("mine", "old", owner=self.b.account_key)
        self.db.delete_user("viewer")
        self.add_user("viewer")
        recreated = User().get_user("viewer")
        self.assertNotEqual(recreated.account_key, self.b.account_key)
        self.assertEqual(self.viewer.get("/api/web/viewing").status_code, 401)
        self.assertEqual(self.mobile("mobile/viewing", old)["code"], 403)
        self.assertFalse(self.profiles.resolve(recreated.account_key).bound)
        self.assertFalse(self.db.get_search_history_items(owner=recreated.account_key))
        self.assertNotIn(self.b.account_key, self.profiles.assignments())

    def test_history_same_id_dedup_and_delete(self):
        for owner, title in [(None, "legacy"), (self.a.account_key, "first"), (self.b.account_key, "second")]:
            self.assertTrue(self.db.insert_search_history_marker(title, "same", search_key="q", owner=owner))
        for client, title, other in [(self.admin, "first", "second"), (self.viewer, "second", "first")]:
            for args in ({}, {"page": 1}):
                history = self.classic(client, "get_search_history", **args)
                self.assertEqual(history["total"], 1)
                self.assertIn(title, str(history))
                self.assertNotIn(other, str(history))
                self.assertNotIn("legacy", str(history))
        self.assertEqual(self.mobile("search/history", self.shared)["data"]["total"], 0)
        self.assertEqual(self.db.delete_search_torrents_by_search_key("q", owner=self.b.account_key), 1)
        self.assertNotEqual(self.classic(self.viewer, "delete_search_history", search_id="same")["code"], 0)
        self.assertEqual(self.classic(self.admin, "delete_search_history", search_id="same")["code"], 0)
        self.db.delete_all_search_torrents()
        self.assertEqual(len(self.db.get_search_history_items(owner=None)), 1)

    def test_async_and_direct_result_access(self):
        with search_progress_for(self.a.account_key):
            ProgressHelper().start()
            ProgressHelper().update(value=40, text="sample search")
        self.assertEqual(self.classic(self.admin, "refresh_process", type="search")["text"], "sample search")
        self.assertNotIn("sample search", str(self.classic(self.viewer, "refresh_process", type="search")))
        start_search_task("private", "sample", owner=self.a.account_key)
        self.addCleanup(finish_search_task, "private", owner=self.a.account_key)
        self.assertEqual(self.classic(self.admin, "search_state", search_id="private")["code"], 0)
        self.assertNotEqual(self.classic(self.viewer, "search_state", search_id="private")["code"], 0)
        row = SEARCHRESULTINFO(OWNER_KEY=self.a.account_key, SEARCH_ID="private", TITLE="sample")
        self.sessions.add(row)
        self.sessions.commit()
        self.assertTrue(self.db.get_search_result_by_id(row.ID, owner=self.a.account_key))
        self.assertEqual(self.classic(self.viewer, "get_search_result", search_id="private")["total"], 0)
        self.assertNotEqual(self.classic(self.viewer, "download", id=row.ID, search_id="private")["retcode"], 0)

    def test_personal_progress_writes_and_admin_only_logs(self):
        self.config["media"]["media_server"] = "emby"
        self.server.get_type.return_value = MediaServerType.EMBY
        ViewingProfiles().assign(self.b.account_key, "b")
        self.server.add_to_continue_watching.return_value = {"code": 0}
        for client in (self.viewer, self.anonymous):
            for path in ("users", "mediaserver", "basic", "trakt"):
                self.assertEqual(client.get("/" + path).status_code, 404)
                self.assertEqual(client.get("/api/web/manage/" + path).status_code, 403)
            for cmd in ("logging", "get_library_playhistory", "user_manager", "get_mediaserver_users",
                        "get_users", "update_config"):
                self.assertEqual(self.classic(client, cmd)["code"], 403)
        url = "mobile/home/featured/continue"
        for token in (self.shared, self.token("guest")):
            self.assertNotEqual(self.mobile(url, token, item_id="12", user_id="a")["code"], 0)
            self.assertEqual(self.mobile("config/info", token)["code"], 403)
        self.server.add_to_continue_watching.assert_not_called()
        self.assertEqual(self.mobile(url, self.token("viewer"), item_id="12", user_id="a")["code"], 0)
        self.server.add_to_continue_watching.assert_called_once_with(user_id="b", item_id="12")

    def test_jellyfin_playing_is_private_on_web_and_mobile(self):
        path = "/api/web/discover/playing"
        self.profiles.assign(self.b.account_key, "b")
        self.server.get_playing_sessions.return_value = [
            {"UserId": "a", "NowPlayingItem": {"Name": "Private", "Type": "Movie", "Id": "hidden"}},
            {"UserId": "b", "Id": "private-session", "UserName": "Bob", "Client": "TV",
             "PlayState": {"IsPaused": True}, "NowPlayingItem": {
                 "Type": "Movie", "Name": "Mine", "Id": "abc", "Path": "/private/file",
                 "ProviderIds": {"Tmdb": "1574", "Imdb": "not-for-menu"}}},
        ]
        with patch("app.mediaserver.MediaServer", return_value=self.server):
            self.assertEqual(self.anonymous.get(path).json["items"], [])
            self.server.get_playing_sessions.assert_not_called()
            result = self.viewer.get(path)
            item, = result.json["items"]
            self.assertEqual((item["state"], item["title"]), ("paused", "Mine"))
            self.assertEqual(item["image"], "/mediaserver/image?item_id=abc&image_type=Primary")
            self.assertEqual(item["film"], {
                "type": "MOV", "key": "local:abc", "title": "Mine", "local": True, "item_id": "abc",
                "tmdbid": "1574", "media_server": "jellyfin", "image": item["image"],
            })
            self.assertNotIn("hidden", result.text)
            self.assertNotIn("/private/file", result.text)
            self.assertNotIn("not-for-menu", result.text)
            self.assertNotIn("private-session", result.text)
            self.assertNotIn("Bob", result.text)
            self.assertIn("no-store", result.headers["Cache-Control"])
            mobile, = self.mobile("mobile/playback/now", self.token("viewer"))["result"]
            self.assertEqual((mobile["server"], mobile["title"]), ("jellyfin", "Mine"))
            self.assertNotIn("film", mobile)

    def test_playing_details_use_the_server_item_and_series_not_episode_provider_id(self):
        self.profiles.assign(self.b.account_key, "b")
        self.server.get_playing_sessions.return_value = [
            {"UserId": "a", "NowPlayingItem": {"Type": "Movie", "Id": "other", "Name": "Same title"}},
            {"UserId": "b", "NowPlayingItem": {"Type": "Movie", "Id": "movie-1", "Name": "Same title"}},
            {"UserId": "b", "NowPlayingItem": {
                "Type": "Episode", "Id": "ep", "SeriesId": "show", "Name": "One", "SeriesName": "Series",
                "ParentIndexNumber": 2, "IndexNumber": 4, "ProviderIds": {"Tmdb": "999"}}},
            {"UserId": "b", "NowPlayingItem": {"Type": "Audio", "Name": "Song", "Id": "track"}},
            {"UserId": "b", "NowPlayingItem": {"Type": "Movie", "Name": "Invalid", "Id": "one&x=2"}},
        ]
        with (patch("app.mediaserver.MediaServer", return_value=self.server),
              patch("web.ui.MediaDb.film_rows", side_effect=[[Mock(TMDBID="123")], [Mock(TMDBID="456")]]) as rows):
            movie, episode, song, invalid = self.viewer.get("/api/web/discover/playing").json["items"]
        self.assertEqual([(call.args[0], call.kwargs["item_id"]) for call in rows.call_args_list],
                         [("Jellyfin", "movie-1"), ("Jellyfin", "show")])
        self.assertEqual(movie["film"]["tmdbid"], "123")
        self.assertEqual(episode["title"], "One")
        film = episode["film"]
        self.assertEqual((film["type"], film["title"], film["tmdbid"], film["item_id"], film["episode"]),
                         ("TV", "Series", "456", "show", "S02E04"))
        self.assertIsNone(song["film"])
        self.assertIsNone(invalid["film"])

    def test_mobile_now_playing_never_includes_other_sessions(self):
        self.config["media"]["media_server"] = "emby"
        self.server.get_type.return_value = MediaServerType.EMBY
        ViewingProfiles().assign(self.b.account_key, "b")
        self.server.get_playing_sessions.return_value = [
            {"UserId": uid, "NowPlayingItem": {"Id": uid, "Name": title}}
            for uid, title in (("a", "Private"), ("b", "Mine"))
        ]
        self.server.get_image_by_id.return_value = ""
        with patch("app.mediaserver.MediaServer", return_value=self.server):
            for token in (self.shared, self.token("guest")):
                self.assertEqual(self.mobile("mobile/playback/now", token)["result"], [])
            result = self.mobile("mobile/playback/now", self.token("viewer"))["result"]
            self.assertEqual([item["title"] for item in result], ["Mine"])

    def test_emby_playing_without_provider_id_keeps_the_local_movie(self):
        self.config["media"]["media_server"] = "emby"
        self.server.get_type.return_value = MediaServerType.EMBY
        ViewingProfiles().assign(self.b.account_key, "b")
        self.server.get_playing_sessions.return_value = [
            {"UserId": "b", "NowPlayingItem": {"Type": "Movie", "Id": 42, "Name": "Local"}},
        ]
        with (patch("app.mediaserver.MediaServer", return_value=self.server),
              patch("web.ui.MediaDb.film_rows", return_value=[]) as rows):
            item, = self.viewer.get("/api/web/discover/playing").json["items"]
        rows.assert_called_once_with("Emby", ["Movie", "movie"], item_id="42")
        film = item["film"]
        self.assertEqual((film["type"], film["item_id"], film["tmdbid"]), ("MOV", "42", ""))

    def test_webhook_login_and_playback_messages_are_admin_only(self):
        with patch("web.action.MessageCenter") as center:
            queue = center.return_value.get_system_messages
            queue.return_value = [{"time": "2026-01-01", "title": "Playback", "content": "Private"}]
            for client in (self.viewer, self.anonymous):
                self.assertEqual(self.classic(client, "refresh_message")["code"], 403)
            for token in (self.shared, self.token("viewer")):
                self.assertEqual(self.mobile("system/message", token)["code"], 403)
            queue.assert_not_called()
            self.assertIn("Private", str(self.classic(self.admin, "refresh_message")))
            self.assertIn("Private", str(self.mobile("system/message", self.token("admin"))))

    def test_upgrade_twice_keeps_identity_without_assigning_legacy_data(self):
        path = self.root / "legacy.db"
        with sqlite3.connect(path) as db:
            db.execute("CREATE TABLE CONFIG_USERS (ID INTEGER PRIMARY KEY)")
            db.execute("INSERT INTO CONFIG_USERS VALUES (1), (2)")
            db.execute("CREATE TABLE SEARCH_RESULT_INFO (ID INTEGER PRIMARY KEY)")
            db.execute("INSERT INTO SEARCH_RESULT_INFO VALUES (1)")
        previous = None
        for _ in range(2):
            ensure_account_schema(path)
            ensure_search_result_scope_schema(path)
            with sqlite3.connect(path) as db:
                keys = db.execute("SELECT ACCOUNT_KEY FROM CONFIG_USERS ORDER BY ID").fetchall()
                self.assertIsNone(db.execute("SELECT OWNER_KEY FROM SEARCH_RESULT_INFO").fetchone()[0])
                self.assertTrue(all(k[0] for k in keys))
                self.assertEqual(len(set(keys)), 2)
                if previous:
                    self.assertEqual(previous, keys)
                previous = keys
