# -*- coding: utf-8 -*-

import json
import threading
from unittest import TestCase
from unittest.mock import Mock, patch

from app.media.recommendation import RecommendationPosterCache, RecommendationService
from app.media.tmdb_locale import using_language
from app.utils.types import MediaType


class MemoryPosterCache:
    def __init__(self, initial=None):
        self.values = dict(initial or {})
        self.sets = []

    def get(self, key):
        return self.values.get(key)

    def set(self, key, value):
        self.values[key] = value
        self.sets.append((key, value))

    def clear(self):
        self.values.clear()
        self.sets.clear()


class FailingPosterCache:
    def get(self, key):
        raise RuntimeError("cache unavailable")

    def set(self, key, value):
        raise RuntimeError("cache unavailable")


class FakeDictHelper:
    def __init__(self):
        self.values = {}
        self.set_calls = []

    def get(self, dtype, key):
        return self.values.get((dtype, key), "")

    def set(self, dtype, key, value):
        self.set_calls.append((dtype, key, value))
        self.values[(dtype, key)] = value


class FakeMedia:
    def __init__(self):
        self.tmdb_info_calls = []
        self.media_info_calls = []

    def get_tmdb_info(self, mtype, tmdbid):
        self.tmdb_info_calls.append((mtype, tmdbid))
        return {"poster_path": "/poster-%s.jpg" % tmdbid}

    def get_media_info(self, title, mtype, strict=True):
        self.media_info_calls.append((title, mtype, strict))
        return type("MediaInfo", (), {
            "tmdb_id": 456,
            "poster_path": "https://image.tmdb.org/t/p/w500/douban.jpg"
        })()


class BlockingMedia:
    def __init__(self, entered_event, release_event):
        self.entered_event = entered_event
        self.release_event = release_event
        self.calls = []
        self._lock = threading.Lock()

    def get_tmdb_info(self, mtype, tmdbid):
        with self._lock:
            self.calls.append(tmdbid)
            if len(self.calls) == 2:
                self.entered_event.set()
        self.release_event.wait(1)
        return {"poster_path": "/poster-%s.jpg" % tmdbid}


class FakeFileTransfer:
    def __init__(self):
        self.calls = []

    def get_media_exists_flag(self, mtype, title, year, mediaid):
        self.calls.append((mtype, title, year, mediaid))
        return ("exists-%s" % mediaid, "rss-%s" % mediaid)


class FakeTrakt:
    def get_movie_recommendations(self, page=1, params=None):
        return [{
            "id": 11,
            "title": "Movie",
            "year": "2026",
            "type": "MOV",
            "media_type": "电影",
            "image": "",
            "overview": "Overview",
            "site": "Trakt"
        }]


