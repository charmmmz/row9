# -*- coding: utf-8 -*-

from tempfile import TemporaryDirectory
from unittest import TestCase
from unittest.mock import Mock, patch
from urllib.parse import quote

from app.media.tmdb_cache import TMDBCache
from web.main import App


class DoubanImageProxyTest(TestCase):
    def setUp(self):
        App.config["TESTING"] = True
        self.client = App.test_client()

    def test_douban_image_proxy_adds_douban_referer(self):
        image_url = "https://img3.doubanio.com/view/photo/m_ratio_poster/public/p2932533733.webp"
        upstream = Mock(status_code=200,
                        content=b"image-bytes",
                        headers={"content-type": "image/webp"})

        with patch("web.main.RequestUtils") as request_utils:
            request_utils.return_value.get_res.return_value = upstream

            response = self.client.get("/douban/image?url=%s" % quote(image_url, safe=""))

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data, b"image-bytes")
        self.assertEqual(response.headers.get("content-type"), "image/webp")
        request_utils.assert_called_once()
        self.assertEqual(request_utils.call_args.kwargs["headers"]["Referer"],
                         "https://movie.douban.com/")
        request_utils.return_value.get_res.assert_called_once_with(
            url=image_url, verify=True, allow_redirects=False)

    def test_legacy_douban_poster_uses_https(self):
        url = "http://img3.doubanio.com/view/photo/m_ratio_poster/public/test.webp"
        with patch("web.main.RequestUtils") as request_utils:
            request_utils.return_value.get_res.return_value = None
            response = self.client.get("/douban/image", query_string={"url": url})
        self.assertEqual(response.status_code, 404)
        request_utils.return_value.get_res.assert_called_once_with(
            url=url.replace("http:", "https:"), verify=True, allow_redirects=False)

    def test_douban_image_proxy_rejects_non_douban_hosts(self):
        image_url = "https://example.com/poster.webp"

        with patch("web.main.RequestUtils") as request_utils:
            response = self.client.get("/douban/image?url=%s" % quote(image_url, safe=""))

        self.assertEqual(response.status_code, 400)
        request_utils.assert_not_called()

    def test_tmdb_image_proxy_uses_configured_proxy(self):
        image_url = "https://image.tmdb.org/t/p/w500/bfXjFTytfFTdo9WeO7lYqzkHG7g.jpg"
        upstream = Mock(status_code=200,
                        content=b"tmdb-image-bytes",
                        headers={"content-type": "image/jpeg"})

        with TemporaryDirectory() as directory, \
                patch("web.main.tmdb_cache", return_value=TMDBCache(directory + "/images.db")), \
                patch("app.utils.RequestUtils") as request_utils, \
                patch("app.media.tmdb_cache.Config") as config:
            config.return_value.get_ua.return_value = "NASTOOL-UA"
            config.return_value.get_proxies.return_value = {"https": "http://proxy.local:7890"}
            request_utils.return_value.get_res.return_value = upstream

            response = self.client.get("/tmdb/image?url=%s" % quote(image_url, safe=""))

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data, b"tmdb-image-bytes")
        self.assertEqual(response.headers.get("content-type"), "image/jpeg")
        self.assertEqual(request_utils.call_args.kwargs["headers"]["Referer"],
                         "https://www.themoviedb.org/")
        self.assertEqual(request_utils.call_args.kwargs["proxies"], {"https": "http://proxy.local:7890"})
        request_utils.return_value.get_res.assert_called_once_with(url=image_url, allow_redirects=False)

    def test_tmdb_image_proxy_rejects_non_tmdb_hosts(self):
        image_url = "https://example.com/t/p/w500/poster.jpg"

        with patch("app.utils.RequestUtils") as request_utils:
            response = self.client.get("/tmdb/image?url=%s" % quote(image_url, safe=""))

        self.assertEqual(response.status_code, 400)
        request_utils.assert_not_called()
