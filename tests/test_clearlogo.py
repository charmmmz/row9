from io import BytesIO
from unittest import TestCase
from unittest.mock import Mock, patch

from PIL import Image

from app.media.tmdbv3api.as_obj import AsObj
from tests import test_web_ui as webcase
from web.backend.clearlogo import prepare_logo


def artwork(size=(500, 140), color=(255, 125, 70, 255)):
    canvas = Image.new("RGBA", size)
    canvas.paste(color, (10, 10, size[0] - 10, size[1] - 10))
    canvas.paste((0, 0, 0, 0), (14, 14, 19, 19))
    buf = BytesIO()
    canvas.save(buf, "PNG")
    return buf.getvalue()


class ClearLogoTest(TestCase):
    def setUp(self):
        self.web = webcase.WebUiTest()
        self.web.setUp()
        self.addCleanup(self.web.doCleanups)
        self.get = self.web.client.get

    def test_only_readable_transparent_marks_are_returned_with_original_colors(self):
        for bad in (b"not an image", artwork((50, 40)), artwork((200, 400)), artwork((1200, 50))):
            self.assertIsNone(prepare_logo(bad))
        self.assertIsNone(prepare_logo(artwork(color=(10, 10, 10, 255))))
        for alpha in (0, 255):
            buf = BytesIO()
            Image.new("RGBA", (400, 160), (255, 255, 255, alpha)).save(buf, "PNG")
            self.assertIsNone(prepare_logo(buf.getvalue()))
        with Image.open(BytesIO(prepare_logo(artwork()))) as image:
            self.assertEqual(image.size, (480, 120))
            self.assertEqual(image.getpixel((0, 0)), (255, 125, 70, 255))
            self.assertEqual(image.getpixel((5, 5))[3], 0)

    @patch("web.backend.clearlogo.tmdb_cache")
    @patch("web.backend.clearlogo.Media")
    @patch("web.backend.film_detail.Media")
    def test_logo_lookup_is_lazy_and_uses_the_original_then_server_language(self, catalog, media, cache):
        self.web.login()
        catalog.return_value.tmdb.language = "zh-CN"
        catalog.return_value.get_tmdb_info.return_value = AsObj(id=42, original_language="ja", title="Movie")
        path = self.get("/api/web/films/MOV/42/info").json["logo"]
        self.assertIn("lang=zh", path)
        media.assert_not_called()
        source = media.return_value.movie
        source.language = "zh-CN"
        source.images.return_value = AsObj(id=42, logos=[
            {"iso_639_1": "en", "file_path": "/English.png"},
            {"iso_639_1": "ja", "file_path": "https://invalid.test/wrong.png"},
            {"iso_639_1": "zh", "file_path": "/Chinese.png"},
            {"iso_639_1": "ja", "file_path": "/Japanese.png"},
        ])
        cache.return_value.image.side_effect = [("image/png", b"broken"), ("image/png", artwork())]
        response = self.get(path)
        self.assertEqual(response.mimetype, "image/png")
        self.assertEqual(response.status_code, 200)
        source.images.assert_called_once_with("42", include_image_language="ja,zh,en,null")
        self.assertEqual([c.args[0] for c in cache.return_value.image.call_args_list],
                         ["https://image.tmdb.org/t/p/w500/Japanese.png", "https://image.tmdb.org/t/p/w500/Chinese.png"])
        media.return_value.tv.images.assert_not_called()

    @patch("web.backend.clearlogo.tmdb_cache")
    @patch("web.backend.clearlogo.Media")
    def test_series_rejects_other_titles_and_survives_missing_art(self, media, cache):
        url = "/tmdb/logo?kind=TV&id=12&original=en&lang=en"
        self.assertEqual(self.get(url).json["code"], 403)
        media.assert_not_called()
        with patch("web.security.token_user", return_value=self.web.user):
            headers = {"Authorization": "personal"}
            self.web.user.pris = "探索"
            self.assertEqual(self.get(url.replace("12", "DB:12"), headers=headers).status_code, 400)
            source = media.return_value.tv
            source.language = "en-US"
            source.images.side_effect = [AsObj(id=13, logos=[{"file_path": "/other.png"}]),
                                         AsObj(id=12, logos=[]), TimeoutError]
            for _ in range(3):
                self.assertEqual(self.get(url, headers=headers).status_code, 204)
            source.images.assert_called_with("12", include_image_language="en,null")
            media.return_value.movie.images.assert_not_called()
            cache.assert_not_called()

    @patch("web.main.RequestUtils")
    @patch("web.main.Config")
    def test_library_logo_requires_library_permission_and_does_not_use_framing(self, config, network):
        self.web.login()
        url = "/mediaserver/image?item_id=s1&image_type=Logo&tag=v1&framing=1"
        self.web.user.pris = "探索"
        self.assertEqual(self.get(url).status_code, 403)
        network.assert_not_called()
        self.web.user.pris = "我的媒体库"
        config.return_value.get_config.side_effect = {
            "media": {"media_server": "jellyfin"}, "jellyfin": {"host": "https://jf.example", "api_key": "test"}
        }.get
        network.return_value.get_res.return_value = Mock(status_code=200, content=artwork())
        response = self.get(url)
        self.assertEqual(response.mimetype, "image/png")
        self.assertIn("private", response.headers["Cache-Control"])
        self.assertNotIn("X-Row9-Frame", response.headers)
        network.return_value.get_res.assert_called_once_with(
            url="https://jf.example/Items/s1/Images/Logo",
            params={"format": "Png", "maxWidth": 780, "quality": 88})
        network.return_value.get_res.return_value.content = b"bad image"
        self.assertEqual(self.get(url).status_code, 204)
