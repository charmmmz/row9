"""HTTP coverage of the account panel with synthetic media and Trakt services."""
import tempfile
from pathlib import Path
from unittest import TestCase
from unittest.mock import patch

from app import douban_browser, douban_connection
from app.db.models import DoubanShelf
from app.movie_tickets import TicketError
from config import Config
from sqlalchemy.orm import Session
from tests import test_account_isolation as accounts
from web.backend import management


class AccountLinksTests(TestCase):
    fixture = accounts.AccountIsolation
    replace, add_user, token = fixture.replace, fixture.add_user, fixture.token
    library, client = staticmethod(fixture.library), staticmethod(fixture.client)
    web = "/api/web/account-links"
    mobile = "/api/v1/mobile/companion/account-links"
    csrf = {"X-UI-CSRF": "csrf"}

    def setUp(self):
        self.fixture.setUp(self)
        self.config["trakt"] = {"client_id": "app-id", "client_secret": "server-only"}
        self.replace(patch.dict(management._trakt_sessions, {}, clear=True))
        self.replace(patch.dict("os.environ", ROW9_DOUBAN_ENABLED="false"))
        self.headers = {"Authorization": self.token("admin")}

    def post(self, action, **data):
        return self.admin.post(self.web, json=dict(action=action, confirm=True, **data), headers=self.csrf)

    def native(self, action, **data):
        return self.admin.post(self.mobile, json=dict(action=action, confirm=True, **data), headers=self.headers)

    def test_private_accounts_and_admin_only_choices(self):
        self.profiles.assign(self.b.account_key, "b")
        self.config["trakt"].update(access_token="secret-access", refresh_token="secret-refresh")
        admin = self.admin.get(self.web)
        self.assertEqual(admin.json["media"]["choices"], [{"id": "a", "name": "Alice"}])
        self.assertTrue(admin.json["trakt"]["connected"])
        for secret in ("server-only", "app-id", "secret-access", "secret-refresh", "Bob"):
            self.assertNotIn(secret, admin.text)
        for response in (self.viewer.get(self.web), self.admin.get(self.mobile, headers={"Authorization": self.token("viewer")})):
            self.assertIsNone(response.json["trakt"])
            self.assertNotIn("services", response.json)
            self.assertNotIn("wish", response.json)
            self.assertEqual(response.json["media"]["name"], "Bob")
            self.assertNotIn("choices", response.json["media"])
            self.assertNotIn("current", response.json["media"])
            self.assertNotIn("Alice", response.text)
        self.assertEqual(self.admin.get(self.mobile, headers={"Authorization": self.shared}).status_code, 401)

    def test_assignment_confirmed_own_and_revision_checked(self):
        revision = self.admin.get(self.web).json["media"]["revision"]
        body = dict(revision=revision, mediaUser="a")
        self.assertEqual(self.admin.post(self.web, json=dict(action="assign", confirm=True, **body)).status_code, 403)
        self.assertEqual(self.admin.post(self.web, json=dict(action="assign", **body), headers=self.csrf).status_code, 400)
        self.assertEqual(self.native("assign", account=self.b.account_key, **body).status_code, 400)
        self.assertEqual(self.native("assign", **body).status_code, 200)
        self.assertEqual(self.post("assign", mediaUser="b", revision=revision).status_code, 409)
        updated = self.admin.get(self.mobile, headers=self.headers).json["media"]
        self.assertEqual(updated["current"], "a")
        self.assertTrue(updated["enabled"])
        self.assertEqual(self.post("history", enabled="false", revision=updated["revision"]).status_code, 400)
        self.assertEqual(self.post("history", enabled=False, revision=updated["revision"]).status_code, 200)
        self.assertFalse(self.admin.get(self.web).json["media"]["enabled"])
        self.config["jellyfin"]["host"] = "http://other.invalid"
        self.assertEqual(self.post("assign", mediaUser="b", revision=updated["revision"]).status_code, 409)

    def test_viewer_can_pause_only_their_history_and_cannot_acquire_other_accounts(self):
        self.fixture.bind(self)
        self.headers = {"Authorization": self.token("viewer")}
        revision = self.viewer.get(self.web).json["media"]["revision"]
        for action in ("assign", "authorize", "verify", "disconnect", "credential"):
            self.assertEqual(self.native(action).status_code, 403)
            response = self.viewer.post(self.web, json=dict(action=action, confirm=True), headers=self.csrf)
            self.assertEqual(response.status_code, 403)
        self.assertEqual(self.native("history", enabled=False, revision=revision).status_code, 200)
        self.assertTrue(self.admin.get(self.web).json["media"]["enabled"])
        self.assertFalse(self.viewer.get(self.web).json["media"]["enabled"])
        own = self.admin.get(self.web).json["media"]["revision"]
        self.assertEqual(self.post("assign", mediaUser="b", revision=own).status_code, 409)

    def test_offline_media_does_not_block_trakt_or_offer_foreign_names(self):
        self.profiles.assign(self.a.account_key, "a")
        self.server.get_users.side_effect = ConnectionError()
        data = self.admin.get(self.web).json
        self.assertTrue(data["media"]["bound"])
        self.assertFalse(data["media"]["choices"])
        self.assertTrue(data["trakt"]["configured"])
        self.config["media"]["media_server"] = "plex"
        self.assertIsNone(self.admin.get(self.web).json["media"])
        self.assertEqual(self.native("assign", mediaUser="a", revision="old").status_code, 409)

    def test_shared_services_show_effective_status_and_hide_all_credentials(self):
        self.config.update(mdblist={"api_key": "legacy-secret"},
                           subtitle={"server": "opensubtitles", "assrt": {"token": "subtitle-secret"}},
                           douban={"users": ["private-user"], "cookie": "private-cookie",
                                   "types": "wish", "interval": 6, "days": 3, "auto_rss": True})
        for response in (self.admin.get(self.web), self.admin.get(self.mobile, headers=self.headers)):
            services = response.json["services"]
            self.assertEqual(set(services), {"mdblist", "tmdb", "assrt"})
            self.assertTrue(services["mdblist"]["configured"])
            self.assertFalse(services["tmdb"]["configured"])
            self.assertTrue(services["assrt"]["configured"])
            self.assertFalse(services["assrt"]["active"])
            self.assertEqual(response.json["wish"], {"configured": True, "enabled": True})
            for value in ("legacy-secret", "subtitle-secret", "private-user", "private-cookie"):
                self.assertNotIn(value, response.text)

    def test_write_only_credentials_are_scoped_and_do_not_switch_providers(self):
        self.config["subtitle"] = {"server": "opensubtitles", "assrt": {"base_url": "https://example.invalid"}}
        def save(cfg):
            self.config.update(cfg)
        with patch.object(Config(), "save_config", side_effect=save) as saved, patch("app.subtitle.Subtitle"):
            for name, write, path in (("mdblist", self.post, "ratings.mdblist_api_key"),
                                      ("tmdb", self.native, "app.rmt_tmdbkey"),
                                      ("assrt", self.native, "subtitle.assrt.token")):
                version = self.admin.get(self.web).json["services"][name]["version"]
                values = dict(service=name, version=version, value="temporary-key")
                reply = write("credential", **values)
                self.assertEqual(reply.status_code, 200)
                self.assertNotIn("temporary-key", reply.text)
                self.assertTrue(reply.json["services"][name]["configured"])
                node = self.config
                for key in path.split("."):
                    node = node[key]
                self.assertEqual(node, "temporary-key")
                self.assertEqual(write("credential", **values).status_code, 409)
            self.assertEqual(saved.call_count, 3)
            self.assertEqual(self.config["subtitle"]["server"], "opensubtitles")
            self.assertEqual(self.config["subtitle"]["assrt"]["base_url"], "https://example.invalid")

    def test_credential_rejects_unconfirmed_invalid_and_redirected_writes(self):
        version = self.admin.get(self.web).json["services"]["tmdb"]["version"]
        body = dict(service="tmdb", value="demo", version=version)
        with patch.object(Config(), "save_config") as save:
            self.assertEqual(self.admin.post(self.web, json=dict(body, action="credential"), headers=self.csrf).status_code, 400)
            for extra in ({"service": "security.api_key"}, {"value": "  "}, {"value": 3}, {"value": "two\nlines"},
                          {"value": "x"*4097}, {"changes": {"app.tmdb_domain": "example.invalid"}}):
                self.assertEqual(self.native("credential", **{**body, **extra}).status_code, 400)
            self.config["app"]["tmdb_domain"] = "new.invalid"
            self.assertEqual(self.post("credential", **body).status_code, 409)
            save.assert_not_called()

    def test_device_code_scoped_by_session_and_never_exposed(self):
        def fake(action, data):
            if action == "trakt_device_code":
                return {"code": 0, "data": {"user_code": "ABCD", "device_code": "never-render-this"}}
            if action == "trakt_device_token":
                self.assertEqual(data, {"device_code": "never-render-this"})
                self.config["trakt"].update(access_token="private", refresh_token="refresh")
                return {"code": 0}
            self.assertEqual(action, "trakt_clear_auth")
            self.config["trakt"].clear()
            return {"code": 0}
        with patch.object(management, "WebAction") as actions:
            actions.return_value.action.side_effect = fake
            start = self.native("authorize")
            self.assertEqual(start.json["userCode"], "ABCD")
            self.assertNotIn("never-render-this", start.text)
            self.assertEqual(self.post("verify").status_code, 400)
            self.assertEqual(self.native("verify", device_code="external").status_code, 400)
            self.assertTrue(self.native("verify").json["trakt"]["connected"])
            self.assertEqual(self.native("verify").status_code, 400)
            self.assertFalse(self.post("disconnect").json["trakt"]["connected"])

    def test_client_rotation_invalidates_pending_authorization(self):
        with patch.object(management, "WebAction") as actions:
            actions.return_value.action.return_value = {"code": 0, "data": dict(user_code="demo", device_code="internal")}
            self.assertEqual(self.post("authorize").status_code, 200)
            self.config["trakt"]["client_id"] = "replacement"
            self.assertEqual(self.post("verify").status_code, 400)
            actions.return_value.action.assert_called_once()

    def test_missing_client_and_partial_tokens_never_prompt_a_live_request(self):
        self.config["trakt"] = {"access_token": "private"}
        state = self.admin.get(self.web).json["trakt"]
        self.assertEqual(state, {"configured": False, "partial": True, "connected": False})
        with patch.object(management, "WebAction") as actions:
            self.assertEqual(self.native("authorize").status_code, 400)
            self.assertEqual(self.post("authorize").status_code, 400)
            actions.assert_not_called()

    def test_rebinding_retires_only_previous_personal_state(self):
        self.profiles.assign(self.a.account_key, "a")
        revision = self.profiles.revision(self.a.account_key)
        owner = "watched:" + revision
        with Session(self.engine) as db, db.begin():
            for key in [owner, "unrelated"]:
                db.add(DoubanShelf(owner=key, connection="c"*32))
        with patch.object(douban_connection, "call") as retire:
            result = self.post("assign", mediaUser="b", revision=revision)
            self.assertTrue(result.json["saved"])
            retire.assert_called_once_with(owner, "retire")
        with Session(self.engine) as db:
            self.assertIsNone(db.get(DoubanShelf, owner))
            self.assertIsNotNone(db.get(DoubanShelf, "unrelated"))

    def test_user_administration_and_legacy_toggle_retire_the_same_binding(self):
        data = dict(server=self.profiles.server, account=self.a.account_key, media_user="a")
        with patch.object(douban_connection, "call") as retire:
            for _ in range(2):
                self.assertEqual(self.admin.post("/api/web/viewing/assign", json=data, headers=self.csrf).status_code, 200)
            retire.assert_not_called()
            original = self.profiles.revision(self.a.account_key)
            data["media_user"] = "b"
            self.assertEqual(self.admin.post("/api/web/viewing/assign", json=data, headers=self.csrf).status_code, 200)
            retire.assert_called_once_with("watched:" + original, "retire")
            retire.reset_mock()
            current = self.profiles.revision(self.a.account_key)
            for enabled in (False, False, True):
                response = self.admin.post("/api/web/viewing", json=dict(enabled=enabled), headers=self.csrf)
                self.assertEqual(response.status_code, 200)
                self.assertEqual(response.json["enabled"], enabled)
            retire.assert_called_once_with("watched:" + current, "retire")

    def test_retire_without_login_never_initializes_chromium(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict("os.environ", ROW9_DOUBAN_ENABLED="true"), \
                patch("app.douban_sandbox.PROFILES", Path(tmp)), patch.object(douban_connection, "_browser", None), \
                patch.object(douban_browser.Browser, "local") as start:
            self.assertEqual(douban_connection.call("test", "retire")["state"], "disconnected")
            start.assert_not_called()

    def test_retire_is_internal_only(self):
        with self.assertRaises(TicketError):
            douban_connection.manage("someone", dict(action="retire"))
        with tempfile.TemporaryDirectory() as tmp:
            worker = douban_browser.Browser(tmp)
            alice, bob = "a"*64, "b"*64
            for key in (alice, bob):
                path = Path(tmp) / key
                path.mkdir(mode=0o700)
                (path / ".connected").write_text("c"*32)
                (path / ".connected").chmod(0o600)
            worker.handle(dict(owner=alice, action="retire"))
            self.assertFalse((Path(tmp) / alice).exists())
            self.assertTrue((Path(tmp) / bob).is_dir())
