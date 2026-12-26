# -*- coding: utf-8 -*-

import json

from unittest import TestCase
from unittest.mock import patch

from app.media.tmdb_locale import display_language, using_language
from app.media.detail_cache import MOBILE_MEDIA_DETAIL_CACHE_TYPE, MobileMediaDetailCache
from app.utils.types import MediaType
from web.action import WebAction, build_media_detail_ratings


class FakeMediaInfo:
    tmdb_id = 278
    douban_id = ""
    tmdb_info = {"external_ids": {"imdb_id": "tt0111161"}}
    vote_average = 8.7
    year = "1994"
    title = "The Shawshank Redemption"
    overview = "Overview"
    runtime = 142
    imdb_id = "tt0111161"

    def get_poster_image(self):
        return "/poster.jpg"

    def get_detail_url(self):
        return "https://www.themoviedb.org/movie/278"

    def get_douban_detail_url(self):
        return ""


class FakeMediaInfoWithoutImdbID(FakeMediaInfo):
    imdb_id = ""


class FakeMediaHandler:
    def get_tmdb_backdrops(self, tmdbinfo):
        return ["/backdrop.jpg"]

    def get_tmdb_genres_names(self, tmdbinfo):
        return "Drama"

    def get_tmdb_factinfo(self, media_info):
        return [{"评分": media_info.vote_average}, {"片长": "2小时22分钟"}]

    def get_tmdb_crews(self, tmdbinfo, nums=6):
        return []

    def get_tmdb_cats(self, mtype, tmdbid):
        return []


class FakeDetailCache:
    def __init__(self, initial=None):
        self.initial = initial
        self.get_calls = []
        self.set_calls = []

    def get(self, media_type, tmdbid):
        self.get_calls.append((media_type, tmdbid))
        return self.initial

    def set(self, media_type, tmdbid, detail):
        self.set_calls.append((media_type, tmdbid, detail))
        return True


class FakeDictHelper:
    def __init__(self):
        self.values = {}
        self.set_calls = []
        self.delete_calls = []

    def get(self, dict_type, key):
        return self.values.get((dict_type, key))

    def set(self, dict_type, key, value):
        self.set_calls.append((dict_type, key, value))
        self.values[(dict_type, key)] = value
        return True

    def delete(self, dict_type, key):
        self.delete_calls.append((dict_type, key))
        self.values.pop((dict_type, key), None)
        return True


class MobileMediaDetailCacheTest(TestCase):
    def test_persists_detail_with_ttl_and_stable_media_key(self):
        dict_helper = FakeDictHelper()
        cache = MobileMediaDetailCache(dict_helper=dict_helper,
                                       ttl_seconds=10,
                                       now=lambda: 100)
        detail = {
            "title": "The Shawshank Redemption",
            "ratings": [{"source": "tmdb", "display": "8.7"}]
        }

        self.assertTrue(cache.set(MediaType.MOVIE, 278, detail))

        key = "mobile_detail:%s:%s:278" % (display_language(), MediaType.MOVIE.value)
        self.assertEqual(dict_helper.set_calls[0][0:2], (MOBILE_MEDIA_DETAIL_CACHE_TYPE, key))
        payload = json.loads(dict_helper.values[(MOBILE_MEDIA_DETAIL_CACHE_TYPE, key)])
        self.assertEqual(payload["expires_at"], 110)
        self.assertEqual(payload["detail"], detail)
        self.assertEqual(cache.get(MediaType.MOVIE, 278), detail)

    def test_legacy_phone_cache_never_reuses_a_different_translation(self):
        cache = MobileMediaDetailCache(dict_helper=FakeDictHelper())
        with using_language("en-US"):
            cache.set(MediaType.MOVIE, 278, {"title": "Birdy"})
        with using_language("zh-CN"):
            self.assertIsNone(cache.get(MediaType.MOVIE, 278))
            cache.set(MediaType.MOVIE, 278, {"title": "鸟人"})
        with using_language("en-US"):
            self.assertEqual(cache.get(MediaType.MOVIE, 278)["title"], "Birdy")

    def test_expired_detail_is_ignored_and_deleted(self):
        dict_helper = FakeDictHelper()
        key = "mobile_detail:%s:%s:278" % (display_language(), MediaType.MOVIE.value)
        dict_helper.values[(MOBILE_MEDIA_DETAIL_CACHE_TYPE, key)] = json.dumps({
            "expires_at": 99,
            "detail": {"title": "Expired"}
        })
        cache = MobileMediaDetailCache(dict_helper=dict_helper,
                                       ttl_seconds=10,
                                       now=lambda: 100)

        self.assertIsNone(cache.get(MediaType.MOVIE, 278))
        self.assertEqual(dict_helper.delete_calls, [(MOBILE_MEDIA_DETAIL_CACHE_TYPE, key)])


