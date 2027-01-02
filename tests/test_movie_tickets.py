import tempfile
import threading
import time
from pathlib import Path
from unittest import TestCase
from unittest.mock import Mock, patch

from app import douban_browser as browser, watched_movies as watched
from app.db.models import ViewingProfile
from tests import test_watched_movies as movies


class TicketTests(TestCase):
    web, mobile, csrf = movies.WatchedMoviesTest.web, movies.WatchedMoviesTest.mobile, movies.WatchedMoviesTest.csrf
    mock = movies.WatchedMoviesTest.mock
    viewer = movies.WatchedMoviesTest.viewer
    start_time = movies.WatchedMoviesTest.start_time
    feed = movies.WatchedMoviesTest.feed

    def setUp(self):
        movies.WatchedMoviesTest.setUp(self)
        movies.WatchedMoviesTest.enable(self)
        watched.playback_stopped("jellyfin", self.stop)
        self.item, = self.feed("&tab=watched")["items"]
        self.path = "/watched/%d/" % self.item["id"]
        self.change = dict(version=0, stars=4, note="只留在自己的票根里")

    def post(self, data, action="ticket", *, mobile=False):
        return self.client.post((self.mobile if mobile else self.web) + self.path + action,
                                headers={} if mobile else self.csrf, json=data)

    def test_private_note_and_rewatch(self):
        with patch("app.douban_connection.call") as remote:
            self.assertEqual(self.item["ticket"]["number"], 1)
            self.assertIn("image_type=Logo", self.item["ticket"]["logo"])
            self.assertEqual(self.post(self.change).json["version"], 1)
            self.assertEqual(self.post(self.change).status_code, 409)
            self.assertEqual(self.feed(base=self.mobile)["items"][0]["ticket"]["note"], self.change["note"])
            self.movie["UserData"]["LastPlayedDate"] = "2027-01-15T08:05:00Z"
            watched.playback_stopped("jellyfin", dict(self.stop, UtcTimestamp="2027-01-15T08:06:00Z"))
            data = self.feed("&tab=watched")
            self.assertEqual(data["ticketCount"], 2)
            new, old = data["items"]
            self.assertEqual(old["revision"], self.item["revision"])
            self.assertEqual(old["unread"], self.item["unread"])
            self.assertEqual(new["ticket"]["previous"], old["events"][0]["time"])
            self.assertEqual((new["ticket"]["number"], new["ticket"]["previousStars"]), (2, 4))
            self.assertEqual((new["ticket"]["stars"], new["ticket"]["note"]), (0, ""))
            first = self.feed("&tab=watched&oldest=1")
            self.assertEqual(first["items"], [old, new])
            self.assertEqual(self.feed("&tab=watched&oldest=1&before="+str(old["revision"]))["items"], [new])
            self.assertEqual(self.post(dict(version=1, note="", stars=0), mobile=True).status_code, 200)
            remote.assert_not_called()

    def test_rebinding_or_permissions_hide_tickets(self):
        self.assertEqual(self.client.post(self.web+self.path+"ticket", json=self.change).status_code, 403)
        for bad in (dict(stars=6), dict(stars=True), dict(version=False), dict(note="a"*141),
                    dict(subject="123"), dict(sync=True)):
            self.assertGreaterEqual(self.post({**self.change, **bad}).status_code, 400)
        self.assertEqual(self.post(self.change).status_code, 200)
        self.user.pris = "下载管理"
        self.assertEqual(self.post(self.change, mobile=True).status_code, 403)
        self.user.pris = "我的媒体库,下载管理"
        with self.store.writer() as db:
            db.get(ViewingProfile, ("viewer", self.server)).REVISION = "other"
        self.assertEqual(self.feed()["items"], [])
        self.assertEqual(self.post(self.change).status_code, 404)

    def test_sync_requires_explicit_saved_rating_and_verified_movie(self):
        remote = self.mock("app.douban_connection.call")
        self.mock("web.backend.film_detail.catalog", return_value={"imdb_id": "tt0109830"})
        lookup = self.mock("web.backend.film_detail.douban_ratings").return_value.get
        self.post(self.change, mobile=True)
        initial = dict(version=1, stars=4, connection="c"*32)
        for op in (dict(stars=3), dict(stars=False), dict(version=0), dict(note="private"),
                   dict(subject="1296794"), dict(connection="")):
            self.assertGreaterEqual(self.post({**initial, **op}, "sync").status_code, 400)
        lookup.return_value = (None, None)
        self.assertEqual(self.post(initial, "sync").status_code, 409)
        remote.assert_not_called()
        lookup.return_value = ("1292720", 9.5)
        remote.return_value = {"state": "error"}
        self.assertEqual(self.post(initial, "sync").status_code, 409)
        self.assertEqual(self.feed()["items"][0]["ticket"]["note"], self.change["note"])
        self.assertIsNone(self.feed()["items"][0]["ticket"]["sentAt"])
        remote.return_value = {"state": "synced"}
        self.assertEqual(self.post(initial, "sync", mobile=True).json["sentStars"], 4)
        self.assertEqual(remote.call_args.kwargs,
                         {"stars": 4, "subject": "1292720", "imdb": "tt0109830", "connection": "c"*32})
        self.assertEqual(self.feed()["items"][0]["ticket"]["sentStars"], 4)

    def test_connection_is_personal_and_csrf_guarded(self):
        path = "/watched/douban"
        remote = self.mock("app.douban_connection.call", return_value={"state":"starting"})
        self.assertEqual(self.client.post(self.web+path, json={"action":"start"}).status_code, 403)
        for payload in ({"action":"rate"}, {"action":"start", "owner":"other"}, {"action":"poll"}):
            self.assertEqual(self.client.post(self.mobile+path, json=payload).status_code, 400)
        remote.assert_not_called()
        response = self.client.post(self.web+path, json={"action":"start"}, headers=self.csrf)
        self.assertEqual(response.status_code, 200)
        self.assertIn("no-store", response.headers["Cache-Control"])
        owner = remote.call_args.args[0]
        self.assertTrue(owner.startswith("watched:"))
        self.client.get(self.mobile+path)
        remote.assert_called_with(owner, "status")

    def test_conflict_during_lookup_cannot_publish_an_outdated_rating(self):
        self.post(self.change)
        def edit_elsewhere(movie):
            from app.movie_tickets import save
            save(self.store, "viewer", self.item["id"], dict(version=1, stars=2, note="后来改了"))
            return dict(subject="1292720", imdb="tt0109830")

        self.mock("web.backend.film_detail.douban_target", side_effect=edit_elsewhere)
        remote = self.mock("app.douban_connection.call")
        result = self.post(dict(version=1, stars=4, connection="c"*32), "sync")
        self.assertEqual(result.status_code, 409)
        remote.assert_not_called()
        self.assertEqual(self.feed()["items"][0]["ticket"]["stars"], 2)


