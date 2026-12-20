"""History mode loads only registered pages. A link never authorizes an operation."""

from pathlib import Path
from unittest import TestCase
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

from web.backend.user import User
from web.main import App


class WebBookmarks(TestCase):
    def setUp(self):
        self.user = User({"id": 71, "account_key": "reader-71", "name": "reader", "pris": "探索"})
        users = patch("web.main.User")
        self.addCleanup(users.stop)
        loader = users.start().return_value
        loader.get.return_value = loader.get_user.return_value = self.user
        self.client = App.test_client()

    def login(self):
        with self.client.session_transaction() as sess:
            sess["_user_id"] = self.user.id
            sess["account_key"] = self.user.account_key

    def test_history_routes_survive_direct_navigation_and_refresh(self):
        self.assertEqual(self.client.get("/").location, "/login")
        guest = App.test_client()
        self.login()
        with (patch("web.ui.ui_assets", return_value={"file": "main.js", "css": ["main.css"]}),
              patch("web.ui.ViewingProfiles.revision", return_value="same-account")):
            self.assertEqual(self.client.get("/").status_code, 200)
            for path in ("/discover", "/following", "/library", "/library/subtitles", "/activity", "/activity/issues",
                         "/downloads", "/settings", "/search", "/resources", "/resources/abc-123",
                         "/subscriptions", "/operations", "/manage", "/files", "/upgrade"):
                with self.subTest(path=path):
                    first = guest.get(path)
                    self.assertEqual(first.status_code, 302)
                    self.assertEqual(urlsplit(first.location).path, "/login")
                    self.assertEqual(parse_qs(urlsplit(first.location).query), {"next": [path]})
                    page = self.client.get(path)
                    self.assertEqual(page.status_code, 200)
                    self.assertIn("data-session", page.text)
                    self.assertIn("no-store", page.cache_control)
                    self.assertEqual(self.client.post(path).status_code, 405)

    def test_history_does_not_shadow_apis_files_or_retired_routes(self):
        self.login()
        for path in ("/ui", "/ui/", "/downloaded", "/profile", "/history", "/unidentification", "/users",
                     "/resources/a/b", "/resources/a!", "/unknown-dashboard", "/static/missing.js", "/api/web/missing"):
            with self.subTest(path=path):
                self.assertEqual(self.client.get(path).status_code, 404)
        for path in ("users", "mediaserver", "basic", "trakt"):
            self.assertEqual(self.client.get("/api/web/manage/" + path).status_code, 403)
        self.assertEqual(self.client.get("/api/web/downloads/manager").status_code, 403)
        with patch("web.main.WebAction") as action:
            self.assertEqual(self.client.post("/downloading", data={"cmd": "remove"}).status_code, 404)
            action.assert_not_called()

    def test_login_keeps_only_local_navigation_state(self):
        deep = "/resources/abc-123?view=download&pick=32"
        first = self.client.get(deep + "&preview=discard&token=private")
        target = parse_qs(urlsplit(first.location).query)["next"][0]
        self.assertEqual(target, deep)
        with patch("web.main.get_login_wallpaper", return_value=None):
            login = self.client.get(first.location)
        self.assertIn('name="next" value="/resources/abc-123?view=download&amp;pick=32"', login.text)
        with patch.object(self.user, "verify_password", return_value=True):
            result = self.client.post("/login", data={"username": "reader", "password": "test", "next": target})
        self.assertEqual(result.location, deep)
        search = App.test_client().get("/search", query_string={"q": "猫 & 99 + #"})
        self.assertEqual(parse_qs(urlsplit(search.location).query)["next"][0],
                         "/search?q=%E7%8C%AB+%26+99+%2B+%23")
        for target in ("", "index", "ui/", "/ui/", "//evil.invalid", r"/\evil.invalid", "https://evil.invalid",
                       "/do?cmd=logout", "/login", "/resources/../../do", "/api/web/account-version"):
            with self.subTest(target=target):
                self.assertEqual(self.client.get("/login", query_string={"next": target}).location, "/")

    def test_server_rendered_access_error_has_protected_sign_out(self):
        self.user.pris = ""
        self.login()
        page = self.client.get("/")
        self.assertEqual(page.status_code, 403)
        self.assertNotIn("data-session", page.text)
        with self.client.session_transaction() as sess:
            csrf = sess["_ui_csrf"]
        self.assertIn(f'name="csrf" value="{csrf}"', page.text)
        self.assertEqual(self.client.get("/logout").status_code, 405)
        self.assertEqual(self.client.post("/logout", data={"csrf": "stale"}).status_code, 403)
        response = self.client.post("/logout", data={"csrf": csrf})
        self.assertEqual(response.status_code, 303)
        self.assertEqual(response.location, "/login")
        self.assertEqual(self.client.get("/api/web/account-version").status_code, 401)

    def test_vue_sources_do_not_offer_the_retired_shell(self):
        root = Path(__file__).resolve().parents[1] / "frontend/src"
        for path in root.rglob("*"):
            if path.suffix in (".ts", ".vue"):
                self.assertNotRegex(path.read_text(), r"返回原版|原版入口|体验新版|/\?next=|\bclassic\(", path)
