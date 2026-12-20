from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock, patch

from app.media.fanart import Fanart
from app.media.scraper import Scraper
from app.utils.types import MediaType


class ScraperClearartTests(TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.season = Path(directory.name) / "Season 01"
        self.season.mkdir()
        self.scraper = object.__new__(Scraper)
        self.media = SimpleNamespace(type=MediaType.TV, tvdb_id=42, fanart=Fanart())

    def scrape_tv(self, enabled=True):
        self.scraper.gen_scraper_files(self.media, {}, {"tv": {"clearart": enabled}},
                                       str(self.season), "Show S01E01", ".mkv")

    @patch("app.media.scraper.RequestUtils")
    @patch.object(Fanart, "_Fanart__request_fanart")
    def test_tv_clearart_uses_tvdb_and_keeps_existing_file(self, request, client):
        url = "https://example.invalid/show.png"
        request.return_value = Mock(status_code=200)
        request.return_value.json.return_value = {
            "hdtvlogo": [], "seasonposter": [],
            "hdclearart": [{}, {"url": url}], "clearart": [{"url": "standard.png"}],
            "moviedisc": [{"url": "wrong.png"}],
        }
        client.return_value.get_res.return_value.content = b"art"
        self.scrape_tv()
        target = self.season / "clearart.png"
        self.assertEqual(target.read_bytes(), b"art")
        target.write_bytes(b"custom")
        self.scrape_tv()
        self.assertEqual(target.read_bytes(), b"custom")
        request.assert_called_once_with(media_type=MediaType.TV, queryid=42)
        client.return_value.get_res.assert_called_once_with(url)
        self.assertIsNone(self.media.fanart.get_seasonposter(MediaType.TV, 42, "1"))

    @patch.object(Fanart, "_Fanart__request_fanart")
    def test_standard_clearart_is_a_fallback_for_series(self, request):
        request.return_value = Mock(status_code=200)
        request.return_value.json.return_value = {"hdclearart": [], "clearart": [{"url": "standard.png"}]}
        for kind in (MediaType.TV, MediaType.ANIME):
            with self.subTest(kind=kind):
                self.assertEqual(Fanart().get_clearart(kind, 42), "standard.png")
        self.assertIsNone(Fanart().get_clearart(MediaType.MOVIE, 42))

    @patch("app.media.scraper.RequestUtils")
    @patch.object(Fanart, "_Fanart__request_fanart")
    def test_disabled_or_missing_clearart_skips_download(self, request, client):
        self.scrape_tv(enabled=False)
        request.assert_not_called()
        request.return_value = Mock(status_code=200)
        request.return_value.json.return_value = {"hdclearart": [], "seasonthumb": [{"season": "1", "url": "s1"}]}
        self.scrape_tv()
        request.assert_called_once_with(media_type=MediaType.TV, queryid=42)
        client.assert_not_called()
        self.assertEqual(list(self.season.iterdir()), [])
        self.assertEqual(self.media.fanart.get_seasonthumb(MediaType.TV, 42, "1"), "s1")

    @patch("app.media.scraper.RequestUtils")
    @patch.object(Fanart, "_Fanart__request_fanart")
    def test_movie_disc_still_uses_tmdb(self, request, client):
        movie = SimpleNamespace(type=MediaType.MOVIE, tmdb_id=77, fanart=Fanart())
        url = "https://example.invalid/disc.png"
        request.return_value = Mock(status_code=200)
        request.return_value.json.return_value = {"movieposter": [], "moviedisc": [{"url": url}]}
        client.return_value.get_res.return_value.content = b"disc"
        self.scraper.gen_scraper_files(movie, {"movie": {}}, {"movie": {"disc": True}},
                                       str(self.season.parent), "Movie", ".mkv")
        request.assert_called_once_with(media_type=MediaType.MOVIE, queryid=77)
        client.return_value.get_res.assert_called_once_with(url)
        self.assertEqual((self.season.parent / "disc.png").read_bytes(), b"disc")
