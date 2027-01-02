"""Private, read-only Douban sync. These tests use neither a real account nor a remote page."""
import tempfile
from pathlib import Path
from unittest import TestCase
from unittest.mock import Mock, patch

from app import douban_browser as browser, douban_reader as reader, watched_movies as watched
from app.db.models import ViewingProfile
from tests import test_movie_tickets as tickets


class PersonalTests(TestCase):
    fixture = tickets.TicketTests
    web, mobile, csrf = fixture.web, fixture.mobile, fixture.csrf
    mock, feed, post = fixture.mock, fixture.feed, fixture.post
    viewer, start_time = fixture.viewer, fixture.start_time
    shelf = "/watched/douban/library"

    def setUp(self):
        self.fixture.setUp(self)
        self.link = "b" * 32
        self.stars = 4
        self.author = "test-viewer"
        self.calls = []
        self.bridge = self.mock("app.douban_connection.call", side_effect=self.call)
        self.target = self.mock("web.backend.film_detail.douban_target",
                                return_value=dict(subject="1292720", imdb="tt0109830"))

    def call(self, owner, action, **kwargs):
        if action == "status":
            return dict(state="connected", connection=self.link)
        self.assertEqual(kwargs["connection"], self.link)
        self.calls.append((action, kwargs))
        if action == "wishes":
            start = kwargs["start"]
            return dict(state="read", account=self.author, next=None if start else 1,
                        items=[dict(id=str(1292720 + start), title="Test", image="", date="2027-01-01")])
        if action == "rating":
            return dict(state="read", account=self.author, stars=self.stars)
        if action == "disconnect":
            return dict(state="disconnected")
        raise AssertionError("unexpected operation " + action)

    def change_settings(self, action, version=0, mobile=False, **kwargs):
        return self.client.post((self.mobile if mobile else self.web) + self.shelf,
                                headers={} if mobile else self.csrf,
                                json=dict(version=version, action=action, connection=self.link, **kwargs))

    def enable(self, wishes=True, ratings=True):
        response = self.change_settings("settings", wishes=wishes, ratings=ratings)
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(self.calls, [])

    def pull(self, version=0, mobile=False):
        return self.post(dict(connection=self.link, version=version), "pull", mobile=mobile)

    def test_explicit_opt_in_pagination_and_connection_isolation(self):
        self.assertEqual(self.pull().status_code, 409)
        self.assertEqual(self.change_settings("refresh").status_code, 409)
        self.assertEqual(self.client.post(self.web + self.shelf, json={}).status_code, 403)
        self.assertEqual(self.change_settings("settings", wishes=1, ratings=False).status_code, 400)
        self.assertEqual(self.change_settings("refresh", account="another").status_code, 400)
        self.enable()
        first = self.change_settings("refresh", 1).json
        self.assertEqual(first["account"], self.author)
        self.assertTrue(first["more"])
        self.assertEqual(self.change_settings("more", 1).status_code, 409)
        second = self.change_settings("more", 2, mobile=True).json
        self.assertEqual(len(second["items"]), 2)
        self.assertFalse(second["more"])
        self.assertEqual([args["start"] for action, args in self.calls], [0, 1])
        self.assertEqual(self.client.get(self.web + self.shelf).json, second)
        self.link = "c" * 32
        fresh = self.client.get(self.mobile + self.shelf).json
        self.assertFalse(fresh["wishes"])
        self.assertEqual(fresh["items"], [])
        self.assertEqual(self.pull().status_code, 409)

    def test_failed_refresh_preserves_list_and_only_exact_members_resolve(self):
        self.enable()
        page = self.change_settings("refresh", 1).json
        self.author = "other"
        self.assertEqual(self.change_settings("refresh", 2).status_code, 409)
        self.assertEqual(self.client.get(self.mobile + self.shelf).json, page)
        detail = self.mock("app.media.douban.DouBan").return_value.get_douban_detail
        url = self.web + self.shelf + "/"
        self.assertEqual(self.client.get(url + "1").status_code, 404)
        detail.assert_not_called()
        detail.return_value = dict(type="movie", title="Wrong", id="1234")
        self.assertEqual(self.client.get(url + "1292720").status_code, 409)
        detail.return_value = dict(type="movie", title="Example", id="1292720")
        self.assertEqual(self.client.get(url + "1292720").json["tmdbid"], "DB:1292720")
        self.user.pris = "我的媒体库"
        self.assertEqual(self.client.get(self.mobile + self.shelf).status_code, 403)

    def test_import_tracks_remote_edits_but_keeps_note_manual_score_and_clear(self):
        self.enable(wishes=False)
        self.assertTrue(self.feed()["items"][0]["ticket"]["pullEnabled"])
        first = self.pull(mobile=True).json
        self.assertTrue(first["imported"])
        self.assertEqual(first["stars"], 4)
        self.assertEqual(self.calls, [("rating", dict(connection=self.link, account=None,
                                                      subject="1292720", imdb="tt0109830"))])
        self.assertEqual(self.post(dict(note="私密短评", stars=4, version=1)).status_code, 200)
        self.stars = 5
        updated = self.pull(2).json
        self.assertEqual((updated["stars"], updated["note"]), (5, "私密短评"))
        for index, value in enumerate([2, 0], start=3):
            self.post(dict(note="私密短评", version=index, stars=value))
            read = self.pull(index+1).json
            self.assertEqual(read["personalStars"], 5)
            self.assertEqual(read["stars"], value)
            self.assertFalse(read["imported"])
        self.assertTrue(all(op == "rating" for op, fields in self.calls))

    def test_remote_removal_keeps_local_stars_and_local_note(self):
        self.enable()
        self.post(dict(version=0, note="我的短评", stars=0))
        self.assertEqual(self.pull(1).json["stars"], 4)
        self.stars = 0
        item = self.pull(2).json
        self.assertEqual((item["stars"], item["note"], item["personalStars"]), (4, "我的短评", 0))

    def test_parallel_edit_and_opt_out_while_reading_never_overwrite(self):
        self.enable()

        def concurrent(owner, action, **fields):
            from app import douban_personal, movie_tickets
            if action == "rating":
                if self.stars == 4:
                    movie_tickets.save(self.store, "viewer", self.item["id"], dict(version=0, stars=1, note="local"))
                else:
                    douban_personal.library(self.store, "viewer", dict(action="settings", connection=self.link,
                                                                     version=1, wishes=False, ratings=False))
            return self.call(owner, action, **fields)

        self.bridge.side_effect = concurrent
        self.assertEqual(self.pull().status_code, 409)
        self.stars = 5
        self.assertEqual(self.pull(1).status_code, 409)
        item = self.feed()["items"][0]["ticket"]
        self.assertEqual((item["stars"], item["note"], item["pullEnabled"]), (1, "local", False))

    def test_no_caller_supplied_user_or_external_write_fields(self):
        self.enable()
        for injection in (dict(account="someone"), dict(subject="1296794"), dict(stars=4), dict(note="private")):
            data = dict(version=0, connection=self.link, **injection)
            self.assertEqual(self.post(data, "pull").status_code, 400)
        self.assertEqual(self.calls, [])

    def test_old_ticket_rebind_stale_version_and_unidentified_movie_do_not_read(self):
        self.enable()
        self.assertEqual(self.pull(1).status_code, 409)
        self.target.return_value = None
        self.assertEqual(self.pull().status_code, 409)
        self.movie["UserData"]["LastPlayedDate"] = "2027-01-15T08:05:00Z"
        watched.playback_stopped("jellyfin", dict(self.stop, UtcTimestamp="2027-01-15T08:06:00Z"))
        new, old = self.feed("&tab=watched")["items"]
        self.assertFalse(old["ticket"]["pullEnabled"])
        self.assertTrue(new["ticket"]["pullEnabled"])
        self.assertEqual(self.pull().status_code, 409)
        with self.store.writer() as db:
            db.get(ViewingProfile, ("viewer", self.server)).REVISION = "other"
        self.assertEqual(self.pull().status_code, 404)
        self.assertEqual(self.calls, [])

    def test_disconnect_keeps_saved_ticket_but_removes_list_and_sync_metadata(self):
        self.enable()
        self.change_settings("refresh", 1)
        self.assertEqual(self.pull().json["stars"], 4)
        self.client.post(self.web + "/watched/douban", headers=self.csrf,
                         json=dict(action="disconnect", connection=self.link))
        item = self.feed()["items"][0]["ticket"]
        self.assertFalse(item["pullEnabled"])
        self.assertNotIn("checkedAt", item)
        self.assertEqual(item["stars"], 4)
        self.assertFalse(self.client.get(self.web + self.shelf).json["items"])


