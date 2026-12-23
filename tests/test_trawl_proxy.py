"""Exercise the in-process renderer with no external connections."""

import json
import socket
import unittest
from unittest.mock import patch

import requests

from web.backend import trawl_proxy as proxy


class RenderProxyTests(unittest.TestCase):
    def setUp(self):
        self.config = {
            "host": "http://trawl:8191",
            "token": "dashboard-only",
            "render_proxy": {
                "enabled": True,
                "origin": "http://127.0.0.1:8712",
                "ready_selector": "#results li",
                "bind": "172.23.0.2",
            },
        }
        self.client = proxy.create_app(self.config).test_client()
        self.peer = "172.23.0.3"
        self.client.environ_base["REMOTE_ADDR"] = self.peer
        settings = patch.object(proxy, "Config")
        self.saved = settings.start().return_value.get_config
        self.addCleanup(settings.stop)
        self.saved.return_value = {"host": f"http://{self.peer}:9117"}
        self.doc = {
            "statusCode": 200,
            "tier": 3,
            "html": "<ul id='results'><li>sample</li></ul>",
            "url": "http://127.0.0.1:8712/search?q=sample",
        }
        session = patch.object(proxy.requests, "Session")
        self.http = session.start().return_value.__enter__.return_value
        self.addCleanup(session.stop)
        self.response = self.http.request.return_value.__enter__.return_value
        self.response.status_code = 200
        self.response.iter_content.side_effect = lambda _: [json.dumps(self.doc).encode()]

    def test_off_by_default_and_bad_configuration_does_not_bind(self):
        with patch.object(proxy, "make_server") as create:
            for cfg in (
                None,
                {},
                {"host": "http://trawl:8191"},
                {"render_proxy": {"enabled": False}},
            ):
                with proxy.serve(cfg, 3000) as app:
                    self.assertIsNone(app)
            for key, value in (
                ("origin", "https://example.org"),
                ("origin", "http://169.254.169.254"),
                ("origin", "http://127.0.0.1@elsewhere"),
                ("origin", "http://127.0.0.1/other"),
                ("client", "0.0.0.0"),
                ("client", "127.0.0.1"),
                ("bind", "0.0.0.0"),
                ("bind", "127.0.0.1"),
                ("ready_selector", "["),
                ("ready_selector", ":unsupported"),
                ("port", 3000),
            ):
                with (
                    self.subTest(key=key, value=value),
                    self.assertLogs(proxy.__name__, "ERROR"),
                    patch.dict(self.config["render_proxy"], {key: value}),
                    proxy.serve(self.config, 3000) as app,
                ):
                    self.assertIsNone(app)
            create.assert_not_called()

    def test_only_the_current_jackett_container_is_allowed(self):
        self.saved.return_value = {"host": "http://jackett:9117/"}
        path = "/item/1"
        old = (socket.AF_INET, socket.SOCK_STREAM, 6, "", (self.peer, 0))
        new = (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("172.23.0.4", 0))
        with patch.object(proxy.socket, "getaddrinfo") as lookup:
            lookup.return_value = [old]
            self.assertEqual(self.client.get(path).status_code, 200)
            lookup.assert_called_with("jackett", None, socket.AF_INET, socket.SOCK_STREAM)
            for addresses in ([new], [old, new], []):
                lookup.return_value = addresses
                self.assertEqual(self.client.get(path).status_code, 403)
            lookup.return_value = [new]
            self.client.environ_base["REMOTE_ADDR"] = "172.23.0.4"
            self.assertEqual(self.client.get(path).status_code, 200)
            lookup.side_effect = socket.gaierror()
            self.assertEqual(self.client.get(path).status_code, 403)
        self.assertEqual(self.http.request.call_count, 2)

    def test_pin_cannot_authorize_a_different_host_or_forwarder(self):
        self.config["render_proxy"]["client"] = self.peer
        client = proxy.create_app(self.config).test_client()
        client.environ_base["REMOTE_ADDR"] = self.peer
        for key in ("Forwarded", "X-Real-IP", "X-Forwarded-For"):
            self.assertEqual(client.get("/item/1", headers={key: self.peer}).status_code, 403)
        for host in ("", "http://127.0.0.1:9117", "http://172.23.0.4:9117", "https://example.org"):
            self.saved.return_value = {"host": host}
            self.assertEqual(client.get("/item/1").status_code, 403)
        client.environ_base["REMOTE_ADDR"] = "172.23.0.4"
        self.saved.return_value = {"host": "172.23.0.4:9117"}
        self.assertEqual(client.get("/item/1").status_code, 403)
        self.http.request.assert_not_called()

    def test_rejects_other_peers_methods_and_targets(self):
        denied = self.client.get(
            "/search?q=sample",
            environ_overrides={"REMOTE_ADDR": "10.0.0.7"},
            headers={"X-Forwarded-For": "127.0.0.1"},
        )
        self.assertEqual(denied.status_code, 403)
        self.assertEqual(self.client.post("/search?q=sample").status_code, 405)
        for path in [
            "/dashboard",
            "/scrape",
            "/item/other",
            "/item/1?foo=bar",
            "/search?q=one&q=two",
            "/search?url=http://localhost/",
            "/search?q=one&key=x",
        ]:
            with self.subTest(path=path):
                self.assertIn(self.client.get(path).status_code, (400, 404))
        self.http.request.assert_not_called()

    def test_returns_only_html_without_client_or_dashboard_credentials(self):
        result = self.client.get("/search?q=sample", headers={"Authorization": "Bearer private"})
        self.assertEqual(result.get_data(as_text=True), self.doc["html"])
        self.assertEqual(result.mimetype, "text/html")
        self.assertIn("sandbox", result.headers["Content-Security-Policy"])
        self.assertEqual(result.headers["Cache-Control"], "no-store")
        self.assertFalse(self.http.trust_env)
        call = self.http.request.call_args
        self.assertEqual(call.args, ("POST", "http://trawl:8191/scrape"))
        self.assertFalse(call.kwargs["allow_redirects"])
        self.assertEqual(call.kwargs["json"]["url"], self.doc["url"])
        self.assertNotIn("dashboard-only", str(call))
        self.assertNotIn("private", str(call))

    def test_incomplete_or_redirected_responses_are_errors_and_slot_releases(self):
        for changes in [
            {"tier": 1},
            {"html": "<ul id='results'></ul>"},
            {"statusCode": 403},
            {"url": "http://127.0.0.1:8712/other"},
        ]:
            with self.subTest(changes=changes), patch.dict(self.doc, changes):
                self.assertEqual(self.client.get("/search?q=sample").status_code, 502)
        self.assertEqual(self.client.get("/search?q=sample").status_code, 200)

    def test_timeout_errors_redirects_and_size_limit(self):
        self.http.request.side_effect = requests.Timeout()
        self.assertEqual(self.client.get("/search?q=sample").status_code, 504)
        self.http.request.side_effect = None
        self.response.status_code = 302
        self.assertEqual(self.client.get("/item/2").status_code, 502)
        self.response.status_code = 200
        self.response.iter_content.side_effect = lambda _: [b"bad json"]
        self.assertEqual(self.client.get("/search?q=sample").status_code, 502)
        with patch.object(proxy, "_MAX_BYTES", 4):
            self.assertEqual(self.client.get("/item/2").status_code, 502)
        self.assertEqual(self.http.request.call_args.args, ("GET", "http://127.0.0.1:8712/item/2"))
