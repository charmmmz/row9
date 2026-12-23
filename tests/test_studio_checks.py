"""Preview APIs run against disposable storage and faked service responses only."""
from datetime import date
from types import SimpleNamespace
from unittest.mock import patch

from app.db.models import CONFIGFILTERGROUP, CONFIGFILTERRULES
from app.helper.meta_helper import MetaHelper
from app.utils.types import MediaType
from tests.test_activity_review import ReviewFixture
from web.backend.site_actions import _series


class PreviewTests(ReviewFixture):
    def setUp(self):
        super().setUp()
        engine = patch("web.backend.studio._Engine", self.engine)
        engine.start()
        self.addCleanup(engine.stop)
        self.reload = self.mock("web.backend.studio_records.reload_service")
        self.cfg = self.mock("web.backend.studio.Config").return_value
        self.cfg.get_config.return_value = {
            "media": {"media_server": "emby", "category": "default-category",
                      "movie_path": [str(self.library)]},
            "jellyfin": {"host": "https://jelly.invalid:8920/media", "api_key": "stored-value"},
            "emby": {"host": "https://emby.invalid", "api_key": "active-key"},
            "app": {"web_port": 3000},
        }
        self.http = self.mock("web.backend.studio_checks.requests.Session").return_value.__enter__.return_value
        self.response = self.http.request.return_value.__enter__.return_value
        self.response.status_code = 200
        self.response.iter_content.side_effect = lambda **_: iter([b'{"MovieCount": 1}'])
        self.mock("web.backend.studio_checks.socket.create_connection").side_effect = AssertionError("unexpected traffic")

    def tearDown(self):
        self.reload.assert_not_called()
        self.cfg.save_config.assert_not_called()
        super().tearDown()

    def post(self, path, data, status=200):
        response = self.client.post("/api/web/" + path, json=data, headers={"X-UI-CSRF": "test"})
        self.assertEqual(response.status_code, status, response.text[:300])
        return response.json

    def cards(self, section):
        response = self.client.get("/api/web/studio/" + section)
        self.assertEqual(response.status_code, 200)
        return response.json["cards"]

    def check(self, section, changes=None, status=200, index=0, action="test", **extra):
        card = self.cards(section)[index]
        return self.post("studio/" + section, dict(action=action, id=card["id"], version=card["version"],
                                                  confirm=True, changes=changes or {}, **extra), status)

    def test_draft_checks_selected_service_only_never_echo_credentials(self):
        result = self.check("mediaserver", {"jellyfin.api_key": "pending-key"})
        self.assertIn("Jellyfin", result["message"])
        method, url = self.http.request.call_args.args
        self.assertEqual((method, url), ("GET", "https://jelly.invalid:8920/media/Items/Counts"))
        args = self.http.request.call_args.kwargs
        self.assertIn("pending-key", args["headers"]["Authorization"])
        self.assertFalse(args["allow_redirects"])
        self.assertFalse(self.http.trust_env)
        self.assertNotIn("pending-key", str(result))
        self.assertEqual(self.cfg.get_config.return_value["jellyfin"]["api_key"], "stored-value")
        self.response.status_code = 302
        error = self.check("mediaserver", status=400)
        self.assertIn("重定向", error["msg"])
        self.assertNotIn("stored-value", str(error))
        self.assertEqual(self.http.request.call_count, 2)

    def test_connection_targets_and_permissions_are_restricted(self):
        for target in ("https://elsewhere.invalid", "https://jelly.invalid:7777/media",
                       "https://jelly.invalid:8920/other", "http://jelly.invalid:8920/media",
                       "https://jelly.invalid:8920/media/%2e%2e"):
            self.check("mediaserver", {"jellyfin.api_key": "new", "jellyfin.host": target}, 400)
        self.check("mediaserver", {"jellyfin.host": "https://jelly.invalid:8096/media"}, 400)
        self.check("mediaserver", {"jellyfin.host": "https://jelly.invalid:8096/media",
                                   "jellyfin.api_key": "stored-value"}, 400)
        self.user.id = 4
        self.user.pris = "服务,系统设置"
        self.post("studio/mediaserver", {"action": "test", "confirm": True}, 403)
        self.http.request.assert_not_called()

    def test_media_web_links_do_not_change_connection_or_receive_credentials(self):
        for index, kind, url, header, key in (
            (0, "jellyfin", "https://jelly.invalid:8920/media", "Authorization", "stored-value"),
            (1, "emby", "https://emby.invalid:443", "X-Emby-Token", "active-key"),
        ):
            with self.subTest(service=kind):
                saved = self.cfg.get_config.return_value[kind]
                result = self.check("mediaserver", {
                    kind + ".web_host": "https://public.invalid:8443/cinema",
                    kind + ".host": saved["host"] + "/",
                }, index=index)
                self.assertIn("后台连接正常", result["message"])
                self.assertIn("未测试网页地址", result["message"])
                self.assertNotIn(key, str(result))
                self.assertNotIn("public.invalid", str(result))
                self.assertNotIn("web_host", saved)
                args = self.http.request.call_args
                self.assertEqual(args.args, ("GET", url + "/Items/Counts"))
                self.assertIn(key, args.kwargs["headers"][header])
                self.assertFalse(args.kwargs["allow_redirects"])
        self.assertEqual(self.http.request.call_count, 2)

    def test_media_draft_reports_the_blocked_target_before_connecting(self):
        for host, expected in [
            ("https://public.invalid:8443", "Web 外部地址"),
            ("https://jelly.invalid:8920/other", "路径"),
            ("https://jelly.invalid:8443/media", "端口"),
            ("http://jelly.invalid:8096/media", "降级"),
        ]:
            error = self.check("mediaserver", {"jellyfin.host": host, "jellyfin.api_key": "pending-key"}, 400)
            self.assertIn(expected, error["msg"])
            self.assertNotIn("pending-key", str(error))
        error = self.check("mediaserver", {"jellyfin.host": "https://public.invalid"}, 400)
        self.assertIn("Web 外部地址", error["msg"])
        self.http.request.assert_not_called()

    def test_media_credentials_are_checked_only_against_the_allowed_server(self):
        self.response.status_code = 401
        error = self.check("mediaserver", {
            "jellyfin.host": "https://jelly.invalid:8096/media",
            "jellyfin.api_key": "new-key",
            "jellyfin.web_host": "https://public.invalid",
        }, 400)
        self.assertIn("拒绝访问", error["msg"])
        self.assertNotIn("new-key", str(error))
        self.assertEqual(self.http.request.call_count, 1)
        call = self.http.request.call_args
        self.assertEqual(call.args[1], "https://jelly.invalid:8096/media/Items/Counts")
        self.assertIn("new-key", call.kwargs["headers"]["Authorization"])

    def test_adapter_paths_only_check_service_metadata(self):
        config = self.cfg.get_config.return_value
        config.update({
            "qbittorrent": {"qbhost": "qb.invalid", "qbport": 8080},
            "transmission": {"trhost": "tr.invalid", "trport": 9091},
            "aria2": {"host": "aria.invalid", "port": 6800},
            "jackett": {"host": "https://jackett.invalid", "api_key": "secret"},
            "prowlarr": {"host": "https://prowlarr.invalid", "api_key": "secret"},
            "plex": {"host": "https://plex.invalid", "token": "secret"},
        })
        fixtures = [
            ("downloader", 0, "/api/v2/app/version", b"v5.0.0"),
            ("downloader", 1, "/transmission/rpc", b'{"result":"success"}'),
            ("downloader", 2, "/jsonrpc", b'{"result":{"version":"1"}}'),
            ("indexer", 0, "/api/v2.0/indexers/all/results/torznab/api", b"<caps/>"),
            ("indexer", 1, "/api/v1/system/status", b'{"appName":"Prowlarr","version":"1"}'),
            ("mediaserver", 2, "/", b'{"MediaContainer":{"machineIdentifier":"fake"}}'),
        ]
        for section, index, expected_path, payload in fixtures:
            with self.subTest(service=section, index=index):
                self.response.iter_content.side_effect = lambda **_: iter([payload[:3], payload[3:]])
                reply = self.check(section, index=index)
                self.assertIn("连接正常", reply["message"])
                self.assertNotIn("secret", str(reply))
                self.assertTrue(self.http.request.call_args.args[1].endswith(expected_path))
                self.assertFalse(self.http.request.call_args.kwargs["allow_redirects"])
        self.assertEqual(self.http.request.call_count, len(fixtures))

    def test_trawl_check_only_reads_health_and_optional_dashboard(self):
        token = "t" * 32
        self.cfg.get_config.return_value["trawl"] = {"host": "http://trawl:8191", "token": token}
        self.response.iter_content.side_effect = [
            [b'{"status":"ok","pool":{"total":1,"available":1,"busy":0}}'],
            [b'{"requests":3,"failures":0}'],
        ]
        index = next(i for i, c in enumerate(self.cards("indexer")) if c["id"] == "trawl")
        result = self.check("indexer", index=index)
        self.assertNotIn(token, str(result))
        self.assertIn("3 次请求", result["message"])
        health, metrics = self.http.request.call_args_list
        self.assertEqual(health.args, ("GET", "http://trawl:8191/health"))
        self.assertNotIn("headers", health.kwargs)
        self.assertEqual(metrics.args, ("GET", "http://trawl:8191/dashboard/metrics"))
        self.assertEqual(metrics.kwargs["headers"], {"Authorization": "Bearer " + token})
        self.assertFalse(metrics.kwargs["allow_redirects"])

    def test_network_checks_bind_only_locally_and_reject_unknown_proxy(self):
        sock = self.mock("web.backend.studio_checks.socket.socket").return_value.__enter__.return_value
        result = self.check("basic", {"app.web_port": "4040"})
        sock.bind.assert_called_once_with(("127.0.0.1", 4040))
        sock.listen.assert_not_called()
        self.assertIn("4040", result["message"])
        sock.bind.side_effect = OSError("busy")
        self.check("basic", {"app.web_port": "4000"}, 400)
        self.check("basic", {"app.proxies": "http://elsewhere.invalid"}, 400)
        self.check("basic", {"app.ssl_cert": "/fixture/cert.pem"}, 400)
        self.http.request.assert_not_called()

    def test_network_only_connects_to_existing_proxy(self):
        saved = "http://proxy.invalid:8081"
        self.cfg.get_config.return_value["app"]["proxies"] = {"https": saved, "http": saved}
        with patch("web.backend.studio_checks.socket.create_connection") as check:
            self.check("basic", {"app.proxies": saved})
            check.assert_called_once_with(("proxy.invalid", 8081), timeout=3)
            self.check("basic", {"app.proxies": "http://proxy.invalid:8082"}, 400)
            self.check("basic", {"app.proxies": False})
            self.assertEqual(check.call_count, 1)

    def test_rule_preview_preserves_the_active_group_and_explains_priority(self):
        with self.store.writer() as db:
            db.add(CONFIGFILTERGROUP(ID=1, GROUP_NAME="Cinema"))
            db.add(CONFIGFILTERRULES(ID=1, ROLE_NAME="HD", GROUP_ID="1", INCLUDE="1080p", PRIORITY="10"))
            db.add(CONFIGFILTERRULES(ID=2, ROLE_NAME="UHD", GROUP_ID="1", INCLUDE="2160p", PRIORITY="9"))
        from app.filter import Filter
        # Avoid initializing the singleton with a real DB in tests.
        with patch.dict("app.utils.commons.INSTANCES"), patch("app.filter.DbHelper"):
            active = Filter()
        self.mock("web.backend.studio_samples.Filter").return_value = active
        self.mock("web.backend.management.Filter").return_value = active
        before = active._rules
        values = {"title": "Movie.2022.2160p.REMUX", "size": 40}
        draft = {"INCLUDE": "2160p", "PRIORITY": "5"}
        winner = self.check("filterrule", draft, index=1, **values)
        self.assertEqual(winner["winner"], "draft")
        self.assertTrue(winner["matched"])
        self.assertEqual(self.check("filterrule", {"INCLUDE": "2160p"}, index=1, **values)["winner"], "2")
        rejected = self.check("filterrule", {"EXCLUDE": "REMUX", **draft}, index=1, **values)
        self.assertFalse(rejected["matched"])
        self.check("filterrule", {"INCLUDE": "("}, status=400, index=1, **values)
        self.assertIs(before, active._rules)
        self.assertEqual(self.cards("filterrule")[1]["values"]["INCLUDE"], "1080p")
        with patch("web.backend.management._Engine", self.engine):
            row = self.client.get("/api/web/manage/filterrule").json["rows"][0]
            quick = {**values, "action": "test-draft", "id": row["id"], "version": row["version"],
                     "changes": draft, "confirm": True}
            self.assertEqual(self.post("manage/filterrule", quick)["winner"], "draft")
            self.post("manage/filterrule", {**quick, "version": "expired"}, 409)

    def test_directory_sample_never_writes_and_honors_draft(self):
        old = list(self.library.iterdir())
        sample = self.check("directorysync", {"RENAME": True}, action="preview", index=1)["layout"]
        self.assertIn("星际穿越", sample["target"])
        self.assertEqual(sample["extra"], "0 B")
        self.assertTrue(sample["source"].endswith(".mkv"))
        self.assertTrue(sample["target"].endswith(".mkv"))
        copy = self.check("directorysync", {"RENAME": False, "MODE": "copy"}, index=1,
                          kind="tv", action="preview")["layout"]
        self.assertEqual(copy["extra"], "8.6 GB")
        self.assertTrue(copy["target"].endswith("S01E09.2160p.WEB-DL.mkv"))
        self.assertEqual(old, list(self.library.iterdir()))
        self.assertTrue(self.source.is_file())

    def test_classification_scraper_and_formats_use_draft_only(self):
        draft = {"app.tmdb_language": "en-US", "media.nfo_poster": True}
        sample = self.check("tmdbcache", draft)["layout"]
        self.assertEqual(sample["category"], "外语电影")
        self.assertTrue(sample["scrape"])
        self.assertIn("Interstellar", sample["target"])
        pics = self.check("tmdbcache", {"scraper_pic.tv.season_poster": True}, index=2, kind="tv")["layout"]
        self.assertEqual(pics["metadata"], ["季海报"])
        self.assertFalse(pics["scrape"])
        self.assertIn("Season 01", self.check("library", kind="tv")["layout"]["target"])
        self.check("tmdbcache", {"media.category": "../hidden"}, 400)
        self.check("library", {"media.movie_name_format": "{title.__class__}"}, 400, index=1)
        sample = self.check("library", {"media.movie_name_format": "{original_title} - {cut} - {edition}"}, index=1)
        self.assertIn(".Final.Cut.", sample["layout"]["source"])
        self.assertTrue(sample["layout"]["target"].endswith("Apocalypse Now - Final Cut - WEB-DL.mkv"))
        self.cfg.get_config.return_value["media"]["movie_name_format"] = "{title} - {cut}"
        self.assertTrue(self.check("library", index=1)["layout"]["target"].endswith("现代启示录 - Final Cut.mkv"))
        self.assertNotIn("nfo_poster", self.cfg.get_config.return_value["media"])

    def test_series_keeps_daily_gaps_and_counter_resets(self):
        records = [
            SimpleNamespace(DATE="2026-12-16", UPLOAD=190, DOWNLOAD=1),
            SimpleNamespace(DATE="2026-12-15", UPLOAD=90, DOWNLOAD=90),
            SimpleNamespace(DATE="2026-12-13", UPLOAD=90, DOWNLOAD=70),
            SimpleNamespace(DATE="2026-12-12", UPLOAD=90, DOWNLOAD=50),
        ]
        series = _series(records, date(2026, 12, 16))
        self.assertEqual(len(series), 30)
        self.assertEqual([(p["up"], p["down"]) for p in series[:4]],
                         [(100, None), (None, None), (None, None), (0, 20)])

    def test_cache_requires_verified_matching_type_and_revision(self):
        from copy import copy
        helper = copy(MetaHelper())
        helper._meta_path = str(self.root / "test.dat")
        helper._meta_data = {
            "OriginalMovie": {"type": MediaType.MOVIE, "id": 1, "title": "Old"},
            "OtherMovie": {"type": MediaType.MOVIE, "id": 3, "title": "Kept"},
        }
        self.mock("web.backend.management.MetaHelper").return_value = helper
        media = self.mock("web.backend.management_cache.Media").return_value
        media.get_tmdb_info.return_value = {"id": 20, "media_type": MediaType.MOVIE,
                                            "title": "New", "release_date": "2001-01-01"}
        entry = self.client.get("/api/web/manage/tmdbcache?q=1").json["rows"][0]
        body = {"confirm": True, "id": entry["id"], "tmdb": "20", "q": "1"}
        url = "manage/tmdbcache"
        r = self.post(url, {**body, "action": "match-preview"})
        self.assertEqual(r["title"], "New")
        self.assertEqual(helper._meta_data["OriginalMovie"]["id"], 1)
        self.post(url, {**body, "action": "match-apply", "preview": "forged"}, 409)
        self.post(url, {**body, "action": "match-apply", "preview": r["preview"]})
        self.assertEqual(helper._meta_data["OriginalMovie"]["id"], 20)
        self.assertEqual(helper._meta_data["OtherMovie"]["title"], "Kept")
        self.post(url, {**body, "action": "match-apply", "preview": r["preview"]}, 409)