class MediaDetailRatingsTest(TestCase):
    def test_build_media_detail_ratings_merges_tmdb_and_external_sources(self):
        calls = []

        def ratings_provider(imdbid, media_type):
            calls.append((imdbid, media_type))
            return [{
                "source": "rotten_tomatoes",
                "label": "RT",
                "value": 86,
                "max": 100,
                "display": "86%",
                "url": "https://www.rottentomatoes.com/m/shawshank_redemption"
            }]

        ratings = build_media_detail_ratings(media_type=MediaType.MOVIE,
                                             vote_average=7.4,
                                             imdbid="tt1234567",
                                             ratings_provider=ratings_provider,
                                             tmdb_url="https://www.themoviedb.org/movie/278")

        self.assertEqual(calls, [("tt1234567", MediaType.MOVIE)])
        self.assertEqual(ratings, [
            {
                "source": "tmdb",
                "label": "TMDB",
                "value": 7.4,
                "max": 10,
                "display": "7.4",
                "url": "https://www.themoviedb.org/movie/278"
            },
            {
                "source": "rotten_tomatoes",
                "label": "RT",
                "value": 86.0,
                "max": 100,
                "display": "86%",
                "url": "https://www.rottentomatoes.com/m/shawshank_redemption"
            }
        ])

    def test_build_media_detail_ratings_skips_external_lookup_without_imdb_id(self):
        ratings = build_media_detail_ratings(media_type=MediaType.TV,
                                             vote_average=8.1,
                                             imdbid="",
                                             ratings_provider=lambda imdbid, media_type: self.fail("should not fetch"))

        self.assertEqual(ratings, [{
            "source": "tmdb",
            "label": "TMDB",
            "value": 8.1,
            "max": 10,
            "display": "8.1"
        }])

    def test_media_detail_response_includes_rating_chips(self):
        rating_chips = [{
            "source": "tmdb",
            "label": "TMDB",
            "value": 8.7,
            "max": 10,
            "display": "8.7"
        }]

        with patch("web.action.WebUtils.get_mediainfo_from_id", return_value=FakeMediaInfo()), \
                patch("web.action.MobileMediaDetailCache", return_value=FakeDetailCache()), \
                patch("web.action.FileTransfer") as filetransfer_cls, \
                patch("web.action.Media", return_value=FakeMediaHandler()), \
                patch("web.action.build_media_detail_ratings", return_value=rating_chips):
            filetransfer_cls.return_value.get_media_exists_flag.return_value = ("0", "")

            response = WebAction.media_detail({"type": "MOV", "tmdbid": "278"})

        self.assertEqual(response["code"], 0)
        self.assertEqual(response["data"]["ratings"], rating_chips)
        self.assertEqual(response["data"]["fact"], [{"片长": "2小时22分钟"}])

    def test_media_detail_uses_tmdb_external_ids_when_media_info_imdb_id_is_missing(self):
        calls = []

        def fake_build_media_detail_ratings(media_type, vote_average=None, imdbid=None, ratings_provider=None,
                                            tmdb_url=None):
            calls.append({
                "media_type": media_type,
                "vote_average": vote_average,
                "imdbid": imdbid,
                "tmdb_url": tmdb_url
            })
            return []

        with patch("web.action.WebUtils.get_mediainfo_from_id", return_value=FakeMediaInfoWithoutImdbID()), \
                patch("web.action.MobileMediaDetailCache", return_value=FakeDetailCache()), \
                patch("web.action.FileTransfer") as filetransfer_cls, \
                patch("web.action.Media", return_value=FakeMediaHandler()), \
                patch("web.action.build_media_detail_ratings", side_effect=fake_build_media_detail_ratings):
            filetransfer_cls.return_value.get_media_exists_flag.return_value = ("0", "")

            response = WebAction.media_detail({"type": "MOV", "tmdbid": "278"})

        self.assertEqual(response["code"], 0)
        self.assertEqual(calls[0]["imdbid"], "tt0111161")

    def test_media_detail_persists_static_detail_cache_without_subscription_state(self):
        rating_chips = [{
            "source": "tmdb",
            "label": "TMDB",
            "value": 8.7,
            "max": 10,
            "display": "8.7"
        }]
        cache = FakeDetailCache()

        with patch("web.action.MobileMediaDetailCache", return_value=cache), \
                patch("web.action.WebUtils.get_mediainfo_from_id", return_value=FakeMediaInfo()), \
                patch("web.action.FileTransfer") as filetransfer_cls, \
                patch("web.action.Media", return_value=FakeMediaHandler()), \
                patch("web.action.build_media_detail_ratings", return_value=rating_chips):
            filetransfer_cls.return_value.get_media_exists_flag.return_value = ("0", "")

            response = WebAction.media_detail({"type": "MOV", "tmdbid": "278"})

        self.assertEqual(response["code"], 0)
        self.assertEqual(cache.get_calls, [(MediaType.MOVIE, "278")])
        self.assertEqual(cache.set_calls[0][0:2], (MediaType.MOVIE, 278))
        self.assertEqual(cache.set_calls[0][2]["ratings"], rating_chips)
        self.assertNotIn("fav", cache.set_calls[0][2])
        self.assertNotIn("rssid", cache.set_calls[0][2])

    def test_media_detail_cache_hit_skips_expensive_fetches_but_refreshes_subscription_state(self):
        cached_detail = {
            "tmdbid": 278,
            "douban_id": "",
            "background": ["/cached-backdrop.jpg"],
            "image": "/cached-poster.jpg",
            "vote": 8.7,
            "year": "1994",
            "title": "The Shawshank Redemption",
            "genres": "Drama",
            "overview": "Cached overview",
            "runtime": "2小时22分钟",
            "ratings": [{
                "source": "tmdb",
                "label": "TMDB",
                "value": 8.7,
                "max": 10,
                "display": "8.7"
            }],
            "fact": [{"片长": "2小时22分钟"}],
            "crews": [],
            "actors": [],
            "link": "https://www.themoviedb.org/movie/278",
            "douban_link": ""
        }
        cache = FakeDetailCache(initial=cached_detail)

        with patch("web.action.MobileMediaDetailCache", return_value=cache), \
                patch("web.action.WebUtils.get_mediainfo_from_id",
                      side_effect=AssertionError("should not fetch tmdb detail")), \
                patch("web.action.FileTransfer") as filetransfer_cls, \
                patch("web.action.Media") as media_cls, \
                patch("web.action.build_media_detail_ratings",
                      side_effect=AssertionError("should not fetch ratings")):
            filetransfer_cls.return_value.get_media_exists_flag.return_value = ("1", "rss-278")

            response = WebAction.media_detail({"type": "MOV", "tmdbid": "278"})

        self.assertEqual(response["code"], 0)
        self.assertEqual(response["data"]["image"], "/cached-poster.jpg")
        self.assertEqual(response["data"]["ratings"], cached_detail["ratings"])
        self.assertEqual(response["data"]["fav"], "1")
        self.assertEqual(response["data"]["rssid"], "rss-278")
        filetransfer_cls.return_value.get_media_exists_flag.assert_called_once_with(
            mtype=MediaType.MOVIE,
            title="The Shawshank Redemption",
            year="1994",
            mediaid=278
        )
        media_cls.assert_not_called()

    def test_media_detail_does_not_cache_failed_tmdb_lookup(self):
        cache = FakeDetailCache()

        with patch("web.action.MobileMediaDetailCache", return_value=cache), \
                patch("web.action.WebUtils.get_mediainfo_from_id", return_value=None):
            response = WebAction.media_detail({"type": "MOV", "tmdbid": "278"})

        self.assertEqual(response["code"], 1)
        self.assertEqual(cache.set_calls, [])
