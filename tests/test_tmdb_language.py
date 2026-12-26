# -*- coding: utf-8 -*-

from unittest import TestCase
from unittest.mock import Mock, patch

from app.media.media import Media
from app.utils.types import MediaType


class TmdbLanguageTest(TestCase):
    @patch.dict("os.environ", {"TMDB_LANGUAGE": "fr-FR", "TMDB_PROXIES": "None"})
    @patch("app.media.media.MetaHelper")
    @patch("app.media.media.TMDBReleaseDatesCache")
    @patch("app.media.media.Config")
    def test_client_language_is_shared_by_features_and_isolated_between_instances(self, config, *_):
        app = {"tmdb_language": "en_us", "rmt_tmdbkey": "demo"}
        config.return_value.get_config.side_effect = lambda key: app if key == "app" else {}
        config.return_value.get_proxies.return_value = {}
        english = Media()
        app["tmdb_language"] = "ja-JP"
        japanese = Media()
        for media, expected in ((english, "en-US"), (japanese, "ja-JP")):
            clients = (media.tmdb, media.search, media.movie, media.tv, media.episode,
                       media.find, media.person, media.trending, media.discover)
            self.assertEqual({client.language for client in clients}, {expected})

        response = Mock(headers={}, json=Mock(return_value={"id": 45, "title": "Example", "results": []}))
        with patch("app.media.media.TMDb.cached_request", return_value=response) as request:
            english.person.details("45", append_to_response="")
            japanese.person.combined_credits("45")
            english.get_tmdb_info(MediaType.MOVIE, 45, language="zh-CN")
            japanese.search.movies({"query": "Example"})
            self.assertEqual([call.args[1].split("language=")[-1] for call in request.call_args_list],
                             ["en-US", "ja-JP", "en-US", "ja-JP"])
        app["tmdb_language"] = ""
        self.assertEqual(Media().person.language, "zh-CN")

    def test_simultaneous_display_languages_do_not_mutate_shared_client_or_background(self):
        from concurrent.futures import ThreadPoolExecutor
        from threading import Barrier
        from app.media.tmdb_locale import using_language
        from app.media.tmdbv3api import TMDb

        shared = TMDb(language="zh-CN")
        barrier = Barrier(2)

        def lookup(locale):
            with using_language(locale):
                barrier.wait(timeout=5)
                current = shared.language
            return current, shared.language

        with ThreadPoolExecutor(max_workers=2) as pool:
            self.assertEqual(list(pool.map(lookup, ["ja-JP", "en-US"])),
                             [("ja-JP", "zh-CN"), ("en-US", "zh-CN")])
        self.assertEqual(shared.language, "zh-CN")

    def test_missing_translation_keeps_original_in_details_and_lists(self):
        media = Media.__new__(Media)
        media.tmdb = Mock(language="ja-JP")
        for kind, field in ((MediaType.MOVIE, "title"), (MediaType.TV, "name")):
            info = {"id": 45, field: "", "original_" + field: "Original"}
            media.movie = media.tv = Mock()
            media.movie.details.return_value = info.copy()
            self.assertEqual(media.get_tmdb_info(kind, 45)[field], "Original")
            self.assertEqual(media._Media__dict_tmdbinfos([info], kind)[0]["title"], "Original")

    def test_english_alias_uses_translations_without_switching_language(self):
        media = Media.__new__(Media)
        media.tmdb = Mock(language="zh-CN")
        for kind, field in ((MediaType.MOVIE, "title"), (MediaType.TV, "name")):
            item = Mock(type=kind, tmdb_id=45)
            media.get_tmdb_info = Mock(return_value={
                field: "中文译名", "translations": {"translations": [
                    {"iso_639_1": "en", "iso_3166_1": "GB", "data": {field: "UK title"}},
                    {"iso_639_1": "en", "iso_3166_1": "US", "data": {field: "US title"}},
                ]},
            })
            self.assertEqual(media.get_tmdb_en_title(item), "US title")
            media.get_tmdb_info.assert_called_once_with(mtype=kind, tmdbid=45, chinese=False)
            media.get_tmdb_info.return_value = {"original_language": "en", "original_" + field: "Original"}
            self.assertEqual(media.get_tmdb_en_title(item), "Original")
            self.assertEqual(media.tmdb.language, "zh-CN")
