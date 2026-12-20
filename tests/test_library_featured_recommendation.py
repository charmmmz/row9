import datetime
from pathlib import Path
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import patch

from app.media.library_recommendation import (
    LIBRARY_RECOMMENDATION_DETAIL_TTL,
    LibraryRecommendationCache,
    LibraryRecommendationService,
)
from app.media.ratings import build_rating
from app.mediaserver.client.emby import Emby
from app.mediaserver.client.jellyfin import Jellyfin
from app.utils.types import MediaServerType
from web.action import WebAction


FIXED_NOW = datetime.datetime(2026, 7, 27, 12, 0, 0).timestamp()


class FakeCache:
    def __init__(self):
        self.daily = {}
        self.recent = {}
        self.details = {}

    def get_daily(self, scope, day):
        return self.daily.get((scope, day))

    def set_daily(self, scope, day, payload):
        self.daily[(scope, day)] = payload
        return True

    def get_recent(self, scope):
        return self.recent.get(scope, [])

    def remember(self, scope, day, item_id):
        self.recent.setdefault(scope, []).insert(0, {
            "day": day,
            "item_id": str(item_id)
        })
        return True

    def get_detail(self, server_type, item_id):
        return self.details.get((server_type, str(item_id)))

    def set_detail(self, server_type, item_id, detail):
        self.details[(server_type, str(item_id))] = detail
        return True


class RecordingDictHelper:
    def __init__(self):
        self.get_calls = []
        self.set_calls = []

    def get(self, dtype, key):
        self.get_calls.append((dtype, key))
        return ""

    def set(self, dtype, key, value, note=""):
        self.set_calls.append((dtype, key, value, note))
        return True


class FakeMediaServer:
    def __init__(self, candidates, history=None):
        self.candidates = candidates
        self.history = history or []
        self.calls = []
        self.library_version = "2026-07-27 10:00:00"

    @staticmethod
    def get_type():
        return MediaServerType.EMBY

    def get_library_recommendation_data(self, user_id=None):
        self.calls.append(user_id)
        return {
            "candidates": self.candidates,
            "history": self.history
        }

    def get_mediasync_status(self):
        return {"time": self.library_version}

    @staticmethod
    def get_web_item_url(item_id):
        return (
            "https://emby.example.com/web/index.html"
            "#!/item?id=%s&serverId=server-1" % item_id
        )


class FakeMedia:
    @staticmethod
    def get_tmdb_info(mtype, tmdbid, language=None, chinese=True):
        return {
            "poster_path": "/poster-%s.jpg" % tmdbid,
            "backdrop_path": "/backdrop-%s.jpg" % tmdbid,
            "vote_average": 8.1,
            "external_ids": {"imdb_id": "tt%s" % tmdbid}
        }


def movie(item_id, **overrides):
    payload = {
        "id": item_id,
        "title": "电影%s" % item_id,
        "original_title": "",
        "year": 2026,
        "overview": "简介",
        "genres": ["科幻"],
        "community_rating": 8.0,
        "critic_rating": 80,
        "date_created": "2026-07-26T12:00:00Z",
        "tmdbid": str(item_id),
        "imdbid": "tt%s" % item_id,
        "runtime_ticks": 72000000000,
        "is_favorite": False,
        "played": False,
        "playback_position_ticks": 0
    }
    payload.update(overrides)
    return payload


