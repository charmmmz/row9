"""Real login scopes and SQLite, with synthetic offline calendar snapshots."""
import json
import tempfile
from datetime import timedelta
from pathlib import Path
from unittest import TestCase
from unittest.mock import patch

from sqlalchemy import create_engine
from sqlalchemy.orm import Session

from app.db.models import Base, CalendarSnapshot, CONFIGUSERS, RSSMOVIES, RSSTVS
from app.digital_release import server_now
from web.backend import calendar_feed, icalendar
from web.backend.account_options import put_option
from web.backend.user import User
from web.main import App


class PersonalCalendarTest(TestCase):
    path = "/api/web/following/reminders"
    native = "/api/v1/mobile/companion/following/reminders"

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.engine = create_engine("sqlite:///" + str(Path(tmp.name) / "test.db"))
        self.addCleanup(self.engine.dispose)
        Base.metadata.create_all(self.engine)
        for name in ("app.viewing_profiles._Engine", "web.backend.calendar_feed._Engine"):
            context = patch(name, self.engine)
            context.start()
            self.addCleanup(context.stop)
        self.client = App.test_client()
        self.today = server_now().date()
        self.movie = "MOV:52:US:数字发行"
        self.series = "TV:16:2:"
        self.public = [
            dict(type="MOV", tmdbid="52", title="Film，电影", date=self.day(1), region="US", name="数字发行"),
            dict(type="MOV", tmdbid="52", title="Film，电影", date=self.day(2), region="HK", name="数字发行"),
            dict(type="TV", tmdbid="16", title="Season", date=self.day(2), season=2, n=1)]
        self.schedules = {
            "MOV:99:0": [dict(n=0, name="数字发行", region="US", date=self.day(3)),
                         dict(n=0, name="实体发行", region="US", date=self.day(4))],
            "TV:23:1": [dict(n=i, date=self.day(i)) for i in (1, 2, 3)],
        }
        with Session(self.engine) as db, db.begin():
            for n in (1, 2):
                db.add(CONFIGUSERS(ID=n, ACCOUNT_KEY=str(n), NAME=f"user{n}",
                                   PASSWORD=f"test-hash{n}", PRIS="探索,订阅管理"))
            db.add(RSSMOVIES(NAME="Movie", TMDBID="99", STATE="D", SAVE_PATH="private"))
            db.add(RSSTVS(NAME="Series", TMDBID="23", STATE="R", CURRENT_EP=2, SEASON="S01"))
            db.add(CalendarSnapshot(LANGUAGE=calendar_feed.language(), PUBLIC=json.dumps({"events": self.public}),
                                    SCHEDULES=json.dumps(self.schedules), UPDATED=server_now().isoformat()))
        login = patch("web.main.User")
        self.users = login.start().return_value
        self.addCleanup(login.stop)
        self.login(1)

    def login(self, n):
        with Session(self.engine) as db:
            self.user = self.users.get.return_value = User.from_record(db.get(CONFIGUSERS, n))
        with self.client.session_transaction() as session:
            session.update(_user_id=n, account_key=str(n), _ui_csrf="test")

    def day(self, offset):
        return (self.today + timedelta(days=offset)).isoformat()

    def post(self, action, **fields):
        response = self.client.post(self.path, headers={"X-UI-CSRF": "test"}, json=dict(action=action, **fields))
        self.assertEqual(response.status_code, 200, response.text)
        return response.json

    def test_explicit_link_only_scoped_revocable_and_live_permissions(self):
        state = self.client.get(self.path).json
        self.assertFalse(any(state[k] for k in ("active", "shows", "movies", "public", "included")))
        self.assertNotIn("path", state)
        self.assertEqual(self.client.post(self.path, json={"action": "link"}).status_code, 403)
        self.assertEqual(App.test_client().get(self.path).status_code, 401)
        self.assertEqual(self.client.get(self.native).json.get("code"), 403)
        self.post("set", id=self.movie, enabled=True)
        self.assertNotIn("path", self.client.get(self.path).json)
        link = self.post("link")["path"]
        self.assertEqual(link, self.post("link")["path"])
        self.assertNotIn("test-hash", link)
        self.login(2)
        self.assertEqual(self.client.get(self.path).json["items"], [])
        with patch("web.security.token_user", return_value=self.user):
            native = self.client.post(self.native, json={"action": "link"}, headers={"Authorization": "personal"})
        other = native.json["path"]
        self.assertNotEqual(link, other)
        self.assertNotIn("VEVENT", self.client.get(other).text)
        self.assertIn("Film", self.client.get(link).text)
        self.assertEqual(self.client.post(link).status_code, 405)
        self.assertEqual(self.client.get(link.replace(".ics", "1.ics")).status_code, 404)
        self.assertEqual(self.client.get(link.split(".")[0] + "." + other.split(".", 1)[1]).status_code, 404)
        self.login(1)
        self.post("revoke")
        self.assertEqual(self.client.get(link).status_code, 404)
        replacement = self.post("link")["path"]
        self.assertNotEqual(link, replacement)
        self.assertIn("Film", self.client.get(replacement).text)
        with Session(self.engine) as db, db.begin():
            db.get(CONFIGUSERS, 1).PRIS = "订阅管理"
        self.assertNotIn("Film", self.client.get(replacement).text)
        self.login(1)
        self.assertEqual(self.client.post(self.path, headers={"X-UI-CSRF": "test"},
                                         json=dict(action="scope", id="public", enabled=True)).status_code, 403)
        with Session(self.engine) as db, db.begin():
            db.get(CONFIGUSERS, 1).PASSWORD = "changed"
        self.assertEqual(self.client.get(replacement).status_code, 404)
        with Session(self.engine) as db, db.begin():
            db.delete(db.get(CONFIGUSERS, 2))
        self.assertEqual(self.client.get(other).status_code, 404)

    def test_live_reschedule_season_and_exclusions(self):
        self.post("set", id=self.movie, enabled=True)
        self.post("set", id=self.series + "0", enabled=True)
        link = self.post("link")["path"]
        client = App.test_client()
        first = client.get(link)
        self.assertEqual(first.status_code, 200)
        self.assertEqual(first.mimetype, "text/calendar")
        self.assertTrue(first.cache_control.no_store)
        self.assertEqual(first.text.count("BEGIN:VEVENT"), 2)
        self.assertIn("TRIGGER:-PT6H", first.text)
        etag = {"If-None-Match": first.headers["ETag"]}
        self.assertEqual(client.get(link, headers=etag).status_code, 304)
        self.assertEqual(client.head(link).status_code, 200)
        with Session(self.engine) as db, db.begin():
            self.assertEqual(calendar_feed._reminder_keys(db), {"MOV:52:0", "TV:16:2"})
            self.schedules["MOV:52:0"] = [dict(n=0, name="数字发行", region="US", date=self.day(5))]
            self.schedules["TV:16:2"] = [dict(n=1, date=self.day(6)), dict(n=2, date=self.day(7))]
            snapshot = db.get(CalendarSnapshot, calendar_feed.language())
            snapshot.SCHEDULES = json.dumps(self.schedules)
            snapshot.PUBLIC = json.dumps({"events": []})
            db.flush()
            other = calendar_feed.snapshot(db, discover=True, follow=True)
            self.assertEqual(set(other["schedules"]), {"MOV:99:0", "TV:23:1"})
        refreshed = client.get(link, headers=etag)
        self.assertEqual(refreshed.status_code, 200)
        self.assertEqual(refreshed.text.count("BEGIN:VEVENT"), 3)
        self.assertIn(self.day(5).replace("-", ""), refreshed.text)
        self.assertNotIn(self.day(1).replace("-", ""), refreshed.text.split("DTSTART")[1].splitlines()[0])
        for line in first.text.splitlines():
            if line.startswith("UID:"):
                self.assertIn(line, refreshed.text)
        self.post("remove", id=self.series + "0")
        self.assertEqual(client.get(link).text.count("BEGIN:VEVENT"), 1)
        self.login(2)
        for key in (self.series + "2", self.movie, "TV:17:1:0", "bad"):
            error = self.client.post(self.path, headers={"X-UI-CSRF": "test"},
                                     json=dict(action="set", id=key, enabled=True))
            self.assertEqual(error.status_code, 400)

    def test_automatic_scope_is_opt_in_respects_region_start_and_pause(self):
        link = self.post("link")["path"]
        self.post("scope", id="movies", enabled=True)
        self.post("scope", id="shows", enabled=True)
        data = self.client.get(link).text
        self.assertNotIn("private", data)
        self.assertNotIn("实体发行", data)
        self.assertEqual(data.count("BEGIN:VEVENT"), 3)
        self.assertNotIn("第 1 集", data)
        self.post("set", id="TV:23:1:2", enabled=False)
        self.assertEqual(self.client.get(link).text.count("BEGIN:VEVENT"), 2)
        self.post("set", id="TV:23:1:2", enabled=True)
        self.assertEqual(self.client.get(link).text.count("BEGIN:VEVENT"), 3)
        with Session(self.engine) as db, db.begin():
            db.query(RSSTVS).update({"STATE": "Q"})
        self.assertEqual(self.client.get(link).text.count("BEGIN:VEVENT"), 1)
        self.post("scope", id="public", enabled=True)
        self.assertEqual(self.client.get(link).text.count("BEGIN:VEVENT"), 3)
        self.post("set", id=self.movie, enabled=False)
        self.assertNotIn("Film", self.client.get(link).text)
        self.post("remove", id=self.movie)
        self.assertIn("Film", self.client.get(link).text)

    def test_scheduler_follows_personal_season_without_creating_a_shared_subscription(self):
        self.post("set", id=self.series + "0", enabled=True)
        link = self.post("link")["path"]
        with Session(self.engine) as db, db.begin():
            db.query(RSSMOVIES).delete()
            db.query(RSSTVS).delete()
        episodes = [dict(n=1, date=self.day(6)), dict(n=2, date=self.day(7))]
        with (patch.object(calendar_feed, "Media"), patch.object(calendar_feed, "_schedule", return_value=episodes) as load,
              patch.object(calendar_feed, "collect", return_value=(self.public[:1], False))):
            calendar_feed.refresh_calendar()
            self.assertEqual(load.call_count, 1)
            self.assertEqual(load.call_args.args[1], "TV:16:2")
            response = App.test_client().get(link)
            self.assertIn("第 2 季 · 第 2 集", response.text)
            self.assertEqual(response.text.count("BEGIN:VEVENT"), 2)
            with Session(self.engine) as db:
                self.assertEqual(calendar_feed.subscription_keys(db), set())
            self.post("remove", id=self.series + "0")
            calendar_feed.refresh_calendar()
            self.assertEqual(load.call_count, 1)

    def test_calendar_reader_uses_owners_region_even_with_another_session(self):
        self.post("scope", id="public", enabled=True)
        link = self.post("link")["path"]
        with Session(self.engine) as db, db.begin():
            put_option(db, "1", "account", "tmdb.region", "HK")
        self.login(2)
        response = self.client.get(link)
        self.assertIn("DTSTART;VALUE=DATE:" + self.day(2).replace("-", ""), response.text)
        self.assertNotIn("DTSTART;VALUE=DATE:" + self.day(1).replace("-", ""), response.text)
        with Session(self.engine) as db, db.begin():
            db.get(CONFIGUSERS, 1).PRIS = "资源搜索"
        self.assertEqual(App.test_client().get(link).status_code, 404)

    def test_builtin_account_can_read_a_calendar_without_a_browser_session(self):
        admin = self.users.get.return_value = User().get(0)
        with self.client.session_transaction() as session:
            session.update(_user_id=admin.id, account_key=admin.account_key, _ui_csrf="test")
        self.post("set", id=self.movie, enabled=True)
        link = self.post("link")["path"]
        self.assertIn("Film", App.test_client().get(link).text)

    def test_utf8_folding_and_control_characters(self):
        data = icalendar.render({"key": ("2028-02-29", "电影🎬" * 45 + ",;\\\r\nEND:VEVENT")}, 1800000000)
        self.assertTrue(data.endswith("\r\n"))
        self.assertTrue(all(len(line.encode()) <= 75 for line in data.split("\r\n")))
        self.assertEqual(data.splitlines().count("END:VEVENT"), 1)
        self.assertIn("DTEND;VALUE=DATE:20280301", data)
        self.assertIn(r"\,\;\\ END:VEVENT", data.replace("\r\n ", ""))
