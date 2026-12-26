"""Exercise the following board with disposable SQLite and no external calls."""
import json
import re
import sqlite3
from datetime import datetime
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock, patch

from sqlalchemy import create_engine
from sqlalchemy.orm import scoped_session, sessionmaker, Session

from app.db.models import Base, BaseMedia, MEDIASYNCITEMS, RSSMOVIES, RSSTVS, RSSTVEPISODES, RSSHISTORY
from app.helper.db_helper import DbHelper
from app.media import Media
from app.media.tmdbv3api.as_obj import AsObj
from app.rss import Rss
from app.subscribe import Subscribe
from app.subscription_filter_schema import ensure_subscription_filter_schema
from app.utils.types import MediaType
from web.backend import calendar_feed, following
from web.backend.user import User
from web.main import App


class FollowingTest(TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name)
        self.engine = create_engine("sqlite:///" + str(self.path / "sample.db"))
        self.addCleanup(self.engine.dispose)
        Base.metadata.create_all(self.engine)
        sessions = scoped_session(sessionmaker(bind=self.engine, expire_on_commit=False))
        self.addCleanup(sessions.remove)
        self.replace("app.db.main_db._Session", sessions)
        self.replace("web.backend.following._Engine", self.engine)
        self.replace("app.viewing_profiles._Engine", self.engine)
        self.replace("web.backend.calendar_feed._Engine", self.engine)
        self.replace("web.backend.following.Sites").return_value.get_site_names.return_value = ["A", "url?api=secret"]
        self.replace("web.backend.following.Indexer").return_value.get_indexer_names.return_value = ["B"]
        self.client = App.test_client()
        self.users = self.replace("web.main.User").return_value
        self.login("订阅管理,资源搜索")
        with Session(self.engine) as db, db.begin():
            db.add(RSSTVS(NAME="Test", ID=1, YEAR="2024", TMDBID="11", SEASON="S02", TOTAL=4,
                          STATE="R", SAVE_PATH="/secret", ACTIVITY_OWNER="secret-owner", FILTER_AUDIO='["DTS"]',
                          KEYWORD="secret alias", NOTE='{"poster":"https://image.tmdb.org/t/p/w500/test.jpg"}',
                          FILTER_TEAM="Studio", DOWNLOAD_SETTING=77, FILTER_RULE=23))
            db.add(RSSMOVIES(NAME="Film", ID=1, TMDBID="11", STATE="D", IMAGE="https://host.invalid/secret"))
            db.add(RSSTVEPISODES(RSSID="1", EPISODES="[1,3]"))
            db.add(RSSHISTORY(TYPE="TV", TMDBID="11", SEASON="S01", NAME="Test", DESC="secret",
                              FINISH_TIME="2024-01-10 17:30:00"))
        self.rules = {"quality": "4k", "source": ["WEB", "REMUX"], "rss": ["A"], "search": ["B"], "word": "HDR.+"}
        self.helper = DbHelper()

    def replace(self, name, *args):
        item = patch(name, *args)
        self.addCleanup(item.stop)
        return item.start()

    def login(self, permissions):
        user = User({"id": 17, "name": "user", "account_key": "example", "pris": permissions})
        self.users.get.return_value = self.users.get_user.return_value = user
        with self.client.session_transaction() as session:
            session.update(_user_id=user.id, account_key=user.account_key, _ui_csrf="test")

    def change(self, operation, item=None, csrf="test", **kwargs):
        body = {"operation": operation, **kwargs}
        if item:
            body.update({k: item[k] for k in ("rid", "type", "revision")})
        return self.client.post("/api/web/following/change", json=body, headers={"X-UI-CSRF": csrf})

    def items(self):
        return following.board()["items"]

    def test_board_scope_and_csrf(self):
        result = self.client.get("/api/web/following/board")
        self.assertEqual(result.status_code, 200)
        self.assertNotIn("secret", result.text)
        self.assertEqual(result.json["history"][0]["season"], 1)
        self.assertEqual(result.json["items"][0]["season"], 2)
        self.assertEqual(self.client.get("/api/web/following/options").json["rss"], ["A"])
        self.assertEqual(self.change("pause", self.items()[0], csrf="bad").status_code, 403)
        self.login("资源搜索")
        for path in ["board", "options", "schedule/TV/11/2"]:
            self.assertEqual(self.client.get("/api/web/following/" + path).status_code, 403)
        self.assertEqual(self.change("cancel", self.items()[0]).status_code, 403)
        self.login("订阅管理")
        self.assertEqual(self.change("add").status_code, 403)

    def test_season_is_confirmed_and_invalid_dates_stay_unknown(self):
        media = self.replace("web.backend.following.Media").return_value
        media.get_tmdb_tv_season_detail.return_value = AsObj(season_number=2, episodes=[
            {"episode_number": 3, "season_number": 2, "name": "Third", "air_date": "2026-02-29"},
            {"episode_number": 1, "season_number": 2, "name": "First", "air_date": "2026-01-01"},
            {"episode_number": 4, "season_number": 1, "name": "Wrong", "air_date": "2026-01-01"},
        ])
        url = "/api/web/following/schedule/TV/11/"
        self.assertEqual(self.client.get(url + "0").status_code, 400)
        self.assertEqual(self.client.get(url + "2").json["episodes"], [
            {"n": 1, "name": "First", "date": "2026-01-01"}, {"n": 3, "name": "Third", "date": ""}])
        self.assertEqual(self.client.get(url + "3").status_code, 503)
        with patch("web.backend.following.WebAction") as action:
            action.return_value.action.return_value = {"start": "2026-05-23", "release_type": "数字发行"}
            self.assertEqual(following.schedule("MOV", "11", 0)["episodes"][0]["date"], "2026-05-23")

    def test_edit_is_scoped_and_conflicts_do_not_overwrite(self):
        tv, movie = self.items()
        self.assertEqual(self.change("edit", tv, rules=self.rules).status_code, 200)
        self.assertEqual(self.change("cancel", tv).status_code, 409)
        self.assertEqual(self.change("pause", {**tv, "type": "MOV"}).status_code, 409)
        self.assertEqual(self.items()[0]["rules"], self.rules)
        self.assertEqual(self.items()[1], movie)
        with Session(self.engine) as db:
            row = db.get(RSSTVS, 1)
            self.assertEqual((row.FILTER_AUDIO, row.FILTER_TEAM, row.KEYWORD), ('["DTS"]', "Studio", "secret alias"))
            self.assertEqual((row.ACTIVITY_OWNER, row.SAVE_PATH, row.DOWNLOAD_SETTING, row.FILTER_RULE),
                             ("secret-owner", "/secret", 77, 23))
        self.assertEqual(following.board()["history"][0]["action"], "edit")
        self.assertEqual(self.change("cancel", self.items()[0]).status_code, 200)
        self.assertEqual(self.items(), [movie])
        with Session(self.engine) as db:
            self.assertEqual(db.query(RSSTVEPISODES).count(), 0)

    def test_selection_scoped_to_subscription_and_preserved_for_legacy_edits(self):
        options = self.client.get("/api/web/following/options").json["selection"]
        self.assertEqual(options["weight"], 15)
        self.assertIn(options["order"], ("site", "seeder"))
        tv, movie = self.items()
        for bad in (None, {}, {"mode": "score", "weight": 33}, {"mode": "site", "weight": 15}):
            self.assertEqual(self.change("edit", tv, rules=dict(self.rules, selection=bad)).status_code, 400)
        for choice in ({"mode": "seeder"}, {"mode": "site"}, {"mode": "score", "weight": 5}):
            edited = dict(self.rules, selection=choice)
            self.assertEqual(self.change("edit", tv, rules=edited).status_code, 200)
            saved, other = self.items()
            self.assertEqual(saved["rules"], edited)
            self.assertEqual(other, movie)
            self.assertEqual(self.change("edit", tv, rules=self.rules).status_code, 409)
            tv = saved
        self.assertEqual(self.change("edit", tv, rules=self.rules).status_code, 200)
        self.assertEqual(self.items()[0]["rules"]["selection"], choice)

    def test_pause_protects_against_scheduler_and_rss_snapshot(self):
        sub = object.__new__(Subscribe)
        sub.dbhelper = self.helper
        sub.sites = sub.indexer = Mock()
        sub.sites.get_site_names.return_value = sub.indexer.get_indexer_names.return_value = []
        tv, movie = self.items()
        target = SimpleNamespace(type=MediaType.TV, rssid=1, _rss_revision=tv["revision"])
        self.assertEqual(sub.current_rss_matches([target]), [target])
        for item in [movie, tv]:
            self.assertEqual(self.change("pause", item).status_code, 200)
        self.assertEqual(sub.current_rss_matches([target]), [])
        self.assertFalse(self.helper.claim_rss_search("TV", 1, tv["revision"]))
        self.assertTrue(self.helper.update_rss_tv_state(rssid=1, state="R"))
        self.assertTrue(self.helper.update_rss_movie_state(rssid=1, state="R"))
        sub.searcher = Mock()
        sub.subscribe_search_tv(rssid=1)
        sub.subscribe_search_movie(rssid=1)
        sub.searcher.search_one_media.assert_not_called()
        for paused in self.items():
            self.assertEqual(paused["state"], "P")
            self.assertEqual(self.change("resume", paused).status_code, 200)
        self.assertEqual([s["state"] for s in self.items()], ["R", "D"])
        self.assertTrue(self.helper.claim_rss_search("TV", 1, tv["revision"]))
        self.assertFalse(self.helper.claim_rss_search("TV", 1, tv["revision"]))
        self.assertEqual(self.change("pause", self.items()[0]).status_code, 409)
        self.assertEqual(following.board()["history"][0]["action"], "search")
        self.assertTrue(self.helper.update_rss_tv_state(rssid=1, state="R"))
        self.assertEqual(following.board()["history"][0]["action"], "watching")

    def test_invalid_rule_and_legacy_record(self):
        tv = self.items()[0]
        for bad in [{"search":["A"]}, {"quality":"RAW"}, {"source":["fake"]}, {"word":"x"*41}, {"rss":"A"}]:
            self.assertEqual(self.change("edit", tv, rules={**self.rules, **bad}).status_code, 400)
        with Session(self.engine) as db, db.begin():
            db.get(RSSTVS, 1).DESC = json.dumps({"rss_sites": ["A"], "save_path": "/secret"})
        legacy = self.items()[0]
        self.assertIsNone(legacy["rules"])
        self.assertEqual(self.change("edit", legacy, rules=self.rules).status_code, 400)
        self.assertEqual(self.change("pause", legacy).status_code, 200)

    def test_add_uses_explicit_season_and_literal_title_filter(self):
        service = object.__new__(Subscribe)
        service.media = Mock()
        service.media.get_tmdb_season_episodes_num.return_value = 8
        service.dbhelper = self.helper
        self.replace("web.backend.following.Subscribe").return_value = service
        film = SimpleNamespace(type=MediaType.TV, tmdb_id="11", title="Test", tmdb_info={"name":"Test"},
                               year="2024", overview="", get_message_image=lambda:"", get_poster_image=lambda:"",
                               get_season_string=lambda:"S03", release_date="", vote_average=0)
        self.replace("app.subscribe.WebUtils.get_mediainfo_from_id").return_value = film
        rules = dict(self.rules, selection={"mode": "score", "weight": 15})
        body = dict(type="TV", title="Test", tmdbid="11", season=3, rules=rules)
        self.assertEqual(self.change("add", **{**body, "season": True}).status_code, 400)
        self.assertEqual(self.change("add", **body).status_code, 201)
        self.assertEqual(self.change("add", **body).status_code, 409)
        self.assertEqual(self.items()[0]["season"], 3)
        self.assertEqual(self.items()[0]["rules"], rules)
        self.assertEqual(following.board()["history"][0]["action"], "added")

    def test_completion_does_not_collide_on_reused_rss_ids(self):
        for kind, season in [("MOV", None), ("TV", "S01"), ("TV", "S02"), ("TV", "S02")]:
            self.helper.insert_rss_history(10, kind, "Sample", "2026", "9", "", "", season=season)
        completed = [r for r in following.board()["history"] if r["tmdbid"] == "9"]
        self.assertCountEqual([(r["type"], r["season"]) for r in completed],
                              [("MOV", 0), ("TV", 1), ("TV", 2)])

    def test_title_constraint_is_literal_for_both_search_and_rss(self):
        movie = self.items()[1]
        rules = dict(self.rules, selection={"mode": "score", "weight": 10})
        self.assertEqual(self.change("edit", movie, rules=rules).status_code, 200)
        service = object.__new__(Subscribe)
        service.dbhelper = self.helper
        service.sites = service.indexer = Mock()
        service.sites.get_site_names.return_value = ["A"]
        service.indexer.get_indexer_names.return_value = ["B"]
        service.searcher = Mock()
        service.searcher.search_one_media.return_value = (None, {}, 0, 0)
        service.downloader = Mock()
        service.downloader.check_exists_medias.return_value = (False, {}, None)
        film = Mock(type=MediaType.MOVIE, site="A", tmdb_id="11")
        with patch.object(service, "_Subscribe__get_media_info", return_value=film):
            service.subscribe_search_movie(rssid=1)
        filters = service.searcher.search_one_media.call_args.kwargs["filters"]
        self.assertEqual(filters["selection"], rules["selection"])
        self.assertEqual(filters["site"], ["B"])
        self.assertTrue(re.search(filters["include"], "Example.HDR.+.WEB"))
        self.assertFalse(re.search(filters["include"], "Example.HDR10.WEB"))
        poll = object.__new__(Rss)
        poll.filter = Mock()
        poll.filter.check_torrent_filter.return_value = (False, 0, "test")
        poll.check_torrent_rss(film, service.get_subscribe_movies(state="R"), {}, None, None, False, None, None)
        self.assertEqual(poll.filter.check_torrent_filter.call_args.kwargs["filter_args"]["include"],
                         filters["include"])

    def test_upgrade_is_repeatable(self):
        db = self.path / "old.db"
        with sqlite3.connect(db) as conn:
            for table in ["RSS_MOVIES","RSS_TVS"]:
                conn.execute(f"CREATE TABLE {table} (NAME TEXT)")
                conn.execute(f"INSERT INTO {table} VALUES ('preserved')")
        for _ in range(2):
            ensure_subscription_filter_schema(db)
        with sqlite3.connect(db) as conn:
            for table in ["RSS_MOVIES","RSS_TVS"]:
                self.assertEqual(conn.execute(f"SELECT NAME,FILTER_INCLUDE,SELECTION FROM {table}").fetchone(),
                                 ("preserved", None, None))

    def release_service(self, state="R"):
        with Session(self.engine) as db, db.begin():
            db.get(RSSMOVIES, 1).STATE = state
        service = object.__new__(Subscribe)
        service.dbhelper = self.helper
        service.sites = service.indexer = Mock()
        service.sites.get_site_names.return_value = ["A"]
        service.indexer.get_indexer_names.return_value = ["B"]
        service.media = Mock()
        service.media.get_tmdb_movie_release_dates.return_value = {"results": [
            {"iso_3166_1": "US", "release_dates": [{"type": 3, "release_date": "2026-01-10"},
                                                    {"type": 4, "release_date": "2026-02-07"}]},
            {"iso_3166_1": "JP", "release_dates": [{"type": "4", "release_date": "2026-01-27T00:00:00Z"}]},
        ]}
        service.searcher = Mock()
        service.searcher.search_one_media.return_value = (None, {}, 0, 0)
        service.downloader = Mock()
        service.downloader.check_exists_medias.return_value = (False, {}, None)
        service._Subscribe__get_media_info = Mock(return_value=Mock(type=MediaType.MOVIE, tmdb_id="11"))
        self.replace("app.subscribe.server_day").return_value = "2026-01-27"
        self.replace("app.helper.db_helper.server_day").return_value = "2026-01-27"
        return service

    def test_digital_release_dispatch_survives_restart_and_uses_subscription_rules(self):
        service = self.release_service()
        self.assertEqual(self.change("edit", self.items()[1], rules=self.rules).status_code, 200)
        service.subscribe_search_releases()
        search = service.searcher.search_one_media
        search.assert_called_once()
        self.assertEqual(search.call_args.kwargs["filters"]["site"], ["B"])
        self.assertEqual(search.call_args.kwargs["filters"]["pix"], "4k")
        self.assertEqual(self.items()[1]["state"], "R")
        # New worker and fresh scoped session, including a regular RSS search.
        from app.db.main_db import _Session
        _Session.remove()
        fresh = self.release_service()
        fresh.subscribe_search_movie(state="R")
        fresh.subscribe_search_releases()
        fresh.searcher.search_one_media.assert_not_called()
        data = following.calendar("2026-01", False, history=True)
        self.assertEqual(data["searches"], [{"tmdbid": "11", "date": "2026-01-27", "status": "unmatched"}])
        self.assertEqual([log["status"] for log in data["history"] if log["action"] == "digital_search"], ["unmatched"])
        # Manual resource searches are independent from the automatic dispatch.
        fresh.subscribe_search_movie(rssid=1)
        fresh.searcher.search_one_media.assert_called_once()

    def test_pending_search_counts_once_even_if_indexer_raises(self):
        service = self.release_service("D")
        service.searcher.search_one_media.side_effect = RuntimeError("unavailable")
        service.subscribe_search_movie()
        service.subscribe_search_releases()
        service.searcher.search_one_media.assert_called_once()
        self.assertEqual(self.items()[1]["state"], "R")
        self.assertEqual(following.calendar("2026-01", False)["searches"][0]["status"], "failed")

    def test_paused_unmapped_and_later_regional_releases_never_trigger(self):
        service = self.release_service("P")
        service.subscribe_search_releases()
        service.media.get_tmdb_movie_release_dates.assert_not_called()
        with Session(self.engine) as db, db.begin():
            movie = db.get(RSSMOVIES, 1)
            movie.STATE = "R"
            movie.TMDBID = "DB:11"
        service.subscribe_search_releases()
        service.media.get_tmdb_movie_release_dates.assert_not_called()
        with Session(self.engine) as db, db.begin():
            db.get(RSSMOVIES, 1).TMDBID = "11"
        for day in ("2026-01-10", "2026-02-07"):
            with patch("app.subscribe.server_day", return_value=day), patch("app.helper.db_helper.server_day", return_value=day):
                service.subscribe_search_releases()
        service.media.get_tmdb_movie_release_dates.return_value = {}
        service.subscribe_search_releases()
        service.searcher.search_one_media.assert_not_called()
        self.assertEqual(following.calendar("2026-01", False)["searches"], [])

    def test_release_dispatch_checks_day_and_database_uniqueness(self):
        service = self.release_service()
        self.assertTrue(self.helper.claim_rss_search("MOV", 1, self.items()[1]["revision"], digital=True))
        self.assertFalse(self.helper.start_release_search(1, "11", "2026-01-26"))
        self.assertTrue(self.helper.start_release_search(1, "11", "2026-01-27"))
        self.assertFalse(self.helper.start_release_search(1, "11", "2026-01-27"))
        service.searcher.search_one_media.assert_not_called()

    def calendar_fixture(self):
        clock = self.replace("web.backend.calendar_feed.server_now")
        clock.return_value = datetime(2026, 1, 27, 2, 59)
        media = self.replace("web.backend.calendar_feed.Media").return_value
        media.get_tmdb_movie_release_dates.return_value = AsObj(results=[
            {"iso_3166_1": "JP", "release_dates": [{"type": 4, "release_date": "2026-01-28"}]},
            {"iso_3166_1": "US", "release_dates": [
                {"type": 3, "release_date": "2026-01-27"}, {"type": 4, "release_date": "2026-01-30"},
                {"type": 5, "release_date": "2026-01-30"}, {"type": 4, "release_date": "2026-02-01"}]}])
        media.get_tmdb_tv_season_detail.return_value = AsObj(season_number=2, episodes=[
            {"season_number": 2, "episode_number": 2, "name": "Second", "air_date": "2026-01-28"}])
        movies = [dict(type="MOV", title="Public", tmdbid="42")]
        for name in ("get_tmdb_trending", "get_tmdb_upcoming_movies", "get_tmdb_hot_movies", "get_tmdb_discover"):
            getattr(media, name).return_value = movies
        return clock, media

    def test_account_calendar_language_is_carried_to_background_workers_and_deduplicated(self):
        from app.media.tmdb_locale import display_language
        clock, media = self.calendar_fixture()
        media.get_tmdb_trending.side_effect = lambda *a, **kw: [
            dict(type="MOV", title=display_language(), tmdbid="99")]
        workers = set()

        def episode_info(*args, **kwargs):
            workers.add(display_language())
            return AsObj(season_number=2, episodes=[])

        media.get_tmdb_tv_season_detail.side_effect = episode_info
        self.login("探索,订阅管理")
        with patch.object(calendar_feed, "Thread") as thread:
            for _ in range(2):
                result = self.client.post("/api/web/tmdb-preferences", json={"language": "ja-JP"},
                                          headers={"X-UI-CSRF": "test"})
                self.assertEqual(result.status_code, 200)
            thread.assert_called_once()
            thread.call_args.kwargs["target"]()
        self.assertIn("ja-JP", workers)
        calendar_feed.refresh_calendars()
        def titles():
            return {e["title"] for e in self.client.get("/api/web/following/agenda").json["events"]
                    if e["tmdbid"] == "99"}
        self.assertEqual(titles(), {"ja-JP"})
        self.client.post("/api/web/tmdb-preferences", json={"language": "inherit"}, headers={"X-UI-CSRF": "test"})
        self.assertEqual(titles(), {display_language()})

    def test_manual_refresh_shares_the_lease_and_preserves_the_last_good_calendar(self):
        clock, media = self.calendar_fixture()
        url = "/api/web/following/agenda"
        refresh = url + "/refresh"
        mobile = "/api/v1/mobile/companion/following/agenda/refresh"
        csrf = {"X-UI-CSRF": "test"}
        token = {"Authorization": "personal-test"}
        self.login("探索,订阅管理")
        self.assertFalse(self.client.get(url).json["canRefresh"])
        self.assertEqual(self.client.post(refresh, json={}, headers=csrf).status_code, 403)
        with patch("web.security.token_user", return_value=self.users.get.return_value):
            self.assertEqual(self.client.post(mobile, json={}, headers=token).status_code, 403)
        self.users.get.return_value.id = 0
        self.assertEqual(self.client.post(refresh, json={}).status_code, 403)
        calendar_feed.refresh_calendar()
        saved = self.client.get(url).json
        self.assertTrue(saved["canRefresh"])
        media.reset_mock()
        clock.return_value = datetime(2026, 1, 27, 2, 59, 30)
        with patch.object(calendar_feed, "Thread") as thread:
            self.assertTrue(self.client.post(refresh, json={}, headers=csrf).json["refreshing"])
            with patch("web.security.token_user", return_value=self.users.get.return_value):
                self.assertTrue(self.client.post(mobile, json={}, headers=token).json["refreshing"])
            calendar_feed.refresh_calendar()
            thread.assert_called_once()
            self.assertEqual(self.client.get(url).json["events"], saved["events"])
            self.assertFalse(media.method_calls)
            thread.call_args.kwargs["target"]()
            self.assertFalse(self.client.get(refresh).json["refreshing"])
            media.get_tmdb_hot_movies.assert_called_once()
            updated = self.client.get(url).json["updated"]
            self.assertNotEqual(saved["updated"], updated)
            with patch.object(calendar_feed, "collect", side_effect=ValueError()):
                self.client.post(refresh, json={}, headers=csrf)
                thread.call_args.kwargs["target"]()
            failed = self.client.get(url).json
            self.assertEqual((failed["updated"], failed["events"]), (updated, saved["events"]))
            self.assertTrue(failed["partial"])
            self.assertFalse(calendar_feed.refreshing())
            thread.return_value.start.side_effect = RuntimeError()
            self.assertEqual(self.client.post(refresh, json={}, headers=csrf).status_code, 503)
            self.assertFalse(calendar_feed.refreshing())

    def test_movie_releases_outside_the_calendar_are_shared_by_all_detail_views(self):
        _, media = self.calendar_fixture()
        dates = media.get_tmdb_movie_release_dates
        dates.return_value["results"].append({"iso_3166_1": "FR", "release_dates": [
            {"type": 1, "release_date": "2025-10-12"}, {"type": 2, "release_date": "2025-10-25"},
            {"type": "4", "release_date": "2026-01-26T00:00:00Z"}, {"type": 6, "release_date": "2028-03-01"},
            {"type": 4, "release_date": "unknown"}, {"type": 9, "release_date": "2025-01-01"}]})
        path = "films/MOV/10001/releases"
        url = "/api/web/" + path
        self.login("我的媒体库")
        self.assertEqual(self.client.get("/api/web/films/MOV/DB:1/releases").status_code, 400)
        dates.assert_not_called()
        data = self.client.get(url).json
        dates.assert_called_once_with("10001")
        self.assertEqual(data["today"], "2026-01-27")
        self.assertEqual(data["dates"]["GLOBAL"], {"影院上映": "2026-01-27", "数字发行": "2026-01-26",
                         "实体发行": "2026-01-30", "首映": "2025-10-12", "限定上映": "2025-10-25", "电视播出": "2028-03-01"})
        self.assertEqual(data["dates"]["US"]["数字发行"], "2026-01-30")
        self.assertEqual(data["dates"]["FR"]["数字发行"], "2026-01-26")
        with patch("web.security.token_user", return_value=self.users.get.return_value):
            response = self.client.get("/api/v1/mobile/companion/" + path, headers={"Authorization": "personal-test"})
            self.assertEqual(response.json, data)
        dates.return_value = {"results": []}
        self.assertEqual(self.client.get(url).json["dates"], {})
        dates.return_value = {}
        self.assertEqual(self.client.get(url).status_code, 503)
        self.login("")
        self.assertEqual(self.client.get(url).status_code, 403)

    def test_agenda_search_requires_both_permissions_and_returns_tmdb_movies(self):
        url = "/api/web/following/agenda/search"
        with patch("web.backend.film_detail.Media") as media:
            search = media.return_value.search.movies
            for permissions in ["探索", "资源搜索", "订阅管理"]:
                self.login(permissions)
                self.assertEqual(self.client.get(url + "?q=Film").status_code, 403)
            self.login("探索,资源搜索")
            self.assertEqual(self.client.get(url + "?q=Film&page=0").status_code, 400)
            self.assertEqual(self.client.get(url + "?q= ").status_code, 400)
            search.assert_not_called()
            search.return_value = [AsObj(id=10001, title="译名", original_title="Film", release_date="2028-01-01"),
                                   {"id": "DB:12", "title": "Unknown"}, {"id": 10001, "title": "译名"}]
            response = self.client.get(url + "?q=Film(2028)&page=2")
            search.assert_called_once_with({"query": "Film", "year": "2028", "page": 2})
            self.assertEqual([item["key"] for item in response.json["items"]], ["MOV:10001"])
            self.assertEqual(response.json["items"][0]["title"], "译名")
            with patch("web.security.token_user", return_value=self.users.get.return_value):
                mobile = self.client.get("/api/v1/mobile/companion/following/agenda/search?q=Film(2028)&page=2",
                                         headers={"Authorization": "personal-test"})
            self.assertEqual(mobile.json, response.json)
            search.side_effect = ValueError()
            self.assertEqual(self.client.get(url + "?q=Film").status_code, 503)

    def test_snapshot_rollover_failure_and_incremental_subscriptions(self):
        clock, media = self.calendar_fixture()
        def read():
            return following.agenda(discover=True, follow=True)

        self.assertTrue(read()["pending"])
        calendar_feed.refresh_calendar()
        first = read()
        self.assertFalse(first["partial"] or first["pending"] or first["stale"])
        self.assertEqual(first["nextUpdate"], "2026-01-27T03:00")
        self.assertEqual((first["start"], first["end"]), ("2025-12-01", "2026-05-06"))
        self.assertEqual(first["schedules"]["TV:11:2"], [{"n": 2, "name": "Second", "date": "2026-01-28"}])
        self.assertEqual([e["date"] for e in first["schedules"]["MOV:11:0"]], ["2026-01-28"])
        self.engine.dispose()
        calendar_feed.refresh_calendar()
        self.assertEqual(read(), first)
        media.get_tmdb_hot_movies.assert_called_once()
        clock.return_value = datetime(2026, 1, 27, 3, 0)
        self.assertTrue(read()["stale"])
        calendar_feed.refresh_calendar()
        fresh = read()
        self.assertFalse(fresh["stale"])
        self.assertEqual(fresh["nextUpdate"], "2026-01-28T03:00")
        self.assertEqual(media.get_tmdb_hot_movies.call_count, 2)
        with Session(self.engine) as db, db.begin():
            db.add(RSSMOVIES(ID=2, NAME="New", TMDBID="333"))
        media.reset_mock()
        calendar_feed.refresh_calendar()
        media.get_tmdb_hot_movies.assert_not_called()
        media.get_tmdb_movie_release_dates.assert_called_once_with("333", refresh=True)
        self.assertIn("MOV:333:0", read()["schedules"])
        clock.return_value = datetime(2026, 1, 28, 3, 0)
        media.get_tmdb_movie_release_dates.return_value = {}
        media.get_tmdb_tv_season_detail.return_value = {}
        calendar_feed.refresh_calendar()
        failed = read()
        self.assertTrue(failed["partial"] and failed["stale"])
        self.assertEqual(failed["updated"], fresh["updated"])
        self.assertEqual(failed["events"][:len(fresh["events"])], fresh["events"])
        self.assertEqual(failed["schedules"]["TV:11:2"], first["schedules"]["TV:11:2"])
        calendar_feed.refresh_calendar()
        media.get_tmdb_hot_movies.assert_called_once()
        with patch.object(calendar_feed, "language", return_value="other"):
            self.assertTrue(read()["pending"])
            self.assertFalse(read()["events"])

    def test_tmdb_heat_is_independent_of_rating_and_missing_values_are_neutral(self):
        info = {"id": 42, "title": "Film", "vote_average": 9}
        cards = Media._Media__dict_tmdbinfos(
            [AsObj(**info, popularity=value) for value in (42.75, None, float("nan"), -1)], MediaType.MOVIE)
        self.assertEqual([card["popularity"] for card in cards], [42.75, 0, 0, 0])
        self.assertEqual({card["vote"] for card in cards}, {9})

    def test_feature_order_precedes_heat_and_is_independent_of_source_order(self):
        def movie(mid, popularity, **extra):
            return dict(type="MOV", key=f"MOV:{mid}", n=0, date="2026-01-30", name="数字发行",
                        backdrop="/art", popularity=popularity, **extra)
        rows = [movie(3, 8), movie(2, 8), movie(1, 1, subscribed=True), movie(4, 12, local=True),
                movie(5, 2), movie(6, 9), dict(movie(7, 50), backdrop=""),
                dict(movie(8, 18), type="TV", key="TV:8", name="Episode")]
        for events in (rows, list(reversed(rows))):
            following.rank_features(events, {"MOV:5", "MOV:4"})
            ordered = sorted((r for r in events if "feature_rank" in r), key=lambda r: r["feature_rank"])
            self.assertEqual([r["key"] for r in ordered],
                             ["MOV:1", "MOV:5", "MOV:6", "MOV:2", "MOV:3", "TV:8", "MOV:4"])

    def test_calendar_retains_popularity_and_out_of_window_releases(self):
        _, media = self.calendar_fixture()
        card = media.get_tmdb_discover.return_value[0]
        card.update(popularity=42.75, backdrop="https://image.tmdb.org/t/p/original/film.jpg")
        media.get_tmdb_movie_release_dates.return_value.results[1]["release_dates"].append(
            {"type": 3, "release_date": "2025-07-04"})
        calendar_feed.refresh_calendar()
        media.reset_mock()
        saved = following.agenda(discover=True, follow=False)
        self.assertEqual(saved["releases"]["42"]["US"]["影院上映"], "2025-07-04")
        self.assertEqual(saved["releases"]["42"]["GLOBAL"]["数字发行"], "2026-01-28")
        self.assertEqual({e["popularity"] for e in saved["events"]}, {42.75})
        self.assertTrue(all(e["date"] >= saved["start"] for e in saved["events"]))
        self.assertEqual(set(following.agenda(discover=False, follow=True)["releases"]), {"11"})
        self.login("探索")
        public = self.client.get("/api/web/following/agenda").json
        self.assertEqual(set(public["releases"]), {"42"})
        self.assertEqual(min(row["feature_rank"] for row in public["events"]), 0)
        self.assertEqual(media.method_calls, [])

    def test_agenda_is_local_scoped_and_shared_with_native(self):
        _, media = self.calendar_fixture()
        # Another scheduler firing during the provider call must not start a second generation.
        media.get_tmdb_hot_movies.side_effect = lambda **kw: (calendar_feed.refresh_calendar() or
                                                               media.get_tmdb_upcoming_movies.return_value)
        calendar_feed.refresh_calendar()
        media.get_tmdb_hot_movies.assert_called_once()
        media.reset_mock()
        route = "following/agenda?history=1"
        url = "/api/web/" + route
        self.login("资源搜索")
        self.assertEqual(self.client.get(url).status_code, 403)
        self.login("探索")
        public = self.client.get(url).json
        self.assertEqual((public["schedules"], public["history"], public["searches"]), ({}, [], []))
        self.assertEqual({e["tmdbid"] for e in public["events"]}, {"42"})
        us = [e for e in public["events"] if e["region"] == "US"]
        self.assertEqual({e["name"]: e["date"] for e in us}, {"影院上映": "2026-01-27", "数字发行": "2026-01-30",
                                                               "实体发行": "2026-01-30"})
        self.assertEqual({e["digital_date"] for e in us}, {"2026-01-28"})
        self.login("订阅管理")
        self.assertEqual({e["tmdbid"] for e in self.client.get(url).json["events"]}, {"11"})
        self.login("探索,订阅管理")
        response = self.client.get(url)
        self.assertNotIn("secret", response.text)
        with patch("web.security.token_user", return_value=self.users.get.return_value):
            mobile = self.client.get("/api/v1/mobile/companion/" + route, headers={"Authorization": "personal-test"})
        self.assertEqual(mobile.json, response.json)
        self.assertEqual([e["date"] for e in calendar_feed.public_month("2026-01")[0]], ["2026-01-28"])
        self.assertEqual(media.method_calls, [])

    def test_agenda_deduplicates_and_uses_live_permissions_and_local_stock(self):
        _, media = self.calendar_fixture()
        media.get_tmdb_discover.return_value = [dict(type="MOV", title="Film", tmdbid=11)]
        calendar_feed.refresh_calendar()
        self.assertEqual(media.get_tmdb_movie_release_dates.call_count, 2)
        self.replace("app.db.media_db._Engine", self.engine)
        self.replace("web.ui.MediaServer").return_value.get_type.return_value = SimpleNamespace(value="jf")
        BaseMedia.metadata.create_all(self.engine)
        with Session(self.engine) as db, db.begin():
            db.add_all([MEDIASYNCITEMS(ITEM_TYPE="Movie", SERVER="jf", TMDBID="11"),
                        MEDIASYNCITEMS(ITEM_TYPE="Series", SERVER="jf", TMDBID="42"),
                        MEDIASYNCITEMS(ITEM_TYPE="Movie", SERVER="other", TMDBID="42")])
        url = "/api/web/following/agenda"
        self.login("探索,订阅管理")
        rows = self.client.get(url).json["events"]
        self.assertFalse(any("local" in row for row in rows))
        self.assertEqual(len(rows), len({(r["tmdbid"], r["name"], r["region"]) for r in rows}))
        self.login("探索,订阅管理,我的媒体库")
        rows = self.client.get(url).json["events"]
        self.assertEqual({row["tmdbid"] for row in rows if row.get("local")}, {"11"})
        with Session(self.engine) as db, db.begin():
            db.query(RSSMOVIES).delete()
            db.query(MEDIASYNCITEMS).delete()
        updated = self.client.get(url).json
        self.assertNotIn("MOV:11:0", updated["schedules"])
        self.assertFalse(any("local" in row for row in updated["events"]))
        self.assertEqual(len(rows), len(updated["events"]))

    def test_calendar_access_and_native_parity(self):
        route = "following/calendar?month=2026-01&history=1"
        web = "/api/web/" + route
        public = self.replace("web.backend.calendar_feed.public_month")
        public.return_value = ([{"type": "MOV", "title": "Public"}], False, False)
        self.assertEqual(self.client.get("/api/web/following/calendar?month=2026-99").status_code, 400)
        self.assertEqual(self.client.get(web).json["events"], [])
        public.assert_not_called()
        self.login("探索")
        self.assertEqual(self.client.get(web).status_code, 403)
        self.login("探索,订阅管理")
        response = self.client.get(web)
        self.assertEqual(response.json["events"][0]["title"], "Public")
        self.assertNotIn("secret", response.text)
        with patch("web.security.token_user", return_value=self.users.get.return_value):
            mobile = self.client.get("/api/v1/mobile/companion/" + route, headers={"Authorization": "personal-test"})
        self.assertEqual(mobile.json, response.json)

    def test_concurrent_calendar_dispatch_uses_a_single_database_marker(self):
        from concurrent.futures import ThreadPoolExecutor
        from threading import Barrier
        from app.db.main_db import _Session

        self.release_service()
        self.assertTrue(self.helper.claim_rss_search("MOV", 1, self.items()[1]["revision"], digital=True))
        ready = Barrier(2)

        def claim():
            try:
                ready.wait(timeout=5)
                return DbHelper().start_release_search(1, "11", "2026-01-27")
            finally:
                _Session.remove()

        with ThreadPoolExecutor(max_workers=2) as pool:
            futures = [pool.submit(claim) for _ in range(2)]
            self.assertCountEqual([f.result(timeout=10) for f in futures], [True, False])
        self.assertEqual(len(following.calendar("2026-01", False)["searches"]), 1)
        self.assertEqual(sum(r["action"] == "digital_search" for r in following.board()["history"]), 1)

    def test_already_owned_does_not_consume_a_dispatch(self):
        service = self.release_service()
        service.downloader.check_exists_medias.return_value = (True, {}, None)
        service.finish_rss_subscribe = Mock()
        service.subscribe_search_releases()
        service.finish_rss_subscribe.assert_called_once()
        service.searcher.search_one_media.assert_not_called()
        self.assertFalse(self.helper.release_dispatched("11", "2026-01-27"))
