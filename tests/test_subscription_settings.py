"""Exercise the native editor against temporary SQLite without contacting media services."""
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock, patch

from sqlalchemy import create_engine
from sqlalchemy.orm import Session, scoped_session, sessionmaker

from app.db.models import Base, RSSMOVIES, RSSTVS, RSSTVEPISODES, SeriesFollow, SubscriptionEvent
from app.helper.db_helper import DbHelper
from app.rss import Rss
from app.subscribe import Subscribe, season_need
from app.utils.types import MediaType
from web.backend import subscription_settings as editor
from web.backend.film_detail import subscription_inventory
from web.backend.user import User
from web.main import App


class SettingsTest(TestCase):
    path = "/api/v1/mobile/companion/films/{}/41/subscription-settings"
    headers = {"Authorization": "person"}
    rules = dict(quality="4k", source=["WEB"], audio=["Atmos"], rss=["A"], search=["B"],
                 word="中字", team="A+B")

    def mock(self, path, **kwargs):
        p = patch(path, **kwargs)
        self.addCleanup(p.stop)
        return p.start()

    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.engine = create_engine("sqlite:///" + str(Path(tmp.name) / "test.db"))
        self.addCleanup(self.engine.dispose)
        Base.metadata.create_all(self.engine)
        sessions = scoped_session(sessionmaker(bind=self.engine, expire_on_commit=False))
        self.addCleanup(sessions.remove)
        self.mock("app.db.main_db._Session", new=sessions)
        self.mock("web.backend.subscription_settings._Engine", new=self.engine)
        self.user = User({"id": 42, "name": "A", "account_key": "one", "pris": "订阅管理,资源搜索,我的媒体库"})
        self.mock("web.security.token_user", side_effect=lambda t: self.user if t == "person" else None)
        self.mock("web.security.is_api_key_authorized", return_value=False)
        self.mock("web.backend.subscription_settings.User").return_value.get.return_value = self.user
        self.mock("web.backend.following.Sites").return_value.get_site_names.return_value = ["A"]
        self.mock("web.backend.following.Indexer").return_value.get_indexer_names.return_value = ["B"]
        self.seasons = [dict(season_number=i, episode_count=6) for i in (0, 1, 2, 4)]
        self.media = SimpleNamespace(title="Sample", year=2022, tmdb_id=41, type=MediaType.TV,
                                     tmdb_info={"seasons": self.seasons}, overview="sample",
                                     get_message_image=lambda: "", get_poster_image=lambda: "",
                                     release_date="2022", vote_average=8)
        self.mock("web.backend.subscription_settings.WebUtils.get_mediainfo_from_id", return_value=self.media)
        self.library = self.mock("web.backend.subscription_settings.subscription_inventory",
                                 return_value={1: set(range(1, 7)), 2: {1, 2}})
        self.client = App.test_client()

    def get(self, kind="TV"):
        response = self.client.get(self.path.format(kind), headers=self.headers)
        self.assertEqual(response.status_code, 200, response.data)
        return response.json

    def post(self, items, op="add", kind="TV", **extra):
        return self.client.post(self.path.format(kind), headers=self.headers,
                                json={"operation": op, "rules": self.rules, "items": items, **extra})

    def test_browser_settings_share_contract_and_require_permissions_and_csrf(self):
        users = self.mock("web.main.User").return_value
        users.get.return_value = users.get_user.return_value = self.user
        with self.client.session_transaction() as session:
            session.update(_user_id=self.user.id, account_key=self.user.account_key, _ui_csrf="test")
        path = "/api/web/films/TV/41/subscription-settings"
        self.assertEqual(self.client.get(path).json, self.get())
        payload = dict(operation="add", items=[dict(number=2, start=3, upgrade=False)], rules=self.rules)
        self.assertEqual(self.client.post(path, json=payload).status_code, 403)
        self.assertEqual(self.client.post(path, json=payload, headers={"X-UI-CSRF": "test"}).status_code, 200)
        row = self.get()["entries"][0]
        self.assertEqual((row["number"], row["start"], row["rules"]), (2, 3, self.rules))
        for permissions in ("订阅管理", "资源搜索"):
            self.user.pris = permissions
            self.assertEqual(self.client.get(path).status_code, 403)

    def test_atomic_multi_season_and_search_rules(self):
        self.assertEqual([r["number"] for r in self.get()["seasons"]], [1, 2, 4])
        items = [dict(number=1, start=1, upgrade=True), dict(number=4, start=3, upgrade=False)]
        self.assertEqual(self.post(items).status_code, 200)
        self.assertEqual(self.post([dict(number=2, start=1, upgrade=False), items[0]]).status_code, 409)
        with Session(self.engine) as db:
            self.assertEqual(db.query(SubscriptionEvent).count(), 2)
            a, b = db.query(RSSTVS).order_by(RSSTVS.SEASON).all()
            self.assertEqual((a.ACTIVITY_OWNER, a.OVER_EDITION, a.SEASON), ("one", 1, "S01"))
            self.assertEqual((b.SEASON, b.CURRENT_EP, b.LACK, b.STATE), ("S04", 3, 4, "D"))
        service = Subscribe.__new__(Subscribe)
        service.dbhelper, service.sites, service.indexer = DbHelper(), Mock(), Mock()
        service.sites.get_site_names.return_value = ["A"]
        service.indexer.get_indexer_names.return_value = ["B"]
        entry = next(iter(service.get_subscribe_tvs(state="D", with_owner=True).values()))
        self.assertEqual(entry["filter_restype"], ["WEB"])
        self.assertEqual(entry["filter_audio"], ["Atmos"])
        self.assertEqual(entry["filter_team"], r"A\+B")
        self.assertEqual(entry["rss_sites"], ["A"])
        self.assertEqual(entry["search_sites"], ["B"])
        self.assertEqual(entry["filter_pix"], "4k")
        self.assertEqual(entry["filter_include"], "中字")

    def test_mixed_seasons_are_separate_in_search_and_one_rss_poll(self):
        items = [dict(number=1, start=1, upgrade=True), dict(number=2, start=2, upgrade=False),
                 dict(number=4, start=3, upgrade=False)]
        choice = {"mode": "score", "weight": 5}
        self.assertEqual(self.post(items, rules=dict(self.rules, selection=choice)).status_code, 200)
        entry = next(r for r in self.get()["entries"] if r["number"] == 4)
        edit = dict(items[-1], id=entry["id"], revision=entry["revision"])
        self.assertEqual(self.post([edit], "edit", rules=dict(self.rules, selection={"mode": "site"})).status_code, 200)
        strategies = {1: choice, 2: choice, 4: {"mode": "site"}}
        sub = object.__new__(Subscribe)
        sub.dbhelper = DbHelper()
        sub.sites, sub.indexer, sub.downloader, sub.searcher = Mock(), Mock(), Mock(), Mock()
        sub.sites.get_site_names.return_value = ["A"]
        sub.indexer.get_indexer_names.return_value = ["B"]
        sub.downloader.check_exists_medias.return_value = (
            False, {41: [dict(season=2, episodes=[1, 4, 6], total_episodes=6)]}, [])
        sub.searcher.search_one_media.side_effect = lambda **kw: (None, kw["no_exists"], 0, 0)
        sub._Subscribe__get_media_info = Mock(side_effect=lambda *args: Mock(tmdb_id=41, tmdb_info={"id": 41},
                                                                             type=MediaType.TV))
        sub.subscribe_search_tv()
        expected = {1: [], 2: [4, 6], 4: [3, 4, 5, 6]}
        def ranges(calls):
            return {item["season"]: item["episodes"] for need in calls for item in need[41]}
        self.assertEqual(ranges(call.kwargs["no_exists"] for call in sub.searcher.search_one_media.call_args_list),
                         expected)
        for call in sub.searcher.search_one_media.call_args_list:
            season = call.kwargs["no_exists"][41][0]["season"]
            self.assertEqual(call.kwargs["filters"]["selection"], strategies[season])
        rss = object.__new__(Rss)
        rss._sites = [dict(name="A", rssurl="example")]
        rss.subscribe, rss.downloader = sub, sub.downloader
        rss.dbhelper, rss.media, rss.filter = Mock(), Mock(), Mock()
        rss.dbhelper.is_torrent_rssd.return_value = False
        rss.media.get_cache_info.return_value = {}
        def release(title):
            item = Mock(type=MediaType.TV, tmdb_id=41, tmdb_info={"id": 41}, org_string=title, title="Sample")
            item.get_season_string.return_value = title.split(".")[1][:3]
            item.get_episode_list.return_value = [] if "S01" in title else [4]
            item.set_torrent_info.side_effect = lambda **values: vars(item).update(values)
            return item
        rss.media.get_media_info.side_effect = release
        rss.filter.check_torrent_filter.return_value = True, 1, ""
        rss.parse_rssxml = Mock(return_value=[dict(title="Sample." + tag, enclosure=tag, seeders=15)
                                              for tag in ("S01", "S02E04", "S04E04")])
        rss.downloader.batch_download.return_value = [], {}
        rss.rssdownload()
        calls = rss.downloader.batch_download.call_args_list
        self.assertEqual(len(calls), 3)
        self.assertEqual(ranges(call.args[2] for call in calls), expected)
        for call in calls:
            self.assertEqual(call.args[1][0].get_season_string(), "S%02d" % call.args[2][41][0]["season"])
            self.assertEqual(call.args[1][0]._subscription_selection, strategies[call.args[2][41][0]["season"]])
            self.assertEqual(call.args[1][0].seeders, 15)

    def test_no_overlap_is_not_an_entire_season(self):
        self.assertEqual(season_need(41, 2, 6, 3, None, {41: [dict(season=2, episodes=[1, 2])]}), {})
        self.assertEqual(season_need(41, 2, 6, 2, [1, 3, 4], {41: [dict(season=2, episodes=[1, 4, 6])]})
                         [41][0]["episodes"], [4])

    def test_new_episode_keeps_noncontiguous_gaps_and_start(self):
        self.assertEqual(self.post([dict(number=2, start=3, upgrade=False)]).status_code, 200)
        with Session(self.engine) as db, db.begin():
            row = db.query(RSSTVS).one()
            row.STATE = "R"
            row.LACK = 2
            db.add(RSSTVEPISODES(RSSID=str(row.ID), EPISODES="3,5"))
        sub = object.__new__(Subscribe)
        sub.dbhelper, sub.sites, sub.indexer = DbHelper(), Mock(), Mock()
        sub.sites.get_site_names.return_value = ["A"]
        sub.indexer.get_indexer_names.return_value = ["B"]
        sub.media, sub.metahelper = Mock(), Mock()
        sub.media.get_tmdb_season_episodes_num.return_value = 7
        sub._Subscribe__get_media_info = Mock(return_value=self.media)
        sub.refresh_rss_metainfo()
        with Session(self.engine) as db:
            self.assertEqual(db.query(RSSTVEPISODES).one().EPISODES, "3,5,7")
            self.assertEqual(db.query(RSSTVS).one().LACK, 3)

    def test_validate_before_writing(self):
        item = dict(number=1, start=1, upgrade=False)
        for bad in (dict(number=3), dict(number=0), dict(number=True), dict(start=7),
                    dict(start=True), dict(upgrade=1), dict(start=0)):
            self.assertEqual(self.post([dict(item, **bad)]).status_code, 400)
        for bad in (dict(selection={"mode": "score"}), dict(source=["X"]), dict(quality="2160"), dict(team="https://secret"),
                    dict(rss=["other"]), dict(audio=["unknown"]), dict(word="x"*41)):
            self.assertEqual(self.post([item], rules=dict(self.rules, **bad)).status_code, 400)
        self.assertEqual(self.post([item, item]).status_code, 400)
        self.assertEqual(self.post([item, dict(number=4, start=1, upgrade=True)]).status_code, 409)
        self.assertEqual(self.post([dict(number=2, start=3, upgrade=True)]).status_code, 409)
        self.assertFalse(self.get()["entries"])

    def test_movie_edit_preserves_owner_and_stale_cancel_rejected(self):
        self.media.type = MediaType.MOVIE
        self.library.return_value = True
        self.assertTrue(self.get("MOV")["movieOwned"])
        self.assertEqual(self.post([dict(number=0, start=1, upgrade=True)], kind="MOV").status_code, 200)
        row = self.get("MOV")["entries"][0]
        self.assertEqual(row["rules"], self.rules)
        self.user.account_key = "two"
        self.assertEqual(self.post([dict(row, upgrade=False)], "edit", "MOV").status_code, 200)
        self.assertEqual(self.post([row], "cancel", "MOV").status_code, 409)
        with Session(self.engine) as db:
            item = db.query(RSSMOVIES).one()
            self.assertEqual((item.ACTIVITY_OWNER, item.OVER_EDITION), ("one", 0))
        self.assertEqual(self.post(self.get("MOV")["entries"], "cancel", "MOV").status_code, 200)
        self.assertFalse(self.get("MOV")["entries"])

    def test_selection_change_keeps_upgrade_threshold_and_survives_legacy_edit(self):
        self.media.type = MediaType.MOVIE
        self.library.return_value = True
        item = dict(number=0, start=1, upgrade=True)
        self.assertEqual(self.post([item], kind="MOV").status_code, 200)
        with Session(self.engine) as db, db.begin():
            db.query(RSSMOVIES).one().FILTER_ORDER = 88
        rules = dict(self.rules, selection={"mode": "score", "weight": 20})
        row = self.get("MOV")["entries"][0]
        self.assertEqual(self.post([row], "edit", "MOV", rules=rules).status_code, 200)
        with Session(self.engine) as db:
            self.assertEqual(db.query(RSSMOVIES).one().FILTER_ORDER, 88)
        self.assertEqual(self.post(self.get("MOV")["entries"], "edit", "MOV").status_code, 200)
        self.assertEqual(self.get("MOV")["entries"][0]["rules"], rules)
        with Session(self.engine) as db:
            self.assertEqual(db.query(RSSMOVIES).one().FILTER_ORDER, 88)

    def test_edit_range_clears_cached_missing_and_preserves_other_seasons(self):
        self.assertEqual(self.post([dict(number=n, start=1, upgrade=False) for n in (2, 4)]).status_code, 200)
        row = self.get()["entries"][0]
        with Session(self.engine) as db, db.begin():
            db.add(RSSTVEPISODES(RSSID=str(row["id"]), EPISODES="[1,3]"))
        self.assertEqual(self.post([dict(row, start=3)], "edit").status_code, 200)
        with Session(self.engine) as db:
            self.assertFalse(db.query(RSSTVEPISODES).count())
            self.assertEqual(db.get(RSSTVS, row["id"]).LACK, 4)
            self.assertEqual(db.query(RSSTVS).count(), 2)

    def test_future_seasons_survive_completion_and_skip_duplicates(self):
        rules = dict(self.rules, selection={"mode": "score", "weight": 20})
        self.assertEqual(self.post([dict(number=2, start=1, upgrade=False)],
                                   rules=rules, future=dict(enabled=True, revision="")).status_code, 200)
        with Session(self.engine) as db, db.begin():
            db.query(RSSTVS).delete()
        self.seasons.append(dict(season_number=5, episode_count=0))
        editor.refresh_new_seasons()
        self.assertFalse(self.get()["entries"])
        self.seasons[-1]["episode_count"] = 8
        self.user.pris = "订阅管理"
        editor.refresh_new_seasons()
        self.user.pris += ",资源搜索"
        self.assertFalse(self.get()["entries"])
        editor.refresh_new_seasons()
        editor.refresh_new_seasons()
        settings = self.get()
        self.assertEqual([r["number"] for r in settings["entries"]], [5])
        self.assertEqual(settings["entries"][0]["rules"], rules)
        self.assertEqual(self.post([], future=dict(enabled=False, revision=settings["future"])).status_code, 200)
        with Session(self.engine) as db:
            self.assertIsNone(db.get(SeriesFollow, "41"))

    def test_permissions_and_unknown_inventory(self):
        self.user.pris = "订阅管理,资源搜索"
        self.assertIsNone(self.get()["seasons"][0]["owned"])
        self.library.assert_not_called()
        self.assertEqual(self.post([dict(number=1, start=1, upgrade=True)]).status_code, 409)
        for self.user.pris in ("订阅管理", "资源搜索"):
            self.assertEqual(self.client.get(self.path.format("TV"), headers=self.headers).status_code, 403)
            self.assertEqual(self.post([]).status_code, 403)

    def test_group_inventory_without_streams_or_missing_files(self):
        self.mock("web.backend.film_detail.MediaDb").return_value.film_rows.return_value = [SimpleNamespace(ITEM_ID="A")]
        backend = self.mock("web.backend.film_detail.MediaServer").return_value
        backend.get_type.return_value.value = "Jellyfin"
        fetch = backend.server.film_episodes
        fetch.return_value = {"Items": [dict(ParentIndexNumber=1, IndexNumber=1, IndexNumberEnd=2),
                                        dict(ParentIndexNumber=1, IndexNumber=3, IsMissing=True),
                                        dict(ParentIndexNumber=2, IndexNumber=3)]}
        self.assertEqual(subscription_inventory("TV", "41", ["Series"]), {1: {1, 2}, 2: {3}})
        fetch.assert_called_once_with("A", None)
        fetch.return_value["TotalRecordCount"] = 8
        with self.assertRaises(ValueError):
            subscription_inventory("TV", "41", ["Series"])
