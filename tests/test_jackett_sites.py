"""Fixed-origin site links. All network calls are intercepted."""

import unittest
from unittest.mock import MagicMock, patch

from web.backend import jackett_sites
from web.backend import trawl_proxy as proxy


class SiteLinkTests(unittest.TestCase):
    def setUp(self):
        self.peer = "172.23.0.3"
        self.settings = {
            "enabled": True,
            "bind": "172.23.0.2",
            "indexers": {"1337x": 8714, "uindex": 8715, "torrentdownload": 8716},
        }
        self.config = {
            "host": "http://trawl:8191",
            "token": "dashboard-secret",
            "render_proxy": self.settings,
        }
        saved = patch.object(proxy, "Config")
        saved.start().return_value.get_config.return_value = {"host": f"http://{self.peer}:9117"}
        self.addCleanup(saved.stop)
        session = patch.object(proxy.requests, "Session")
        self.http = session.start().return_value.__enter__.return_value
        self.addCleanup(session.stop)
        self.upstream = self.http.request.return_value.__enter__.return_value
        self.upstream.status_code = 200
        self.upstream.headers = {
            "Content-Type": "text/html; charset=UTF-8",
            "Set-Cookie": "private",
            "X-Row9-Renderer": "trawl-passive-v1",
        }
        self.upstream.iter_content.return_value = [b"<table></table>"]
        apps = proxy._listeners(self.config, 3000)
        self.clients = {
            site: apps[port].test_client() for site, port in self.settings["indexers"].items()
        }
        for client in self.clients.values():
            client.environ_base["REMOTE_ADDR"] = self.peer

    def test_invalid_sites_or_port_conflicts_do_not_bind(self):
        for bad in (
            ["uindex"],
            {"https://uindex.org": 8714},
            {"1337x": True},
            {"uindex": 3000},
            {"torrentdownload": 80},
            {"uindex": 8714, "1337x": 8714},
        ):
            with (
                self.subTest(bad=bad),
                patch.dict(self.settings, indexers=bad),
                patch.object(proxy, "make_server") as bind,
                self.assertLogs(proxy.__name__, "ERROR"),
                proxy.serve(self.config, 3000) as app,
            ):
                self.assertIsNone(app)
                bind.assert_not_called()

    def test_failure_to_bind_closes_previous_ports_before_serving(self):
        server = MagicMock()
        with (
            patch.object(proxy, "make_server", side_effect=[server, OSError()]),
            self.assertLogs(proxy.__name__, "ERROR"),
            proxy.serve(self.config, 3000) as app,
        ):
            self.assertIsNone(app)
            server.__exit__.assert_called_once()
            server.__enter__.return_value.serve_forever.assert_not_called()

    def test_fixed_origins_query_encoding_and_no_credentials(self):
        for site, path, expected in (
            ("1337x", "/sort-search/row%209/time/desc/4/", "/sort-search/row%209/time/desc/4/"),
            ("1337x", "/search/demo/1/", "/search/demo/1/"),
            ("1337x", "/cat/TV/1/", "/cat/TV/1/"),
            ("uindex", "/search.php?search=&c=0", "/search.php?search=&c=0"),
            (
                "uindex",
                "/search.php?c=0&search=%E7%94%B5%26%2B",
                "/search.php?c=0&search=%E7%94%B5%26%2B",
            ),
            ("torrentdownload", "/", "/"),
            ("torrentdownload", "/searchd?q=a%20b", "/searchd?q=a+b"),
            ("torrentdownload", "/search?q=one", "/search?q=one"),
        ):
            with self.subTest(site=site, path=path):
                res = self.clients[site].get(
                    path, headers={"Host": "elsewhere.invalid", "Authorization": "private"}
                )
                self.assertEqual(res.status_code, 200)
                self.assertNotIn("Set-Cookie", res.headers)
                self.assertEqual(res.headers["Cache-Control"], "no-store")
                self.assertFalse(self.http.trust_env)
                call = self.http.request.call_args
                self.assertEqual(call.args, ("POST", "http://trawl:8193/row9/render"))
                self.assertEqual(
                    call.kwargs["json"],
                    {"url": jackett_sites.ORIGINS[site] + expected, "listing": True},
                )
                self.assertFalse(call.kwargs["allow_redirects"])
                self.assertNotIn("private", str(call))
                self.assertNotIn("dashboard-secret", str(call))

    def test_no_unmarked_response_or_fallback_to_public_network(self):
        del self.upstream.headers["X-Row9-Renderer"]
        self.assertEqual(self.clients["torrentdownload"].get("/").status_code, 502)
        self.upstream.iter_content.assert_not_called()
        self.http.request.assert_called_once()
        self.assertEqual(
            self.http.request.call_args.args, ("POST", "http://trawl:8193/row9/render")
        )
        with patch.dict(self.config, host="https://example.org/"), self.assertRaises(ValueError):
            proxy._listeners(self.config, 3000)

    def test_passive_browser_stop_is_latched_without_replaying_anything(self):
        self.upstream.status_code = 428
        self.upstream.headers["X-Row9-Stop"] = "manual_verification_required"
        client = self.clients["uindex"]
        with self.assertLogs(jackett_sites.__name__, "WARNING"):
            for _ in range(2):
                result = client.get("/search.php?search=demo&c=0")
                self.assertEqual(result.status_code, 428)
                self.assertEqual(
                    result.json, {"error": "manual_verification_required", "site": "uindex"}
                )
        self.http.request.assert_called_once()
        self.upstream.iter_content.assert_not_called()

    def test_only_direct_jackett_get_and_exact_templates(self):
        client = self.clients["torrentdownload"]
        self.assertEqual(
            client.get("/", environ_overrides={"REMOTE_ADDR": "172.23.0.4"}).status_code, 403
        )
        self.assertEqual(client.get("/", headers={"X-Real-IP": self.peer}).status_code, 403)
        self.assertEqual(client.post("/").status_code, 405)
        for site, paths in {
            "1337x": [
                "/search/../1/",
                "/search/demo/5/",
                "/cat/TV/2/",
                "/search/a%2Fb/1/",
                "/sort-search/demo/other/desc/1/",
                "/search/%252e%252e/1/",
                "/search/a/1/?x=y",
            ],
            "uindex": ["/search.php?search=x&c=2", "/search.php?search=x&c=0&url=y", "/search?q=x"],
            "torrentdownload": [
                "/search?q=x&q=y",
                "/search?q=%00",
                "/search?q=%xx",
                "/?url=https://example.org",
                "/searchd?q=" + "a" * 4096,
                "/search.php?search=x&c=0",
            ],
        }.items():
            for path in paths + [
                "/scrape",
                "/dashboard",
                "/cdn-cgi/challenge-platform/",
                "/item/1",
            ]:
                with self.subTest(site=site, path=path):
                    self.assertIn(self.clients[site].get(path).status_code, (400, 404))
        self.http.request.assert_not_called()

    def test_only_details_seen_in_the_same_site_result(self):
        for site, listing, detail, markup in (
            ("1337x", "/cat/Movies/1/", "/torrent/123/demo/", '<tr><td class="coll-1">'),
            (
                "uindex",
                "/search.php?search=x&c=0",
                "/details.php?id=123",
                '<table class="sr-table"><tr>',
            ),
            (
                "torrentdownload",
                "/searchd?q=x",
                "/123/row%20demo",
                '<table class="table2"><tr><div class="tt-name">',
            ),
        ):
            with self.subTest(site=site):
                client = self.clients[site]
                self.assertEqual(client.get(detail).status_code, 404)
                self.upstream.iter_content.return_value = [
                    (
                        f'<base href="https://example.org/"><script>bad</script>{markup}'
                        f'<a href="{detail}">title</a><a href="//example.org/">bad</a>'
                        '<a href="/cdn-cgi/challenge">challenge</a><a href="/../admin">bad</a>'
                    ).encode()
                ]
                result = client.get(listing)
                self.assertEqual(result.status_code, 200)
                self.assertNotIn(b"example.org", result.data)
                self.assertNotIn(b"<script", result.data)
                self.assertEqual(client.get(detail).status_code, 200)
                self.assertEqual(
                    self.http.request.call_args.kwargs["json"],
                    {"url": jackett_sites.ORIGINS[site] + detail, "listing": False},
                )
                self.assertEqual(client.get("/cdn-cgi/challenge").status_code, 404)
                for other, peer in self.clients.items():
                    if other != site:
                        self.assertEqual(peer.get(detail).status_code, 404)

    def test_challenge_stops_before_reading_body_and_latches_only_that_site(self):
        self.upstream.status_code = 403
        self.upstream.headers["cf-mitigated"] = "challenge"
        client = self.clients["1337x"]
        with self.assertLogs(jackett_sites.__name__, "WARNING") as log:
            res = client.get("/search/private/1/")
        self.assertNotIn("private", str(log.output))
        self.assertEqual(res.status_code, 428)
        self.assertEqual(res.json["error"], "manual_verification_required")
        self.upstream.iter_content.assert_not_called()
        self.upstream.status_code = 200
        del self.upstream.headers["cf-mitigated"]
        self.assertEqual(client.get("/search/private/2/").status_code, 428)
        self.http.request.assert_called_once()
        self.assertEqual(self.clients["torrentdownload"].get("/").status_code, 200)

    def test_html_challenge_denial_and_rate_limit_do_not_retry(self):
        for status, body, reason in (
            (200, b"<title>Just a moment...</title>", "manual_verification_required"),
            (503, b"<title>Just a moment...</title>", "manual_verification_required"),
            (200, b"<div class='cf-turnstile'>private</div>", "manual_verification_required"),
            (403, b"private", "access_denied"),
            (429, b"private", "rate_limited"),
        ):
            with self.subTest(status=status), self.assertLogs(jackett_sites.__name__, "WARNING"):
                client = proxy.create_app(self.config, site="torrentdownload").test_client()
                client.environ_base["REMOTE_ADDR"] = self.peer
                self.upstream.status_code = status
                self.upstream.iter_content.return_value = [body]
                self.http.request.reset_mock()
                for _ in range(2):
                    res = client.get("/")
                    self.assertEqual(res.status_code, 428)
                    self.assertEqual(res.json["error"], reason)
                    self.assertNotIn(b"private", res.data)
                self.http.request.assert_called_once()

    def test_temporary_outage_does_not_pause_a_site(self):
        client = self.clients["torrentdownload"]
        self.upstream.status_code = 503
        self.assertEqual(client.get("/").status_code, 502)
        self.upstream.status_code = 200
        self.assertEqual(client.get("/").status_code, 200)

    def test_redirects_and_non_html_are_not_forwarded(self):
        self.upstream.status_code = 302
        self.upstream.headers["Location"] = "https://example.org"
        client = self.clients["torrentdownload"]
        res = client.get("/")
        self.assertEqual(res.status_code, 502)
        self.assertNotIn("Location", res.headers)
        self.http.request.assert_called_once()
        self.upstream.status_code = 200
        self.upstream.headers["Content-Type"] = "application/octet-stream"
        self.assertEqual(client.get("/").status_code, 502)
        self.upstream.iter_content.assert_not_called()
