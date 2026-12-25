import json
import tempfile
from pathlib import Path
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock, patch

import requests

from app import library_search as engine
from web.backend.library import search_shelf
from web.backend.user import User
from web.main import App


def row(i, title="Harry Potter", mid="671", kind="Movie", year=2001, specs=None):
    return SimpleNamespace(ID=i, ITEM_ID=f"{i:032x}", TITLE=title, ORGIN_TITLE=title, TMDBID=mid,
                           ITEM_TYPE=kind, YEAR=str(year), SHELF_SPECS=json.dumps(specs) if specs else None,
                           PATH=f"/private/secret/{title}.mkv")


def hit(i, score=1):
    return {"guid": f"{i:032x}", "_rankingScore": score}


def reply(*hits, total=None, **extra):
    response = Mock(status_code=200)
    response.json.return_value = {"hits": list(hits), "totalHits": total if total is not None else len(hits), **extra}
    return response


class LibrarySearchTest(TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.file = Path(self.folder.name) / "library-search.json"
        self.opts = engine.validate({"engine": "meilisearch", "url": "http://search:7700", "key": "restricted"})
        self.rows = [row(1), row(2, title="Harry Potter II", mid="672", year=2002), row(3), row(4, kind="Series")]
        for mock in [patch.object(engine, "settings_file", return_value=self.file),
                     patch("web.ui.MediaServer"), patch("web.ui.MediaDb"), patch("web.main.User"),
                     patch("web.security.is_api_key_authorized", side_effect=lambda t: t == "shared"),
                     patch("web.security.token_user", side_effect=lambda t: self.user if t == "personal" else None)]:
            mock.start()
            self.addCleanup(mock.stop)
        from web import main, ui
        self.user = User({"id": 3, "name": "reader", "account_key": "r", "pris": "我的媒体库"})
        main.User.return_value.get.return_value = self.user
        ui.MediaServer.return_value.get_type.return_value.value = "Jellyfin"
        ui.MediaDb.return_value.shelf_rows.return_value = self.rows
        self.client = App.test_client()
        self.search = "/api/v1/search/films"
        self.conf = "/api/web/library/search-settings"
        transport = patch("requests.Session.post")
        self.post = transport.start()
        self.addCleanup(transport.stop)
        engine.save_settings(self.opts)

    def login(self):
        with self.client.session_transaction() as session:
            session.update(_user_id=self.user.id, account_key="r", _ui_csrf="ok")

    def shelf(self, **args):
        return search_shelf(self.rows, "Jellyfin", ["Movie"], {"q": "哈利波特", **args})

    def test_personal_api_and_browser_share_results_not_credentials(self):
        self.post.return_value = reply(hit(3), hit(2), hit(99))
        self.assertEqual(self.client.get(self.search).status_code, 401)
        self.login()
        args = dict(q="哈利波特", scope="library")
        for token in ("shared", "expired", "", " "):
            resp = self.client.get(self.search, headers={"Authorization": token}, query_string=args)
            self.assertEqual(resp.status_code, 401)
        web = self.client.get(self.search, query_string=args)
        mobile = self.client.get(self.search, headers={"Authorization": "personal"}, query_string=args)
        self.assertEqual(web.status_code, 200)
        self.assertEqual(web.json, mobile.json)
        self.assertEqual([i["key"] for i in web.json["items"]], ["MOV:671", "MOV:672"])
        self.assertNotIn("private", web.text)
        self.assertNotIn("restricted", web.text)
        self.post.assert_called_once()
        opts = self.post.call_args.kwargs
        self.assertFalse(opts["allow_redirects"])
        self.assertEqual(opts["json"]["matchingStrategy"], "all")
        self.assertEqual(opts["json"]["attributesToSearchOn"],
                         ["name", "sortName", "originalTitle", "localizedSearchTitles"])
        self.assertEqual(opts["json"]["attributesToRetrieve"], ["guid"])
        self.assertIn("Movie", opts["json"]["filter"])
        self.assertIn("Series", opts["json"]["filter"])
        self.assertNotIn("secret", str(opts))
        self.assertEqual(self.client.get(self.search + "?scope=online").status_code, 403)
        self.user.pris = "资源搜索"
        self.assertEqual(self.client.get(self.search, query_string=args).status_code, 403)
        with patch("web.ui.search_films", return_value=([{"key": "MOV:671"}], False)):
            self.assertEqual(self.client.get(self.search + "?scope=online&source=tmdb&q=A").json["items"],
                             [{"key": "MOV:671"}])

    def test_settings_admin_only_csrf_masking_and_destination(self):
        self.login()
        self.assertEqual(self.client.get(self.conf).status_code, 403)
        self.user.id = 0
        self.login()
        public = self.client.get(self.conf)
        self.assertTrue(public.json["has_key"])
        self.assertNotIn("restricted", public.text)
        body = {"action": "save", "settings": {**self.opts, "strategy": "frequency", "scope": "full", "key": ""}}
        self.assertEqual(self.client.post(self.conf, json=body).status_code, 403)
        headers = {"X-UI-CSRF": "ok"}
        self.assertEqual(self.client.post(self.conf, headers=headers, json=body).status_code, 200)
        self.assertEqual(engine.settings()["key"], "restricted")
        self.assertEqual(self.file.stat().st_mode & 0o777, 0o600)
        self.post.return_value = reply(hit(1))
        self.shelf()
        data = self.post.call_args.kwargs["json"]
        self.assertEqual(data["matchingStrategy"], "frequency")
        self.assertIn("overview", data["attributesToSearchOn"])
        self.assertNotIn("path", data["attributesToSearchOn"])
        search_shelf(self.rows, "Jellyfin", ["Movie"], {"q": "哈利波特"}, True)
        self.assertIn("path", self.post.call_args.kwargs["json"]["attributesToSearchOn"])
        body["action"] = "test"
        body["settings"]["url"] = "http://elsewhere"
        self.assertEqual(self.client.post(self.conf, headers=headers, json=body).status_code, 400)
        self.assertEqual(self.post.call_count, 2)

    def test_stale_id_dedup_and_page_order(self):
        self.post.return_value = reply(hit(99), hit(2), hit(3), hit(1), hit(4))
        first = self.shelf(page_size=2)
        self.assertEqual((first["total"], first["pages"], first["more"]), (3, 2, True))
        self.assertEqual([r["key"] for r in first["items"]], ["MOV:672", "MOV:671"])
        self.assertEqual(self.shelf(page_size=2, page=2)["items"][0]["key"], "TV:671")
        self.assertEqual(self.shelf(view="keys")["keys"], ["MOV:672", "MOV:671", "TV:671"])
        self.assertEqual(self.shelf(type="series")["total"], 1)
        self.assertEqual(self.shelf(type="movie", copies="true")["total"], 1)
        self.assertEqual(self.shelf(sort="added")["items"][0]["key"], "MOV:671")
        self.assertEqual(self.post.call_count, 1)

    def test_multi_edition_sort_applies_before_pagination(self):
        versions = [{"resolution": "4K"}, {"resolution": "1080p"}]
        self.rows = [row(1, "Bravo", "11", year=2022, specs=versions),
                     row(2, "Charlie", "12", year=2024, specs=versions),
                     row(3, "Alpha", "13", year=2020, specs=versions),
                     row(4, "Delta", "14", year=2025, specs=versions[1:]),
                     row(5, "Echo", "15", year=2026, specs=versions[:1] * 2)]
        for sort, expected in (("year", ["12", "11", "13"]), ("title", ["13", "11", "12"]),
                               ("added", ["11", "12", "13"])):
            args = dict(q="", page_size=2, copies="true", resolution="1080p", sort=sort)
            pages = [self.shelf(page=n, **args) for n in (1, 2)]
            self.assertEqual([page["more"] for page in pages], [True, False])
            self.assertEqual([item["tmdbid"] for page in pages for item in page["items"]], expected)

    def test_edition_filters_must_match_one_file(self):
        self.rows = [row(1, specs=[{"resolution": "4K", "effect": "hdr"}]),
                     row(2, specs=[{"resolution": "1080p", "effect": "vision"}])]
        self.post.return_value = reply(hit(2))
        self.assertEqual(self.shelf(resolution="4K", effect="vision")["total"], 0)
        self.assertEqual(self.shelf(resolution="4K", effect="hdr")["total"], 1)

    def test_missing_chinese_matches_a_specific_copy_and_excludes_unknown_tracks(self):
        self.rows = [row(1, specs=[dict(resolution="4K", chinese=True, lossless_surround=True)]),
                     row(2, specs=[dict(resolution="1080p", chinese=False, lossless_surround=False)]),
                     row(3, mid="672", specs=[dict(resolution="4K", chinese=None)]),
                     row(4, mid="673")]
        self.post.return_value = reply(hit(1), hit(2), hit(3), hit(4))
        self.assertEqual(self.shelf()["total"], 3)
        for flag, resolution in [("yes", "4K"), ("no", "1080p")]:
            items = self.shelf(subtitles=flag)["items"]
            self.assertEqual([(item["key"], item["resolution"]) for item in items], [("MOV:671", resolution)])
        self.assertEqual(self.shelf(subtitles="no", resolution="4K")["total"], 0)
        self.assertEqual(self.shelf(subtitles="no", lossless_surround="true")["total"], 0)

    def test_missing_chinese_returns_the_season_and_episode_of_the_matching_file(self):
        self.rows = [row(1, kind="Series", specs=[
            dict(season=2, episode=1, chinese=True),
            dict(season=2, episode=2, chinese=None),
            dict(season=2, episode=3, chinese=False, effect="vision"),
            dict(season=1, episode=3, chinese=False, effect="hdr"),
        ])]
        self.post.return_value = reply(hit(1))
        item, = self.shelf(subtitles="no", effect="vision")["items"]
        self.assertEqual((item["season"], item["spec_episode"]), (2, 3))
        self.assertEqual(self.shelf(subtitles="yes", effect="vision")["total"], 0)

    def test_list_badges_follow_the_filtered_file(self):
        self.rows = [row(1, specs=[
            {"resolution": "4K", "effect": "vision", "sound": "atmos", "carrier": "thd", "enhanced": True},
            {"resolution": "1080p", "effect": "hdr", "sound": "dtsx", "carrier": "ma",
             "enhanced": False, "audio_tracks": [{"title": "private"}]},
        ])]
        self.post.return_value = reply(hit(1))
        item = self.shelf(effect="hdr")["items"][0]
        self.assertEqual([item[k] for k in ("resolution", "effect", "sound", "carrier", "enhanced")],
                         ["1080p", "hdr", "dtsx", "ma", False])
        self.assertNotIn("private", str(item))
        self.assertNotIn("spec_episode", item)

    def test_list_does_not_treat_a_filename_as_an_audio_track(self):
        self.rows = [row(1, specs=[dict(resolution="4K", sound="atmos", carrier="thd", inferred=["audio"],
                                       best_audio="TrueHD · Dolby Atmos", default_audio="DD+")])]
        self.post.return_value = reply(hit(1))
        item = self.shelf()["items"][0]
        self.assertEqual((item["sound"], item["carrier"]), ("", ""))
        self.assertIsNone(item["best_audio"])
        self.assertIsNone(item["default_audio"])

    def test_successful_empty_does_not_fall_back(self):
        self.post.return_value = reply()
        empty = self.shelf(q="Harry")
        self.assertEqual(empty["total"], 0)
        self.assertFalse(empty["fallback"])
        self.post.side_effect = requests.Timeout
        self.assertTrue(self.shelf(q="Potter")["fallback"])
        self.assertEqual(self.shelf(q="Potter")["total"], 3)
        engine.save_settings({**self.opts, "fallback": False})
        with self.assertRaises(engine.SearchUnavailable):
            self.shelf(q="Potter")

    def test_empty_and_numeric_titles(self):
        self.rows = [row(1, "1917"), row(2, "Blade Runner 2049", mid="2", year=2017)]
        self.assertEqual(self.shelf(q="")["total"], 2)
        self.post.assert_not_called()
        self.post.side_effect = [reply(hit(1)), reply(hit(2)), reply(hit(2)), reply(), reply(hit(2), hit(1))]
        self.assertEqual(self.shelf(q="1917")["total"], 1)
        self.assertEqual(self.shelf(q="Blade Runner 2049")["items"][0]["title"], "Blade Runner 2049")
        self.assertEqual(self.shelf(q="银翼杀手 2017")["total"], 1)

    def test_overflow_partitions_and_flags_unreachable_results(self):
        self.post.side_effect = [reply(hit(1), total=4),
                                 reply(hit(2), total=3, facetDistribution={"parentId": {"a" * 32: 3}}),
                                 reply(hit(3), hit(2), hit(1, .8)), reply(hit(4))]
        self.assertFalse(self.shelf()["partial"])
        self.assertIn("parentId", self.post.call_args_list[2].kwargs["json"]["filter"])
        self.post.side_effect = [reply(hit(1), total=4), reply(hit(2)), reply(hit(4))]
        self.assertTrue(self.shelf(q="the")["partial"])

    def test_no_remote_index_for_other_servers_or_local_search(self):
        engine.save_settings({**self.opts, "engine": "local"})
        self.assertEqual(self.shelf(q="Harry Potter 2002")["total"], 1)
        self.assertEqual(self.shelf(q="secret")["total"], 0)
        engine.save_settings(self.opts)
        self.assertEqual(search_shelf(self.rows, "Emby", ["Movie"], {"q": "Potter"})["total"], 3)
        self.post.assert_not_called()
