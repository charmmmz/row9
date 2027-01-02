from unittest import TestCase
from unittest.mock import patch
from urllib.parse import urlsplit

import requests

from app.media.douban import DouBan
from app.media.doubanapi import DoubanApi, DoubanWeb
from app.utils import RequestUtils


class DoubanHTTPTests(TestCase):
    def setUp(self):
        self.sent = []
        self.status = 200
        self.body = b'<html><span property="v:itemreviewed">The Thing</span></html>'

        def respond(session, request, **kwargs):
            self.sent.append((request, kwargs))
            response = requests.Response()
            response.status_code = self.status
            response.request = request
            response.url = request.url
            response._content = self.body
            if self.status == 302:
                response.headers["Location"] = "https://example.org/login"
            return response

        transport = patch.object(requests.Session, "send", respond)
        transport.start()
        self.addCleanup(transport.stop)

    def test_text_get_preserves_cookie_values_with_or_without_session(self):
        with requests.Session() as session:
            for client in (None, session):
                result = RequestUtils(cookies="demo=abc==; flag=1", session=client).get(
                    "https://movie.douban.com/", params={"page": 2})
                self.assertEqual(result, self.body.decode())
                request, options = self.sent[-1]
                self.assertEqual(request.headers.get("Cookie"), "demo=abc==; flag=1")
                self.assertEqual(urlsplit(request.url).query, "page=2")
                self.assertTrue(options["verify"])
                self.assertFalse(options["allow_redirects"])

    def test_account_pages_use_only_current_settings(self):
        client = DouBan()
        settings = {"cookie": "viewer=one=="}
        with patch("app.media.douban.Config") as config:
            config.return_value.get_config.return_value = settings
            for kind in ("wish", "collect", "do"):
                client.get_douban_wish(kind, "sample", 0)
            client.get_user_info("sample")
            settings["cookie"] = "viewer=two"
            client.get_user_info("sample")
            settings.clear()
            client.get_user_info("sample")
        self.assertEqual([r.headers.get("Cookie") for r, _ in self.sent],
                         ["viewer=one=="] * 4 + ["viewer=two", None])
        for request, options in self.sent:
            self.assertEqual(request.method, "GET")
            self.assertEqual(urlsplit(request.url).netloc, "movie.douban.com")
            self.assertTrue(options["verify"])
            self.assertFalse(options["allow_redirects"])

    def test_detail_does_not_forward_login_to_another_origin(self):
        web = DoubanWeb()
        self.status = 302
        self.assertIsNone(web.detail("demo=original", "1296794"))
        self.assertEqual(len(self.sent), 1)
        request, options = self.sent[0]
        self.assertEqual(request.url, "https://movie.douban.com/subject/1296794/")
        self.assertEqual(request.headers.get("Cookie"), "demo=original")
        self.assertFalse(options["allow_redirects"])
        self.status = 200
        self.assertEqual(web.detail("demo=original", "1296794")["title"], "The Thing")
        web.search("demo=original", "The Thing")
        self.assertNotIn("Cookie", self.sent[-1][0].headers)

    def test_public_douban_requests_verify_tls_without_login(self):
        self.body = b'{"subjects":[]}'
        DoubanWeb().movie_hot(0)
        DoubanApi().rating_detail("1234567", "movie")
        self.assertEqual(len(self.sent), 2)
        for request, options in self.sent:
            self.assertEqual(urlsplit(request.url).scheme, "https")
            self.assertNotIn("Cookie", request.headers)
            self.assertTrue(options["verify"])
            self.assertFalse(options["allow_redirects"])

    def test_tls_failure_never_retries_insecurely(self):
        with patch.object(requests.Session, "send", side_effect=requests.exceptions.SSLError) as send:
            self.assertIsNone(DoubanWeb().detail("demo=test", "5000001"))
        self.assertEqual(send.call_count, 1)
        self.assertTrue(send.call_args.kwargs["verify"])