class RecommendationServiceTest(TestCase):
    def setUp(self):
        locale = using_language("zh-CN")
        locale.__enter__()
        self.addCleanup(locale.__exit__, None, None, None)

    def test_tmdb_combined_chart_keeps_movie_and_show_order_and_drops_people(self):
        from app.media.media import Media
        media = Media.__new__(Media)
        media.trending = Mock()
        media.trending.all_day.return_value = [
            {"id": 8, "media_type": "tv", "name": "Show"},
            {"id": 9, "media_type": "person", "name": "Actor"},
            {"id": 8, "media_type": "movie", "title": "Movie"},
        ]
        media.trending.movie_week.return_value = [{"id": 7, "title": "Film"}]
        media.tv = Mock()
        media.tv.top_rated.return_value = [{"id": 6, "name": "Series"}]
        service = RecommendationService(media_factory=lambda: media, filetransfer_factory=FakeFileTransfer)
        items = service.get_recommend({"type": "TRENDING", "window": "day", "subtype": "all", "page": 2})["Items"]
        self.assertEqual([(row["type"], row["title"]) for row in items], [("TV", "Show"), ("MOV", "Movie")])
        media.trending.all_day.assert_called_once_with(page=2)
        media.trending.all_week.return_value = media.trending.all_day.return_value + [
            {"id": i, "media_type": "movie", "title": str(i)} for i in range(10, 27)]
        page = service.get_recommend({"type": "TRENDING", "subtype": "all"})
        self.assertEqual(len(page["Items"]), 19)
        self.assertTrue(page["more"])
        self.assertEqual(service.get_recommend({"type": "TRENDING", "subtype": "MOV"})["Items"][0]["id"], 7)
        media.trending.movie_week.assert_called_once_with(page=1)
        self.assertEqual(service.get_recommend({"type": "TV", "subtype": "top"})["Items"][0]["type"], "TV")

    def test_trakt_chart_uses_shared_posters_and_library_state_without_personal_recommendations(self):
        trakt = Mock()
        trakt.get_chart.return_value = ([{"id": 10, "type": "TV", "title": "Show", "vote": 8.2}], True)
        service = RecommendationService(media_factory=FakeMedia, trakt_factory=lambda: trakt,
                                        filetransfer_factory=FakeFileTransfer, poster_cache=MemoryPosterCache())
        result = service.get_recommend({"type": "TRAKT", "chart": "watched", "subtype": "show", "page": 7})
        trakt.get_chart.assert_called_once_with("watched", "show", 7)
        trakt.get_show_recommendations.assert_not_called()
        self.assertTrue(result["more"])
        item = result["Items"][0]
        self.assertEqual((item["source"], item["tmdbid"], item["fav"]), ("trakt", 10, "exists-10"))
        self.assertIsNone(item.get("orgid"))  # Missing Trakt IDs must never be replaced by TMDB IDs.
        self.assertTrue(item["image"].endswith("poster-10.jpg"))

    def test_search_reports_library_state_even_for_subscribed_titles(self):
        transfer = Mock()
        transfer.get_media_exists_flag.side_effect = [("1", "subscription"), ("0", "")]
        provider = Mock(return_value=[
            {"id": 456, "title": "Subscribed", "year": "2026", "type": "TV"},
            {"id": 789, "title": "Missing", "type": "MOV"}
        ])
        service = RecommendationService(media_factory=FakeMedia,
                                        search_provider=provider,
                                        filetransfer_factory=lambda: transfer)
        with patch("app.media.recommendation.MediaServer") as server:
            server.return_value.check_item_exists.return_value = True
            cards = service.get_recommend({"type": "SEARCH", "keyword": "test", "source": "tmdb"})["Items"]

        self.assertEqual([card["in_library"] for card in cards], [True, False])
        self.assertEqual(cards[0]["fav"], "1")
        server.return_value.check_item_exists.assert_called_once_with(title="Subscribed", year="2026", tmdbid=456)

    def test_recommendation_poster_cache_uses_stable_dict_type(self):
        dict_helper = FakeDictHelper()
        dict_helper.values[("RecommendationPosterCache", "poster:trakt:电影:123")] = json.dumps({
            "image": "https://image.tmdb.org/t/p/w500/cached.jpg"
        })
        cache = RecommendationPosterCache(dict_helper=dict_helper)

        self.assertEqual(cache.get("poster:trakt:电影:123"), {
            "image": "https://image.tmdb.org/t/p/w500/cached.jpg"
        })

        cache.set("poster:trakt:电影:456", {
            "image": "https://image.tmdb.org/t/p/w500/new.jpg"
        })

        self.assertEqual(dict_helper.set_calls[0][0], "RecommendationPosterCache")

    def test_trakt_items_are_standardized_and_poster_result_is_persisted(self):
        media = FakeMedia()
        cache = MemoryPosterCache()
        service = RecommendationService(media_factory=lambda: media,
                                        poster_cache=cache,
                                        max_workers=1)

        cards = service.normalize_items([{
            "id": 123,
            "title": "Movie",
            "year": "2026",
            "type": "MOV",
            "media_type": "电影",
            "image": "https://trakt.example/poster.jpg",
            "overview": "Overview",
            "site": "Trakt"
        }], source="trakt")

        self.assertEqual(cards[0]["source"], "trakt")
        self.assertEqual(cards[0]["source_id"], "123")
        self.assertEqual(cards[0]["source_image"], "https://trakt.example/poster.jpg")
        self.assertEqual(cards[0]["tmdbid"], 123)
        self.assertEqual(cards[0]["image"], "https://image.tmdb.org/t/p/w500/poster-123.jpg")
        self.assertEqual(media.tmdb_info_calls, [(MediaType.MOVIE, 123)])
        self.assertEqual(cache.values["poster:zh-CN:trakt:电影:123"]["image"], cards[0]["image"])

    def test_persisted_poster_cache_is_used_without_calling_tmdb(self):
        media = FakeMedia()
        cache = MemoryPosterCache({
            "poster:zh-CN:trakt:电影:123": {
                "image": "https://image.tmdb.org/t/p/w500/cached.jpg",
                "tmdbid": 123,
                "detail_hydrated": True
            }
        })
        service = RecommendationService(media_factory=lambda: media,
                                        poster_cache=cache,
                                        max_workers=1)

        cards = service.normalize_items([{
            "id": 123,
            "title": "Movie",
            "year": "2026",
            "type": "MOV",
            "media_type": "电影",
            "image": "",
            "overview": "",
            "site": "Trakt"
        }], source="trakt")

        self.assertEqual(cards[0]["image"], "https://image.tmdb.org/t/p/w500/cached.jpg")
        self.assertEqual(media.tmdb_info_calls, [])

    def test_cached_trakt_detail_can_upgrade_external_ratings_without_tmdb_call(self):
        media = FakeMedia()
        cache = MemoryPosterCache({
            "poster:zh-CN:trakt:电影:123": {
                "image": "https://image.tmdb.org/t/p/w500/cached.jpg",
                "backdrop": "https://image.tmdb.org/t/p/original/cached.jpg",
                "tmdbid": 123,
                "imdbid": "tt1234567",
                "ratings": [{
                    "source": "tmdb",
                    "label": "TMDB",
                    "value": 7.3,
                    "max": 10,
                    "display": "7.3"
                }, {
                    "source": "rotten_tomatoes",
                    "label": "RT",
                    "value": 86,
                    "max": 100,
                    "display": "86%"
                }],
                "detail_hydrated": True
            }
        })
        service = RecommendationService(
            media_factory=lambda: media,
            poster_cache=cache,
            max_workers=1,
            ratings_provider=lambda imdbid, mtype: [{
                "source": "rotten_tomatoes",
                "label": "RT",
                "value": 86,
                "max": 100,
                "display": "86%"
            }]
        )

        cards = service.normalize_items([{
            "id": 123,
            "title": "Movie",
            "year": "2026",
            "type": "MOV",
            "media_type": "电影",
            "image": "",
            "overview": "",
            "site": "Trakt"
        }], source="trakt")

        self.assertEqual(media.tmdb_info_calls, [])
        self.assertEqual(cards[0]["ratings"], [
            {
                "source": "tmdb",
                "label": "TMDB",
                "value": 7.3,
                "max": 10,
                "display": "7.3"
            },
            {
                "source": "rotten_tomatoes",
                "label": "RT",
                "value": 86.0,
                "max": 100,
                "display": "86%"
            }
        ])
        self.assertTrue(cache.values["poster:zh-CN:trakt:电影:123"]["external_ratings_hydrated"])

    def test_trakt_poster_hydration_can_skip_external_ratings(self):
        media = FakeMedia()
        cache = MemoryPosterCache({
            "poster:zh-CN:trakt:电影:123": {
                "image": "https://image.tmdb.org/t/p/w500/cached.jpg",
                "backdrop": "https://image.tmdb.org/t/p/original/cached.jpg",
                "tmdbid": 123,
                "imdbid": "tt1234567",
                "ratings": [{
                    "source": "tmdb",
                    "label": "TMDB",
                    "value": 7.3,
                    "max": 10,
                    "display": "7.3"
                }],
                "detail_hydrated": True
            }
        })
        calls = []
        service = RecommendationService(
            media_factory=lambda: media,
            poster_cache=cache,
            max_workers=1,
            hydrate_external_ratings=False,
            ratings_provider=lambda imdbid, mtype: calls.append((imdbid, mtype)) or [{
                "source": "rotten_tomatoes",
                "label": "RT",
                "value": 86,
                "max": 100,
                "display": "86%"
            }]
        )

        cards = service.normalize_items([{
            "id": 123,
            "title": "Movie",
            "year": "2026",
            "type": "MOV",
            "media_type": "电影",
            "image": "",
            "overview": "",
            "site": "Trakt"
        }], source="trakt")

        self.assertEqual(calls, [])
        self.assertEqual(cards[0]["ratings"], [{
            "source": "tmdb",
            "label": "TMDB",
            "value": 7.3,
            "max": 10,
            "display": "7.3"
        }])
        self.assertNotIn("external_ratings_hydrated", cache.values["poster:zh-CN:trakt:电影:123"])

    def test_trakt_list_hydration_can_defer_tmdb_detail(self):
        media = FakeMedia()
        service = RecommendationService(media_factory=lambda: media,
                                        poster_cache=MemoryPosterCache(),
                                        max_workers=1,
                                        hydrate_external_ratings=False,
                                        hydrate_tmdb_details=False)

        cards = service.normalize_items([{
            "id": 123,
            "title": "Movie",
            "year": "2026",
            "type": "MOV",
            "media_type": "电影",
            "image": "https://trakt.example/poster.jpg",
            "overview": "Overview",
            "site": "Trakt"
        }], source="trakt")

        self.assertEqual(cards[0]["image"], "https://trakt.example/poster.jpg")
        self.assertEqual(cards[0]["tmdbid"], 123)
        self.assertEqual(media.tmdb_info_calls, [])
        self.assertEqual(cards[0]["ratings"], [])

    def test_trakt_mobile_list_ignores_cached_external_ratings_when_detail_is_deferred(self):
        media = FakeMedia()
        cache = MemoryPosterCache({
            "poster:zh-CN:trakt:电影:123": {
                "image": "https://image.tmdb.org/t/p/w500/cached.jpg",
                "backdrop": "https://image.tmdb.org/t/p/original/cached.jpg",
                "tmdbid": 123,
                "imdbid": "tt1234567",
                "ratings": [{
                    "source": "tmdb",
                    "label": "TMDB",
                    "value": 7.3,
                    "max": 10,
                    "display": "7.3",
                    "url": "https://www.themoviedb.org/movie/123"
                }, {
                    "source": "rotten_tomatoes",
                    "label": "RT",
                    "value": 86,
                    "max": 100,
                    "display": "86%"
                }, {
                    "source": "metacritic",
                    "label": "MC",
                    "value": 71,
                    "max": 100,
                    "display": "71%"
                }],
                "detail_hydrated": True,
                "external_ratings_hydrated": True
            }
        })
        service = RecommendationService(media_factory=lambda: media,
                                        poster_cache=cache,
                                        max_workers=1,
                                        hydrate_external_ratings=False,
                                        hydrate_tmdb_details=False)

        cards = service.normalize_items([{
            "id": 123,
            "title": "Movie",
            "year": "2026",
            "type": "MOV",
            "media_type": "电影",
            "image": "",
            "overview": "",
            "site": "Trakt"
        }], source="trakt")

        self.assertEqual(media.tmdb_info_calls, [])
        self.assertEqual(cards[0]["ratings"], [{
            "source": "tmdb",
            "label": "TMDB",
            "value": 7.3,
            "max": 10,
            "display": "7.3",
            "url": "https://www.themoviedb.org/movie/123"
        }])

    def test_legacy_poster_cache_is_upgraded_without_replacing_cached_image(self):
        media = FakeMedia()

        def get_tmdb_info(mtype, tmdbid):
            media.tmdb_info_calls.append((mtype, tmdbid))
            return {
                "poster_path": "/poster-%s.jpg" % tmdbid,
                "backdrop_path": "/backdrop-%s.jpg" % tmdbid,
                "vote_average": 7.3
            }

        media.get_tmdb_info = get_tmdb_info
        cache = MemoryPosterCache({
            "poster:zh-CN:trakt:电影:123": {
                "image": "https://image.tmdb.org/t/p/w500/cached.jpg",
                "tmdbid": 123
            }
        })
        service = RecommendationService(media_factory=lambda: media,
                                        poster_cache=cache,
                                        max_workers=1)

        cards = service.normalize_items([{
            "id": 123,
            "title": "Movie",
            "year": "2026",
            "type": "MOV",
            "media_type": "电影",
            "image": "",
            "overview": "",
            "site": "Trakt"
        }], source="trakt")

        self.assertEqual(cards[0]["image"], "https://image.tmdb.org/t/p/w500/cached.jpg")
        self.assertEqual(cards[0]["backdrop"], "https://image.tmdb.org/t/p/original/backdrop-123.jpg")
        self.assertEqual(cards[0]["ratings"], [{
            "source": "tmdb",
            "label": "TMDB",
            "value": 7.3,
            "max": 10,
            "display": "7.3",
            "url": "https://www.themoviedb.org/movie/123"
        }])
        self.assertEqual(media.tmdb_info_calls, [(MediaType.MOVIE, 123)])
        self.assertTrue(cache.values["poster:zh-CN:trakt:电影:123"]["detail_hydrated"])
        self.assertEqual(cache.values["poster:zh-CN:trakt:电影:123"]["image"],
                         "https://image.tmdb.org/t/p/w500/cached.jpg")

    def test_cache_failure_does_not_block_tmdb_poster_hydration(self):
        media = FakeMedia()
        service = RecommendationService(media_factory=lambda: media,
                                        poster_cache=FailingPosterCache(),
                                        max_workers=1)

        cards = service.normalize_items([{
            "id": 123,
            "title": "Movie",
            "year": "2026",
            "type": "MOV",
            "media_type": "电影",
            "image": "",
            "overview": "",
        }], source="trakt")

        self.assertEqual(cards[0]["image"], "https://image.tmdb.org/t/p/w500/poster-123.jpg")
        self.assertEqual(media.tmdb_info_calls, [(MediaType.MOVIE, 123)])

    def test_douban_items_fall_back_to_proxy_when_tmdb_match_missing(self):
        media = FakeMedia()
        media.get_media_info = lambda *args, **kwargs: None
        service = RecommendationService(media_factory=lambda: media,
                                        poster_cache=MemoryPosterCache(),
                                        max_workers=1)

        cards = service.normalize_items([{
            "id": "DB:1",
            "title": "Douban Movie",
            "year": "2026",
            "type": "MOV",
            "media_type": "电影",
            "image": "https://img3.doubanio.com/view/photo/m_ratio_poster/public/p2932533733.webp",
            "overview": ""
        }], source="douban")

        self.assertTrue(cards[0]["image"].startswith("/douban/image?url="))
        self.assertEqual(cards[0]["source"], "douban")
        self.assertEqual(cards[0]["source_id"], "DB:1")

    def test_uncached_poster_hydration_runs_concurrently(self):
        entered_event = threading.Event()
        release_event = threading.Event()
        media = BlockingMedia(entered_event=entered_event,
                              release_event=release_event)
        service = RecommendationService(media_factory=lambda: media,
                                        poster_cache=MemoryPosterCache(),
                                        max_workers=2)

        result = []
        worker = threading.Thread(target=lambda: result.extend(service.normalize_items([
            {"id": 101, "title": "A", "year": "2026", "type": "MOV", "media_type": "电影", "image": ""},
            {"id": 102, "title": "B", "year": "2026", "type": "MOV", "media_type": "电影", "image": ""},
        ], source="trakt")))
        worker.start()

        self.assertTrue(entered_event.wait(0.5))
        release_event.set()
        worker.join(1)
        self.assertFalse(worker.is_alive())
        self.assertEqual([item["tmdbid"] for item in result], [101, 102])

    def test_get_recommend_fetches_standardizes_and_appends_library_state(self):
        filetransfer = FakeFileTransfer()
        service = RecommendationService(
            trakt_factory=FakeTrakt,
            media_factory=FakeMedia,
            filetransfer_factory=lambda: filetransfer,
            poster_cache=MemoryPosterCache(),
            max_workers=1
        )

        result = service.get_recommend({
            "type": "TRAKT",
            "subtype": "movie",
            "page": 1,
            "params": {}
        })

        self.assertEqual(result["code"], 0)
        self.assertEqual(result["Items"][0]["fav"], "exists-11")
        self.assertEqual(result["Items"][0]["rssid"], "rss-11")
        self.assertEqual(filetransfer.calls, [("MOV", "Movie", "2026", 11)])
