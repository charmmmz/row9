# -*- coding: utf-8 -*-

from unittest import TestCase
from unittest.mock import patch
from urllib.parse import parse_qs, urlparse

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


class RatingProviderTest(TestCase):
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

    @patch("app.media.doubanapi.DoubanApi")
    def test_douban_rating_only_uses_unique_matching_subjects(self, api):
        search = api.return_value.rating_search
        target = {"id": "1292052", "rating": {"value": 9.7, "count": 101, "max": 10}}
        row = {"target_type": "movie", "target_id": "1292052", "target": target}
        search.return_value = {"total": 1, "items": [row]}
        self.assertEqual(fetch_douban_ratings("tt0111161", "MOV"), [{
            "source": "douban", "label": "豆瓣", "max": 10, "value": 9.7,
            "display": "9.7", "url": "https://movie.douban.com/subject/1292052/",
        }])
        search.assert_called_once_with("tt0111161")
        self.assertEqual(fetch_douban_ratings("tt0111161", "TV"), [])
        for payload in (None, {"total": 2, "items": [row, row]},
                        {"total": 1, "items": [{**row, "target_id": "123"}]},
                        {"total": 1, "items": [{**row, "target": {**target, "imdb_id": "tt1234567"}}]},
                        {"total": 1, "items": [row], "banned": True}):
            search.return_value = payload
            self.assertEqual(fetch_douban_ratings("tt0111161", "MOV"), [])
        search.return_value = {"total": 1, "items": [row]}
        for field, value in (("value", 0), ("value", 11), ("max", 100), ("count", 0)):
            with patch.dict(target["rating"], {field: value}):
                self.assertEqual(fetch_douban_ratings("tt0111161", "MOV"), [])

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