class LibraryRecommendationServiceTest(TestCase):
    def setUp(self):
        LibraryRecommendationCache.clear_detail_memory()

    def service(self, candidates, history=None, cache=None):
        return LibraryRecommendationService(
            media_server=FakeMediaServer(candidates, history),
            media=FakeMedia(),
            ratings_provider=lambda imdbid, media_type: [
                build_rating("imdb", 8.4)
            ],
            cache=cache or FakeCache(),
            now=lambda: FIXED_NOW,
            pool_size=20
        )

    def test_rank_excludes_watched_but_includes_in_progress_movies(self):
        candidates = [
            movie("watched", played=True, community_rating=10),
            movie("progress", playback_position_ticks=100, community_rating=10),
            movie("missing-overview", overview=""),
            movie("science"),
            movie("drama", genres=["剧情"], community_rating=9.0,
                  date_created="2020-01-01T00:00:00Z")
        ]
        history = [
            movie("history-%s" % index, genres=["科幻"])
            for index in range(10)
        ]

        ranked = self.service(candidates, history).rank_candidates(
            candidates,
            history,
            seed="test"
        )

        self.assertEqual(ranked[0]["id"], "progress")
        self.assertEqual(
            {item["id"] for item in ranked},
            {"progress", "science", "drama"}
        )
        self.assertEqual(ranked[0]["reason"], "继续观看")
        self.assertEqual(
            next(item for item in ranked if item["id"] == "science")["reason"],
            "科幻片"
        )

    def test_reason_prefers_specific_genre_over_generic_drama(self):
        candidates = [
            movie("crime", genres=["Drama", "Crime"])
        ]
        history = [
            movie("history-%s" % index, genres=["Drama", "Crime"])
            for index in range(10)
        ]

        ranked = self.service(candidates, history).rank_candidates(
            candidates,
            history,
            seed="test"
        )

        self.assertEqual(ranked[0]["reason"], "犯罪片")
        self.assertNotIn("Drama", ranked[0]["reason"])

    def test_daily_pool_is_reused_and_offset_changes_movie(self):
        cache = FakeCache()
        media_server = FakeMediaServer([
            movie("1", community_rating=9.0),
            movie("2", community_rating=8.5)
        ], [movie("history", genres=["科幻"])])
        service = LibraryRecommendationService(
            media_server=media_server,
            media=FakeMedia(),
            ratings_provider=lambda imdbid, media_type: [
                build_rating("imdb", 8.4)
            ],
            cache=cache,
            now=lambda: FIXED_NOW,
            pool_size=20
        )

        first = service.get_featured_movie(user_id="user-1", offset=0)
        second = service.get_featured_movie(user_id="user-1", offset=1)

        self.assertEqual(first["code"], 0)
        self.assertEqual(second["code"], 0)
        self.assertNotEqual(first["data"]["id"], second["data"]["id"])
        self.assertEqual(media_server.calls, ["user-1"])
        self.assertTrue(first["personalized"])
        self.assertTrue(first["data"]["backdrop_proxy"].startswith("/tmdb/image?url="))
        self.assertEqual(first["data"]["media_server"], "emby")
        self.assertEqual(
            first["data"]["media_server_url"],
            "https://emby.example.com/web/index.html"
            "#!/item?id=%s&serverId=server-1" % first["data"]["id"]
        )
        self.assertEqual(
            [rating["source"] for rating in first["data"]["ratings"]],
            ["tmdb", "imdb"]
        )

    def test_daily_pool_limits_in_progress_movies_to_one_in_four(self):
        candidates = [
            movie("progress-%s" % index,
                  playback_position_ticks=100,
                  community_rating=10)
            for index in range(8)
        ] + [
            movie("fresh-%s" % index, community_rating=7)
            for index in range(8)
        ]
        service = self.service(candidates)

        results = [
            service.get_featured_movie(user_id="user-1", offset=index)
            for index in range(4)
        ]
        ids = [result["data"]["id"] for result in results]

        self.assertTrue(all(
            item_id.startswith("fresh-")
            for item_id in ids[:3]
        ))
        self.assertTrue(ids[3].startswith("progress-"))
        self.assertEqual(results[3]["data"]["reason"], "继续观看")

    def test_previous_featured_skips_missing_art_in_reverse_order(self):
        cache = FakeCache()
        service = self.service([movie("1"), movie("2"), movie("3")], cache=cache)
        service.get_featured_movie()
        pool = next(iter(cache.daily.values()))["items"]
        cache.set_detail("Emby", pool[1]["id"], {"backdrop": ""})

        result = service.get_featured_movie(offset=1, direction=-1)

        self.assertEqual(result["index"], 0)
        self.assertEqual(result["data"]["id"], pool[0]["id"])

    def test_recent_daily_pick_is_suppressed_for_new_day(self):
        cache = FakeCache()
        scope = "emby:user-1"
        cache.recent[scope] = [{
            "day": "2026-07-26",
            "item_id": "1"
        }]
        service = self.service([
            movie("1", community_rating=10),
            movie("2", community_rating=8)
        ], cache=cache)

        result = service.get_featured_movie(user_id="user-1")

        self.assertEqual(result["code"], 0)
        self.assertEqual(result["data"]["id"], "2")

    def test_empty_user_uses_non_personalized_library_selection(self):
        media_server = FakeMediaServer([movie("1")])
        service = LibraryRecommendationService(
            media_server=media_server,
            media=FakeMedia(),
            ratings_provider=lambda *_: [],
            cache=FakeCache(),
            now=lambda: FIXED_NOW
        )

        result = service.get_featured_movie(user_id="")

        self.assertEqual(result["code"], 0)
        self.assertFalse(result["personalized"])
        self.assertEqual(media_server.calls, [None])

    def test_library_sync_version_invalidates_daily_pool(self):
        media_server = FakeMediaServer([movie("1")])
        service = LibraryRecommendationService(
            media_server=media_server,
            media=FakeMedia(),
            ratings_provider=lambda *_: [],
            cache=FakeCache(),
            now=lambda: FIXED_NOW
        )

        first = service.get_featured_movie(user_id="user-1")
        media_server.library_version = "2026-07-27 11:00:00"
        second = service.get_featured_movie(user_id="user-1")

        self.assertEqual(first["code"], 0)
        self.assertEqual(second["code"], 0)
        self.assertEqual(media_server.calls, ["user-1", "user-1"])

    def test_featured_movie_uses_configured_language_and_retains_original_title(self):
        class TmdbGenre:
            def __init__(self, name):
                self.name = name

            def get(self, key):
                return self.name if key == "name" else None

            def __str__(self):
                return "{'id': 18, 'name': '%s'}" % self.name

        class LocalizedMedia:
            def __init__(self):
                self.calls = []
                self.tmdb = SimpleNamespace(language="en-US")

            def get_tmdb_info(self, mtype, tmdbid, language=None, chinese=True):
                self.calls.append((language, chinese))
                if self.tmdb.language == "zh-CN":
                    return {
                        "title": "大红灯笼高高挂",
                        "overview": "民国年间，颂莲嫁入陈府。",
                        "backdrop_path": "/backdrop.jpg",
                        "genres": [TmdbGenre("剧情")]
                    }
                return {
                    "original_language": "zh",
                    "original_title": "大红灯笼高高挂",
                    "title": "Raise the Red Lantern",
                    "overview": "English overview",
                    "genres": [TmdbGenre("Drama")],
                    "poster_path": "/poster.jpg",
                    "backdrop_path": "/backdrop.jpg",
                    "vote_average": 8.1,
                    "external_ids": {"imdb_id": "tt0101640"}
                }

        media = LocalizedMedia()
        service = LibraryRecommendationService(
            media_server=FakeMediaServer([
                movie(
                    "1",
                    tmdbid="10404",
                    title="Raise the Red Lantern",
                    overview="English library overview",
                    genres=["Drama"]
                )
            ]),
            media=media,
            ratings_provider=lambda *_: [],
            cache=FakeCache(),
            now=lambda: FIXED_NOW
        )

        result = service.get_featured_movie()

        self.assertEqual(result["data"]["title"], "Raise the Red Lantern")
        self.assertEqual(result["data"]["original_title"], "大红灯笼高高挂")
        self.assertEqual(result["data"]["overview"], "English overview")
        self.assertEqual(result["data"]["genres"], ["Drama"])
        self.assertEqual(media.calls, [(None, True)])

        media.tmdb.language = "zh-CN"
        translated = service.get_featured_movie()["data"]
        self.assertEqual(translated["title"], "大红灯笼高高挂")
        self.assertEqual(translated["genres"], ["剧情"])
        self.assertEqual(media.calls, [(None, True), (None, True)])

    def test_jellyfin_uses_library_fields_and_rechecks_a_changed_etag(self):
        server = FakeMediaServer([movie("1", title="自定片名", overview="本地简介", etag="v1")])
        server.get_type = lambda: MediaServerType.JELLYFIN
        media = FakeMedia()
        cache = FakeCache()
        service = LibraryRecommendationService(media_server=server, media=media, cache=cache,
                                               now=lambda: FIXED_NOW, ratings_provider=lambda *_: [])
        online = {**media.get_tmdb_info(None, 1), "title": "Online", "overview": "External",
                  "original_title": "Original", "genres": [{"name": "Drama"}]}
        with patch.object(media, "get_tmdb_info", return_value=online) as fetch:
            result = service.get_featured_movie()["data"]
            self.assertEqual(result["title"], "自定片名")
            self.assertEqual(result["overview"], "本地简介")
            self.assertEqual(result["genres"], ["科幻"])
            self.assertEqual(result["original_title"], "Original")
            service.get_featured_movie()
            fetch.assert_called_once()
            server.candidates[0].update(etag="v2", overview="修订简介")
            server.library_version = "2026-07-27 11:00:00"
            self.assertEqual(service.get_featured_movie()["data"]["overview"], "修订简介")
            self.assertEqual(fetch.call_count, 2)

    def test_detail_cache_is_shared_in_memory_without_database_writes(self):
        now = [FIXED_NOW]
        dict_helper = RecordingDictHelper()
        first_cache = LibraryRecommendationCache(
            dict_helper=dict_helper,
            now=lambda: now[0]
        )
        second_cache = LibraryRecommendationCache(
            dict_helper=dict_helper,
            now=lambda: now[0]
        )

        self.assertTrue(first_cache.set_detail(
            "Emby",
            "movie-1",
            {"title": "内存缓存"}
        ))
        self.assertEqual(
            second_cache.get_detail("Emby", "movie-1"),
            {"title": "内存缓存"}
        )
        self.assertEqual(dict_helper.get_calls, [])
        self.assertEqual(dict_helper.set_calls, [])

        first_cache.set_detail("Jellyfin", "movie-1", {"etag": "new", "title": "本地片名"})
        now[0] += LIBRARY_RECOMMENDATION_DETAIL_TTL + 1
        self.assertIsNone(second_cache.get_detail("Emby", "movie-1"))
        self.assertEqual(second_cache.get_detail("Jellyfin", "movie-1")["title"], "本地片名")

    def test_mobile_featured_contract_flattens_item_for_api_envelope(self):
        featured = {
            "code": 0,
            "personalized": True,
            "index": 2,
            "total": 20,
            "data": {
                "id": "movie-1",
                "tmdbid": "10404",
                "title": "大红灯笼高高挂"
            }
        }

        with patch.object(
            WebAction,
            "get_library_featured_movie",
            return_value=featured
        ):
            result = WebAction.get_mobile_library_featured({"offset": 2})

        self.assertEqual(result, {
            "code": 0,
            "personalized": True,
            "index": 2,
            "total": 20,
            "item": featured["data"]
        })

    def test_mobile_featured_preserves_service_error(self):
        expected = {"code": 1, "msg": "当前媒体服务器暂不支持馆内电影推荐"}

        with patch.object(
            WebAction,
            "get_library_featured_movie",
            return_value=expected
        ):
            result = WebAction.get_mobile_library_featured({"offset": 0})

        self.assertEqual(result, expected)