class ReadOnlyBrowserTests(TestCase):
    def test_generic_account_menu_uses_only_the_mine_page_profile_header(self):
        driver = Mock()
        driver.current_url = reader.HOME + "mine/"
        generic = ["https://www.douban.com/mine/"]
        profile = ["https://movie.douban.com/people/me/wish?sort=time",
                   "https://movie.douban.com/people/me/collect",
                   "https://foreign.invalid/people/not-me/wish"]
        with patch.object(reader, "logged_in", return_value=True):
            driver.execute_script.side_effect = [generic, generic, profile]
            self.assertEqual(reader.identify(driver, ""), "me")
            self.assertIn("#db-usr-profile", driver.execute_script.call_args.args[0])
            driver.execute_script.side_effect = [generic, generic, profile + ["https://movie.douban.com/people/other/wish"]]
            with self.assertRaises(browser.Unavailable):
                reader.identify(driver, "")

    def test_strict_page_ignores_untrusted_posters_and_rejects_foreign_links(self):
        card = dict(href="https://movie.douban.com/subject/123/", title="A", poster="https://example.com/a.jpg", date="")
        page = dict(films=[card], empty=False, next="https://movie.douban.com/people/me/wish?start=1")
        parsed = reader._parse_page(page, "me", 0)
        self.assertEqual((parsed["items"][0]["image"], parsed["next"]), ("", 1))
        for bad in (dict(page, next="https://movie.douban.com/people/other/wish?start=1"),
                    dict(page, films=[dict(card, href="https://another.invalid/subject/123/")]),
                    dict(page, films=[], next="")):
            with self.assertRaises(browser.Unavailable):
                reader._parse_page(bad, "me", 0)

    def test_account_menu_only_and_read_never_calls_rate(self):
        driver = Mock()
        driver.current_url = browser.MOVIE + "1292720/"
        driver.execute_script.return_value = ["https://www.douban.com/people/me/"]
        with patch.object(reader, "logged_in", return_value=True), patch.object(reader, "check_movie"), \
                patch.object(reader, "current_stars", return_value=5):
            self.assertEqual(reader.rating(driver, None, "1292720", "tt0109830")["stars"], 5)
            with self.assertRaises(browser.Expired):
                reader.identify(driver, "another")
            driver.find_element.assert_not_called()
        with tempfile.TemporaryDirectory() as folder, patch.object(browser, "chromium"), \
                patch.object(browser, "rate") as write, patch.object(reader, "rating", return_value={"state": "read"}):
            worker = browser.Browser(folder)
            owner = "b"*64
            path = Path(folder) / owner
            path.mkdir(mode=0o700)
            (path / ".connected").write_text("e"*32)
            (path / ".connected").chmod(0o600)
            result = worker.handle(dict(action="rating", owner=owner, connection="e"*32, subject="1", imdb="tt0109830"))
            self.assertEqual(result["state"], "read")
            write.assert_not_called()
