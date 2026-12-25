# -*- coding: utf-8 -*-

import json
from unittest import TestCase
from unittest.mock import patch

from app.media.media import Media
from app.media.tmdbv3api import Movie
from app.media.tmdb_release_cache import (
    TMDB_RELEASE_DATES_CACHE_TYPE,
    TMDBReleaseDatesCache,
)


class FakeDictHelper:
    def __init__(self):
        self.values = {}
        self.set_calls = []
        self.delete_calls = []
        self.delete_type_calls = []

    def get(self, dtype, key):
        return self.values.get((dtype, key))

    def set(self, dtype, key, value):
        self.set_calls.append((dtype, key, value))
        self.values[(dtype, key)] = value
        return True

    def delete(self, dtype, key):
        self.delete_calls.append((dtype, key))
        self.values.pop((dtype, key), None)
        return True

    def delete_type(self, dtype):
        self.delete_type_calls.append(dtype)
        for key in list(self.values):
            if key[0] == dtype:
                self.values.pop(key)
        return True


class FakeMovie:
    def __init__(self, payload):
        self.payload = payload
        self.calls = []

    def release_dates(self, tmdbid):
        self.calls.append(tmdbid)
        return self.payload


class TMDBReleaseDatesCacheTest(TestCase):
    def test_release_queries_bypass_the_unbounded_lifetime_http_cache(self):
        movie = Movie()
        with patch.object(movie, "_call", return_value={"results": []}) as call:
            movie.release_dates(278)
            call.assert_called_once_with("/movie/278/release_dates", "", call_cached=False)

    def test_persists_movie_release_dates_with_stable_key_and_ttl(self):
        dict_helper = FakeDictHelper()
        cache = TMDBReleaseDatesCache(dict_helper=dict_helper,
                                      ttl_seconds=10,
                                      empty_ttl_seconds=3,
                                      now=lambda: 100)
        payload = {
            "results": [{
                "iso_3166_1": "US",
                "release_dates": [{"type": 4, "release_date": "2026-07-07T00:00:00Z"}]
            }]
        }

        self.assertTrue(cache.set_movie_release_dates(278, payload))

        key = "movie:278:release_dates:v1"
        self.assertEqual(dict_helper.set_calls[0][0:2], (TMDB_RELEASE_DATES_CACHE_TYPE, key))
        stored = json.loads(dict_helper.values[(TMDB_RELEASE_DATES_CACHE_TYPE, key)])
        self.assertEqual(stored["expires_at"], 110)
        self.assertEqual(stored["payload"], payload)
        self.assertEqual(cache.get_movie_release_dates(278), payload)

    def test_empty_release_dates_use_short_ttl(self):
        dict_helper = FakeDictHelper()
        cache = TMDBReleaseDatesCache(dict_helper=dict_helper,
                                      ttl_seconds=10,
                                      empty_ttl_seconds=3,
                                      now=lambda: 100)

        self.assertTrue(cache.set_movie_release_dates(278, {}))

        stored = json.loads(dict_helper.set_calls[0][2])
        self.assertEqual(stored["expires_at"], 103)
        self.assertEqual(stored["payload"], {})

    def test_expired_release_dates_are_ignored_and_deleted(self):
        dict_helper = FakeDictHelper()
        key = "movie:278:release_dates:v1"
        dict_helper.values[(TMDB_RELEASE_DATES_CACHE_TYPE, key)] = json.dumps({
            "expires_at": 99,
            "payload": {"results": [{"iso_3166_1": "US"}]}
        })
        cache = TMDBReleaseDatesCache(dict_helper=dict_helper,
                                      ttl_seconds=10,
                                      empty_ttl_seconds=3,
                                      now=lambda: 100)

        self.assertIsNone(cache.get_movie_release_dates(278))
        self.assertEqual(dict_helper.delete_calls, [(TMDB_RELEASE_DATES_CACHE_TYPE, key)])

    def test_clear_removes_release_date_cache_type(self):
        dict_helper = FakeDictHelper()
        dict_helper.values[(TMDB_RELEASE_DATES_CACHE_TYPE, "movie:278:release_dates:v1")] = "{}"
        cache = TMDBReleaseDatesCache(dict_helper=dict_helper)

        self.assertTrue(cache.clear())

        self.assertEqual(dict_helper.delete_type_calls, [TMDB_RELEASE_DATES_CACHE_TYPE])
        self.assertEqual(dict_helper.values, {})


class MediaReleaseDatesCacheTest(TestCase):
    def test_media_release_dates_use_persistent_cache(self):
        payload = {"results": [{"iso_3166_1": "US"}]}
        dict_helper = FakeDictHelper()
        media = object.__new__(Media)
        media.movie = FakeMovie(payload)
        media.release_dates_cache = TMDBReleaseDatesCache(dict_helper=dict_helper,
                                                          ttl_seconds=10,
                                                          now=lambda: 100)

        first = media.get_tmdb_movie_release_dates(278)
        second = media.get_tmdb_movie_release_dates(278)

        self.assertEqual(first, payload)
        self.assertEqual(second, payload)
        self.assertEqual(media.movie.calls, [278])

    def test_media_release_dates_cache_hit_skips_tmdb_call(self):
        payload = {"results": [{"iso_3166_1": "US"}]}
        dict_helper = FakeDictHelper()
        cache = TMDBReleaseDatesCache(dict_helper=dict_helper,
                                      ttl_seconds=10,
                                      now=lambda: 100)
        cache.set_movie_release_dates(278, payload)
        media = object.__new__(Media)
        media.movie = FakeMovie({"results": []})
        media.release_dates_cache = cache

        self.assertEqual(media.get_tmdb_movie_release_dates(278), payload)
        self.assertEqual(media.movie.calls, [])
        self.assertEqual(media.get_tmdb_movie_release_dates(278, refresh=True), {"results": []})
        self.assertEqual(media.get_tmdb_movie_release_dates(278), {"results": []})
        self.assertEqual(media.movie.calls, [278])
