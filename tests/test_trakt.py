# -*- coding: utf-8 -*-

import time
from unittest import TestCase
from unittest.mock import Mock, patch

from app.media.trakt import Trakt
from web.action import WebAction


class FakeResponse:
    def __init__(self, status_code=200, payload=None):
        self.status_code = status_code
        self._payload = payload or {}

    def json(self):
        return self._payload


class FakeRequest:
    def __init__(self, post_response=None, get_response=None):
        self.post_response = post_response
        self.get_response = get_response
        self.posts = []
        self.gets = []

    def post_res(self, url, json=None, **kwargs):
        self.posts.append({"url": url, "json": json, "kwargs": kwargs})
        return self.post_response

    def get_res(self, url, params=None, **kwargs):
        self.gets.append({"url": url, "params": params, "kwargs": kwargs})
        return self.get_response


class TraktClientTest(TestCase):
    def test_public_chart_shapes_pagination_and_no_personal_credentials(self):
        for kind, code in (("movie", "MOV"), ("show", "TV")):
            for chart, path in (("popular", "popular"), ("trending", "trending"), ("watched", "watched/weekly")):
                with self.subTest(kind=kind, chart=chart):
                    items = [{"title": "A", "ids": {}}, {"title": "B", "ids": {"tmdb": 90}}]
                    payload = items if chart == "popular" else [{kind: item} for item in items]
                    response = FakeResponse(payload=payload)
                    response.headers = {"X-Pagination-Page-Count": "3"}
                    client = Trakt(config={"client_id": "public", "access_token": "private"})
                    with patch("app.media.trakt.RequestUtils") as http:
                        http.return_value.get_res.return_value = response
                        cards, more = client.get_chart(chart, kind, 2)
                        headers = http.call_args.kwargs["headers"]
                        self.assertNotIn("Authorization", headers)
                        self.assertEqual(headers["trakt-api-key"], "public")
                        http.return_value.get_res.assert_called_once_with(
                            url=f"https://api.trakt.tv/{kind}s/{path}",
                            params={"page": 2, "limit": 20, "extended": "full"})
                        self.assertEqual([(c["id"], c["type"]) for c in cards], [(90, code)])
                        self.assertTrue(more)
                        self.assertFalse(client.get_chart(chart, kind, 3)[1])

    def test_public_charts_reject_unknown_paths_and_report_provider_errors(self):
        request = FakeRequest(get_response=FakeResponse(status_code=503))
        client = Trakt(config={"client_id": "client"}, request=request)
        for args in (("../", "movie"), ("watched", "user"), ("trending", "show", 501)):
            self.assertRaises(ValueError, client.get_chart, *args)
        self.assertFalse(request.gets)
        self.assertRaises(RuntimeError, client.get_chart, "trending", "movie")
        self.assertEqual(len(request.gets), 1)

    def test_normalize_movie_with_tmdb_id(self):
        movie = Trakt.normalize_movie({
            "title": "Dune: Part Two",
            "year": 2024,
            "ids": {"trakt": 123, "tmdb": 693134},
            "rating": 8.14,
            "overview": "Paul Atreides unites with Chani.",
            "released": "2024-03-01",
            "images": {"poster": ["https://image.example/poster.jpg"]},
        })

        self.assertEqual(movie["id"], 693134)
        self.assertEqual(movie["orgid"], 123)
        self.assertEqual(movie["type"], "MOV")
        self.assertEqual(movie["media_type"], "电影")
        self.assertEqual(movie["title"], "Dune: Part Two")
        self.assertEqual(movie["vote"], 8.1)
        self.assertEqual(movie["image"], "https://image.example/poster.jpg")
        self.assertEqual(movie["date"], "2024-03-01")
        self.assertEqual(movie["site"], "Trakt")

    def test_normalize_show_with_tmdb_id(self):
        show = Trakt.normalize_show({
            "title": "Shogun",
            "year": 2024,
            "ids": {"trakt": 456, "tmdb": 126308},
            "rating": 8.91,
            "overview": "A collision of worlds.",
            "first_aired": "2024-02-27T00:00:00.000Z",
            "images": {"poster": ["https://image.example/show.jpg"]},
        })

        self.assertEqual(show["id"], 126308)
        self.assertEqual(show["orgid"], 456)
        self.assertEqual(show["type"], "TV")
        self.assertEqual(show["media_type"], "电视剧")
        self.assertEqual(show["title"], "Shogun")
        self.assertEqual(show["vote"], 8.9)
        self.assertEqual(show["image"], "https://image.example/show.jpg")
        self.assertEqual(show["date"], "2024-02-27")
        self.assertEqual(show["site"], "Trakt")

    def test_skip_items_without_tmdb_id(self):
        trakt = Trakt(config={
            "client_id": "client",
            "client_secret": "secret",
            "access_token": "access",
            "refresh_token": "refresh",
            "expires_at": int(time.time()) + 3600,
        }, request=FakeRequest(get_response=FakeResponse(payload=[
            {"title": "No TMDB", "ids": {"trakt": 1}},
            {"title": "With TMDB", "ids": {"trakt": 2, "tmdb": 999}, "year": 2026},
        ])))

        movies = trakt.get_movie_recommendations()

        self.assertEqual(len(movies), 1)
        self.assertEqual(movies[0]["id"], 999)

    def test_device_code_uses_auth_host(self):
        device_code = {"device_code": "device", "verification_url": "https://auth.trakt.tv/activate"}
        request = FakeRequest(post_response=FakeResponse(payload=device_code))
        trakt = Trakt(config={"client_id": "client"}, request=request)

        self.assertEqual(trakt.get_device_code(), device_code)
        self.assertEqual(request.posts[0]["url"], "https://auth.trakt.tv/oauth/device/code")
        self.assertEqual(request.posts[0]["json"], {"client_id": "client"})

    def test_device_token_accepts_client_id_without_secret(self):
        tokens = {"access_token": "access", "refresh_token": "refresh"}
        for config in ({"client_id": "client"}, {"client_id": "client", "client_secret": ""}):
            with self.subTest(config=config):
                request = FakeRequest(post_response=FakeResponse(payload=tokens))
                saved = Mock()
                trakt = Trakt(config=config, config_saver=saved, request=request)

                self.assertEqual(trakt.poll_device_token("device"), (True, tokens))
                self.assertEqual(request.posts[0]["url"], "https://auth.trakt.tv/oauth/device/token")
                self.assertEqual(request.posts[0]["json"], {"client_id": "client", "code": "device"})
                self.assertTrue(trakt.is_authorized())
                saved.assert_called_once_with(config)

    def test_recommendations_refresh_with_client_id_and_use_api_host(self):
        config = {
            "client_id": "client",
            "redirect_uri": "http://localhost:3000/callback",
            "access_token": "old-access",
            "refresh_token": "old-refresh",
            "expires_at": int(time.time()) - 10,
        }
        request = FakeRequest(
            post_response=FakeResponse(payload={"access_token": "new-access", "refresh_token": "new-refresh"}),
            get_response=FakeResponse(payload=[{"title": "Movie", "ids": {"tmdb": 999}}]),
        )
        trakt = Trakt(config=config, request=request)

        movies = trakt.get_movie_recommendations()

        self.assertEqual([movie["id"] for movie in movies], [999])
        self.assertEqual(request.posts[0]["url"], "https://auth.trakt.tv/oauth/token")
        self.assertEqual(request.posts[0]["json"], {
            "client_id": "client",
            "redirect_uri": "http://localhost:3000/callback",
            "refresh_token": "old-refresh",
            "grant_type": "refresh_token",
        })
        self.assertEqual(config["refresh_token"], "new-refresh")
        self.assertEqual(request.gets[0]["url"], "https://api.trakt.tv/recommendations/movies")

    def test_refresh_expiring_token_persists_new_token_fields(self):
        saved = []
        created_at = int(time.time())
        config = {
            "client_id": "client",
            "client_secret": "secret",
            "redirect_uri": "urn:ietf:wg:oauth:2.0:oob",
            "access_token": "old-access",
            "refresh_token": "old-refresh",
            "expires_at": created_at - 10,
        }
        request = FakeRequest(post_response=FakeResponse(payload={
            "access_token": "new-access",
            "refresh_token": "new-refresh",
            "expires_in": 604800,
            "created_at": created_at,
            "token_type": "bearer",
            "scope": "public",
        }))
        trakt = Trakt(config=config, config_saver=lambda cfg: saved.append(dict(cfg)), request=request)

        self.assertTrue(trakt.refresh_access_token())

        self.assertEqual(config["access_token"], "new-access")
        self.assertEqual(config["refresh_token"], "new-refresh")
        self.assertEqual(config["expires_at"], created_at + 604800)
        self.assertEqual(saved[-1]["access_token"], "new-access")
        self.assertEqual(request.posts[0]["url"], "https://auth.trakt.tv/oauth/token")
        self.assertEqual(request.posts[0]["json"]["client_secret"], "secret")
        self.assertEqual(request.posts[0]["json"]["grant_type"], "refresh_token")