class FakeResponse:
    def __init__(self, payload, status_code=200):
        self._payload = payload
        self.status_code = status_code

    def json(self):
        return self._payload

    def __bool__(self):
        return self.status_code < 400


class FakeRequest:
    def __init__(self, responses):
        self.responses = list(responses)
        self.calls = []
        self.post_calls = []

    def get_res(self, url, params=None):
        self.calls.append((url, params or {}))
        return self.responses.pop(0)

    def post_res(self, url, params=None, json=None, **kwargs):
        self.post_calls.append((url, params or {}, json or {}))
        return self.responses.pop(0)


class JellyfinFamilyRecommendationAdapterTest(TestCase):
    item = {
        "Id": "movie-1",
        "Name": "电影",
        "OriginalTitle": "Movie",
        "ProductionYear": 2026,
        "Overview": "简介",
        "Genres": ["剧情"],
        "CommunityRating": 8.2,
        "CriticRating": 75,
        "DateCreated": "2026-07-26T12:00:00Z",
        "ProviderIds": {"Tmdb": "10", "Imdb": "tt10"},
        "RunTimeTicks": 72000000000,
        "UserData": {
            "Played": False,
            "IsFavorite": True,
            "PlaybackPositionTicks": 0
        }
    }

    def test_emby_returns_user_scoped_candidates_and_history(self):
        request = FakeRequest([
            FakeResponse({"Items": [self.item]}),
            FakeResponse({"Items": [self.item]})
        ])
        client = Emby.__new__(Emby)
        client._host = "http://emby/"
        client._apikey = "key"

        with patch("app.mediaserver.client.emby.RequestUtils",
                   return_value=request):
            result = client.get_library_recommendation_data("user-1")

        self.assertEqual(result["candidates"][0]["tmdbid"], "10")
        self.assertTrue(result["candidates"][0]["is_favorite"])
        self.assertEqual(len(result["history"]), 1)
        self.assertEqual(
            request.calls[0][0],
            "http://emby/emby/Users/user-1/Items"
        )
        self.assertEqual(request.calls[1][1]["Filters"], "IsPlayed")

    def test_jellyfin_returns_global_candidates_without_history(self):
        request = FakeRequest([
            FakeResponse({"Items": [dict(self.item, Etag="a1")]})
        ])
        client = Jellyfin.__new__(Jellyfin)
        client._host = "http://jellyfin/"
        client._apikey = "key"

        with patch("app.mediaserver.client.jellyfin.RequestUtils",
                   return_value=request) as request_utils:
            result = client.get_library_recommendation_data()

        authorization = request_utils.call_args.kwargs["headers"]["Authorization"]
        self.assertTrue(authorization.startswith('MediaBrowser '))
        self.assertIn('Token="key"', authorization)
        self.assertEqual(len(result["candidates"]), 1)
        self.assertEqual(result["history"], [])
        self.assertEqual(request.calls[0][0], "http://jellyfin/Items")
        self.assertNotIn("api_key", request.calls[0][1])
        self.assertFalse(request.calls[0][1]["EnableUserData"])
        self.assertEqual(
            set(request.calls[0][1]["Fields"].split(",")),
            {"Overview", "DateCreated", "Genres", "ProviderIds", "OriginalTitle", "Etag"}
        )
        self.assertEqual(result["candidates"][0]["etag"], "a1")
        self.assertEqual(result["candidates"][0]["runtime_ticks"], 72000000000)
        self.assertEqual(result["candidates"][0]["community_rating"], 8.2)

    def test_jellyfin_builds_browser_link_using_external_address_or_server(self):
        client = Jellyfin.__new__(Jellyfin)
        client._host = "http://jellyfin:8096/"
        client._client_config = {
            "web_host": "https://media.example.com/jellyfin/web/index.html?api_key=secret#/home"
        }

        self.assertEqual(
            client.get_web_item_url("movie-1"),
            "https://media.example.com/jellyfin/web/index.html#/details?id=movie-1"
        )
        client._client_config = {}
        self.assertEqual(
            client.get_web_item_url("movie-1"),
            "http://jellyfin:8096/web/index.html#/details?id=movie-1"
        )
        client._client_config = {"web_host": "https://user:secret@media.example.com"}
        self.assertEqual(client.get_web_item_url("movie-1"), "")

    def test_recommendation_user_id_rejects_path_characters(self):
        client = Emby.__new__(Emby)
        client._host = "http://emby/"
        client._apikey = "key"

        with self.assertRaises(ValueError):
            client.get_library_recommendation_data("../admin")

    def test_emby_builds_external_web_item_url_without_api_key(self):
        request = FakeRequest([
            FakeResponse({"Id": "server-1"})
        ])
        client = Emby.__new__(Emby)
        client._host = "http://emby:8096/"
        client._apikey = "secret-key"
        client._server_id = None
        client._client_config = {
            "host": "http://emby:8096",
            "web_host": "https://emby.example.com/web/index.html#!/home",
            "api_key": "secret-key"
        }

        with patch("app.mediaserver.client.emby.RequestUtils",
                   return_value=request):
            url = client.get_web_item_url("movie-1")

        self.assertEqual(
            url,
            "https://emby.example.com/web/index.html"
            "#!/item?id=movie-1&serverId=server-1"
        )
        self.assertNotIn("secret-key", url)
        self.assertEqual(
            request.calls[0][0],
            "http://emby:8096/emby/System/Info/Public"
        )

    def test_emby_web_item_url_rejects_embedded_credentials(self):
        client = Emby.__new__(Emby)
        client._host = "http://emby:8096/"
        client._server_id = None
        client._client_config = {
            "web_host": "https://user:password@emby.example.com"
        }

        self.assertEqual(client.get_web_item_url("movie-1"), "")

    def test_emby_adds_unwatched_movie_to_continue_without_losing_favorite(self):
        request = FakeRequest([
            FakeResponse({
                "Id": "movie-1",
                "Type": "Movie",
                "RunTimeTicks": 72000000000,
                "UserData": {
                    "Played": False,
                    "PlaybackPositionTicks": 0,
                    "PlayCount": 0,
                    "IsFavorite": True
                }
            }),
            FakeResponse([
                {
                    "LibraryOptions": {
                        "MinResumePct": 3,
                        "MaxResumePct": 90
                    }
                }
            ]),
            FakeResponse({}, status_code=204)
        ])
        client = Emby.__new__(Emby)
        client._host = "http://emby/"
        client._apikey = "key"

        with patch("app.mediaserver.client.emby.RequestUtils",
                   return_value=request):
            result = client.add_to_continue_watching(
                user_id="user-1",
                item_id="movie-1"
            )

        self.assertEqual(result["code"], 0)
        self.assertTrue(result["added"])
        self.assertEqual(result["played_percentage"], 3.5)
        self.assertEqual(len(request.post_calls), 1)
        self.assertEqual(
            request.post_calls[0][0],
            "http://emby/emby/Users/user-1/Items/movie-1/UserData"
            "?api_key=key"
        )
        self.assertEqual(request.post_calls[0][1], {})
        payload = request.post_calls[0][2]
        self.assertTrue(payload["IsFavorite"])
        self.assertFalse(payload["Played"])
        self.assertEqual(payload["PlaybackPositionTicks"], 2520000000)

    def test_emby_keeps_existing_continue_position(self):
        request = FakeRequest([
            FakeResponse({
                "Id": "movie-1",
                "Type": "Movie",
                "RunTimeTicks": 72000000000,
                "UserData": {
                    "Played": False,
                    "PlaybackPositionTicks": 123456
                }
            })
        ])
        client = Emby.__new__(Emby)
        client._host = "http://emby/"
        client._apikey = "key"

        with patch("app.mediaserver.client.emby.RequestUtils",
                   return_value=request):
            result = client.add_to_continue_watching(
                user_id="user-1",
                item_id="movie-1"
            )

        self.assertEqual(result["code"], 0)
        self.assertTrue(result["already"])
        self.assertEqual(result["position_ticks"], 123456)
        self.assertEqual(request.post_calls, [])


class LibraryFeaturedUiContractTest(TestCase):
    root = Path(__file__).resolve().parents[1]

    def test_mobile_api_exposes_featured_library_movie(self):
        api = (self.root / "web/apiv1.py").read_text()
        action = (self.root / "web/action.py").read_text()

        self.assertIn("@mobile.route('/home/featured')", api)
        self.assertIn("@mobile.route('/home/featured/continue')", api)
        self.assertIn("cmd='get_mobile_library_featured'", api)
        self.assertIn("cmd='add_library_featured_to_continue'", api)
        self.assertIn('"get_mobile_library_featured": self.get_mobile_library_featured', action)

    def test_emby_settings_expose_browser_reachable_web_host(self):
        from app.conf import ModuleConf

        config = ModuleConf.MEDIASERVER_CONF["emby"]["config"]

        self.assertIn("web_host", config)
        self.assertFalse(config["web_host"]["required"])
        self.assertIn("浏览器", config["web_host"]["tooltip"])
