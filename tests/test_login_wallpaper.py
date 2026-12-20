# -*- coding: utf-8 -*-

import base64
from pathlib import Path
from unittest import TestCase
from unittest.mock import Mock, call, patch

from jinja2 import Environment, FileSystemLoader, select_autoescape

from web.backend import wallpaper


class LoginWallpaperTest(TestCase):

    def tearDown(self):
        wallpaper._get_login_wallpaper.cache_clear()

    @patch("web.backend.wallpaper.RequestUtils")
    @patch.object(wallpaper.Media, "get_movie_discover")
    @patch("web.backend.wallpaper.Config")
    def test_tmdb_failure_falls_back_to_bing(
            self, config_mock, movies_mock, request_utils_mock):
        config_mock.return_value.get_config.return_value = {
            "wallpaper": "themoviedb",
            "rmt_tmdbkey": "tmdb-key",
        }
        movies_mock.return_value = [{"title": "TMDB Movie", "backdrop_path": "/tmdb.jpg"}]
        failed_response = Mock(status_code=503, content=b"")
        bing_response = Mock(status_code=200, json=Mock(return_value={"images": [{"url": "/bing.jpg"}]}))
        successful_response = Mock(status_code=200, content=b"bing-image")
        request_utils_mock.return_value.get_res.side_effect = (
            failed_response, bing_response, successful_response,
        )

        result = wallpaper.get_login_wallpaper(today="20260727")

        self.assertEqual(
            base64.b64encode(b"bing-image").decode(),
            result.image,
        )
        self.assertIsNone(result.movie)

    @patch("web.backend.wallpaper.RequestUtils")
    @patch.object(wallpaper.Media, "get_movie_discover")
    @patch("web.backend.wallpaper.Config")
    def test_refresh_keeps_the_backdrop_and_movie_in_sync(self, config_mock, movies_mock, request_utils_mock):
        config_mock.return_value.get_config.return_value = {"rmt_tmdbkey": "tmdb-key"}
        movies_mock.side_effect = [
            [{"title": "Movie without a backdrop"}, {
                "id": 101,
                "title": "First Movie",
                "backdrop_path": "/first.jpg",
                "release_date": "2024-11-02",
                "vote_average": 7.83,
                "overview": "First synopsis.",
            }],
            [{"id": 102, "title": "Second Movie", "backdrop_path": "/second.jpg"}],
        ]
        image_request = request_utils_mock.return_value.get_res
        image_request.side_effect = [Mock(status_code=200, content=b"first"), Mock(status_code=200, content=b"second")]

        first = wallpaper.get_login_wallpaper()
        self.assertIs(first, wallpaper.get_login_wallpaper())
        self.assertEqual(b"first", base64.b64decode(first.image))
        self.assertEqual(
            ("First Movie", "2024", 7.8, "First synopsis."),
            tuple(first.movie[key] for key in ("title", "year", "vote", "overview")),
        )

        second = wallpaper.refresh_login_wallpaper()
        self.assertEqual(b"second", base64.b64decode(second.image))
        self.assertEqual("Second Movie", second.movie["title"])
        self.assertEqual([call(first.movie["backdrop"]), call(second.movie["backdrop"])], image_request.call_args_list)

    def test_row9_login_without_wallpaper_keeps_form_and_ticket(self):
        template = Environment(
            loader=FileSystemLoader(Path(__file__).resolve().parents[1] / "web/templates"),
            autoescape=select_autoescape(),
        ).get_template("login.html")
        html = template.render(LoginWallpaper=None, GoPage="/library", err_msg="登录失败")
        self.assertIn("<title>登录 · Row 9</title>", html)
        self.assertIn('class="row9-horizon"', html)
        self.assertIn('id="ticket-title">放映员 99', html)
        self.assertNotIn('id="login-wallpaper"', html)
        self.assertIn('action="/login" method="post"', html)
        self.assertIn('name="next" value="/library"', html)
        self.assertIn('name="remember" checked', html)
        self.assertEqual(2, html.count('aria-describedby="login_retmsg"'))

    def test_login_uses_standalone_assets_and_escapes_redirect_and_errors(self):
        template = Environment(
            loader=FileSystemLoader(Path(__file__).resolve().parents[1] / "web/templates"),
            autoescape=select_autoescape(),
        ).get_template("login.html")
        html = template.render(LoginWallpaper=wallpaper.LoginWallpaper("aW1hZ2U="),
                               GoPage='/library" autofocus="', err_msg="<script>unsafe</script>")
        self.assertLess(html.index("/static/js/login-theme.js"), html.index("/static/css/login.css"))
        self.assertIn('src="/static/js/login.js"', html)
        self.assertIn('id="login-theme"', html)
        self.assertIn('id="login-reveal"', html)
        self.assertIn('id="login-wallpaper"', html)
        self.assertIn('autocomplete="username"', html)
        self.assertIn('autocomplete="current-password"', html)
        self.assertIn('name="next" value="/library&#34; autofocus=&#34;"', html)
        self.assertIn("&lt;script&gt;unsafe&lt;/script&gt;", html)
        self.assertNotIn("/static/ui/", html)
        self.assertNotIn("/static/vendor/", html)

    def test_caption_uses_the_original_title_and_hides_missing_fields(self):
        template = Environment(
            loader=FileSystemLoader(Path(__file__).resolve().parents[1] / "web/templates"),
            autoescape=select_autoescape(),
        ).get_template("login.html")
        image = wallpaper.LoginWallpaper("aW1hZ2U=")
        bing = template.render(LoginWallpaper=image)
        self.assertIn('id="login-wallpaper"', bing)
        self.assertNotIn("nastool-login-film", bing)

        movie = {"title": "", "original_title": "<Original Title>", "year": "2001", "vote": 0, "overview": ""}
        html = template.render(LoginWallpaper=wallpaper.LoginWallpaper(image.image, movie), err_msg="登录失败")
        self.assertIn("&lt;Original Title&gt;", html)
        self.assertIn("2001", html)
        self.assertIn("登录失败", html)
        self.assertNotIn("nastool-login-film-rating", html)
        self.assertNotIn("nastool-login-film-overview", html)

        movie["overview"] = "A synopsis with < & > characters."
        html = template.render(LoginWallpaper=wallpaper.LoginWallpaper(image.image, movie))
        self.assertIn('class="nastool-login-film-overview"', html)
        self.assertIn("A synopsis with &lt; &amp; &gt; characters.", html)

    @patch("web.backend.wallpaper.get_login_wallpaper")
    def test_periodic_refresh_clears_wallpaper_cache(self, get_wallpaper_mock):
        get_wallpaper_mock.return_value = "refreshed"

        with patch.object(
                wallpaper._get_login_wallpaper,
                "cache_clear") as cache_clear_mock:
            result = wallpaper.refresh_login_wallpaper()

        self.assertEqual("refreshed", result)
        cache_clear_mock.assert_called_once_with()
