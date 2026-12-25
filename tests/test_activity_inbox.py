"""Exercise real persisted events and Web boundaries with isolated files and fake clients."""
import hashlib
import inspect
import json
import sqlite3
import tempfile
import time
from datetime import datetime
from pathlib import Path
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock, patch

from bencode import bencode
from sqlalchemy import create_engine
from sqlalchemy.orm import Session, scoped_session, sessionmaker

from app import activity_titles, library_search
from app.activity import ActivityLog, SHARED, Task, torrent_digest
from app.activity_monitor import completed, confirm_library, monitor_client, transferred, library_synced, monitor_activity
from app.db import ensure_account_schema
from app.db.models import Base, DOWNLOADHISTORY, DOWNLOADMEDIAIDENTITY, TRANSFERHISTORY
from app.db.models import CalendarSnapshot, RSSMOVIES, RSSTVS
from app.downloader import Downloader
from app.helper import DbHelper
from app.mediaserver.client.jellyfin import Jellyfin
from app.subscribe import Subscribe
from app.utils.types import DownloaderType, MediaServerType, MediaType
from web.backend.user import User
from web.backend import calendar_feed, release_alerts
from web.main import App


class ActivityTest(TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.root = Path(root.name).resolve()
        self.engine = create_engine("sqlite:///" + str(self.root / "events.db"))
        self.addCleanup(self.engine.dispose)
        Base.metadata.create_all(self.engine)
        self.store = ActivityLog(self.engine)
        self.user = User({"id": 12, "name": "viewer", "account_key": "viewer",
                          "pris": "下载管理,订阅管理,我的媒体库,媒体整理"})
        for mock in (patch("app.activity._Engine", self.engine), patch("web.main.User")):
            replacement = mock.start()
            self.addCleanup(mock.stop)
        replacement.return_value.get.return_value = self.user
        replacement.return_value.get_user.return_value = self.user
        self.client = App.test_client()
        with self.client.session_transaction() as s:
            s["_user_id"], s["account_key"], s["_ui_csrf"] = 12, "viewer", "csrf"
        self.media = {"title": "Film", "tmdbid": "14", "type": "MOV", "resolution": "4K",
                      "size": "1 GB", "episode": "", "subscription": True}
        self.digest = "a" * 40
        self.kind = DownloaderType.QB.value

    def create(self, owner="viewer"):
        i = self.store.create(owner, self.media)
        self.store.bind(i, self.kind, self.digest)
        self.store.submitted(i, True)
        return i

    def task(self, i):
        with Session(self.engine) as db:
            return db.get(Task, i)

    def feed(self, query=""):
        response = self.client.get("/api/web/activity" + query)
        self.assertEqual(response.status_code, 200)
        return response.json

    def post(self, url, operation, **kw):
        return self.client.post("/api/web/activity/" + url, json={"operation": operation, **kw},
                                headers={"X-UI-CSRF": "csrf"})

    def release_fixture(self):
        self.user.pris = "探索,订阅管理,资源搜索,下载管理"
        clock = patch("web.backend.release_alerts.server_now")
        self.addCleanup(clock.stop)
        now = clock.start()
        now.return_value = datetime(2026, 2, 1, 15)
        movie = dict(type="MOV", tmdbid="32", name="数字发行", title="Movie", region="GLOBAL",
                     date="2026-02-01", popularity=101, season=0, n=0, secret="hidden")
        tv = dict(type="TV", tmdbid="32", title="Show", date=movie["date"], season=2, n=1, popularity=99)
        events = [movie, movie, tv, dict(movie, tmdbid="1", region="FR"),
                  dict(movie, tmdbid="2", name="影院上映"), dict(movie, tmdbid="3", name="实体发行"),
                  dict(movie, tmdbid="4", date="2026-01-31"), dict(movie, tmdbid="5", date="2026-02-02"),
                  dict(movie, tmdbid="6", popularity=0), dict(tv, tmdbid="7", n=2), dict(tv, tmdbid="8", season=0)]
        with Session(self.engine) as db, db.begin():
            db.add(CalendarSnapshot(LANGUAGE=calendar_feed.language(), PUBLIC=json.dumps({"events": events})))
        return now

    def test_release_alerts_are_opt_in_account_scoped_and_shared_with_mobile(self):
        endpoint = "/api/web/activity/releases"
        headers = {"X-UI-CSRF": "csrf"}
        self.assertEqual(self.client.get(endpoint).status_code, 403)
        now = self.release_fixture()
        self.assertEqual(self.client.get(endpoint).json, {"MOV": False, "TV": False})
        self.assertFalse(self.feed("?alerts=1")["releases"])
        self.assertEqual(self.client.post(endpoint, json={"MOV": True}).status_code, 403)
        for body in ({"MOV": 1}, {"TV": "false"}, {"MOV": True, "account": "other"}, {}, {"bad": False}):
            self.assertEqual(self.client.post(endpoint, json=body, headers=headers).status_code, 400)
        self.assertEqual(self.client.post(endpoint, json={"MOV": True}, headers=headers).json, {"MOV": True, "TV": False})
        self.assertEqual(self.feed("?alerts=1")["releaseUnread"], ["MOV:32:0"])
        self.assertEqual(self.feed("?count=1"), {"unread": 0})
        self.assertEqual(self.feed("?count=1&alerts=1"), {"unread": 1})
        with patch("web.security.token_user", return_value=self.user):
            url = "/api/v1/mobile/companion/activity"
            self.assertEqual(self.client.post(url + "/releases", json={"TV": True}).json, {"MOV": True, "TV": True})
            self.assertEqual(self.client.get(url + "?alerts=1").json, self.feed("?alerts=1"))
        result = self.feed("?alerts=1")
        self.assertEqual(result["releaseUnread"], ["MOV:32:0", "TV:32:2"])
        self.assertNotIn("secret", str(result))
        self.assertEqual(result["items"], [])
        self.assertFalse(release_alerts.inbox(self.engine, "other", False))
        self.assertNotIn("releases", self.feed("?tab=issues&alerts=1"))
        self.assertNotIn("releases", self.feed("?film=MOV:32&alerts=1"))
        self.assertEqual(len(self.feed("?alerts=1&q=show")["releases"]), 1)
        now.return_value = datetime(2026, 2, 2)
        self.client.post(endpoint, json={"MOV": True}, headers=headers)
        self.assertEqual(self.feed("?alerts=1")["unread"], 3)
        self.client.post(endpoint, json={"MOV": False}, headers=headers)
        self.assertEqual(self.feed("?alerts=1")["releaseUnread"], ["TV:32:2"])
        now.return_value = datetime(2026, 2, 9)
        self.assertEqual(self.feed("?alerts=1")["unread"], 0)

    def test_release_alert_daily_limit_is_ranked_and_does_not_refill_after_subscribing(self):
        self.release_fixture()
        release_alerts.preferences(self.engine, "viewer", {"MOV": True})
        with Session(self.engine) as db, db.begin():
            row = db.get(CalendarSnapshot, calendar_feed.language())
            sample = json.loads(row.PUBLIC)["events"][0]
            row.PUBLIC = json.dumps({"events": [dict(sample, tmdbid=str(n), popularity=n)
                                               for n in (10, 55, 33, 11, 33, 21)]})
        self.assertEqual(self.feed("?alerts=1")["releaseUnread"], ["MOV:55:0", "MOV:33:0", "MOV:21:0"])
        with Session(self.engine) as db, db.begin():
            db.add(RSSMOVIES(TMDBID="33", NAME="New"))
        self.assertEqual(self.feed("?alerts=1")["releaseUnread"], ["MOV:55:0", "MOV:21:0"])
        self.user.pris = "下载管理"
        self.assertNotIn("releases", self.feed("?alerts=1"))
        self.assertEqual(self.post("read", "release", releases=["MOV:55:0"]).status_code, 403)

    def test_release_alert_read_undo_and_subscription_filter(self):
        self.release_fixture()
        for kind in ("MOV", "TV"):
            release_alerts.preferences(self.engine, "viewer", {kind: True})
        first = self.feed("?alerts=1")
        self.assertEqual(first["revision"], 0)
        self.assertEqual(self.post("read", "release", releases=["MOV:32:0"]).status_code, 200)
        self.assertEqual([r["id"] for r in self.feed("?alerts=1&tab=unread")["releases"]], ["TV:32:2"])
        batch = self.post("read", "all", revision=0, releases=first["releaseUnread"]).json["batch"]
        self.assertEqual(self.feed("?count=1&alerts=1")["unread"], 0)
        self.post("read", "undo", batch=batch)
        self.assertEqual(self.feed("?alerts=1")["releaseUnread"], ["TV:32:2"])
        own = self.create()
        page = self.feed("?alerts=1")
        batch = self.post("read", "all", revision=page["revision"], releases=page["releaseUnread"]).json["batch"]
        self.assertEqual(self.feed("?alerts=1")["unread"], 0)
        self.post("read", "undo", batch=batch)
        self.assertTrue(self.task(own).unread)
        self.assertEqual(self.feed("?alerts=1")["unread"], 2)
        with patch("web.backend.release_alerts.MediaServer") as server, patch("web.backend.release_alerts.MediaDb") as media:
            server.return_value.get_type.return_value = MediaServerType.JELLYFIN
            media.calendar_movies.return_value = {"32"}
            self.assertEqual([a["id"] for a in release_alerts.inbox(self.engine, "viewer", True)], ["TV:32:2"])
        with Session(self.engine) as db, db.begin():
            db.add(RSSMOVIES(TMDBID="32", NAME="Movie"))
            db.add(RSSTVS(TMDBID="32", SEASON="S01", NAME="Show"))
        self.assertEqual([a["id"] for a in self.feed("?alerts=1")["releases"]], ["TV:32:2"])
        with Session(self.engine) as db, db.begin():
            db.add(RSSTVS(TMDBID="32", SEASON="S02", NAME="Show"))
        self.assertFalse(self.feed("?alerts=1")["releases"])

    def test_film_filter_respects_account_and_distinguishes_tv_from_movie(self):
        movie = self.create()
        self.create("other")
        self.create(SHARED)
        self.media["type"] = "TV"
        series = self.create()
        self.assertEqual([e["id"] for e in self.feed("?film=MOV:14")["items"]], [movie])
        self.assertEqual([e["id"] for e in self.feed("?film=TV:14")["items"]], [series])
        self.assertFalse(self.feed("?film=TV:1")["items"])
        self.assertEqual(self.client.get("/api/web/activity?film=14").status_code, 400)
        self.assertEqual(self.feed("?count=1")["unread"], 2)

    def film_rows(self, *records):
        with self.store.writer() as db:
            db.add_all(records)

    def test_film_history_is_read_only_and_identical_on_web_and_mobile(self):
        self.film_rows(
            DOWNLOADHISTORY(TYPE="电影", TMDBID="9277", TORRENT="The.Sting.1973", DATE="2026-12-08 21:08:30",
                            ENCLOSURE="https://example.invalid/secret?passkey=hidden"),
            TRANSFERHISTORY(TYPE="电影", TMDBID=9277, MODE="硬链接", DATE="2026-12-18 07:01:59",
                            DEST_PATH="/private/The Sting", DEST_FILENAME="The Sting.mkv"),
            TRANSFERHISTORY(TYPE="电视剧", TMDBID=9277, MODE="复制", DATE="2026-12-18 07:02:00",
                            DEST_PATH="/tv/Season 1", DEST_FILENAME="Episode.mkv", SEASON_EPISODE="S01E02"),
            DOWNLOADHISTORY(TYPE="动漫", TMDBID="9277", TORRENT="Series", DATE="2026-12-08 21:08:30"),
        )
        before = self.feed()
        row = SimpleNamespace(PATH="/jellyfin/The Sting/The Sting.mkv", DATE_CREATED="2026-12-18T21:03:42.0000000Z")
        with patch("app.mediaserver.media_server.MediaServer") as server, patch(
                "app.db.media_db.MediaDb.film_rows", return_value=[row]) as library:
            server.return_value.get_type.return_value = MediaServerType.JELLYFIN
            query = "?film=MOV:9277&history=1"
            page = self.feed(query)
            library.assert_called_once_with("Jellyfin", ["Movie", "movie"], tmdbid="9277")
            self.assertEqual(page["items"], [])
            self.assertEqual([e["kind"] for e in page["history"]], ["indexed", "sorted", "submitted"])
            self.assertEqual(page["history"][1]["detail"], "硬链接 · The Sting.mkv")
            self.assertEqual(page["history"][2]["time"], int(time.mktime((2026, 12, 8, 21, 8, 30, 0, 0, -1))))
            self.assertNotIn("/private/", str(page))
            self.assertNotIn("passkey", str(page))
            with patch("web.security.token_user", return_value=self.user), patch(
                    "web.security.is_api_key_authorized", return_value=False):
                mobile = self.client.get("/api/v1/mobile/companion/activity" + query, headers={"Authorization": "personal"})
                self.assertEqual(mobile.json, page)
            tv = self.feed("?film=TV:9277&history=1")
            self.assertEqual([e["kind"] for e in tv["history"]], ["sorted", "submitted"])
            self.assertIn("S01E02", tv["history"][0]["detail"])
            row.PATH = "/jellyfin/Other/The Sting.mkv"
            self.assertEqual([e["kind"] for e in self.feed(query)["history"]], ["sorted", "submitted"])
            self.assertEqual(self.feed(), before)
            self.assertFalse(self.feed("?tab=watchable")["items"])
            for suffix in ("?film=MOV:9277", "?history=1", query + "&tab=unread", query + "&before=42",
                           query + "&item=5", query + "&q=abc", query + "&count=1"):
                self.assertNotIn("history", self.feed(suffix))

    def test_film_history_obeys_independent_permissions_and_never_exposes_other_accounts(self):
        self.create("other")
        self.film_rows(
            DOWNLOADHISTORY(TYPE="MOV", TMDBID="14", TORRENT="Release", DATE="2026-11-30 21:08:30"),
            TRANSFERHISTORY(TYPE="电影", TMDBID=14, DATE="2026-12-01 01:20:00", MODE="复制",
                            DEST_PATH="/movie/Film", DEST_FILENAME="Film.mkv"),
        )
        with patch("app.film_history._library_dates") as library:
            for rights, expected in [("下载管理", ["submitted"]), ("媒体整理", ["sorted"]), ("订阅管理", [])]:
                self.user.pris = rights
                result = self.feed("?film=MOV:14&history=1")
                self.assertEqual(result["items"], [])
                self.assertEqual([e["kind"] for e in result.get("history", [])], expected)
            library.assert_not_called()

    def test_film_history_deduplicates_visible_tasks_across_pages_but_keeps_other_editions_and_repeats(self):
        now = int(time.time())

        def date(seconds):
            return time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(now + seconds))

        job = self.create()
        self.store.observe(job, "complete")
        self.store.transfer(job, ["/movie/Film/Film.mkv"])
        self.store.ready(job, self.task(job).latest, "Jellyfin")
        self.film_rows(
            DOWNLOADMEDIAIDENTITY(TYPE="MOV", TMDBID="14", DOWNLOAD_ID=self.digest.upper(), TORRENT_NAME="Release"),
            DOWNLOADHISTORY(TYPE="电影", TMDBID="14", TORRENT="Release", DATE=date(0)),
            DOWNLOADHISTORY(TYPE="电影", TMDBID="14", TORRENT="Release", DATE=date(-86400)),
            DOWNLOADHISTORY(TYPE="电影", TMDBID="14", TORRENT="New release", DATE=date(0)),
            TRANSFERHISTORY(TYPE="电影", TMDBID=14, DATE=date(0), DEST_PATH="/movie/Film", DEST_FILENAME="Film.mkv"),
            TRANSFERHISTORY(TYPE="电影", TMDBID=14, DATE=date(0), DEST_PATH="/movie/Film", DEST_FILENAME="4K.mkv"),
            TRANSFERHISTORY(TYPE="电影", TMDBID=14, DATE=date(0), DEST_PATH="/movie/Film", DEST_FILENAME="4K.mkv"),
            TRANSFERHISTORY(TYPE="电影", TMDBID=14, DATE="bad", DEST_FILENAME="bad.mkv"),
        )
        self.user.pris = "下载管理,媒体整理"
        page = self.feed("?film=MOV:14&history=1")
        self.assertEqual([task["id"] for task in page["items"]], [job])
        self.assertEqual([e["detail"] for e in page["history"]], ["4K.mkv", "New release", "Release"])
        self.store.create("viewer", self.media)
        result = self.store.inbox("viewer", False, limit=1, film=("MOV", "14"), history=True, downloads=True, files=True)
        self.assertTrue(result["more"])
        self.assertEqual(result["history"], page["history"])

    def test_film_history_matches_magnet_hash_without_guessing_from_ambiguous_names(self):
        job = self.create()
        date = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(self.task(job).created))
        self.film_rows(
            DOWNLOADMEDIAIDENTITY(TYPE="MOV", TMDBID="14", DOWNLOAD_ID=self.digest, TORRENT_NAME="Same"),
            DOWNLOADMEDIAIDENTITY(TYPE="MOV", TMDBID="14", DOWNLOAD_ID="c" * 40, TORRENT_NAME="Same"),
            DOWNLOADHISTORY(TYPE="电影", TMDBID="14", TORRENT="Same", DATE=date),
            DOWNLOADHISTORY(TYPE="电影", TMDBID="14", TORRENT="Other", DATE=date,
                            ENCLOSURE="magnet:?xt=urn:btih:" + self.digest.upper()),
            TRANSFERHISTORY(TYPE="电影", TMDBID=14, DATE=date, MODE="复制",
                            SOURCE_PATH="/private/discs", SOURCE_FILENAME="Movie.BDMV"),
        )
        with patch("app.film_history._library_dates") as library:
            page = self.feed("?film=MOV:14&history=1")
            library.assert_not_called()
        self.assertEqual([e["detail"] for e in page["history"]], ["复制 · Movie.BDMV", "Same"])
        self.assertNotIn(self.digest, str(page))

    def multilingual_search(self):
        from app.db.models import BaseMedia, MEDIASYNCITEMS
        from web import ui

        opts = dict(library_search.DEFAULTS, engine="meilisearch")
        entries = create_engine("sqlite://")
        self.addCleanup(entries.dispose)
        BaseMedia.metadata.create_all(entries)
        with Session(entries) as db, db.begin():
            for i, kind, mid in [(1, "Movie", "213"), (2, "Series", "213"), (3, "Movie", "")]:
                db.add(MEDIASYNCITEMS(SERVER="Jellyfin", ITEM_ID=f"{i:032x}", ITEM_TYPE=kind, TMDBID=mid,
                                      TITLE="North by Northwest", ORGIN_TITLE="", YEAR="1959"))
        for stub in (patch("app.library_search.settings", return_value=opts),
                     patch("web.ui.MediaServer"), patch("app.db.media_db._Engine", entries),
                     patch("app.library_search.lookup", return_value=([f"{1:032x}", f"{3:032x}", "f"*32], False))):
            stub.start()
            self.addCleanup(stub.stop)
        ui.MediaServer.return_value.get_type.return_value = MediaServerType.JELLYFIN
        return library_search.lookup

    def test_aliases_respect_scope_kind_pagination_and_personal_token(self):
        lookup = self.multilingual_search()
        movie = dict(self.media, title="North by Northwest", tmdbid="213")
        for owner in ("other", SHARED):
            self.store.create(owner, movie)
        self.store.create("viewer", dict(movie, type="TV"))
        self.store.create("viewer", dict(movie, tmdbid=""))
        older = self.store.create("viewer", movie)
        literal = self.store.create("viewer", dict(movie, title="西北偏北", tmdbid=""))
        newer = self.store.create("viewer", dict(movie, title="西北偏北", tmdbid=213))
        for _ in range(51):
            self.store.create("viewer", self.media)
        page = self.feed("?q=西北偏北&tab=unread")
        self.assertEqual([r["id"] for r in page["items"]], [newer, literal, older])
        self.assertEqual(page["unread"], 56)
        self.assertFalse(page["more"])
        self.assertNotIn("keys", page)
        self.assertEqual(lookup.call_args.args[1:3], ("西北偏北", False))
        before = page["items"][1]["revision"]
        self.assertEqual([r["id"] for r in self.feed(f"?q=西北偏北&before={before}")["items"]], [older])
        with patch("web.security.token_user", return_value=self.user), patch(
                "web.security.is_api_key_authorized", return_value=False):
            response = self.client.get("/api/v1/mobile/companion/activity?q=西北偏北&tab=unread",
                                       headers={"Authorization": "personal"})
        self.assertEqual(response.json, page)
        self.assertFalse(self.feed("?q=西北偏北&tab=issues")["items"])
        self.assertFalse(self.feed("?q=西北偏北&film=TV:213")["items"])

    def test_alias_permissions_outage_literal_fields_and_year(self):
        lookup = self.multilingual_search()
        self.media.update(title="North by Northwest", year="1959", episode="S01E03", tmdbid="213")
        own = self.create()
        self.feed("?q=  ")
        self.feed("?q=西北偏北&count=1")
        self.user.pris = "下载管理"
        self.assertFalse(self.feed("?q=西北偏北")["items"])
        self.assertEqual(self.feed("?q=4K")["items"][0]["id"], own)
        lookup.assert_not_called()
        self.user.pris = "下载管理,我的媒体库"
        lookup.side_effect = library_search.SearchUnavailable
        for q in ("1959", "s01e03", "north"):
            page = self.feed("?q=" + q)
            self.assertTrue(page["fallback"])
            self.assertEqual([i["id"] for i in page["items"]], [own])
        lookup.side_effect = None
        lookup.return_value = ([], False)
        self.assertFalse(self.feed("?q=西北偏北")["fallback"])
        self.assertEqual(self.feed("?q=North")["items"][0]["id"], own)
        lookup.side_effect = [([], False), ([f"{1:032x}"], True)]
        year = self.feed("?q=西北偏北%201959")
        self.assertTrue(year["partial"])
        self.assertEqual([i["id"] for i in year["items"]], [own])

    def test_queue_aliases_warm_by_id_only_and_do_not_disclose_other_accounts(self):
        lookup = self.multilingual_search()
        lookup.return_value = ([], False)
        self.user.pris = "下载管理,我的媒体库,资源搜索"
        self.media.update(title="Harry Potter and the Philosopher's Stone", tmdbid="671", year="2001")
        own = self.create()
        self.media.update(type="TV", title="Other series")
        self.digest = "b" * 40
        self.create("other")
        self.media.update(tmdbid="not-an-id")
        self.digest = "c" * 40
        self.create()
        movie = dict(id=671, release_date="2001-11-16",
                     translations={"translations": [{"data": {"title": "哈利·波特与魔法石"}}]})
        series = dict(id=671, first_air_date="2001-01-01",
                      alternative_titles={"results": [{"title": "哈利波特剧集"}]})
        with patch.object(activity_titles, "_titles", {}), patch("app.mediaserver.MediaServer") as server, \
                patch("app.media.Media.tmdb", True), patch("app.media.Media.get_tmdb_info") as lookup_id:
            server.return_value.get_type.return_value = MediaServerType.JELLYFIN
            lookup_id.side_effect = lambda mtype, tmdbid, chinese: movie if mtype == MediaType.MOVIE else series
            activity_titles.refresh_titles()
            activity_titles.refresh_titles()
            self.assertEqual(len(lookup_id.call_args_list), 2)
            self.assertEqual({call.kwargs["tmdbid"] for call in lookup_id.call_args_list}, {"671"})
            self.assertEqual(set(activity_titles.matching_titles("哈利波特", True)), {"MOV:671", "TV:671"})
            self.assertEqual(activity_titles.matching_titles("哈利 · 波特 魔法石 2001", True), ["MOV:671"])
            self.assertFalse(activity_titles.matching_titles("魔法石 2002", True))
            self.assertFalse(activity_titles.matching_titles("··", True))
            page = self.feed("?q=哈利波特%202001&tab=active")
            self.assertEqual([r["id"] for r in page["items"]], [own])
            self.assertNotIn("queueKeys", page)
            jobs = self.feed("?q=哈利波特&tab=completed&queue=1")
            self.assertEqual(jobs["queueKeys"], ["MOV:671"])
            self.assertEqual(jobs["items"], [])
            self.assertNotIn("剧集", str(jobs))
            self.user.pris = "下载管理"
            self.assertNotIn("queueKeys", self.feed("?q=哈利波特&tab=completed&queue=1"))
            self.assertFalse(self.feed("?q=魔法石")["items"])
            self.assertEqual(lookup_id.call_count, 2)

    def test_account_permissions_filters_and_undo_never_restore_over_new_events(self):
        own, other = self.create(), self.create("other")
        self.create(SHARED)
        self.assertEqual(self.feed("?count=1"), {"unread": 1})
        self.assertEqual(len(self.store.inbox("other", True)["items"]), 2)
        self.assertEqual(self.feed("?item=" + str(other))["items"], [])
        self.assertEqual(self.feed("?q=film&tab=active")["items"][0]["id"], own)
        self.assertFalse(self.feed("?q=%25")["items"])
        record = {"id": other, "revision": self.task(other).latest}
        self.assertEqual(self.post("read", "read", **record).status_code, 409)
        with patch("web.ui.Downloader") as client:
            self.assertEqual(self.post("action", "pause", **record).status_code, 409)
            client.assert_not_called()
        self.assertEqual(self.client.post("/api/web/activity/read", json={"operation": "all"}).status_code, 403)
        first = self.feed()["revision"]
        batch = self.post("read", "all", revision=first).json["batch"]
        self.assertFalse(self.feed("?tab=unread")["items"])
        self.assertEqual(self.store.inbox("other", False)["unread"], 1)
        self.post("read", "undo", batch=batch)
        self.assertEqual(self.feed()["unread"], 1)
        self.store.observe(own, "complete")
        self.assertEqual(self.post("read", "read", id=own, revision=first).status_code, 409)
        self.post("read", "all", revision=first)
        self.assertEqual(self.feed()["unread"], 1)
        self.store.transfer(own, failure="请核对文件")
        self.post("read", "read", id=own, revision=self.task(own).latest)
        result = self.feed("?tab=issues")
        self.assertEqual((result["issues"], result["unread"]), (1, 0))
        self.user.pris = "探索"
        self.assertEqual(self.client.get("/api/web/activity").status_code, 403)
        self.assertEqual(self.post("action", "sync", **record).status_code, 403)

    def test_handle_missing_keeps_the_timeline_and_only_clears_the_selected_alert(self):
        i = self.create()
        self.store.observe(i, "missing")
        self.digest = "b" * 40
        other = self.create()
        self.store.observe(other, "missing")
        target = self.feed("?item=" + str(i))["items"][0]
        self.assertTrue(target["canHandleMissing"])
        record = dict(id=i, revision=target["revision"])
        with patch("web.ui.Downloader") as dl:
            client = dl.return_value.activity_client.return_value
            client.get_torrents.return_value = ([], False)
            self.assertEqual(self.post("action", "handle-missing", **record).json, {"saved": True})
            self.assertEqual(self.post("action", "handle-missing", **record).status_code, 409)
            client.get_torrents.assert_called_once_with(ids=["a" * 40])
            self.assertEqual(len(client.method_calls), 1)
        issues = self.feed("?tab=issues")
        self.assertEqual((issues["issues"], issues["unread"]), (1, 1))
        self.assertEqual([row["id"] for row in issues["items"]], [other])
        self.assertFalse(self.feed("?tab=completed")["items"])
        self.store.observe(i, "missing")
        item = self.feed("?item=" + str(i))["items"][0]
        self.assertEqual(item["state"], "handled")
        self.assertFalse(item["unread"])
        self.assertNotIn("canHandleMissing", item)
        self.assertNotIn("removal", item)
        self.assertEqual(item["events"][1:], target["events"])

    def test_handle_missing_checks_scope_rights_and_revision_before_contacting_downloader(self):
        i = self.create()

        def handle():
            return self.post("action", "handle-missing", id=i, revision=self.task(i).latest)

        with patch("web.ui.Downloader") as dl:
            self.assertEqual(handle().status_code, 409)
            self.store.observe(i, "missing")
            body = dict(id=i, revision=self.task(i).latest, operation="handle-missing")
            self.assertEqual(self.client.post("/api/web/activity/action", json=body).status_code, 403)
            self.assertEqual(self.post("action", "handle-missing", id=i, revision=body["revision"] - 1).status_code, 409)
            self.user.pris = "订阅管理,媒体整理"
            self.assertNotIn("canHandleMissing", self.feed()["items"][0])
            self.assertEqual(handle().status_code, 403)
            self.user.pris = "下载管理"
            i = self.create("other")
            self.store.observe(i, "missing")
            self.assertEqual(handle().status_code, 409)
            dl.return_value.activity_client.assert_not_called()

    def test_handle_missing_rechecks_the_queue_and_rejects_concurrent_recovery(self):
        i = self.create()
        self.store.observe(i, "missing")
        record = dict(id=i, revision=self.task(i).latest)
        with patch("web.ui.Downloader") as dl:
            client = dl.return_value.activity_client.return_value
            client.get_torrents.return_value = ([], True)
            failure = self.post("action", "handle-missing", **record)
            self.assertEqual(failure.status_code, 503)
            self.assertIn("核对下载队列", failure.json["msg"])
            client.get_torrents.return_value = ([{"hash": self.digest, "state": "queuedDL"}], False)
            self.assertEqual(self.post("action", "handle-missing", **record).status_code, 409)
            self.assertEqual(self.task(i).state, "missing")

            def recovered(ids):
                self.store.observe(i, "running")
                return [], False

            client.get_torrents.side_effect = recovered
            self.assertEqual(self.post("action", "handle-missing", **record).status_code, 409)
            self.assertEqual(self.task(i).state, "running")

    def test_personal_mobile_token_can_handle_missing_transmission_task(self):
        self.kind = DownloaderType.TR.value
        i = self.create()
        self.store.observe(i, "missing")
        with patch("web.security.token_user", return_value=self.user), patch(
                "web.security.is_api_key_authorized", return_value=False), patch("web.ui.Downloader") as dl:
            client = dl.return_value.activity_client.return_value
            client.get_torrents.return_value = ([], False)
            response = self.client.post("/api/v1/mobile/companion/activity/action",
                                        json={"operation": "handle-missing", "id": i, "revision": self.task(i).latest},
                                        headers={"Authorization": "personal"})
            self.assertEqual(response.status_code, 200)
            client.get_torrents.assert_called_once_with()
        self.assertEqual(self.task(i).state, "handled")

    def test_snapshot_evidence_and_transfer_before_queue_removal(self):
        i = self.create()
        qb = Mock()
        qb.get_replace_path.side_effect = lambda path: path
        row = {"hash": self.digest, "state": "downloading", "progress": .62,
               "content_path": "/private/Film.mkv", "dlspeed": 200}
        qb.get_torrents.return_value = ([row], False)
        monitor_client(self.store, qb, self.kind, [self.task(i)])
        self.assertEqual(self.feed()["items"][0]["live"]["progress"], 62)
        self.assertNotIn("/private/", json.dumps(self.feed()))
        qb.get_torrents.return_value = ([], False)
        with patch("app.activity_monitor.time.time", return_value=int(time.time()) + 150):
            monitor_client(self.store, qb, self.kind, [self.task(i)])
        self.assertEqual(self.task(i).state, "missing")
        completed(DownloaderType.QB, [{"id": self.digest, "path": row["content_path"]}])
        completed(DownloaderType.QB, [{"id": self.digest, "path": row["content_path"]}])
        self.assertEqual(self.task(i).state, "complete")
        transferred(row["content_path"], ["/library/Film/Film (4K).mkv"], [], False)
        server = SimpleNamespace(server_type="Jellyfin")
        movie = {"type": "Movie", "tmdbid": "14", "path": "/movies/Film/Film (HD).mkv"}
        self.assertFalse(confirm_library(self.store, self.task(i), server, [movie]))
        movie["path"] = "/movies/Film/Film (4K).mkv"
        self.assertTrue(confirm_library(self.store, self.task(i), server, [movie]))
        stored = ActivityLog(self.engine).inbox("viewer", False)["items"]
        self.assertEqual(len(stored), 1)
        self.assertEqual([e["kind"] for e in stored[0]["events"]],
                         ["ready", "indexed", "sorted", "complete", "missing", "running", "submitted", "match"])
        self.assertNotIn("files", stored[0])
        self.assertEqual(self.feed()["items"][0]["files"], ["Film (4K).mkv"])

    def test_no_completion_on_check_or_recycled_identifier(self):
        qb = Mock()
        i = self.create()
        row = {"hash": self.digest, "state": "checkingUP", "progress": 1}
        qb.get_torrents.return_value = ([row], False)
        monitor_client(self.store, qb, self.kind, [self.task(i)])
        self.assertEqual(self.task(i).state, "submitted")
        row.update(state="uploading", added_on=1)
        monitor_client(self.store, qb, self.kind, [self.task(i)])
        self.assertEqual(self.task(i).state, "unlinked")

    def test_repeated_hash_cannot_take_over_another_accounts_download(self):
        first, second = self.create(), self.create("other")
        self.assertEqual(self.task(first).digest, self.digest)
        self.assertIsNone(self.task(second).digest)
        completed(DownloaderType.QB, [{"id": self.digest, "path": "/input/movie.mkv"}])
        self.assertEqual(self.task(first).state, "complete")
        self.assertEqual(self.task(second).state, "unlinked")
        self.assertIsNone(self.task(second).source)

    def test_paused_subscription_can_start_and_remains_one_task(self):
        i = self.create()
        qb = Mock()
        torrent = {"hash": self.digest, "state": "stoppedDL", "progress": 0}
        qb.get_torrents.return_value = ([torrent], False)
        for _ in range(2):
            monitor_client(self.store, qb, self.kind, [self.task(i)])
        self.assertEqual(self.task(i).state, "awaiting")
        self.assertEqual(self.feed("?tab=issues")["issues"], 1)
        with patch("web.ui.Downloader") as downloader:
            downloader.return_value.activity_client.return_value = qb
            self.assertEqual(self.post("action", "resume", id=i, revision=self.task(i).latest).status_code, 202)
            qb.start_torrents.assert_called_once_with(ids=self.digest)
        torrent.update(state="downloading", progress=.1)
        monitor_client(self.store, qb, self.kind, [self.task(i)])
        torrent.update(state="stalledUP", progress=1)
        monitor_client(self.store, qb, self.kind, [self.task(i)])
        self.assertEqual(self.feed()["items"][0]["state"], "complete")
        self.assertEqual([e["kind"] for e in self.feed()["items"][0]["events"]],
                         ["complete", "running", "awaiting", "submitted", "match"])

    def test_watchable_is_a_single_unread_revision_and_scoped_to_the_personal_feed(self):
        self.media.update(subscription=False, delivery="link")
        i = self.create()
        self.store.observe(i, "complete")
        self.assertEqual(self.feed("?count=1")["unread"], 0)
        self.store.transfer(i, files=["/data/Film/new.mkv"])
        self.assertEqual(self.feed("?tab=active")["items"][0]["state"], "sorted")
        self.assertEqual(self.feed("?tab=watchable")["items"], [])
        server = SimpleNamespace(server_type="Jellyfin")
        old = {"type": "Movie", "tmdbid": "14", "path": "/movies/Film/old.mkv"}
        library_synced(server, [old])
        self.assertEqual(self.feed("?count=1")["unread"], 0)
        new = dict(old, path="/movies/Film/new.mkv")
        stale = self.task(i)
        library_synced(server, [old, new])
        page = self.feed("?tab=watchable")
        row, = page["items"]
        self.assertTrue(row["watchable"] and row["unread"])
        self.assertEqual(page["unread"], 1)
        self.assertEqual(self.feed("?tab=active")["items"], [])
        self.assertEqual(self.feed("?tab=watchable&q=missing")["items"], [])
        self.assertFalse(self.feed(f"?tab=watchable&before={row['revision']}")["items"])
        self.assertFalse(self.store.inbox("other", False, tab="watchable")["items"])
        with patch("web.security.token_user", return_value=self.user), patch(
                "web.security.is_api_key_authorized", return_value=False):
            response = self.client.get("/api/v1/mobile/companion/activity?tab=watchable",
                                       headers={"Authorization": "personal"})
            self.assertEqual(response.json, page)
        self.post("read", "read", id=i, revision=row["revision"])
        self.assertFalse(confirm_library(self.store, stale, server, [new]))
        library_synced(server, [new])
        self.assertEqual(self.feed("?count=1")["unread"], 0)
        self.assertEqual(self.task(i).latest, row["revision"])

    def test_save_only_is_finished_but_not_watchable_and_directory_import_is_distinct(self):
        self.media.update(subscription=False, delivery="save")
        i = self.create()
        self.store.observe(i, "complete")
        self.store.transfer(i, ["/wrong/film/video.mkv"])
        row, = self.feed("?tab=unread")["items"]
        self.assertEqual(row["state"], "complete")
        self.assertFalse(row["watchable"])
        self.assertFalse(self.feed("?tab=active")["items"])
        self.assertEqual(self.feed("?tab=completed")["items"][0]["id"], i)
        directory = self.store.create("viewer", dict(self.media, delivery=None))
        with self.store.writer() as db:
            task = db.get(Task, directory)
            task.files = json.dumps(["/data/film/movie.mkv"])
            self.store.append(db, task, "sorted")
        self.store.ready(directory, self.task(directory).latest, "Jellyfin")
        self.assertFalse(self.feed("?tab=watchable")["items"])

    def test_repeated_download_alerts_are_scoped_to_owner_hash_and_version(self):
        self.media.update(subscription=False)

        def finished(owner, filename):
            job = self.create(owner)
            self.store.observe(job, "complete")
            self.store.transfer(job, [f"/media/Film/{filename}"])
            self.store.ready(job, self.task(job).latest, "Jellyfin")
            return self.task(job)

        original = finished("viewer", "1080p.mkv")
        self.post("read", "read", id=original.id, revision=original.latest)
        self.assertFalse(finished("viewer", "1080p.mkv").unread)
        self.assertTrue(finished("other", "1080p.mkv").unread)
        self.assertTrue(finished("viewer", "4K.mkv").unread)

    def history_entry(self, source, dest, when, episode=""):
        with self.store.writer() as db:
            db.add(TRANSFERHISTORY(TYPE="电视剧" if episode else "电影", TMDBID=14, SEASON_EPISODE=episode,
                                   SOURCE_PATH=str(Path(source).parent), SOURCE_FILENAME=Path(source).name,
                                   DEST_PATH=str(Path(dest).parent), DEST_FILENAME=Path(dest).name,
                                   DATE=time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(when))))

    @patch("app.mediaserver.media_server.MediaServer")
    def test_early_index_waits_for_download_then_rechecks_only_that_version(self, service):
        from app.db.models import BaseMedia, MEDIASYNCITEMS
        entries = create_engine("sqlite://")
        self.addCleanup(entries.dispose)
        BaseMedia.metadata.create_all(entries)
        with Session(entries) as db, db.begin():
            for provider, mid, key in [("Jellyfin", "14", "movie"), ("Emby", "14", "other"), ("Jellyfin", "15", "old")]:
                db.add(MEDIASYNCITEMS(SERVER=provider, ITEM_TYPE="Movie", TMDBID=mid, ITEM_ID=key))
        lookup = patch("app.db.media_db._Engine", entries)
        lookup.start()
        self.addCleanup(lookup.stop)
        service.return_value.get_type.return_value = MediaServerType.JELLYFIN
        server = service.return_value.server
        server.server_type = "Jellyfin"
        service.return_value.get_web_item_url.return_value = "https://video.example/web/#/details?id=movie"
        self.media.update(subscription=False)
        i = self.create()
        start = self.task(i).created
        source = "/incoming/Film.mkv"
        self.store.observe(i, "running", source, {"progress": 12})
        self.history_entry(source, "/data/Film/new.mkv", start + 1)
        with patch("time.time", return_value=start + 4):
            library_synced(server, [{"id": "movie", "type": "Movie", "tmdbid": "14", "path": "/film/Film/new.mkv"}])
        row, = self.feed()["items"]
        self.assertEqual(row["state"], "running")
        self.assertFalse(row["watchable"] or row["unread"])
        self.assertNotIn("_index", row)
        self.assertNotIn("watchUrl", row)
        movie = {"Id": "movie", "Type": "Movie", "ProviderIds": {"Tmdb": "14"}, "Path": "/film/Film/old.mkv"}
        server.library_tracks.return_value = {"Items": [movie]}
        with patch("time.time", return_value=start + 10):
            self.store.observe(i, "complete", source)
            monitor_activity()
        self.assertEqual(self.task(i).state, "sorted")
        self.assertEqual(self.feed("?count=1")["unread"], 0)
        movie["MediaSources"] = [{"Path": "/film/Film/new.mkv"}]
        with patch("time.time", return_value=start + 45):
            monitor_activity()
        self.assertEqual(server.library_tracks.call_args.args[0]["Ids"], "movie")
        service.return_value.sync_mediaserver.assert_not_called()
        row, = self.feed("?tab=watchable")["items"]
        self.assertTrue(row["unread"])
        self.assertEqual(row["watchUrl"], "https://video.example/web/#/details?id=movie")
        self.assertEqual([(e["kind"], e["time"] - start) for e in row["events"][:4]],
                         [("ready", 45), ("complete", 10), ("indexed", 4), ("sorted", 1)])
        self.user.pris = "下载管理"
        row, = self.feed("?tab=watchable")["items"]
        self.assertNotIn("watchUrl", row)
        self.assertNotIn("new.mkv", json.dumps(row))

    def test_season_uses_per_file_progress_and_never_realerts_for_the_pack(self):
        self.media.update(subscription=False, type="TV", episode="S01")
        i = self.create()
        start = self.task(i).created
        self.store.observe(i, "running", "/input/Show", {"progress": 40})
        qb = Mock()
        qb.get_torrents.return_value = ([{"hash": self.digest, "state": "downloading", "progress": .5,
                                          "content_path": "/input/Show", "added_on": start}], False)
        qb.get_replace_path.side_effect = lambda p: p
        qb.get_files.return_value = [{"name": "Show/5.mkv", "progress": 1, "size": 500},
                                     {"name": "Show/6.mkv", "progress": .3, "size": 500}]
        for n in (5, 6):
            self.history_entry(f"/input/Show/{n}.mkv", f"/data/Season/S01E0{n}.mkv", start, f"S01 E0{n}")
        server = object.__new__(Jellyfin)
        server._user = "viewer"
        item = {"type": "Series", "tmdbid": "14", "id": "series"}
        episodes = [{"Id": str(n), "Path": f"/media/Season/S01E0{n}.mkv"} for n in (5, 6)]
        with patch.object(server, "_Jellyfin__get_sync_data", return_value={"Items": episodes}):
            for _ in range(2):
                monitor_client(self.store, qb, self.kind, [self.task(i)])
                library_synced(server, [item])
            first, = self.feed("?tab=watchable")["items"]
            self.assertEqual(first["episode"], "S01E05")
            self.assertEqual(self.task(i).state, "running")
            self.post("read", "read", id=first["id"], revision=first["revision"])
            self.store.observe(i, "complete")
            self.store.transfer(i, ["/data/Season/S01E05.mkv", "/data/Season/S01E06.mkv"])
            library_synced(server, [item])
            library_synced(server, [item])
        page = self.feed("?tab=watchable")
        self.assertEqual([row["episode"] for row in page["items"]], ["S01E06", "S01E05"])
        self.assertEqual(page["unread"], 1)
        self.assertNotIn("_episodes", json.dumps(self.feed()))
        self.assertNotIn("_selected", json.dumps(self.feed()))
        self.assertEqual(self.feed("?tab=completed")["items"][0]["id"], i)

    def test_transmission_uses_selected_files_and_never_guesses_from_a_hardlink(self):
        self.media.update(subscription=False, type="TV", episode="S01")
        self.kind = DownloaderType.TR.value
        i = self.create()
        start = self.task(i).created
        for n in range(1, 4):
            self.history_entry(f"/input/Show/{n}.mkv", f"/library/Season/S01E0{n}.mkv", start, f"S01E0{n}")
        tr = Mock()
        row = Mock(hashString=self.digest, download_dir="/input")
        row.name = "Show"
        row.get = {"percentDone": .6, "addedDate": start, "status": 4}.get
        tr.get_torrents.return_value = ([row], False)
        tr.get_replace_path.side_effect = lambda path: path
        tr.trc.get_torrent.return_value = {
            "hashString": self.digest,
            "files": [{"name": f"Show/{n}.mkv", "length": 100, "bytesCompleted": 99 if n == 2 else 100}
                      for n in range(1, 4)],
            "fileStats": [{"wanted": True}, {"wanted": True}, {"wanted": False}],
        }
        monitor_client(self.store, tr, self.kind, [self.task(i)])
        server = Mock(server_type="Jellyfin")
        server.activity_episodes.return_value = [f"/media/Season/S01E0{n}.mkv" for n in range(1, 4)]
        library_synced(server, [{"type": "Series", "tmdbid": "14", "id": "series"}])
        item, = self.feed("?tab=watchable")["items"]
        self.assertEqual(item["episode"], "S01E01")
        self.assertEqual(self.task(i).state, "running")

    def test_confirm_movie_disc_requires_the_actual_additional_path(self):
        self.media.update(title="Earthlings", tmdbid="30238")
        i = self.create()
        self.store.observe(i, "complete")
        target = "/library/Earthlings (2005)/Earthlings (2005)-cd2.avi"
        self.store.transfer(i, files=[target])
        first = "/movies/Earthlings (2005)/Earthlings (2005)-cd1.avi"
        item = {"type": "Movie", "id": "film", "tmdbid": "30238", "path": first}
        server = object.__new__(Jellyfin)
        server._user = "viewer"
        with patch.object(server, "_Jellyfin__get_sync_data") as query:
            for other in (dict(item, tmdbid="14"), dict(item, path=first.replace("-cd1", "")),
                          dict(item, path=first.replace("-cd1", "-4K-cd1"))):
                self.assertFalse(confirm_library(self.store, self.task(i), server, [other]))
            query.assert_not_called()
            query.return_value = {"Items": [{"Path": first.replace("cd1", "cd3")}]}
            self.assertFalse(confirm_library(self.store, self.task(i), server, [item]))
            query.return_value = {"Items": [{"Path": first.replace("cd1", "cd2")}]}
            self.assertTrue(confirm_library(self.store, self.task(i), server, [item]))
            self.assertEqual(query.call_args.args[0], "Videos/film/AdditionalParts")

    def test_confirm_exact_episodes(self):
        self.media.update(type="TV", episode="S01E09")
        i = self.create()
        self.store.observe(i, "complete")
        self.store.transfer(i, files=["/tv/Show/Season 1/S01E09.mkv"])
        item = {"type": "Series", "id": "series", "tmdbid": "14", "path": "/tv/Show"}
        server = Mock(server_type="Jellyfin")
        server.activity_episodes.return_value = ["/tv/Show/Season 1/S01E08.mkv"]
        self.assertFalse(confirm_library(self.store, self.task(i), server, [item]))
        server.activity_episodes.return_value = ["/tv/Show/Season 1/S01E09.mkv"]
        self.assertTrue(confirm_library(self.store, self.task(i), server, [item]))

    def test_real_download_wrapper_records_subscription_even_on_failure(self):
        media = SimpleNamespace(title="Film", tmdb_id="14", type=MediaType.MOVIE, _activity_subscription="viewer",
                                poster_path="https://private.invalid/token?key=hidden", resource_pix="2160p")
        downloader = object.__new__(inspect.getclosurevars(Downloader).nonlocals["cls"])
        downloader._submit_download = Mock(return_value=(False, "sensitive error"))
        self.assertFalse(downloader.download(media)[0])
        result = self.feed()["items"][0]
        self.assertEqual(result["image"], "")
        self.assertNotIn("sensitive", json.dumps(result))
        self.assertEqual([e["kind"] for e in result["events"]], ["download_error", "match"])

    def test_subscription_owner_survives_background_submission_and_metadata_is_private(self):
        sessions = scoped_session(sessionmaker(bind=self.engine, expire_on_commit=False))
        self.addCleanup(sessions.remove)
        media = SimpleNamespace(title="Film", year="2024", type=MediaType.MOVIE,
                                get_message_image=lambda: "", get_season_episode_string=lambda: "",
                                tmdb_id="14", page_url="", site="", org_string="Film (2024)",
                                enclosure="magnet:?xt=urn:btih:" + self.digest)
        helper = DbHelper()
        sub = object.__new__(Subscribe)
        sub.dbhelper = helper
        sub.sites = Mock()
        sub.indexer = Mock()
        sub.indexer.get_indexer_names.return_value = []
        sub.sites.get_site_names.return_value = []
        with patch("app.db.main_db._Session", sessions):
            with patch("web.security.account_key", return_value="viewer"):
                self.assertEqual(helper.insert_rss_movie(media, state="R"), 0)
            internal = next(iter(sub.get_subscribe_movies(state="R", with_owner=True).values()))
            self.assertEqual(internal["_owner"], "viewer")
            self.assertNotIn("_owner", next(iter(sub.get_subscribe_movies().values())))
            self.assertNotIn("ACTIVITY_OWNER", helper.get_rss_movies()[0].as_dict())
        media._activity_subscription = internal["_owner"]
        client = Mock()
        client.add_torrent.return_value = True
        downloader = object.__new__(inspect.getclosurevars(Downloader).nonlocals["cls"])
        downloader._default_client_type = DownloaderType.QB
        downloader.clients = {self.kind: client}
        downloader.dbhelper = Mock()
        downloader.get_download_setting = Mock(return_value={})
        downloader.get_default_download_setting = Mock(return_value="-1")
        self.assertTrue(downloader.download(media, download_dir="/test", download_setting=1)[0])
        result = self.feed()["items"][0]
        self.assertEqual(result["state"], "submitted")
        self.assertEqual(self.task(result["id"]).digest, self.digest)
        self.assertNotIn(self.digest, json.dumps(result))
        self.assertTrue(result["subscription"])
        self.assertFalse(self.store.inbox("admin", True)["items"])

    def test_hashes_and_control_validate_the_live_task(self):
        info = {"name": "movie.mkv", "pieces": bytes(range(256))}
        self.assertEqual(torrent_digest(bencode({"info": info})), hashlib.sha1(bencode(info)).hexdigest())
        self.assertEqual(torrent_digest("magnet:?xt=urn:btih:" + self.digest), self.digest)
        i = self.create()
        self.store.observe(i, "running")
        with patch("web.ui.Downloader") as downloader:
            qb = downloader.return_value.activity_client.return_value
            record = {"id": i, "revision": self.task(i).latest}
            qb.get_torrents.return_value = ([], False)
            self.assertEqual(self.post("action", "pause", **record).status_code, 409)
            qb.stop_torrents.assert_not_called()
            qb.get_torrents.return_value = ([{"hash": self.digest, "state": "downloading"}], False)
            self.assertEqual(self.post("action", "pause", **record).status_code, 202)
            qb.stop_torrents.assert_called_once_with(ids=self.digest)

    def test_conflict_only_links_the_snapshot_and_never_replaces_an_existing_file(self):
        old = self.root / "Old.mkv"
        source = self.root / "Source.mkv"
        old.write_bytes(b"first")
        source.write_bytes(b"second")
        i = self.create()
        self.store.observe(i, "complete", str(source))
        transferred(str(source), [], [(str(source), str(old))], False)
        item = self.feed()["items"][0]
        self.assertEqual(item["state"], "conflict")
        record = {"id": i, "revision": item["revision"]}
        new = self.root / item["conflict"]["new"]
        new.write_bytes(b"existing")
        self.assertEqual(self.post("action", "keep", **record).status_code, 409)
        self.assertEqual(new.read_bytes(), b"existing")
        new.unlink()
        with patch("config.Config") as config, patch("app.mediaserver.MediaServer") as service:
            config.return_value.get_config.return_value = {
                "media_server": "jellyfin", "refresh_mediaserver": True, "movie_path": str(self.root.parent),
            }
            service.return_value.get_type.return_value = MediaServerType.JELLYFIN
            self.assertEqual(self.post("action", "keep", **record).status_code, 200)
            service.return_value.refresh_library_by_items.assert_called_once_with([
                {"target_path": str(self.root.parent), "directory": str(self.root), "filename": new.name}
            ])
        self.assertEqual(self.post("action", "keep", **record).status_code, 409)
        self.assertEqual(old.read_bytes(), b"first")
        self.assertTrue(source.samefile(new))

    def test_migration_keeps_old_subscriptions_unassigned(self):
        path = self.root / "old.db"
        with sqlite3.connect(path) as db:
            db.execute("CREATE TABLE CONFIG_USERS(ID INTEGER)")
            for table in ("RSS_TVS", "RSS_MOVIES"):
                db.execute(f"CREATE TABLE {table}(ID INTEGER)")
                db.execute(f"INSERT INTO {table} VALUES (1)")
        ensure_account_schema(path)
        ensure_account_schema(path)
        with sqlite3.connect(path) as db:
            self.assertIsNone(db.execute("SELECT ACTIVITY_OWNER FROM RSS_TVS").fetchone()[0])
            self.assertIsNone(db.execute("SELECT ACTIVITY_OWNER FROM RSS_MOVIES").fetchone()[0])

    def test_only_release_picture_before_confirmation_and_no_library_query(self):
        self.media.update(resolution="2160p", effect="Dolby Vision / HDR10", title="Film DTS:X")
        job = self.create()
        with patch("app.activity_specs.MediaDb.activity_specs") as read:
            for state in ("running", "complete", "sorted"):
                if state == "sorted":
                    self.store.transfer(job, files=["/data/Film/version.mkv"])
                else:
                    self.store.observe(job, state)
                item, = self.feed()["items"]
                self.assertEqual(item["formats"], {"resolution": "4K", "effect": "DV"})
            read.assert_not_called()

    @patch("app.mediaserver.media_server.MediaServer")
    def test_ready_formats_follow_the_same_file_and_permissions_without_writing_events(self, server):
        from app.db.media_db import MediaDb
        from app.db.models import BaseMedia, MEDIASYNCITEMS
        from app.library_specs import index_tracks

        server.return_value.get_type.return_value = MediaServerType.JELLYFIN
        entries = create_engine("sqlite://")
        self.addCleanup(entries.dispose)
        BaseMedia.metadata.create_all(entries)
        self.media.update(resolution="720p", effect="SDR")
        job = self.create()
        self.store.observe(job, "complete")
        self.store.transfer(job, files=["/data/library/Film/B.mkv"])
        self.store.ready(job, self.task(job).latest, "Jellyfin")
        revision = self.task(job).latest
        self.user.pris = "下载管理,我的媒体库"
        movie = {"Type": "Movie", "Id": "movie", "Path": "/srv/Film/A.mkv", "MediaSources": [
            {"Path": "/srv/Film/A.mkv", "MediaStreams": [
                {"Type": "Video", "Width": 1920}, {"Type": "Audio", "Codec": "ac3"}]},
            {"Path": "/srv/Film/B.mkv", "MediaStreams": [
                {"Type": "Video", "Width": 3840, "VideoRangeType": "DOVIWithHDR10"},
                {"Type": "Audio", "Codec": "dts", "Profile": "DTS-HD MA", "AudioSpatialFormat": "DTSX"}]}]}
        rows = {"movie": {"type": "Movie"}}
        index_tracks(rows, lambda _: {"TotalRecordCount": 1, "Items": [movie]}, Mock())
        with patch("app.db.media_db._Engine", entries), patch.object(
                MediaDb, "activity_specs", wraps=MediaDb.activity_specs) as read:
            self.assertEqual(self.feed("?count=1"), {"unread": 1})
            read.assert_not_called()
            self.assertEqual(self.feed()["items"][0]["formats"], {})
            with Session(entries) as db:
                db.add(MEDIASYNCITEMS(SERVER="Jellyfin", ITEM_TYPE="Movie", TMDBID="14",
                                      PATH=movie["Path"], SHELF_SPECS=rows["movie"]["shelf_specs"]))
                db.commit()
            read.reset_mock()
            result = self.feed("?item=" + str(job))
            read.assert_called_once_with("Jellyfin", {"14"})
            item, = result["items"]
            self.assertEqual(item["formats"], {"resolution": "4K", "effect": "vision",
                                               "sound": "dtsx", "carrier": "ma"})
            self.assertNotIn("files", item)
            for hidden in ("file_match", "/srv", "/data/", "B.mkv", "MediaStreams"):
                self.assertNotIn(hidden, json.dumps(result))
            self.assertEqual((item["revision"], result["unread"]), (revision, 1))
            self.user.pris = "下载管理"
            read.reset_mock()
            self.assertEqual(self.feed()["items"][0]["formats"], {})
            read.assert_not_called()

    @patch("app.mediaserver.media_server.MediaServer")
    @patch("app.activity_specs.MediaDb.activity_specs")
    def test_legacy_movie_paths_and_episode_packs_never_mix_badges(self, read, server):
        from app.library_specs import file_match

        server.return_value.get_type.return_value = MediaServerType.JELLYFIN
        first = self.create()
        self.store.observe(first, "complete")
        self.store.transfer(first, files=["/media/Film/B.mkv"])
        self.store.ready(first, self.task(first).latest, "Jellyfin")
        self.media.update(type="TV", episode="S01E01-E02")
        second = self.create()
        paths = ["/data/S1/S01E01.mkv", "/data/S1/S01E02.mkv"]
        self.store.observe(second, "complete")
        self.store.transfer(second, files=paths)
        self.store.ready(second, self.task(second).latest, "Jellyfin")
        spec = dict(resolution="1080p", basis="server", effect="hdr", sound="atmos", carrier="thd")
        read.return_value = [
            SimpleNamespace(TMDBID="14", ITEM_TYPE="Movie", PATH="/srv/Film/A.mkv", SHELF_SPECS=json.dumps([spec])),
            SimpleNamespace(TMDBID="14", ITEM_TYPE="Movie", PATH="/srv/Film/B.mkv",
                            SHELF_SPECS=json.dumps([dict(spec, inferred=["audio", "range"])])),
            SimpleNamespace(TMDBID="14", ITEM_TYPE="Series", PATH="/srv/S1", SHELF_SPECS=json.dumps([
                dict(spec, file_match=file_match(paths[0])),
                dict(spec, carrier="ddp", file_match=file_match(paths[1])),
                dict(spec, resolution="4K", file_match=file_match("/data/S1/S01E03.mkv"))]))]
        items = self.feed()["items"]
        read.assert_called_once_with("Jellyfin", {"14"})
        self.assertEqual({item["id"]: item["formats"] for item in items},
                         {first: {"resolution": "1080p"}, second: {"resolution": "1080p", "effect": "hdr"}})
        read.return_value.pop()
        self.assertEqual(self.feed("?film=TV:14")["items"][0]["formats"], {})
        read.side_effect = RuntimeError("unavailable")
        self.assertEqual(self.feed("?film=MOV:14")["items"][0]["formats"], {})

    @patch("app.mediaserver.media_server.MediaServer")
    @patch("app.activity_specs.MediaDb.activity_specs")
    def test_legacy_episode_requires_an_unambiguous_match(self, read, server):
        server.return_value.get_type.return_value = MediaServerType.JELLYFIN
        self.media.update(type="TV", episode="S01E05")
        job = self.create()
        self.store.observe(job, "complete")
        self.store.transfer(job, files=["/target/S01/Show.S01E05.mkv"])
        self.store.ready(job, self.task(job).latest, "Jellyfin")
        spec = dict(basis="server", season=1, episode=5, resolution="720p", sound="dd")
        row = SimpleNamespace(TMDBID="14", ITEM_TYPE="Series", PATH="/srv/S01")
        read.return_value = [row]
        for records, expected in (
            ([dict(spec, episode=6)], {}),
            ([spec], {"resolution": "720p", "sound": "dd"}),
            ([spec, dict(spec, resolution="1080p")], {}),
            ([dict(spec, basis="filename")], {}),
        ):
            row.SHELF_SPECS = json.dumps(records)
            self.assertEqual(self.feed()["items"][0]["formats"], expected)
