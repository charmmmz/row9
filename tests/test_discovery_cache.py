import tempfile
import time
from concurrent.futures import Future, ThreadPoolExecutor
from pathlib import Path
from unittest import TestCase
from unittest.mock import Mock, patch

from app.media.discovery_artwork import refresh_discovery_artwork, warm_first_screen, _warm
from app.media.tmdb_cache import DAY, TMDBCache, image_url
from app.media.tmdbv3api import Trending
from web.main import App

CDN = "https://image.tmdb.org/t/p/"
ORIGINAL = CDN + "original/a.jpg"
PREVIEW = CDN + "w780/a.jpg"
DAY_CHART = "/trending/movie/day"


def upstream(content=b"jpeg-data", mime="image/jpeg"):
    return Mock(content=content, headers={"content-type": mime}, status_code=200)


class PublicArtTest(TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "tmdb.sqlite3"
        self.now = 100 * DAY
        self.cache = TMDBCache(self.path, clock=lambda: self.now)
        for module in ("web.main", "app.media.discovery_artwork", "app.media.tmdb_cache"):
            patcher = patch(module + ".tmdb_cache", return_value=self.cache)
            patcher.start()
            self.addCleanup(patcher.stop)
        network = patch("app.utils.RequestUtils")
        self.get = network.start().return_value.get_res
        self.addCleanup(network.stop)
        self.get.return_value = upstream()
        self.client = App.test_client()

    def test_previews_reuse_the_same_file_across_job_proxy_and_restart(self):
        _warm([{"backdrop": ORIGINAL}, {"backdrop": PREVIEW}])
        result = self.client.get("/tmdb/image", query_string={"url": ORIGINAL, "size": "w780"})
        self.assertEqual(result.data, b"jpeg-data")
        self.assertEqual(self.cache.image(PREVIEW), TMDBCache(self.path, clock=lambda: self.now).image(PREVIEW))
        self.get.assert_called_once_with(url=PREVIEW, allow_redirects=False)
        self.get.return_value = upstream(b"original")
        result = self.client.get("/tmdb/image", query_string={"url": ORIGINAL})
        self.assertEqual(result.data, b"original")
        self.assertEqual(self.get.call_count, 2)
        self.now += 7 * DAY
        self.cache.image(PREVIEW)
        self.assertEqual(self.get.call_count, 3)

    def test_racing_misses_fetch_once(self):
        def fetch(**kwargs):
            time.sleep(0.03)
            return upstream()
        self.get.side_effect = fetch
        with ThreadPoolExecutor(max_workers=8) as pool:
            results = list(pool.map(self.cache.image, [PREVIEW] * 10))
        self.assertEqual(results, [("image/jpeg", b"jpeg-data")] * 10)
        self.assertEqual(self.get.call_count, 1)

    def test_no_personal_images_or_error_documents_cached(self):
        for url in ("/mediaserver/image?item_id=x", "https://elsewhere.invalid/t/p/w780/a.jpg",
                    "https://user@image.tmdb.org/t/p/w780/a.jpg", CDN + "w780/../a.jpg"):
            self.assertIsNone(image_url(url))
            self.assertEqual(self.client.get("/tmdb/image", query_string={"url": url}).status_code, 400)
        self.get.assert_not_called()
        self.get.side_effect = [upstream(b"bad", "text/html"), None, upstream()]
        self.assertIsNone(self.cache.image(PREVIEW))
        self.assertIsNone(self.cache.image(PREVIEW))
        self.assertEqual(self.cache.image(PREVIEW)[1], b"jpeg-data")

    def test_capacity_and_unwritable_storage(self):
        cache = TMDBCache(self.path, limit=12)
        cache.image(PREVIEW)
        cache.image(ORIGINAL)
        cache.image(ORIGINAL)
        cache.image(PREVIEW)
        self.assertEqual(self.get.call_count, 3)
        # A read-only or invalid cache path cannot break the proxy.
        blocked = TMDBCache(self.path / "not-a-directory")
        self.assertEqual(blocked.image(PREVIEW)[1], b"jpeg-data")

    def test_stale_refresh_does_not_lose_last_good_or_carry_personal_state(self):
        def feed(fetch, refresh=False):
            return self.cache.feed("domain", DAY_CHART, "page=1", "zh-CN", fetch, refresh=refresh)
        load = Mock(return_value={"results": [{"id": 10}]})
        feed(load)["results"][0]["rssid"] = "personal"
        self.assertEqual(feed(load)["results"], [{"id": 10}])
        load.assert_called_once()
        self.now += 6 * 3600
        self.assertEqual(feed(Mock(side_effect=TimeoutError()))["results"], [{"id": 10}])
        self.assertEqual(feed(lambda: {"results": []})["results"], [{"id": 10}])
        self.assertEqual(feed(lambda: {"results": [{"id": 11}]}, True), feed(load))
        self.assertEqual(feed(load)["results"][0]["id"], 11)
        self.now += 8 * DAY
        with self.assertRaises(TimeoutError):
            feed(Mock(side_effect=TimeoutError()))

    @patch("web.backend.logo_warmup.warm_logos")
    def test_daily_refresh_updates_current_language_preserving_regions_and_excluding_page_two(self, warm):
        client = Trending(language="zh-CN")
        response = {"results": [{"id": 1, "backdrop_path": "/a.jpg", "poster_path": "/p.jpg"}]}
        regional = "sort_by=popularity.desc&watch_region=CN&with_watch_monetization_types=flatrate&page=1"
        with patch.dict("os.environ", {"TMDB_API_KEY": "not-a-real-key", "TMDB_LANGUAGE": "zh-CN",
                                       "TMDB_CACHE_ENABLED": "True"}), \
                patch.object(client, "_call", return_value=response) as fetch, \
                patch("app.media.Media", return_value=Mock(trending=client, tmdb=client)):
            client.public_feed(DAY_CHART, "page=1")
            client.public_feed(DAY_CHART, "page=2")
            client.public_feed("/discover/tv", regional, "en-US")
            client.public_feed("/discover/tv", regional.replace("CN", "US"), "en-US")
            client.public_feed("/discover/tv", regional, "zh-CN")
            client.public_feed("/discover/tv", regional, "en-US")
            self.assertEqual(fetch.call_count, 5)
            fetch.reset_mock()
            refresh_discovery_artwork()
            self.assertEqual(warm.call_args_list[0].args[0], [{"type": "MOV", "tmdbid": 1}])
            self.assertEqual(warm.call_args_list[2].args[0], [{"type": "TV", "tmdbid": 1}])
            self.assertEqual(warm.call_args_list[4].args[0], [])  # mixed feed requires an explicit media type
            self.assertEqual(fetch.call_count, 7)
            self.assertEqual({call.kwargs["language"] for call in fetch.call_args_list}, {"zh-CN"})
            self.assertTrue(all(not call.kwargs["call_cached"] for call in fetch.call_args_list))
            self.assertTrue(all("page=2" not in call.args[1] for call in fetch.call_args_list))
            self.assertEqual({call.kwargs["url"] for call in self.get.call_args_list},
                             {PREVIEW, CDN + "w500/p.jpg"})
            self.assertEqual(self.get.call_count, 2)
            self.assertNotIn(b"not-a-real-key", self.path.read_bytes())
            refresh_discovery_artwork()
            self.assertEqual(self.get.call_count, 2)

    def test_refresh_does_not_block_a_reader_or_overwrite_language(self):
        from threading import Event
        args = ("domain", DAY_CHART, "page=1", "zh-CN")
        self.cache.feed(*args, lambda: {"results": [{"id": 10}]})
        started, release = Event(), Event()

        def slow():
            started.set()
            release.wait(timeout=3)
            return {"results": [{"id": 11}]}

        with ThreadPoolExecutor(max_workers=2) as pool:
            background = pool.submit(self.cache.feed, *args, slow, refresh=True)
            try:
                self.assertTrue(started.wait(timeout=2))
                result = pool.submit(self.cache.feed, *args, lambda: self.fail("duplicate fetch"))
                self.assertEqual(result.result(timeout=1)["results"][0]["id"], 10)
            finally:
                release.set()
            self.assertEqual(background.result()["results"][0]["id"], 11)
        self.assertEqual(self.cache.feed(*args, slow)["results"][0]["id"], 11)

    def test_raw_tmdb_response_isolated_from_account_decoration(self):
        from app.media.media import Media
        from app.utils.types import MediaType
        media = Media.__new__(Media)
        media.trending = Trending(language="en-US")
        raw = {"results": [{"id": 17, "title": "Example", "vote_average": 7.4, "backdrop_path": "/a.jpg"}]}
        request = Mock(return_value=Mock(headers={}, json=Mock(return_value=raw)))
        media.trending._session.request = request
        with patch.dict("os.environ", {"TMDB_API_KEY": "demo", "TMDB_LANGUAGE": "fr-FR",
                                       "TMDB_CACHE_ENABLED": "True", "TMDB_PROXIES": "None"}):
            first = media.get_tmdb_trending(MediaType.MOVIE, "day")
            first[0].update(fav=True, rssid="private", progress_percent=70)
            second = media.get_tmdb_trending(MediaType.MOVIE, "day")
        self.assertEqual(request.call_count, 1)
        self.assertIn("language=en-US", request.call_args.args[1])
        self.assertEqual(second[0]["backdrop"], ORIGINAL)
        self.assertFalse({"fav", "rssid", "progress_percent"}.intersection(second[0]))
        self.assertNotIn(b"private", self.path.read_bytes())

    def test_first_screen_limits_work_and_strips_account_fields(self):
        items = [{"tmdbid": i, "type": "MOV", "image": ORIGINAL, "backdrop": PREVIEW,
                  "rssid": "private", "progress_percent": 45} for i in range(10)]
        jobs = [Future() for _ in range(5)]
        with patch("app.media.discovery_artwork.Config") as config, \
                patch("app.media.discovery_artwork._workers.submit", side_effect=jobs) as submit:
            config.return_value.get_config.return_value = {"rmt_tmdbkey": "demo"}
            try:
                for _ in range(5):
                    warm_first_screen(items, trakt=True)
                self.assertEqual(submit.call_count, 4)
                cards = submit.call_args.args[1]
                self.assertEqual([card["tmdbid"] for card in cards], list(range(6)))
                self.assertTrue(all(set(card) == {"tmdbid", "type", "image", "backdrop"} for card in cards))
                jobs[0].set_result(None)
                warm_first_screen(items)
                self.assertEqual(submit.call_count, 5)
            finally:
                for job in jobs:
                    job.cancel()

    def test_warming_only_resolves_public_ids_for_trakt(self):
        with patch("app.media.recommendation.RecommendationService") as resolver:
            resolver.return_value.normalize_items.return_value = [{"backdrop": ORIGINAL}]
            _warm([{"tmdbid": 42, "type": "MOV", "rssid": "secret"}], trakt=True)
            resolver.return_value.normalize_items.assert_called_once_with([{"id": 42, "type": "MOV"}], source="trakt")
            self.get.assert_called_once_with(url=PREVIEW, allow_redirects=False)
