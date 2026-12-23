# -*- coding: utf-8 -*-

import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Barrier, Event
from unittest import TestCase
from unittest.mock import patch
from urllib.parse import parse_qs, urlparse

from app.media.douban_ratings import DoubanRatingCache
from app.media.ratings import fetch_douban_ratings, fetch_external_ratings, fetch_mdblist_ratings
from app.utils.types import MediaType


class FakeMDBListResponse:
    status_code = 200

    def json(self):
        return {
            "score": 81,
            "ratings": [
                {"source": "imdb", "value": 7.6, "url": 45},
                {"source": "tomatoes", "value": 86, "url": "/m/arrival_2016"},
                {"source": "popcorn", "value": 91, "url": "/m/arrival_2016"},
                {"source": "metacritic", "value": 72, "url": "/arrival"},
                {"source": "tmdb", "value": 83},
                {"source": "trakt", "value": 84}
            ]
        }


class FakeMDBListObsessionResponse:
    status_code = 200

    def json(self):
        return {
            "title": "Obsession",
            "year": 2026,
            "score": 0,
            "ratings": [
                {"source": "metacritic", "value": 72, "url": "/obsession"}
            ]
        }


class FakeRequest:
    def __init__(self, response):
        self.urls = []
        self.response = response

    def get_res(self, url):
        self.urls.append(url)
        return self.response


