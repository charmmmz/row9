import json
from unittest.mock import patch
from sqlalchemy.orm import Session

from app.db.models import CONFIGRSSPARSER, CONFIGUSERRSS, RSSHISTORY, RSSTVS, RSSTVEPISODES
from tests.test_activity_review import ReviewFixture


class AdvancedSubscriptions(ReviewFixture):
    path = "/api/web/subscriptions/"

    def setUp(self):
        super().setUp()
        self.user.pris += ",订阅管理"
        p = patch("web.backend.subscriptions._Engine", self.engine)
        p.start()
        self.addCleanup(p.stop)
        self.checker = self.mock("web.backend.subscriptions.RssChecker").return_value
        self.mock("web.backend.following.DbHelper").return_value.resource_preferences.return_value = {"weight": 10}
        with self.store.writer() as db:
            db.add(
                RSSTVS(
                    NAME="Example",
                    ID=3,
                    STATE="R",
                    SEASON="S01",
                    SAVE_PATH="/private",
                    ACTIVITY_OWNER="hidden",
                    TOTAL=12,
                    TMDBID="42",
                )
            )
            db.add(RSSHISTORY(NAME="Sample", TYPE="MOV", ID=2, DESC="secret"))

    def post(self, action, data, expected=200):
        r = self.client.post(self.path + action, json=data, headers={"X-UI-CSRF": "test"})
        self.assertEqual(r.status_code, expected, r.text)
        return r.json

    def test_shared_rules_preserve_hidden_fields_and_reject_stale(self):
        with self.store.writer() as db:
            db.add(RSSTVEPISODES(RSSID="3", EPISODES="1,11"))
        r = self.client.get(self.path + "rules")
        self.assertNotIn("hidden", r.text)
        self.assertNotIn("/private", r.text)
        row = r.json["items"][0]
        self.assertEqual(r.json["selection"]["weight"], 10)
        self.post("edit", dict(row, selection={"mode": "unknown"}), 400)
        self.post("edit", dict(row, first=10, last=4), 400)
        self.post(
            "edit",
            dict(row, first=2, last=10, include="test", exclude="CAM | TS", keyword="alias", upgrade=True,
                 selection={"mode": "score", "weight": 10}),
        )
        self.post("edit", row, 409)
        with Session(self.engine) as db:
            value = db.get(RSSTVS, 3)
            self.assertEqual(json.loads(value.SELECTION), {"mode": "score", "weight": 10})
            self.assertEqual((value.TOTAL, value.LACK), (10, 9))
            self.assertEqual(db.query(RSSTVEPISODES).count(), 0)
            self.assertEqual(
                (value.CURRENT_EP, value.TOTAL_EP, value.KEYWORD, value.OVER_EDITION), (2, 10, "alias", 1)
            )
            self.assertEqual(
                (value.SAVE_PATH, value.ACTIVITY_OWNER, value.FILTER_EXCLUDE),
                ("/private", "hidden", "CAM|TS"),
            )

    def test_sample_and_feed_are_never_fetched_or_echoed(self):
        data = dict(
            mode="link",
            title="Test",
            sample="<rss><channel><item><title>X</title><link>private</link></item></channel></rss>",
        )
        self.assertEqual(self.post("preview", data)["items"], [dict(title="X", linked=True)])
        self.post("preview", dict(data, sample="<!DOCTYPE x><rss/>"), 400)
        self.post("parser", data)
        parser = next(iter(self.client.get(self.path + "feeds").json["parsers"]))
        self.post(
            "feed",
            dict(
                title="Test",
                parser=parser,
                interval=10,
                url="https://feed.invalid/p?secret=test",
                include="4K | HDR",
            ),
        )
        r = self.client.get(self.path + "feeds")
        self.assertNotIn("secret", r.text)
        info = r.json["items"][0]
        self.assertFalse(info["enabled"])
        self.assertTrue(info["editable"])
        self.post("toggle", info)
        self.post("toggle", info, 409)
        with Session(self.engine) as db:
            row = db.query(CONFIGUSERRSS).one()
            self.assertEqual(row.STATE, "Y")
            self.assertIn("secret", row.ADDRESS)
        self.assertEqual(self.checker.init_config.call_count, 3)

    def test_history_and_access(self):
        r = self.client.get(self.path + "history?q=Sample")
        self.assertNotIn("secret", r.text)
        item = r.json["items"][0]
        self.user.id = 7
        self.assertEqual(self.client.get(self.path + "feeds").status_code, 403)
        self.post("delete", item, 403)
        self.user.id = 0
        self.post("delete", item)
        self.assertFalse(self.client.get(self.path + "history").json["items"])

    def test_test_match_escapes_search_terms(self):
        data = dict(include="HEVC", exclude="TS | a.+", sample="Example.HEVC.a123")
        self.assertIn("符合", self.post("test", data)["result"])
        self.assertIn("排除", self.post("test", dict(data, sample="Example.HEVC.TS"))["result"])

    def test_read_only_conditions_can_be_copied_without_exposing_private_data(self):
        with self.store.writer() as db:
            source = db.get(RSSTVS, 3)
            source.DESC = json.dumps(dict(filter_pix="4k", save_path="/secret", rss_sites=["A"]))
            source.FILTER_EXCLUDE = "(private|extra).*"
            source.FILTER_INCLUDE = "https://example.invalid/?passkey=hidden"
            source.KEYWORD = "token=hidden"
        original, = self.client.get(self.path + "rules").json["items"]
        self.assertIsNone(original["rules"])
        params = {k: original[k] for k in ("id", "type", "revision")}
        preview = self.post("clone-preview", params)["item"]
        self.assertEqual((preview["rss"], preview["quality"]), (["A"], "4k"))
        self.assertTrue(preview["omitted"])
        self.assertFalse(self.post("clone", params)["enabled"])
        draft, = self.client.get(self.path + "drafts").json["items"]
        for payload in (original, preview, draft):
            for sensitive in ("hidden", "private", "secret", "passkey"):
                self.assertNotIn(sensitive, str(payload))
        self.post("edit", dict(params, upgrade=False, group=0, quality="4k"), 409)
        with Session(self.engine) as db:
            self.assertEqual(db.query(RSSTVS).one().KEYWORD, "token=hidden")

    def test_nonstandard_source_and_parser_keep_private_fields_on_server(self):
        with self.store.writer() as db:
            db.add(CONFIGRSSPARSER(ID=8, NAME="Saved", TYPE="JSON", SYSDEF="N", PARAMS="private",
                                   FORMAT=json.dumps({"list": "$.passkey=hidden", "item": {
                                       name: {"path": "$.url"} for name in ("title", "link", "enclosure")}})))
            db.add(CONFIGUSERRSS(ID=3, NAME="Custom", USES="R", PARSER="8", INTERVAL="10", STATE="N",
                                 ADDRESS="https://example.invalid/?token=hidden", INCLUDE="(private|extra).*"))
        response = self.client.get(self.path + "feeds")
        self.assertFalse(response.json["items"][0]["editable"])
        self.assertFalse(response.json["formats"][0]["editable"])
        self.assertNotIn("hidden", response.text)
        self.assertNotIn("private", response.text)
        self.post("feed", dict(response.json["items"][0], interval=10, title="Changed"), 400)
        with Session(self.engine) as db:
            self.assertEqual(db.query(CONFIGUSERRSS).one().NAME, "Custom")