class TraktWebActionTest(TestCase):
    def test_get_recommend_delegates_to_recommendation_service(self):
        expected = {"code": 0, "Items": [{"id": 11, "title": "Movie", "type": "MOV"}]}
        action = object.__new__(WebAction)
        request = {
            "type": "TRAKT",
            "subtype": "movie",
            "page": 2,
            "params": {"ignore_watched": "true"}
        }
        with patch("web.action.RecommendationService") as service_cls:
            service_cls.return_value.get_recommend.return_value = expected

            result = action.get_recommend(request)

        service_cls.assert_called_once()
        service_cls.return_value.get_recommend.assert_called_once_with(request)
        self.assertEqual(result, expected)

    def test_get_recommend_passes_downloaded_provider_to_service(self):
        action = object.__new__(WebAction)
        action.get_downloaded = lambda data: {"Items": [{"id": data.get("page")}]}
        with patch("web.action.RecommendationService") as service_cls:
            service_cls.return_value.get_recommend.return_value = {"code": 0, "Items": []}

            result = action.get_recommend({
                "type": "DOWNLOADED",
                "page": 3
            })

        downloaded_provider = service_cls.call_args.kwargs["downloaded_provider"]
        self.assertEqual(downloaded_provider(9), [{"id": 9}])
        self.assertEqual(result, {"code": 0, "Items": []})

    def test_get_recommend_passes_search_provider_to_service(self):
        action = object.__new__(WebAction)
        action.get_downloaded = lambda data: {"Items": []}
        media = Mock()
        media.to_dict.return_value = {"id": 99}
        with patch("web.action.RecommendationService") as service_cls, \
                patch("web.action.WebUtils.search_media_infos") as search:
            service_cls.return_value.get_recommend.return_value = {"code": 0, "Items": []}
            search.return_value = [media]

            action.get_recommend({"type": "SEARCH", "page": 1})
            search_provider = service_cls.call_args.kwargs["search_provider"]
            self.assertEqual(search_provider("keyword", "tmdb", 2), [{"id": 99}])

        search.assert_called_once_with(keyword="keyword", source="tmdb", page=2)
