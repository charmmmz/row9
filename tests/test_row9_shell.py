"""The remaining HTML shell must work without the retired dashboard bundle."""

import json
import re
from pathlib import Path
from unittest import TestCase

from flask import Flask, render_template, session


ROOT = Path(__file__).resolve().parents[1]
TEMPLATES = ROOT / "web/templates"
STATIC = ROOT / "web/static"


class Row9ShellTest(TestCase):
    def setUp(self):
        app = Flask(__name__, template_folder=str(TEMPLATES), static_folder=str(STATIC))
        app.secret_key = "test"
        context = app.test_request_context("/")
        context.push()
        self.addCleanup(context.pop)
        session["_ui_csrf"] = "csrf-test"

    def test_entry_renders_all_manifest_styles_scripts_and_personal_controls(self):
        bootstrap = {"scope": "user-a", "username": "</script><script>alert(1)</script>"}
        entry = {"file": "main.hash.js", "css": ["base.hash.css", "page.hash.css"]}
        html = render_template("ui.html", entry=entry, AccountVersion="account-version", bootstrap=bootstrap)
        for path in [*entry["css"], entry["file"]]:
            self.assertIn("/static/ui/" + path, html)
        self.assertIn('data-session="', html)
        self.assertNotIn(bootstrap["username"], html)
        self.assertIn('src="/static/js/account-session.js" data-version="account-version"', html)
        self.assertIn('src="/static/js/resource-titles.js" data-csrf="csrf-test"', html)
        self.assertIn('href="/static/css/resource-titles.css"', html)
        self.assertNotIn('action="/logout"', html)
        self.assertNotIn('href="/"', html)

    def test_blocked_entry_does_not_need_javascript_or_expose_the_bootstrap(self):
        html = render_template("ui.html", error="暂时无法访问 <test>", bootstrap={"scope": "private-scope"})
        self.assertIn("暂时无法访问 &lt;test&gt;", html)
        self.assertIn('href="/"', html)
        self.assertIn('<form action="/logout" method="post">', html)
        self.assertIn('type="hidden" name="csrf" value="csrf-test"', html)
        self.assertNotIn("private-scope", html)
        self.assertNotIn("<script", html)
        self.assertNotIn("/static/ui/", html)

    def test_error_pages_work_without_an_authenticated_session_or_build(self):
        session.clear()
        for status in (404, 500):
            with self.subTest(status=status):
                html = render_template(f"{status}.html", error="private failure details")
                self.assertIn(f"<title>{status} · Row 9</title>", html)
                self.assertIn('href="/"', html)
                self.assertNotIn("private failure details", html)
                self.assertNotIn("<script", html)
                self.assertNotIn("/logout", html)

    def test_entry_pages_and_their_fonts_images_and_app_icons_are_self_contained(self):
        # Build files are tested separately. No other URL should depend on a build or CDN.
        for name in ("404.html", "500.html", "login.html", "ui.html"):
            html = render_template(name, bootstrap={}, error="不可用")
            self.assertIn('href="/static/site.webmanifest"', html)
            for url in re.findall(r'\b(?:src|href)="([^"]+)"', html):
                if url == "/":
                    continue
                self.assertTrue(url.startswith("/static/"), url)
                file = STATIC / url.removeprefix("/static/")
                self.assertTrue(file.is_file(), file)
                if file.suffix == ".css":
                    for asset in re.findall(r'url\(["\']?([^"\'()]+)', file.read_text(encoding="utf-8")):
                        self.assertTrue((file.parent / asset).is_file(), asset)
        manifest = json.loads((STATIC / "site.webmanifest").read_text(encoding="utf-8"))
        for item in manifest["icons"]:
            self.assertTrue((STATIC / item["src"]).is_file(), item["src"])

    def test_integration_and_media_fallback_images_still_exist(self):
        for source in ("app/conf/moduleconf.py", "app/media/meta/_base.py"):
            data = (ROOT / source).read_text(encoding="utf-8")
            for name in set(re.findall(r"static/img/([\w.-]+)", data)):
                self.assertTrue((STATIC / "img" / name).is_file(), name)

    def test_retired_dashboard_and_runtime_are_absent(self):
        for path in (TEMPLATES / "navigation.html", TEMPLATES / "index.html",
                     STATIC / "components", STATIC / "vendor/tabler", STATIC / "vendor/jquery",
                     STATIC / "js/ui.js", STATIC / "css/ui-modern.css"):
            self.assertFalse(path.exists(), path)
        for page in TEMPLATES.rglob("*.html"):
            self.assertNotRegex(page.read_text(encoding="utf-8"), r"(?i)jquery|tabler|/static/components/")