class DoubanRatingTest(TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "cache" / "douban.sqlite3"
        self.now = 1_000_000
        cache = patch("app.media.douban_ratings.douban_ratings")
        self.cache = cache.start()
        self.addCleanup(cache.stop)
        self.restart()
        self.target = {"id": "1292052", "rating": {"value": 9.7, "count": 101, "max": 10}}
        self.row = {"target_type": "movie", "target_id": "1292052", "target": self.target}
        self.match = {"total": 1, "items": [self.row]}

    def restart(self):
        self.cache.return_value = DoubanRatingCache(self.path, clock=lambda: self.now)

    @staticmethod
    def scores():
        return fetch_douban_ratings("tt0111161", "MOV")

    @patch("app.media.doubanapi.apiv2.RequestUtils")
    @patch("app.media.doubanapi.apiv2.time", side_effect=[90001, 90899, 90900])
    def test_douban_uses_a_bounded_time_window_and_a_short_timeout(self, clock, http):
        from app.media.doubanapi import DoubanApi
        api = DoubanApi()
        http.return_value.get_res.return_value.json.return_value = {"total": 0, "items": []}
        for _ in range(3):
            api.rating_search("tt0199912")
        self.assertEqual(http.return_value.get_res.call_count, 2)
        self.assertEqual(http.call_args.kwargs["timeout"], 4)
        self.assertEqual(http.return_value.get_res.call_args.kwargs["params"]["q"], "tt0199912")

    @patch("app.media.doubanapi.apiv2.RequestUtils")
    @patch("app.media.doubanapi.apiv2.time", side_effect=[90001, 90001, 176401])
    def test_detail_refresh_uses_correct_endpoint_and_bypasses_old_process_cache(self, clock, http):
        from app.media.doubanapi import DoubanApi
        api = DoubanApi()
        for category in ("movie", "tv", "movie"):
            api.rating_detail("1292052", category)
        self.assertEqual([urlparse(call.kwargs["url"]).path for call in http.return_value.get_res.call_args_list],
                         ["/api/v2/movie/1292052", "/api/v2/tv/1292052", "/api/v2/movie/1292052"])
        self.assertEqual(http.call_args.kwargs["timeout"], 4)

    @patch("app.media.doubanapi.DoubanApi")
    def test_douban_rating_only_uses_unique_matching_subjects(self, api):
        search = api.return_value.rating_search
        target, row = self.target, self.row
        search.return_value = self.match
        self.assertEqual(self.scores(), [{
            "source": "douban", "label": "豆瓣", "max": 10, "value": 9.7,
            "display": "9.7", "url": "https://movie.douban.com/subject/1292052/",
        }])
        search.assert_called_once_with("tt0111161")
        self.assertEqual(fetch_douban_ratings("tt0111161", "TV"), [])
        for payload in (None, {"total": 2, "items": [row, row]},
                        {"total": 1, "items": [{**row, "target_id": "123"}]},
                        {"total": 1, "items": [{**row, "target": {**target, "imdb_id": "tt1234567"}}]},
                        {"total": 1, "items": [row], "banned": True}):
            self.path.unlink()  # Each response must be validated as a first lookup.
            search.return_value = payload
            self.assertEqual(self.scores(), [])
        search.return_value = self.match
        for field, value in (("value", 0), ("value", 11), ("max", 100), ("count", 0)):
            self.path.unlink()
            with patch.dict(target["rating"], {field: value}):
                self.assertEqual(self.scores(), [])

    @patch("app.media.doubanapi.DoubanApi")
    def test_concurrent_first_views_share_one_lookup(self, api):
        api.return_value.rating_search.return_value = self.match
        ready = Barrier(6)

        def open_film(_):
            ready.wait(timeout=3)
            return self.scores()[0]["display"]

        with ThreadPoolExecutor(max_workers=6) as clients:
            self.assertEqual(list(clients.map(open_film, range(6))), ["9.7"] * 6)
        api.return_value.rating_search.assert_called_once_with("tt0111161")

    @patch("app.media.doubanapi.DoubanApi")
    def test_unwritable_cache_still_serves_validated_search_result(self, api):
        self.path.parent.touch()  # A file cannot be used as the cache directory.
        api.return_value.rating_search.return_value = self.match
        self.assertEqual(self.scores()[0]["display"], "9.7")

    @patch("app.media.doubanapi.DoubanApi")
    def test_restart_and_on_demand_refresh_of_expired_score(self, api):
        api.return_value.rating_search.return_value = self.match
        started, finish = Event(), Event()

        def detail(subject, category):
            started.set()
            if not finish.wait(3):
                raise TimeoutError
            return {**self.target, "rating": {**self.target["rating"], "value": 9.6}}

        refresh = api.return_value.rating_detail
        refresh.side_effect = detail
        first = self.scores()
        self.now += 86400 - 1
        self.restart()
        self.assertEqual(self.scores(), first)
        self.now += 1
        refresh.assert_not_called()
        with ThreadPoolExecutor(max_workers=1) as worker, patch("app.media.douban_ratings._workers", worker):
            try:
                self.assertEqual(self.scores(), first)
                self.assertTrue(started.wait(1))
                self.assertEqual(self.scores(), first)
            finally:
                finish.set()
        refresh.assert_called_once_with("1292052", "movie")
        self.restart()
        self.assertEqual(self.scores()[0]["display"], "9.6")
        api.return_value.rating_search.assert_called_once_with("tt0111161")

    @patch("app.media.doubanapi.DoubanApi")
    def test_bad_refresh_keeps_identity_and_last_score_with_backoff(self, api):
        api.return_value.rating_search.return_value = self.match
        first = self.scores()
        refresh = api.return_value.rating_detail
        self.now += 90 * 86400
        for response in (TimeoutError(), None, {**self.target, "banned": True}, {**self.target, "id": "123"},
                         {**self.target, "imdb_id": "tt1234567"}, {**self.target, "type": "tv"},
                         {**self.target, "rating": None}):
            refresh.reset_mock()
            refresh.side_effect = [response]
            with ThreadPoolExecutor(max_workers=1) as worker, patch("app.media.douban_ratings._workers", worker):
                self.assertEqual(self.scores(), first)
            self.now += 3599
            self.restart()
            self.assertEqual(self.scores(), first)
            refresh.assert_called_once_with("1292052", "movie")
            self.now += 1
        api.return_value.rating_search.assert_called_once_with("tt0111161")

    @patch("app.media.doubanapi.DoubanApi")
    def test_unrated_subject_keeps_id_but_ambiguous_search_never_assigns_one(self, api):
        search = api.return_value.rating_search
        search.return_value = {"total": 2, "items": [self.row, self.row]}
        self.assertEqual(self.scores(), [])
        self.now += 86399
        self.assertEqual(self.scores(), [])
        self.assertEqual(search.call_count, 1)
        self.now += 1
        search.return_value = self.match
        with patch.dict(self.target, {"rating": None}):
            self.assertEqual(self.scores(), [])
        self.restart()
        self.now += 86400
        api.return_value.rating_detail.return_value = self.target
        self.assertEqual(self.scores()[0]["display"], "9.7")
        api.return_value.rating_detail.assert_called_once_with("1292052", "movie")
        self.assertEqual(search.call_count, 2)


class RatingProviderTest(TestCase):
    def test_fetch_mdblist_ratings_normalizes_supported_sources(self):
        request = FakeRequest(FakeMDBListResponse())

        ratings = fetch_mdblist_ratings(imdbid="tt1234567",
                                        media_type="movie",
                                        api_key="mdb-key",
                                        request=request)

        parsed_url = urlparse(request.urls[0])
        query = parse_qs(parsed_url.query)
        self.assertEqual(parsed_url.netloc, "api.mdblist.com")
        self.assertEqual(parsed_url.path, "/imdb/movie/tt1234567/")
        self.assertEqual(query["apikey"], ["mdb-key"])
        self.assertEqual(ratings, [
            {
                "source": "rotten_tomatoes",
                "label": "RT",
                "value": 86.0,
                "max": 100,
                "display": "86%",
                "url": "https://www.rottentomatoes.com/m/arrival_2016"
            },
            {
                "source": "rotten_popcorn",
                "label": "Popcorn",
                "value": 91.0,
                "max": 100,
                "display": "91%",
                "url": "https://www.rottentomatoes.com/m/arrival_2016"
            },
            {
                "source": "imdb",
                "label": "IMDb",
                "value": 7.6,
                "max": 10,
                "display": "7.6",
                "url": "https://www.imdb.com/title/tt1234567/"
            },
            {
                "source": "metacritic",
                "label": "MC",
                "value": 72.0,
                "max": 100,
                "display": "72%",
                "url": "https://www.metacritic.com/movie/arrival"
            },
            {
                "source": "mdblist",
                "label": "MDB",
                "value": 81.0,
                "max": 100,
                "display": "81%"
            }
        ])

    def test_fetch_mdblist_metacritic_uses_search_for_ambiguous_bare_slug(self):
        request = FakeRequest(FakeMDBListObsessionResponse())

        ratings = fetch_mdblist_ratings(imdbid="tt1234568",
                                        media_type="movie",
                                        api_key="mdb-key",
                                        request=request)

        self.assertEqual(ratings, [{
            "source": "metacritic",
            "label": "MC",
            "value": 72.0,
            "max": 100,
            "display": "72%",
            "url": "https://www.metacritic.com/search/Obsession%202026/"
        }])

    def test_fetch_external_ratings_prefers_mdblist_key(self):
        request = FakeRequest(FakeMDBListResponse())

        ratings = fetch_external_ratings(imdbid="tt1234567",
                                         media_type="movie",
                                         config={"ratings": {"mdblist_api_key": "mdb-key"}},
                                         request=request)

        self.assertEqual(ratings[0]["source"], "rotten_tomatoes")
        self.assertIn("api.mdblist.com", request.urls[0])

    def test_fetch_external_ratings_uses_show_path_for_tv_media(self):
        request = FakeRequest(FakeMDBListResponse())

        fetch_external_ratings(imdbid="tt0944947",
                               media_type=MediaType.TV,
                               config={"ratings": {"mdblist_api_key": "mdb-key"}},
                               request=request)

        self.assertEqual(urlparse(request.urls[0]).path, "/imdb/show/tt0944947/")

    def test_fetch_external_ratings_is_disabled_without_mdblist_key(self):
        ratings = fetch_external_ratings(imdbid="tt1234567", config={})

        self.assertEqual(ratings, [])
