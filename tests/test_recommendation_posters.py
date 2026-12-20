# -*- coding: utf-8 -*-

from unittest import TestCase
from unittest.mock import Mock, patch
from urllib.parse import quote

from app.media.recommendation import RecommendationPosterCache, RecommendationService
from tests.test_recommendation_service import FakeDictHelper


class RecommendationPosterHydrationTest(TestCase):
    def setUp(self):
        self.media = Mock()
        self.storage = FakeDictHelper()
        self.ratings = Mock(return_value=[])
        self.service = RecommendationService(
            media_factory=lambda: self.media,
            poster_cache=RecommendationPosterCache(dict_helper=self.storage),
            ratings_provider=self.ratings,
        )

    def test_trakt_card_uses_tmdb_poster_when_source_image_missing(self):
        self.media.get_tmdb_info.return_value = {"poster_path": "/poster.jpg"}
        cards = [{
            "id": 123,
            "type": "MOV",
            "media_type": "电影",
            "title": "Movie",
            "year": "2026",
            "image": "",
            "site": "Trakt",
        }]

        cards = self.service.normalize_items(cards, source="trakt")

        self.assertEqual(cards[0]["image"], "https://image.tmdb.org/t/p/w500/poster.jpg")
        self.media.get_tmdb_info.assert_called_once()

    def test_trakt_card_hydrates_backdrop_and_ratings_from_tmdb_detail(self):
        self.media.get_tmdb_info.return_value = {
            "poster_path": "/poster.jpg",
            "backdrop_path": "/backdrop.jpg",
            "vote_average": 7.4,
            "external_ids": {
                "imdb_id": "tt1234567"
            }
        }
        cards = [{
            "id": 123,
            "type": "MOV",
            "media_type": "电影",
            "title": "Movie",
            "year": "2026",
            "vote": 8.2,
            "image": "",
            "site": "Trakt",
        }]

        cards = self.service.normalize_items(cards, source="trakt")

        self.assertEqual(cards[0]["image"], "https://image.tmdb.org/t/p/w500/poster.jpg")
        self.assertEqual(cards[0]["backdrop"], "https://image.tmdb.org/t/p/original/backdrop.jpg")
        self.assertEqual(cards[0]["imdbid"], "tt1234567")
        self.assertEqual(cards[0]["ratings"], [
            {
                "source": "trakt",
                "label": "Trakt",
                "value": 8.2,
                "max": 10,
                "display": "8.2"
            },
            {
                "source": "tmdb",
                "label": "TMDB",
                "value": 7.4,
                "max": 10,
                "display": "7.4",
                "url": "https://www.themoviedb.org/movie/123"
            }
        ])
        self.media.get_tmdb_info.assert_called_once()

    def test_trakt_card_merges_optional_external_ratings(self):
        self.media.get_tmdb_info.return_value = {
            "poster_path": "/poster.jpg",
            "backdrop_path": "/backdrop.jpg",
            "vote_average": 7.4,
            "external_ids": {
                "imdb_id": "tt1234567"
            }
        }
        self.ratings.return_value = [{
            "source": "rotten_tomatoes",
            "label": "RT",
            "value": 86,
            "max": 100,
            "display": "86%"
        }]

        cards = self.service.normalize_items([{
            "id": 123,
            "type": "MOV",
            "media_type": "电影",
            "title": "Movie",
            "year": "2026",
            "vote": 8.2,
            "image": "",
            "site": "Trakt",
        }], source="trakt")

        self.assertEqual(cards[0]["ratings"], [
            {
                "source": "trakt",
                "label": "Trakt",
                "value": 8.2,
                "max": 10,
                "display": "8.2"
            },
            {
                "source": "tmdb",
                "label": "TMDB",
                "value": 7.4,
                "max": 10,
                "display": "7.4",
                "url": "https://www.themoviedb.org/movie/123"
            },
            {
                "source": "rotten_tomatoes",
                "label": "RT",
                "value": 86,
                "max": 100,
                "display": "86%"
            }
        ])

    def test_trakt_card_reuses_cached_tmdb_poster(self):
        self.media.get_tmdb_info.return_value = {"poster_path": "/poster.jpg"}
        cards = [{
            "id": 123,
            "type": "MOV",
            "media_type": "电影",
            "title": "Movie",
            "year": "2026",
            "image": "",
            "site": "Trakt",
        }]

        self.service.normalize_items(cards, source="trakt")
        reloaded = RecommendationService(
            media_factory=lambda: self.media,
            poster_cache=RecommendationPosterCache(dict_helper=self.storage),
            ratings_provider=self.ratings,
        )
        second_cards = reloaded.normalize_items(cards, source="trakt")

        self.assertEqual(second_cards[0]["image"], "https://image.tmdb.org/t/p/w500/poster.jpg")
        self.media.get_tmdb_info.assert_called_once()

    def test_trakt_card_prefers_tmdb_poster_over_existing_source_image(self):
        self.media.get_tmdb_info.return_value = {"poster_path": "/poster.jpg"}
        cards = [{
            "id": 123,
            "type": "MOV",
            "media_type": "电影",
            "title": "Movie",
            "year": "2026",
            "image": "https://trakt.example/poster.jpg",
            "site": "Trakt",
        }]

        cards = self.service.normalize_items(cards, source="trakt")

        self.assertEqual(cards[0]["image"], "https://image.tmdb.org/t/p/w500/poster.jpg")
        self.media.get_tmdb_info.assert_called_once()

    def test_trakt_card_keeps_existing_source_image_when_tmdb_lookup_missing(self):
        self.media.get_tmdb_info.return_value = None
        response = Mock(status_code=404)
        response.text = ""
        cards = [{
            "id": 123456789,
            "type": "MOV",
            "media_type": "电影",
            "title": "Movie",
            "year": "2026",
            "image": "https://trakt.example/poster.jpg",
            "site": "Trakt",
        }]

        with patch("app.media.recommendation.RequestUtils") as request_utils:
            request_utils.return_value.get_res.return_value = response

            cards = self.service.normalize_items(cards, source="trakt")

        self.assertEqual(cards[0]["image"], "https://trakt.example/poster.jpg")
        self.media.get_tmdb_info.assert_called_once()

    def test_trakt_card_uses_tmdb_web_poster_when_api_lookup_missing(self):
        self.media.get_tmdb_info.return_value = None
        response = Mock(status_code=200)
        response.text = (
            '<html><head>'
            '<meta property="og:image" '
            'content="https://media.themoviedb.org/t/p/w500/fallback.jpg">'
            '</head></html>'
        )
        cards = [{
            "id": 987654321,
            "type": "MOV",
            "media_type": "电影",
            "title": "Movie",
            "year": "2026",
            "image": "",
            "site": "Trakt",
        }]

        with patch("app.media.recommendation.RequestUtils") as request_utils:
            request_utils.return_value.get_res.return_value = response

            cards = self.service.normalize_items(cards, source="trakt")

        self.assertEqual(cards[0]["image"], "https://image.tmdb.org/t/p/w500/fallback.jpg")
        self.media.get_tmdb_info.assert_called_once()

    def test_douban_card_uses_strict_tmdb_match_when_available(self):
        self.media.get_media_info.return_value = Mock(
            tmdb_id=456,
            poster_path="https://image.tmdb.org/t/p/w500/douban.jpg",
        )
        cards = [{
            "id": "DB:1",
            "type": "MOV",
            "media_type": "电影",
            "title": "Douban Movie",
            "year": "2026",
            "image": "https://douban.example/poster.jpg",
        }]

        cards = self.service.normalize_items(cards, source="douban")

        self.assertEqual(cards[0]["image"], "https://image.tmdb.org/t/p/w500/douban.jpg")
        self.assertEqual(cards[0]["tmdbid"], 456)
        self.media.get_media_info.assert_called_once()

    def test_douban_card_keeps_source_image_when_strict_match_missing(self):
        self.media.get_media_info.return_value = None
        cards = [{
            "id": "DB:1",
            "type": "MOV",
            "media_type": "电影",
            "title": "Douban Movie",
            "year": "2026",
            "image": "https://douban.example/poster.jpg",
        }]

        cards = self.service.normalize_items(cards, source="douban")

        self.assertEqual(cards[0]["image"], "https://douban.example/poster.jpg")
        self.assertNotIn("tmdbid", cards[0])

    def test_douban_card_proxies_douban_image_when_strict_match_missing(self):
        self.media.get_media_info.return_value = None
        image_url = "https://img3.doubanio.com/view/photo/m_ratio_poster/public/p2932533733.webp"
        cards = [{
            "id": "DB:1",
            "type": "MOV",
            "media_type": "电影",
            "title": "Douban Movie",
            "year": "2026",
            "image": image_url,
        }]

        cards = self.service.normalize_items(cards, source="douban")

        self.assertEqual(cards[0]["image"], "/douban/image?url=%s" % quote(image_url, safe=""))
        self.assertNotIn("tmdbid", cards[0])
