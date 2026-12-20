from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock, patch

from app.searcher import Searcher, media_search_filters, media_search_titles
from app.utils.types import MediaType


class MediaSearchTests(TestCase):
    def setUp(self):
        self.media = SimpleNamespace(
            begin_season=None, get_season_list=Mock(return_value=[3]), get_episode_list=Mock(return_value=[2]),
            title="Arrival", cn_name="降临", en_name="", original_title="Arrival", original_language="en",
            keyword="", year="2016", type=MediaType.MOVIE,
        )

    @patch("app.searcher.Media")
    @patch("app.searcher.Config")
    def test_original_and_localized_title_order_without_duplicate_queries(self, config, media):
        settings = config.return_value.get_config
        settings.return_value = {"search_en_title": False}
        self.assertEqual(media_search_titles(self.media), ("降临", "Arrival"))
        settings.return_value = {"search_en_title": True}
        self.assertEqual(media_search_titles(self.media), ("Arrival", "降临"))
        self.media.cn_name = ""
        self.assertEqual(media_search_titles(self.media), ("Arrival", None))
        media.assert_not_called()
        self.media.original_language = "fr"
        media.return_value.get_tmdb_en_title.return_value = "Another title"
        self.assertEqual(media_search_titles(self.media), ("Another title", "Arrival"))
        self.media.en_name = "English alias"
        self.assertEqual(media_search_titles(self.media), ("English alias", "Arrival"))
        media.return_value.get_tmdb_en_title.assert_called_once_with(self.media)

    def test_only_default_to_season_one_for_an_episode(self):
        self.assertEqual(media_search_filters(self.media)["season"], [1])
        self.media.get_episode_list.return_value = []
        self.assertIsNone(media_search_filters(self.media)["season"])
        self.media.begin_season = 3
        self.assertEqual(media_search_filters(self.media)["season"], [3])

    def test_manual_keyword_bypasses_title_lookup(self):
        self.media.keyword = "custom query"
        searcher = object.__new__(Searcher)
        searcher.progress = Mock()
        searcher.search_medias = Mock(return_value=[])
        with patch("app.searcher.media_search_titles") as titles:
            searcher.search_one_media(self.media, None, {}, sites=["example"], filters={"year": "2017"})
        titles.assert_not_called()
        searcher.search_medias.assert_called_once()
        args = searcher.search_medias.call_args.kwargs
        self.assertEqual(args["key_word"], "custom query")
        self.assertEqual(args["filter_args"], dict(season=[1], episode=[2], year="2017", type=MediaType.MOVIE,
                                                   site=["example"], seeders=True))

    def test_web_only_retries_an_empty_result_if_still_running(self):
        from web.backend import search_torrents as web

        self.media.tmdb_info = {"id": 1}
        self.media.get_title_string = Mock(return_value="Arrival")
        for results, cancelled, expected in [
            ([], False, ["降临", "Arrival"]), ([], True, ["降临"]), ([object()], False, ["降临"])
        ]:
            with self.subTest(cancelled=cancelled, found=bool(results)), \
                    patch.object(web.WebUtils, "get_mediainfo_from_id", return_value=self.media), \
                    patch.object(web, "ProgressHelper"), patch.object(web, "Searcher") as searcher, \
                    patch.object(web, "stopped") as stopped, patch("app.searcher.Config") as config:
                config.return_value.get_config.return_value = {"search_en_title": False}
                # Stop before persistence, after checking whether to try the second title.
                stopped.side_effect = lambda *args, close=False: close or (cancelled and search.called)
                search = searcher.return_value.search_medias
                search.return_value = results
                web._search_medias_for_web("Arrival", True, {}, 1, MediaType.MOVIE, "search", "user")
                self.assertEqual([call.kwargs["key_word"] for call in search.call_args_list], expected)