class IsolatedBrowserTests(TestCase):
    def test_cancel_clears_temporary_session_and_screen(self):
        ready = threading.Event()

        def waiting(driver, publish, stop, deadline):
            publish("scan", "only-for-this-attempt")
            ready.set()
            stop.wait(2)

        with tempfile.TemporaryDirectory() as path, patch.object(browser, "chromium"), \
                patch.object(browser, "login", side_effect=waiting):
            worker = browser.Browser(Path(path))
            alice = "a"*64
            event = worker.handle(dict(owner=alice, action="start"))
            self.assertTrue(ready.wait(2))
            attempt = dict(owner=alice, attempt=event["attempt"])
            self.assertNotIn("screen", worker.handle(dict(owner=alice, action="status")))
            self.assertNotIn("screen", worker.handle(dict(owner=alice, action="poll", attempt="x")))
            self.assertIn("screen", worker.handle(dict(action="poll", **attempt)))
            self.assertEqual(worker.handle(dict(action="cancel", **attempt)), {"state": "disconnected"})
            for _ in range(100):
                if not worker.busy:
                    break
                time.sleep(.01)
            self.assertEqual(worker.handle(dict(action="poll", **attempt)), {"state": "disconnected"})
            self.assertEqual(list(Path(path).iterdir()), [])

    def test_expired_login_erases_profile_and_does_not_retry(self):
        with tempfile.TemporaryDirectory() as path, patch.object(browser, "chromium"), \
                patch.object(browser, "rate", side_effect=browser.Expired("请重新连接")) as rate:
            worker = browser.Browser(Path(path))
            owner = "a"*64
            profile = Path(path) / owner
            profile.mkdir(mode=0o700)
            (profile / ".connected").write_text("c"*32)
            (profile / ".connected").chmod(0o600)
            packet = dict(owner=owner, action="rate", connection="c"*32, subject="1296794", imdb="tt0084787", stars=4)
            self.assertEqual(worker.handle(packet)["state"], "error")
            self.assertFalse(profile.exists())
            self.assertEqual(worker.handle(dict(owner=owner, action="status")), {"state": "disconnected"})
            self.assertEqual(worker.handle(packet)["state"], "error")
            rate.assert_called_once()

    def test_reject_unexpected_confirmation_form_without_submitting(self):
        driver, form = Mock(), Mock()
        driver.current_url = browser.MOVIE + "1296794/"
        driver.find_elements.return_value = []
        form.get_attribute.return_value = browser.MOVIE + "1292720/interest"
        controls = [Mock() for _ in browser.LABELS]
        for label, control in zip(browser.LABELS, controls):
            control.get_attribute.return_value = label

        def elements(element, selector):
            if selector.startswith("form#"):
                return [form]
            if "[title]" in selector:
                return controls
            return []

        with patch.object(browser, "check_movie"), patch.object(browser, "visible", side_effect=elements):
            with self.assertRaisesRegex(browser.Unavailable, "确认页"):
                browser.rate(driver, "1296794", "tt0084787", 4)
        form.find_elements.assert_not_called()
        form.submit.assert_not_called()

    def test_no_account_or_attempt_can_claim_another_login(self):
        with tempfile.TemporaryDirectory() as path, patch.object(browser, "chromium") as launch, \
                patch.object(browser, "login") as login, patch.object(browser, "rate") as rate:
            worker = browser.Browser(Path(path))
            alice, bob = "a"*64, "b"*64
            started = worker.handle(dict(owner=alice, action="start"))
            for _ in range(100):
                if not worker.busy:
                    break
                time.sleep(.01)
            poll = dict(action="poll", attempt=started["attempt"])
            self.assertEqual(worker.handle(dict(owner=bob, **poll))["state"], "error")
            link = worker.handle(dict(owner=alice, **poll))
            self.assertEqual(link["state"], "connected")
            self.assertNotIn("screen", link)
            packet = dict(action="rate", connection=link["connection"], subject="1296794", imdb="tt0084787", stars=5)
            self.assertEqual(worker.handle(dict(owner=bob, **packet))["state"], "error")
            rate.assert_not_called()
            self.assertEqual(worker.handle(dict(owner=alice, **packet))["state"], "synced")
            rate.assert_called_once()
            self.assertEqual(worker.handle(dict(owner=alice, action="disconnect", connection=link["connection"]))["state"], "disconnected")
            self.assertEqual(list(Path(path).iterdir()), [])
            self.assertEqual(worker.handle(dict(owner=alice, **packet))["state"], "error")
