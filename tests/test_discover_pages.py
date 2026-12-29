"""Row 9 discovery. Providers and account storage are isolated from the operator's media library."""
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import patch

from sqlalchemy import create_engine

from app.db.models import DiscoveryOption, ViewingProfile
from app.media.tmdbv3api.as_obj import AsObj
from app.mediaserver.client.emby import Emby
from app.mediaserver.client.jellyfin import Jellyfin
from app.viewing_profiles import ViewingProfiles
from tests import test_web_ui as webcase
from web.backend import discover_pages
from web.backend.film_detail import catalog


class DiscoveryPagesTest(TestCase):
    def setUp(self):
        self.web = webcase.WebUiTest()
        self.web.setUp()
        self.addCleanup(self.web.doCleanups)
        self.web.login()
        engine = create_engine("sqlite://")
        self.addCleanup(engine.dispose)
        for table in (DiscoveryOption, ViewingProfile):
            table.__table__.create(engine)
        connection = patch("app.viewing_profiles._Engine", engine)
        connection.start()
        self.addCleanup(connection.stop)
        self.get = lambda path: self.web.client.get("/api/web/discover/" + path)
        self.post = lambda body: self.web.post("discover/preferences", body)

    @patch("web.backend.calendar_feed.prepare_calendar")
    @patch("app.media.tmdb_locale.Config")
    def test_tmdb_choices_are_account_scoped_partial_and_shared_with_companion(self, config, prepare):
        from app.media.tmdb_locale import display_language
        from web.backend.account_options import active_languages

        settings = {"tmdb_language": "zh_CN", "rmt_tmdbkey": "never-expose"}
        config.return_value.get_config.return_value = settings
        path = "/api/v1/mobile/companion/tmdb-preferences"
        headers = {"Authorization": "personal-test"}
        browser = self.web.client
        defaults = dict(region="US", language="inherit", serverLanguage="zh-CN")
        self.assertEqual(browser.get("/api/web/tmdb-preferences").json, defaults)
        self.assertEqual(self.web.post("tmdb-preferences", {"region": "TW"}, csrf="bad").status_code, 403)
        for invalid in ({}, {"language": "en"}, {"language": []}, {"region": "GLOBAL"},
                        {"region": "JP", "apiKey": "secret"}, {"account": "other"}):
            self.assertEqual(self.web.post("tmdb-preferences", invalid).status_code, 400)
        self.assertEqual(self.web.post("tmdb-preferences", {"region": "JP"}).json, dict(defaults, region="JP"))
        with patch("web.security.token_user", return_value=self.web.user):
            self.assertEqual(browser.get(path, headers=headers).json, dict(defaults, region="JP"))
            result = browser.post(path, headers=headers, json={"language": "en-US"}).json
            self.assertEqual(result, dict(defaults, region="JP", language="en-US"))
        self.assertEqual(active_languages(), {"en-US"})
        prepare.assert_called_once_with("en-US")
        with patch("web.ui.catalog", side_effect=lambda *a, **kw: {"title": display_language()}), \
                patch("web.backend.discover_pages._browse", return_value={"code": 0, "Items": []}) as browse:
            self.assertEqual(browser.get("/api/web/films/MOV/42/info?language=ja-JP").json["title"], "en-US")
            self.get("browse?source=streaming&kind=TV")
            self.assertEqual(browse.call_args.args[3], "JP")
            self.assertEqual(display_language(), "zh-CN")
            with patch("web.backend.account_options.account_key", return_value="other-account"):
                self.assertEqual(browser.get("/api/web/tmdb-preferences").json, defaults)
                self.assertEqual(browser.get("/api/web/films/MOV/42/info").json["title"], "zh-CN")
            self.assertEqual(browser.get("/api/web/tmdb-preferences").json, result)
            self.web.post("tmdb-preferences", {"language": "inherit"})
            settings["tmdb_language"] = "ja-JP"
            self.assertEqual(browser.get("/api/web/films/MOV/42/info").json["title"], "ja-JP")
            self.assertEqual(browser.get("/api/web/tmdb-preferences").json,
                             dict(defaults, region="JP", serverLanguage="ja-JP"))
            self.assertEqual(active_languages(), set())

    def test_mobile_layout_shares_web_shelves_but_preserves_density_and_favorites(self):
        path = "/api/v1/mobile/companion/discover/layout"
        client = self.web.client
        headers = {"Authorization": "personal-test"}
        revision = self.get("preferences").get_json()["revision"]
        layout = dict(discover_pages.DEFAULT, density="compact", hidden=["festival"])
        self.post(dict(action="layout", layout=layout, revision=revision))
        self.assertEqual(client.get(path).get_json()["error"], "invalid_session")
        with patch("web.security.token_user", return_value=self.web.user), \
                patch.object(discover_pages, "FavoriteShelf") as favorites:
            initial = client.get(path, headers=headers).get_json()
            self.assertEqual(initial, dict(order=layout["order"], hidden=["festival"], revision=revision))
            updated = dict(initial, order=initial["order"][::-1], hidden=["recent", "saved"])
            for invalid in (dict(updated, hidden=["bad"]), dict(updated, order=updated["order"][:-1]),
                            dict(updated, density="standard"), dict(updated, hidden=["saved", "saved"])):
                self.assertEqual(client.post(path, headers=headers, json=invalid).status_code, 400)
            self.assertEqual(client.post(path, headers=headers, json=dict(updated, revision="old")).status_code, 409)
            self.assertEqual(client.post(path, headers=headers, json=updated).get_json(), updated)
            self.web.user.pris = "我的媒体库"
            self.assertEqual(client.get(path, headers=headers).status_code, 403)
            self.assertEqual(client.post(path, headers=headers, json=initial).status_code, 403)
            self.web.user.pris = "探索"
            favorites.assert_not_called()
        self.assertEqual(self.get("preferences").get_json()["layout"],
                         dict(layout, order=updated["order"], hidden=updated["hidden"]))

    def test_account_settings_and_binding_scoped_lists(self):
        prefs = self.get("preferences").get_json()
        self.assertEqual(prefs["layout"], discover_pages.DEFAULT)
        layout = {"order": discover_pages.SHELVES[::-1], "density": "compact", "hidden": ["recent"]}
        payload = {"action": "layout", "layout": layout, "revision": prefs["revision"]}
        self.assertEqual(self.post(payload).get_json()["layout"], layout)
        bad = dict(layout, order=["recent"] * len(layout["order"]))
        self.assertEqual(self.post(dict(payload, layout=bad)).status_code, 400)
        saved = {"action": "save", "revision": prefs["revision"], "key": "MOV:101",
                 "card": {"title": "Film", "tmdbid": "101", "year": "2026",
                          "image": "https://private.invalid/poster", "media_server_url": "private",
                          "progress_percent": 66}}
        card = self.post(saved).get_json()["saved"][0]
        self.assertEqual(card, {"key": "MOV:101", "title": "Film", "type": "MOV", "tmdbid": "101",
                                "year": "2026", "image": ""})
        self.assertEqual(len(self.post(saved).get_json()["saved"]), 1)
        self.assertEqual(discover_pages.saved_movie_keys("test-viewer"), {"MOV:101"})
        self.assertEqual(discover_pages.saved_movie_keys("other-viewer"), set())
        mark = {"action": "remove", "key": "local:dev-1", "revision": prefs["revision"], "progress": 21.3}
        self.assertEqual(self.post(mark).get_json()["removed"], {"local:dev-1": 21.3})
        self.assertEqual(self.post(dict(mark, progress=True)).status_code, 400)
        self.assertEqual(self.post(dict(mark, action="restore")).get_json()["removed"], {})
        self.assertEqual(self.get("preferences").get_json()["saved"], [card])
        self.assertEqual(self.post(dict(saved, action="unsave")).get_json()["saved"], [])
        self.post(saved)
        self.post(mark)
        self.web.user.account_key = "other-viewer"
        self.web.login()
        other = self.get("preferences").get_json()
        self.assertEqual(other["layout"], discover_pages.DEFAULT)
        self.assertEqual(other["saved"], [])
        self.assertEqual(other["removed"], {})
        self.assertEqual(self.post(saved).status_code, 409)
        self.web.user.account_key = "test-viewer"
        self.web.login()
        with patch.object(ViewingProfiles, "users", return_value={"guest": "Test"}):
            ViewingProfiles().assign("test-viewer", "guest")
        rebound = self.get("preferences").get_json()
        self.assertEqual(rebound["layout"], layout)
        self.assertEqual(discover_pages.saved_movie_keys("test-viewer"), set())
        self.assertEqual(rebound["saved"], [])
        self.assertEqual(rebound["removed"], {})
        self.assertEqual(self.post(mark).status_code, 409)

    def test_subtitle_preferences_are_independent_and_never_enable_overwrite(self):
        path = "library/subtitle-preferences"
        read = lambda: self.web.client.get("/api/web/" + path)
        wanted = {"language": "zh-CN", "duplicate": "ask"}
        self.assertEqual(self.web.post(path, wanted, csrf="bad").status_code, 403)
        for values in (dict(wanted, duplicate="replace"), dict(wanted, language="unknown"),
                       dict(wanted, token="invalid"), dict(wanted, confirmed=True)):
            self.assertEqual(self.web.post(path, values).status_code, 400)
        self.assertEqual(self.web.post(path, wanted).get_json(), wanted)
        self.assertEqual(read().get_json(), wanted)
        with patch("web.security.is_api_key_authorized", return_value=False), \
                patch("web.security.token_user", return_value=self.web.user):
            api = "/api/v1/mobile/companion/" + path
            headers = {"Authorization": "phone"}
            self.assertEqual(self.web.client.get(api, headers=headers).json, wanted)
            self.assertEqual(self.web.client.post(api, headers=headers, json=wanted).status_code, 405)
        self.web.user.account_key = "other-viewer"
        self.web.login()
        self.assertEqual(read().get_json(), {"language": "all", "duplicate": "copy"})
        self.assertEqual(self.web.post(path, dict(wanted, duplicate="skip")).status_code, 200)
        self.web.user.account_key = "test-viewer"
        self.web.user.pris = "我的媒体库"
        self.web.login()
        self.assertEqual(read().get_json(), wanted)
        self.web.user.pris = "探索"
        self.assertEqual(read().status_code, 403)
        self.assertEqual(self.web.post(path, wanted).status_code, 403)
        self.assertEqual(self.web.post(path + "/match", {}).status_code, 403)

    @patch("web.backend.subtitles.CandidateSource")
    def test_sample_reads_only_names_and_checks_episode_and_source(self, provider):
        sample = lambda data: self.web.post("library/subtitle-preferences/match", data)
        data = {"video": "Sample.S02E01.2160p.23.976fps.WEB-DL.mkv",
                "subtitle": "Sample.S02E01.4K.24fps.WEB-DL.zh-TW.srt"}
        result = sample(data).get_json()
        self.assertTrue(result["source_ok"])
        self.assertTrue(result["episode_ok"])
        self.assertEqual(result["language"], "繁体中文")
        self.assertEqual(result["video_rate"], "23.976 fps")
        self.assertEqual(result["subtitle_rate"], "24 fps")
        mismatch = sample(dict(data, subtitle="Sample.S02E02.1080p.BluRay.ass")).get_json()
        self.assertFalse(mismatch["source_ok"])
        self.assertFalse(mismatch["episode_ok"])
        for invalid in ("../dir/sub.srt", "https://example.org/test.srt", "", "a" * 256):
            self.assertEqual(sample(dict(data, subtitle=invalid)).status_code, 400)
        provider.assert_not_called()

    @patch.object(discover_pages, "MediaDb")
    @patch.object(discover_pages, "WebAction")
    def test_jellyfin_queue_is_personal_and_never_forges_playback(self, action, media):
        profiles = ViewingProfiles()
        profiles.kind = "jellyfin"
        owner = self.web.user.account_key
        row = SimpleNamespace(ITEM_TYPE="Movie", TITLE="Local movie", YEAR=2027, TMDBID=770)
        media.return_value.film_rows.return_value = [row]
        with patch.object(discover_pages, "ViewingProfiles", return_value=profiles), patch.object(
                profiles, "users", return_value={"one": "A", "two": "B"}):
            payload = {"action": "queue", "key": "local:abc", "revision": profiles.revision(owner)}
            self.assertEqual(self.post(payload).status_code, 422)
            profiles.assign(owner, "one")
            payload["revision"] = profiles.revision(owner)
            self.assertEqual(self.post(dict(payload, progress=5)).status_code, 400)
            queued = self.post(payload).get_json()["queue"]
            self.assertEqual(len(queued), 1)
            self.assertEqual(queued[0]["title"], "Local movie")
            self.assertEqual(queued[0]["item_id"], "abc")
            self.assertNotIn("progress_percent", queued[0])
            self.assertEqual(self.post(payload).get_json()["queue"], queued)
            self.web.user.pris = "探索"
            self.assertEqual(self.post(payload).status_code, 403)
            self.assertEqual(self.get("preferences").get_json()["queue"], [])
            self.web.user.pris = "我的媒体库,探索"
            self.web.user.account_key = "other"
            self.web.login()
            self.assertEqual(self.get("preferences").get_json()["queue"], [])
            self.web.user.account_key = owner
            self.web.login()
            self.assertEqual(self.get("preferences").get_json()["queue"], queued)
            self.assertEqual(self.post(dict(payload, action="dequeue")).get_json()["queue"], [])
            self.post(payload)
            profiles.assign(owner, "two")
            self.assertEqual(self.post(payload).status_code, 409)
            self.assertEqual(self.get("preferences").get_json()["queue"], [])
            media.return_value.film_rows.return_value = []
            self.assertEqual(self.post(dict(payload, revision=profiles.revision(owner))).status_code, 422)
        action.add_library_featured_to_continue.assert_not_called()

    @patch.object(discover_pages, "WebAction")
    def test_permissions_and_input_do_not_reach_providers(self, action):
        for query in ("source=trakt", "source=tmdb&page=0", "source=upcoming&days=44",
                      "source=bangumi&weekday=8", "source=../", "kind=bad"):
            with self.subTest(query=query):
                self.assertEqual(self.get("browse?" + query).status_code, 403 if query == "source=trakt" else 400)
        self.assertEqual(self.web.post("discover/preferences", {}, csrf="x").status_code, 403)
        self.assertEqual(self.web.post("discover/resume", {}, csrf="x").status_code, 403)
        self.web.user.pris = "订阅管理"
        for path in ("browse", "preferences", "people/12", "people/12/profile"):
            self.assertEqual(self.get(path).status_code, 403)
        self.assertEqual(self.post({}).status_code, 403)
        self.assertEqual(self.web.post("discover/resume", {}).status_code, 403)
        self.assertEqual(action.mock_calls, [])

    @patch("app.mediaserver.client.emby.RequestUtils")
    @patch.object(Jellyfin, "_request")
    def test_episode_clients_never_use_the_default_user(self, jellyfin, emby):
        for cls, request in ((Emby, emby), (Jellyfin, jellyfin)):
            client = object.__new__(cls)
            client._host = "https://example.org/"
            client._apikey = "test"
            client._user = "admin"
            query = request.return_value.get_res
            for invalid in ("", None, "bad/id"):
                self.assertRaises(ValueError, client.resume_episodes, invalid)
            query.assert_not_called()
            query.return_value.status_code = 200
            query.return_value.json.return_value = {"Items": [{"Id": "1"}]}
            self.assertEqual(client.resume_episodes("viewer"), [{"Id": "1"}])
            self.assertTrue(query.call_args.args[0].endswith("/Users/viewer/Items"))
            params = query.call_args.kwargs["params"]
            self.assertEqual(params["Filters"], "IsResumable")
            self.assertEqual(params["IncludeItemTypes"], "Episode")
            self.assertTrue(params["EnableUserData"])

    @patch.object(discover_pages, "MediaDb")
    @patch.object(discover_pages, "MediaServer")
    def test_episode_resume_uses_the_bound_viewer_and_never_projects_other_userdata(self, server, synced):
        client = server.return_value
        profiles = ViewingProfiles()
        owner = self.web.user.account_key
        self.assertEqual(self.get("episodes?revision=old").status_code, 409)
        self.assertEqual(self.get("episodes?revision=" + profiles.revision(owner)).get_json()["items"], [])
        client.server.resume_episodes.assert_not_called()
        client.get_type.return_value.value = profiles.kind.title()
        client.get_web_item_url.return_value = "https://example.org/episode"
        synced.return_value.film_rows.return_value = []
        row = {"Id": "ep-1", "SeriesId": "show-1", "SeriesName": "Show", "Type": "Episode",
               "RunTimeTicks": 9000000000, "ParentIndexNumber": 2, "IndexNumber": 3,
               "ProviderIds": {"Tmdb": "789"}, "UserData": {"PlaybackPositionTicks": 4500000000, "Rating": 9}}
        client.server.resume_episodes.return_value = [row, row, dict(row, SeriesId="invalid/id"),
                                                     dict(row, SeriesId="show-2", UserData={"Played": True})]
        with patch.object(ViewingProfiles, "users", return_value={"bound": "Viewer"}):
            profiles.assign(owner, "bound")
            items = self.get("episodes?revision=" + profiles.revision(owner) + "&user=another").get_json()["items"]
        client.server.resume_episodes.assert_called_once_with("bound")
        self.assertEqual(len(items), 1)
        self.assertEqual(items[0]["progress_percent"], 50)
        self.assertEqual(items[0]["episode"], "S02E03")
        self.assertEqual((items[0]["season"], items[0]["spec_episode"]), (2, 3))
        self.assertEqual(items[0]["tmdbid"], "")
        self.assertEqual(items[0]["item_id"], "show-1")
        self.assertNotIn("UserData", items[0])

    @patch.object(discover_pages, "WebAction")
    def test_emby_write_uses_current_binding_and_item_only(self, action):
        revision = self.get("preferences").get_json()["revision"]
        payload = {"item_id": "300", "user_id": "spoof", "revision": "stale"}
        add = action.add_library_featured_to_continue
        self.assertEqual(self.web.post("discover/resume", payload).status_code, 409)
        self.assertEqual(self.web.post("discover/resume", dict(payload, revision=revision, item_id="-/")).status_code, 400)
        add.assert_not_called()
        add.return_value = {"code": 0, "already": True, "position_ticks": 1500}
        self.assertEqual(self.web.post("discover/resume", dict(payload, revision=revision)).get_json(),
                         {"already": True, "added": False})
        add.assert_called_once_with({"item_id": "300"})
        add.return_value = {"code": 1, "msg": "仅限 Emby"}
        self.assertEqual(self.web.post("discover/resume", dict(payload, revision=revision)).status_code, 422)

    @patch.object(discover_pages, "WebAction")
    def test_native_charts_follow_personal_access_and_device_region(self, action):
        prefix = "/api/v1/mobile/companion/"
        path = "discover/browse?"
        self.assertNotIn("items", self.web.client.get(prefix + path).json)
        with patch("web.security.is_api_key_authorized", return_value=False), \
                patch("web.security.token_user", return_value=self.web.user):
            def phone(endpoint):
                return self.web.client.get(prefix + endpoint, headers={"Authorization": "phone"})

            self.web.user.pris = "我的媒体库"
            self.assertEqual(phone("capabilities").json["charts"], [])
            self.assertEqual(phone(path).status_code, 403)
            self.web.user.pris = "探索"
            expected = [o["id"] for o in discover_pages.chart_options(False)]
            self.assertEqual([o["id"] for o in phone("capabilities").json["charts"]], expected)
            self.assertEqual(phone(path + "source=trakt-watched").status_code, 403)
            self.assertEqual(phone(path + "source=streaming&region=ABC").status_code, 400)
            self.assertEqual(phone(path + "source=upcoming&region=ES").status_code, 400)
            self.assertEqual(action.mock_calls, [])
            fetch = action.return_value.get_recommend
            fetch.return_value = {"code": 0, "Items": [{"id": 12, "title": "TV"}]}
            response = phone(path + "source=streaming&kind=TV&region=ES")
            self.assertEqual(response.json["items"][0]["key"], "TV:12")
            self.assertEqual(fetch.call_args.args[0]["params"]["watch_region"], "ES")
            self.web.user.id = 0
            self.assertIn("trakt-watched", [o["id"] for o in phone("capabilities").json["charts"]])
            fetch.return_value = {"code": 0, "Items": [
                {"id": 12, "orgid": 731, "title": "Show", "type": "TV", "vote": 8},
                {"id": 31, "orgid": "7/ratings", "title": "Bad ID", "type": "TV", "vote": 7},
                {"id": 32, "title": "No ID", "type": "TV", "vote": 6}
            ]}
            response = phone(path + "source=trakt-watched&kind=TV")
            self.assertEqual(response.status_code, 200)
            self.assertEqual(fetch.call_args.args[0]["chart"], "watched")
            self.assertEqual(response.json["items"][0]["key"], "TV:12")
            self.assertEqual([i["rating"].get("trakt_id") for i in response.json["items"]], ["731", None, None])
            self.assertNotIn("trakt_id", phone(path + "source=week&kind=TV").json["items"][0]["rating"])
            self.web.login()
            self.assertNotIn("trakt_id", self.get("browse?source=trakt-watched&kind=TV").json["items"][0]["rating"])

    @patch.object(discover_pages, "WebAction")
    def test_chart_catalog_and_permissions_share_the_same_allowlist(self, action):
        options = discover_pages.chart_options(False)
        self.assertEqual({item["provider"] for item in options}, {"TMDB", "豆瓣", "Bangumi"})
        admin = discover_pages.chart_options(True)
        self.assertEqual({item["id"] for item in admin}, set(discover_pages.SOURCES) - {"upcoming"})
        for item in admin:
            if item["provider"] == "Trakt":
                self.assertEqual(self.get("browse?source=" + item["id"]).status_code, 403)
        for query in ("source=top250&kind=TV", "source=anime&kind=MOV", "source=theaters&kind=TV",
                      "source=streaming&region=ZZ", "source=top-rated&kind=all", "source=trakt-unknown"):
            with self.subTest(query=query):
                self.assertEqual(self.get("browse?" + query).status_code, 400)
        self.assertEqual(action.mock_calls, [])
        self.web.user.id = 0
        self.web.login()
        request = action.return_value.get_recommend
        request.return_value = {"code": 0, "Items": [{"id": 12, "title": "Test"}]}
        for item in admin:
            for kind in item["kinds"]:
                with self.subTest(chart=item["id"], kind=kind):
                    result = self.get(f"browse?source={item['id']}&kind={kind}")
                    self.assertEqual(result.status_code, 200)
                    self.assertEqual(result.json["label"], item["provider"] + " · " + item["title"])
                    if kind != "all":
                        self.assertEqual(result.json["items"][0]["type"], kind)

    @patch.object(discover_pages, "WebAction")
    def test_charts_forward_only_the_selected_filters(self, action):
        request = action.return_value.get_recommend
        request.return_value = {"code": 0, "Items": []}
        for source, subtype, kind in (
            ("tmdb", "hm", "MOV"), ("tmdb", "ht", "TV"), ("top-rated", "top", "TV"),
            ("now-playing", "nm", "MOV"), ("on-air", "nt", "TV"), ("soon", "upcoming", "MOV"),
            ("top250", "dbtop", "MOV"), ("douban", "dbhm", "MOV"), ("douban", "dbht", "TV"),
            ("chinese-weekly", "dbct", "TV"), ("global-weekly", "dbgt", "TV"), ("anime", "dbdh", "TV"),
            ("variety", "dbzy", "TV"), ("showing", "dbom", "MOV"), ("douban-soon", "dbnm", "MOV"),
        ):
            with self.subTest(source=source, kind=kind):
                self.get(f"browse?source={source}&kind={kind}&page=2&subtype=sim")
                self.assertEqual(request.call_args.args[0], {"type": kind, "subtype": subtype, "page": 2})
        for window, kind in (("week", "all"), ("week", "MOV"), ("day", "TV")):
            self.get(f"browse?source={window}&kind={kind}")
            self.assertEqual(request.call_args.args[0],
                             {"type": "TRENDING", "subtype": kind, "window": window, "page": 1})
        self.get("browse?source=streaming&kind=TV&region=JP&sort_by=foo")
        self.assertEqual(request.call_args.args[0], {
            "type": "DISCOVER", "subtype": "TV", "page": 1,
            "params": {"watch_region": "JP", "with_watch_monetization_types": "flatrate", "sort_by": "popularity.desc"},
        })
        self.get("browse?source=theaters&region=HK")
        self.assertEqual(request.call_args.args[0]["params"],
                         {"region": "HK", "with_release_type": "2|3", "sort_by": "popularity.desc"})
        self.web.user.id = 0
        self.web.login()
        for chart in ("trending", "popular", "watched"):
            request.return_value = {"code": 0, "Items": [{"id": 2, "title": "X"}], "more": True}
            result = self.get(f"browse?source=trakt-{chart}&kind=TV&page=6&chart=bad")
            self.assertEqual(request.call_args.args[0],
                             {"type": "TRAKT", "subtype": "show", "chart": chart, "page": 6})
            self.assertTrue(result.json["more"])
            self.assertEqual(result.json["offset"], 100)
        result = self.get("browse?source=trakt&kind=MOV&page=5")
        self.assertFalse(result.json["more"])
        self.assertEqual(request.call_args.args[0], {"type": "TRAKT", "subtype": "movie", "page": 5})

    @patch.object(discover_pages, "WebAction")
    def test_mixed_browse_paginates_two_feeds_without_an_extra_page(self, action):
        request = action.return_value.get_recommend
        def response(kind, size):
            return {"code": 0, "Items": [{"id": i + 1, "type": kind, "title": "Title"} for i in range(size)]}
        request.side_effect = [response("MOV", 20), response("TV", 20), response("MOV", 10), response("TV", 10)]
        first = self.get("browse?source=tmdb&kind=all").json
        self.assertTrue(first["more"])
        self.assertEqual([item["key"] for item in first["items"][:2]], ["MOV:1", "TV:1"])
        second = self.get("browse?source=tmdb&kind=all&page=2").json
        self.assertFalse(second["more"])
        self.assertEqual(second["offset"], 40)

    @patch.object(discover_pages, "WebAction")
    def test_provider_cards_filters_and_calendar(self, action):
        request = action.return_value.get_recommend
        request.side_effect = lambda data: {"code": 0, "Items": [
            {"id": 26, "title": "A", "type": data["type"], "fav": "2", "rssid": "private",
             "image": "https://image.tmdb.org/t/p/w500/26.jpg"}]}
        items = self.get("browse?source=tmdb&kind=all&page=2").get_json()["items"]
        self.assertEqual([i["key"] for i in items], ["MOV:26", "TV:26"])
        self.assertTrue(items[0]["local"])
        self.assertNotIn("rssid", items[0])
        self.assertEqual(request.call_args.args[0], {"type": "TV", "subtype": "ht", "page": 2})
        request.side_effect = None
        request.return_value = {"code": 0, "Items": [{"id": "DB:12", "title": "Title", "vote": 9.0}]}
        db = self.get("browse?source=top250").get_json()
        self.assertEqual(db["items"][0]["tmdbid"], "DB:12")
        self.assertEqual(db["items"][0]["rating"], {"label": "豆瓣", "display": "9.0"})
        request.return_value = {"code": 0, "Items": [{"id": "BG:9", "type": "TV", "title": "Anime", "weekday": "星期一"}]}
        bg = self.get("browse?source=bangumi&weekday=1").get_json()["items"][0]
        self.assertEqual((bg["key"], bg["tmdbid"], bg["weekday"]), ("TV:BG:9", "", "星期一"))
        self.assertEqual(request.call_args.args[0]["week"], 1)
        action.get_up_next.return_value = {"code": 0, "Items": [
            {"id": n, "title": "Event", "event_id": str(n), "event_date": f"2026-12-{n:02}"}
            for n in range(21, 0, -1)]}
        page = self.get("browse?source=upcoming&region=JP&days=30&page=2").get_json()
        self.assertEqual(page["items"][0]["event_id"], "21")
        self.assertFalse(page["more"])
        action.get_up_next.assert_called_once_with({"region": "JP", "days": 30, "limit": 60})

    @patch("web.backend.film_detail.Media")
    def test_web_credits_use_existing_profiles_without_changing_companion_data(self, media):
        metadata = media.return_value.get_tmdb_info
        metadata.return_value = AsObj(id=80, credits={
            "crew": [{"name": "Director", "id": 45, "job": "Director", "profile_path": "/portrait.jpg"}],
            "cast": [{"name": "Actor", "id": 46, "character": "  Lead  ", "profile_path": "/face.png"},
                     {"name": "Extra", "id": 47, "character": None, "profile_path": "https://private.invalid/img"}]})
        film = self.web.client.get("/api/web/films/MOV/80/info").get_json()
        metadata.assert_called_once()
        director, actor, extra = film["people"]
        self.assertEqual(director["image"], "https://image.tmdb.org/t/p/w185/portrait.jpg")
        self.assertEqual(actor["image"], "https://image.tmdb.org/t/p/w185/face.png")
        self.assertEqual(actor["character"], "Lead")
        self.assertEqual(extra, {"role": "actor", "id": "47", "name": "Extra"})
        with patch("web.security.token_user", return_value=self.web.user):
            companion = self.web.client.get("/api/v1/mobile/companion/films/MOV/80/info",
                                            headers={"Authorization": "personal-test"}).get_json()
        self.assertEqual(companion["people"][1], {"role": "actor", "id": "46", "name": "Actor"})

    @patch.object(discover_pages, "Media")
    def test_profile_is_requested_separately_and_keeps_the_configured_language(self, media):
        person = media.return_value.person
        for pid in ("0", "012", "name", "1１", "12345678901234"):
            self.assertEqual(self.get("people/" + pid + "/profile").status_code, 400)
        person.details.assert_not_called()
        person.details.return_value = AsObj(id=45, name="Other name", biography="  Brief bio. \n",
                                           profile_path="/face.jpg", homepage="https://invalid.example/",
                                           translations={"translations": [
                                               {"iso_639_1": "zh", "data": {"biography": "中文"}}]})
        self.assertEqual(self.get("people/45/profile").json, {
            "id": "45", "biography": "Brief bio.", "image": "https://image.tmdb.org/t/p/w185/face.jpg",
        })
        person.details.assert_called_once_with(person_id="45", append_to_response="")
        person.combined_credits.assert_not_called()

    @patch.object(discover_pages, "Media")
    def test_profile_translations_missing_photos_and_wrong_identity(self, media):
        details = media.return_value.person.details
        url = "people/45/profile"
        for missing in (None, "  ", 123):
            details.return_value = AsObj(id=45, biography=missing, profile_path="//invalid.example/face.jpg",
                                         translations={"translations": [
                                             {"iso_639_1": "en", "data": {"biography": "English"}}]})
            self.assertEqual(self.get(url).json, {"id": "45", "biography": "", "image": ""})
        details.return_value = AsObj(id=46, biography="Another person")
        self.assertEqual(self.get(url).status_code, 503)
        details.side_effect = TimeoutError
        self.assertEqual(self.get(url).status_code, 503)
        media.return_value.person.combined_credits.return_value = AsObj(cast=[], crew=[])
        self.assertEqual(self.get("people/45").json, {"items": [], "more": False})

    @patch("web.backend.film_detail.Media")
    @patch.object(discover_pages, "Media")
    def test_cast_and_creator_links_filter_typed_works(self, media, metadata):
        metadata.return_value.get_tmdb_info.return_value = AsObj(id=80, credits={
            "crew": [{"name": "Director", "id": 45, "job": "Director"}],
            "cast": [{"original_name": "Actor", "id": 46}, {"name": "Extra"}]})
        film = catalog("MOV", "80")
        self.assertEqual([c["id"] for c in film["people"]], ["45", "46"])
        self.assertEqual(film["cast"], ["Actor", "Extra"])
        credits = media.return_value.person.combined_credits
        credits.return_value = AsObj(
            cast=[{"id": 30, "original_name": "Show", "media_type": "tv"}, {"id": 10, "title": "Movie", "media_type": "movie"}],
            crew=[{"id": 10, "title": "Movie", "media_type": "movie"}, {"id": 11, "title": "Other", "media_type": "movie"}])
        self.assertEqual(self.get("people/oops").status_code, 400)
        self.assertEqual([f["key"] for f in self.get("people/45").get_json()["items"]], ["MOV:10", "MOV:11"])
        self.assertEqual([f["key"] for f in self.get("people/45?kind=TV").get_json()["items"]], ["TV:30"])
        credits.assert_called_with(person_id="45")
