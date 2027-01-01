import json
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

from sqlalchemy import create_engine
from sqlalchemy.orm import Session

from app import watched_movies as watched
from app.activity import ActivityLog
from app.db.models import Base, MovieWatchSetting, ViewingProfile
from app.mediaserver import WebhookEvent
from app.utils.types import MediaServerType
from app.viewing_profiles import ViewingProfiles
from web.backend.user import User
from web.main import App


class WatchedMoviesTest(unittest.TestCase):
    web = "/api/web/activity"
    mobile = "/api/v1/mobile/companion/activity"
    csrf = {"X-UI-CSRF": "test"}
    viewer = "a" * 32
    start_time = 1_799_996_400  # 2027-01-15 07:00 UTC

    def mock(self, name, **kwargs):
        context = patch(name, **kwargs)
        self.addCleanup(context.stop)
        return context.start()

    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.engine = create_engine("sqlite:///" + str(Path(root.name) / "db"))
        self.addCleanup(self.engine.dispose)
        Base.metadata.create_all(self.engine)
        self.mock("app.activity._Engine", new=self.engine)
        self.mock("app.viewing_profiles._Engine", new=self.engine)
        self.kind = "jellyfin"
        self.mock("app.viewing_profiles.Config").return_value.get_config.side_effect = (
            lambda key: {"media_server": self.kind} if key == "media" else {"host": "server"})
        self.store = ActivityLog(self.engine)
        self.server = ViewingProfiles().server
        with self.store.writer() as db:
            db.add(ViewingProfile(ACCOUNT="viewer", SERVER=self.server, MEDIA_USER=self.viewer))
        self.user = User({"id": 17, "account_key": "viewer", "name": "Movie Fan", "pris": "下载管理,我的媒体库"})
        users = self.mock("web.main.User").return_value
        users.get.return_value = users.get_user.return_value = self.user
        self.mock("web.security.token_user", return_value=self.user)
        self.client = App.test_client()
        with self.client.session_transaction() as session:
            session["_user_id"], session["account_key"], session["_ui_csrf"] = 17, "viewer", "test"
        self.clock = self.mock("app.watched_movies.time").time
        self.clock.return_value = self.start_time
        self.stop = dict(NotificationType="PlaybackStop", UserId="AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA",
                         ItemType="Movie", ItemId="film-1", UtcTimestamp="2027-01-15T08:00:00Z",
                         PlayedToCompletion=True, Name="spoof", Provider_tmdb="2")
        self.movie = dict(Type="Movie", Id="film-1", Name="Forrest Gump", ProductionYear=1994,
                          RunTimeTicks=142 * 600_000_000, Path="/private/files",
                          ProviderIds={"Tmdb": "13", "Imdb": "tt0109830"},
                          UserData=dict(Played=True, PlaybackPositionTicks=0, LastPlayedDate="2027-01-15T07:30:00Z"))
        self.media = self.mock("app.watched_movies.MediaServer").return_value
        self.media.get_type.return_value = MediaServerType.JELLYFIN
        self.media.server.viewer_movie.return_value = self.movie
        self.mock("app.watched_movies._pending", new={})

    def enable(self):
        started = self.clock.return_value
        response = self.client.post(self.web + "/watched", json={"enabled": True}, headers=self.csrf)
        self.assertEqual(response.json, {"bound": True, "enabled": True})
        self.clock.return_value = started + 4000

    def feed(self, fields="", base=None):
        response = self.client.get((base or self.web) + "?watched=1" + fields)
        self.assertEqual(response.status_code, 200, response.text)
        return response.json

    def test_personal_opt_in_and_only_future_completions(self):
        endpoint = self.web + "/watched"
        self.assertEqual(self.client.get(endpoint).json, {"bound": True, "enabled": False})
        self.assertEqual(self.client.post(endpoint, json={"enabled": True}).status_code, 403)
        for body in ({}, {"enabled": 1}, {"enabled": True, "since": 1}):
            self.assertEqual(self.client.post(endpoint, headers=self.csrf, json=body).status_code, 400)
        watched.monitor_watched()
        self.media.server.get_playing_sessions.assert_not_called()
        self.enable()
        self.client.post(self.mobile + "/watched", json={"enabled": True})
        with Session(self.engine) as db:
            self.assertEqual(db.query(MovieWatchSetting).one().SINCE, self.start_time)
        for changes in (dict(PlayedToCompletion=False), dict(PlayedToCompletion="false"), dict(ItemType="Episode"),
                        dict(UserId="someone-else"), dict(ItemId="../other"), dict(UtcTimestamp=""),
                        dict(UtcTimestamp="2027-01-15T06:59:59Z"), dict(UtcTimestamp="2037-01-15T08:00:00Z")):
            watched.playback_stopped("jellyfin", dict(self.stop, **changes))
        self.media.server.viewer_movie.assert_not_called()
        data = self.movie["UserData"]
        for changes in (dict(Played=False), dict(LastPlayedDate=None),
                        dict(LastPlayedDate="2027-01-15T08:04:00Z"),
                        dict(LastPlayedDate="2027-01-15T07:59:59+01:00")):
            self.movie["UserData"] = dict(data, **changes)
            watched.playback_stopped("jellyfin", self.stop)
        self.assertEqual(self.feed()["items"], [])
        self.movie["UserData"] = data
        handler = object.__new__(WebhookEvent)
        with patch.object(handler, "send_webhook_message"):
            handler.jellyfin_action(dict(self.stop, UtcTimestamp="2027-01-15T08:00:00.0000000"))
        job, = self.feed("&tab=watched")["items"]
        self.assertEqual((job["title"], job["runtime_minutes"], job["state"]), ("Forrest Gump", 142, "watched"))
        self.assertEqual(job["events"][0]["time"], self.start_time + 3600)
        self.assertNotIn("/private", json.dumps(job))
        self.media.server.viewer_movie.assert_called_with(self.viewer, "film-1")
        self.client.post(self.mobile + "/watched", json={"enabled": False})
        self.movie["UserData"]["LastPlayedDate"] = "2027-01-15T08:04:00Z"
        watched.playback_stopped("jellyfin", self.stop)
        self.enable()
        watched.playback_stopped("jellyfin", self.stop)
        self.assertEqual(len(self.feed()["items"]), 1)

    def test_jellyfin_completion_uses_current_viewer_list_when_movie_detail_is_stale(self):
        from app.mediaserver.client.jellyfin import Jellyfin

        self.enable()
        client = object.__new__(Jellyfin)
        self.media.server = client
        stale = dict(self.movie, UserData=dict(self.movie["UserData"], Played=False))
        listing = {"Items": []}

        def query(path, params=None):
            if path == f"Users/{self.viewer}/Items/film-1":
                return stale
            self.assertEqual(path, f"Users/{self.viewer}/Items")
            self.assertEqual(params["Ids"], "film-1")
            return listing

        with patch.object(client, "_Jellyfin__get_sync_data", side_effect=query):
            for rows in ([], [dict(self.movie, Id="wrong")], [stale], [self.movie, stale]):
                listing["Items"] = rows
                watched.playback_stopped("jellyfin", self.stop)
                self.assertEqual(self.feed()["items"], [])
            listing["Items"] = [self.movie]
            watched.playback_stopped("jellyfin", self.stop)
            watched.playback_stopped("jellyfin", self.stop)
        job, = self.feed("&tab=watched")["items"]
        self.assertEqual((job["title"], job["tmdbid"]), ("Forrest Gump", "13"))

    def test_watched_and_download_are_independent_and_read_state_is_shared(self):
        self.enable()
        normal = self.store.create("viewer", {"title": "Forrest Gump", "subscription": False, "type": "MOV", "tmdbid": "13"})
        with ThreadPoolExecutor(3) as pool:
            list(pool.map(lambda _: watched.playback_stopped("jellyfin", self.stop), range(3)))
        job, = self.feed("&tab=watched&q=Gump")["items"]
        self.assertEqual(self.feed(base=self.mobile)["items"], self.feed()["items"])
        self.assertEqual(self.feed("&count=1"), {"unread": 1})
        self.assertEqual(self.client.get(self.web + "?count=1").json, {"unread": 0})
        self.assertEqual([t["id"] for t in self.feed("&film=MOV:13")["items"]], [normal])
        self.assertNotEqual(job["id"], normal)
        for tab in ("completed", "watchable", "issues", "active"):
            self.assertFalse(any(t["state"] == "watched" for t in self.feed("&tab=" + tab)["items"]))
        payload = dict(operation="all", watched=True, revision=job["revision"])
        batch = self.client.post(self.mobile + "/read", json=payload).json["batch"]
        self.assertEqual(self.feed()["unread"], 0)
        self.client.post(self.web + "/read", headers=self.csrf, json=dict(operation="undo", batch=batch, watched=True))
        self.assertEqual(self.feed()["unread"], 1)
        self.client.post(self.web + "/read", headers=self.csrf, json=dict(payload, operation="read", id=job["id"]))
        self.assertEqual(self.feed(base=self.mobile)["unread"], 0)
        watched.playback_stopped("jellyfin", self.stop)
        self.assertEqual(self.feed()["unread"], 0)
        self.clock.return_value += 8000
        self.movie["UserData"]["LastPlayedDate"] = "2027-01-15T09:00:00Z"
        watched.playback_stopped("jellyfin", dict(self.stop, UtcTimestamp="2027-01-15T10:00:00Z"))
        newer, older = self.feed("&tab=watched")["items"]
        self.assertEqual(self.feed("&tab=watched&before=" + str(newer["revision"]))["items"], [older])
        self.assertEqual(older["id"], job["id"])
        self.assertEqual(self.store.inbox("other", True, watched=True, library=True)["items"], [])

    def test_polling_needs_live_movie_then_verified_completion_and_is_deduplicated(self):
        self.enable()
        sessions = self.media.server.get_playing_sessions
        active = dict(UserId=self.viewer, NowPlayingItem={"Type": "Movie", "Id": "film-1"})
        self.movie["UserData"]["Played"] = False
        sessions.return_value = [active]
        watched.monitor_watched()
        sessions.return_value = [active, dict(active, PlayState={"PositionTicks": 10})]
        watched.monitor_watched()
        self.media.server.viewer_movie.assert_called_once_with(self.viewer, "film-1")
        self.assertEqual(self.feed()["items"], [])
        sessions.side_effect = ConnectionError
        watched.monitor_watched()
        self.assertEqual(self.feed()["items"], [])
        sessions.side_effect = None
        sessions.return_value = []
        watched.monitor_watched()
        self.assertEqual(self.feed()["items"], [])
        self.movie["UserData"].update(Played=True, PlaybackPositionTicks=10)
        watched.monitor_watched()
        self.assertEqual(len(self.feed()["items"]), 1)
        watched.playback_stopped("jellyfin", self.stop)
        self.assertEqual(len(self.feed()["items"]), 1)

    def test_jellyfin_rewatch_needs_completion_notice_when_already_played(self):
        self.enable()
        sessions = self.media.server.get_playing_sessions
        sessions.return_value = [dict(UserId=self.viewer, NowPlayingItem=self.movie,
                                      PlayState={"PositionTicks": self.movie["RunTimeTicks"] - 1})]
        watched.monitor_watched()
        sessions.return_value = []
        self.movie["UserData"]["LastPlayedDate"] = "2027-01-15T07:59:59Z"
        watched.monitor_watched()
        self.assertFalse(watched._pending)
        self.assertEqual(self.feed()["items"], [])
        self.movie["UserData"].pop("PlaybackPositionTicks")
        watched.playback_stopped("jellyfin", self.stop)
        self.assertEqual(len(self.feed()["items"]), 1)

    def test_inflight_stop_cannot_cross_new_opt_in_or_deleted_profile(self):
        self.enable()
        sessions = self.media.server.get_playing_sessions
        sessions.return_value = [dict(UserId=self.viewer, NowPlayingItem=self.movie,
                                      PlayState={"PositionTicks": self.movie["RunTimeTicks"] - 1})]
        watched.monitor_watched()
        self.assertTrue(watched._pending)
        self.media.server.viewer_movie.reset_mock()
        sessions.return_value = []
        self.client.post(self.mobile + "/watched", json={"enabled": False})
        self.enable()
        watched.monitor_watched()
        self.media.server.viewer_movie.assert_not_called()
        self.assertFalse(watched._pending)

        def unbind(*_):
            ViewingProfiles(self.engine).assign("viewer", "")
            return self.movie

        self.media.server.viewer_movie.side_effect = unbind
        self.movie["UserData"]["LastPlayedDate"] = "2027-01-15T08:44:00Z"
        watched.playback_stopped(self.kind, dict(self.stop, UtcTimestamp="2027-01-15T08:45:00Z"))
        self.media.server.viewer_movie.assert_called_once()
        endpoint = self.mobile + "/watched"
        self.assertEqual(self.client.get(endpoint).json, {"bound": False, "enabled": False})
        self.assertEqual(self.client.post(endpoint, json={"enabled": True}).status_code, 409)
        self.assertEqual(self.feed()["items"], [])

    def test_emby_stop_confirms_only_the_bound_movie(self):
        self.kind = "emby"
        self.media.get_type.return_value = MediaServerType.EMBY
        with self.store.writer() as db:
            db.add(ViewingProfile(ACCOUNT="viewer", SERVER=ViewingProfiles().server, MEDIA_USER=self.viewer))
        self.enable()
        message = {"Event": "playback.stop", "User": {"Id": self.viewer}, "Date": self.stop["UtcTimestamp"],
                   "Item": {"Id": "film-1", "Type": "Movie"}, "PlaybackInfo": {"PlayedToCompletion": True}}
        handler = object.__new__(WebhookEvent)
        with patch.object(handler, "send_webhook_message"):
            handler.emby_action(dict(message, PlaybackInfo={}))
            self.media.server.viewer_movie.assert_not_called()
            self.media.server.viewer_movie.return_value = dict(self.movie, Type="Episode")
            handler.emby_action(message)
            self.assertEqual(self.feed()["items"], [])
            self.media.server.viewer_movie.return_value = self.movie
            handler.emby_action(message)
        job, = self.feed()["items"]
        self.assertEqual(job["events"][0]["detail"], "Emby")

    def test_only_verified_destinations_with_or_without_numeric_scores(self):
        from web.backend.film_detail import watched_ratings
        catalog = self.mock("web.backend.film_detail.Media").return_value.get_tmdb_info
        catalog.return_value = {"id": 13, "external_ids": {"imdb_id": "tt0109830"}}
        lookup = self.mock("web.backend.film_detail.douban_ratings").return_value.get
        lookup.return_value = ("1292720", None)
        self.mock("web.backend.film_detail.fetch_external_ratings", return_value=[])
        self.assertEqual(watched_ratings({"title": "Forrest Gump", "tmdbid": "1/evil", "douban_id": "x"}), [])
        catalog.assert_not_called()
        result = watched_ratings({"tmdbid": "13"})
        self.assertEqual([r["source"] for r in result], ["douban", "imdb", "tmdb"])
        self.assertEqual([r["display"] for r in result], ["—", "—", "—"])
        self.assertEqual(watched_ratings({"tmdbid": "13", "imdb_id": "tt0000001"}), result[2:])
        self.assertEqual(watched_ratings({"tmdbid": "13", "douban_id": "9999999"}), result[1:])
        catalog.side_effect = TimeoutError
        self.assertEqual(watched_ratings({"tmdbid": "13", "imdb_id": "tt0109830"}), result)

    def test_ratings_are_by_id_and_scoped_to_current_binding(self):
        self.enable()
        watched.playback_stopped("jellyfin", self.stop)
        job, = self.feed()["items"]
        path = "/watched/%d/ratings" % job["id"]
        self.mock("web.backend.film_detail.catalog", return_value={"vote": 8.53})
        self.mock("web.backend.film_detail.fetch_external_ratings", return_value=[
            dict(source="imdb", value=8.8, url="https://wrong.invalid/")])
        lookup = self.mock("web.backend.film_detail.douban_ratings").return_value.get
        lookup.return_value = ("1292720", 9.5)
        values = self.client.get(self.web + path).json["ratings"]
        self.assertEqual([r["display"] for r in values], ["9.5", "8.8", "8.5"])
        self.assertEqual([r["url"] for r in values], ["https://movie.douban.com/subject/1292720/",
                         "https://www.imdb.com/title/tt0109830/", "https://www.themoviedb.org/movie/13"])
        self.assertEqual(self.client.get(self.mobile + path).json["ratings"], values)
        lookup.side_effect = TimeoutError
        self.assertEqual(self.client.get(self.web + path).json["ratings"], values[1:])
        self.user.pris = "下载管理"
        self.assertEqual(self.client.get(self.web + path).status_code, 403)
        self.assertEqual(self.feed()["items"], [])
        self.user.pris = "下载管理,我的媒体库"
        with self.store.writer() as db:
            db.get(ViewingProfile, ("viewer", self.server)).REVISION = "new"
        self.assertEqual(self.client.get(self.web + path).status_code, 404)
        self.assertEqual(self.feed()["items"], [])
        self.assertFalse(self.client.get(self.web + "/watched").json["enabled"])
