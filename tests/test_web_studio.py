"""Round trips in disposable databases, with all external clients replaced."""

import inspect
import json
import os
import sqlite3
from contextlib import closing
from datetime import datetime
from types import SimpleNamespace
from unittest.mock import patch, Mock
from zipfile import ZipFile

from sqlalchemy.orm import Session

from app.backup_restore import PENDING, apply_pending, unpack
from app.brushtask import in_brush_window
from app.db.models import CONFIGUSERS, CONFIGFILTERRULES, TRANSFERHISTORY, TRANSFERUNKNOWN, WebHome
from tests.test_activity_review import ReviewFixture


class StudioTests(ReviewFixture):
    def setUp(self):
        super().setUp()
        self.user.pris += ",下载管理,站点管理,订阅管理,服务"
        for target in ("studio", "web_home", "subscriptions", "site_actions"):
            engine = patch("web.backend." + target + "._Engine", self.engine)
            engine.start()
            self.addCleanup(engine.stop)
        self.mock("web.backend.studio_records.reload_service")
        self.mock("web.backend.subscriptions.RssChecker")
        self.mock(
            "web.backend.file_manager.Downloader"
        ).return_value.get_download_visit_dirs.return_value = []
        self.mock("web.backend.file_manager.FileTransfer").return_value = self.transfer
        self.transfer._tv_path = []
        self.transfer._anime_path = []
        self.transfer._unknown_path = []

    def post(self, path, body, status=200):
        result = self.client.post("/api/web/" + path, json=body, headers={"X-UI-CSRF": "test"})
        self.assertEqual(result.status_code, status, (path, result.text[:250]))
        return result.json

    def get(self, path):
        result = self.client.get("/api/web/" + path)
        self.assertEqual(result.status_code, 200, (path, result.text[:250]))
        return result.json

    def cards(self, key):
        return self.get("studio/" + key)["cards"]

    def edit(self, key, changes, card=None, status=200, action="save", **extra):
        card = card or self.cards(key)[0]
        return self.post(
            "studio/" + key,
            dict(
                id=card["id"], changes=changes, action=action, confirm=True, version=card["version"], **extra
            ),
            status,
        )

    def test_retired_home_preference_uses_default_until_user_picks_an_allowed_page(self):
        owner = self.user.account_key
        with Session(self.engine) as db, db.begin():
            db.add(WebHome(ACCOUNT=owner, DESTINATION="classic"))
        self.assertEqual(self.get("home"), {"home": "default"})
        self.post("home", {"home": "classic"}, 400)
        with Session(self.engine) as db:
            self.assertEqual(db.get(WebHome, owner).DESTINATION, "classic")
        self.post("home", {"home": "library"})
        self.assertEqual(self.get("home"), {"home": "library"})
        self.user.pris = "服务"
        self.assertEqual(self.get("home"), {"home": "default"})

    def test_user_lifecycle_and_home_scope(self):
        self.edit("users", {"name": "reader", "password": "pass-fixture", "rights": ["服务"]})
        card = self.cards("users")[1]
        self.assertNotIn("pass-fixture", str(card))
        self.edit("users", {"rights": ["超级管理员"]}, card, 400)
        self.edit("users", {"rights": ["探索"]}, card)
        self.edit("users", {"rights": ["服务"]}, card, 409)
        with self.store.writer() as db:
            db.add(WebHome(ACCOUNT=card["id"], DESTINATION="profile"))
        self.edit("users", {}, self.cards("users")[1], action="remove")
        with Session(self.engine) as db:
            self.assertIsNone(db.get(WebHome, card["id"]))
            self.assertFalse(db.query(CONFIGUSERS).count())
        self.post("home", {"home": "profile"})
        self.assertEqual(self.get("home")["home"], "profile")
        self.post("home", {"home": "https://example.invalid"}, 400)
        self.post("home", {"home": "discover"}, 400)
        self.assertEqual(self.client.post("/api/web/studio/users", json={}).status_code, 403)
        self.user.id = 18
        self.user.pris = "服务"
        self.assertEqual(self.client.get("/api/web/studio/users").status_code, 403)
        self.post("service-tools", {"section": "users"}, 400)
        self.post("manage/schedule", {"action": "run", "id": "sync", "confirm": True}, 403)
        self.post("files/locate", {"from": "unknown", "ids": [1]}, 403)

    def test_trawl_keeps_private_listener_settings_and_indexer(self):
        cfg = self.mock("web.backend.studio.Config").return_value
        proxy = {"enabled": True, "origin": "http://10.0.0.34:8181"}
        cfg.get_config.return_value = {
            "pt": {"search_indexer": "jackett"},
            "trawl": {"host": "http://trawl:8191", "token": "t" * 32, "render_proxy": proxy},
        }
        card = next(c for c in self.cards("indexer") if c["id"] == "trawl")
        self.assertNotIn("t" * 32, str(card))
        self.assertNotIn(proxy["origin"], str(card))
        self.edit("indexer", {"trawl.host": "http://new:8191"}, card, 400)
        self.edit("indexer", {"trawl.render_proxy.enabled": False}, card, 400)
        self.edit("indexer", {"pt.search_indexer": "trawl"}, card, 400)
        cfg.save_config.assert_not_called()
        result = self.edit("indexer", {"trawl.host": "http://new:8191", "trawl.token": False}, card)
        saved = cfg.save_config.call_args.args[0]
        self.assertEqual(saved["trawl"]["render_proxy"], proxy)
        self.assertEqual(saved["pt"]["search_indexer"], "jackett")
        self.assertIsNone(saved["trawl"]["token"])
        self.assertIn("重启", result["message"])

    def test_saved_secrets_not_returned_or_transferred(self):
        config = {
            "media": {"media_server": "jellyfin"},
            "jellyfin": {
                "host": "http://jellyfin.invalid",
                "api_key": "saved-credential",
                "untouched": "example",
            },
        }
        cfg = self.mock("web.backend.studio.Config").return_value
        cfg.get_config.return_value = config
        self.mock("app.mediaserver.MediaServer")
        card = self.cards("mediaserver")[0]
        self.assertNotIn("saved-credential", str(card))
        self.edit("mediaserver", {"jellyfin.host": "http://other.invalid"}, card, 400)
        self.edit("mediaserver", {"jellyfin.unknown": "forged"}, card, 400)
        self.edit("mediaserver", {"jellyfin.web_host": "https://example.invalid"}, card)
        saved = cfg.save_config.call_args.args[0]
        self.assertEqual(saved["jellyfin"]["api_key"], "saved-credential")
        self.assertEqual(saved["jellyfin"]["untouched"], "example")
        self.assertEqual(saved["jellyfin"]["web_host"], "https://example.invalid")
        self.assertEqual(saved["jellyfin"]["host"], config["jellyfin"]["host"])

    def test_web_only_update_preserves_viewing_identity(self):
        from app.viewing_profiles import ViewingProfiles

        cfg = self.mock("web.backend.studio.Config").return_value
        self.mock("app.mediaserver.MediaServer")
        for index, service in enumerate(("jellyfin", "emby")):
            with self.subTest(service=service):
                saved = {"host": "http://library.invalid:8096", "api_key": "stored"}
                cfg.get_config.return_value = {"media": {"media_server": service}, service: saved}
                card = self.cards("mediaserver")[index]
                self.edit("mediaserver", {service + ".web_host": "https://user:pass@public.invalid"}, card, 400)
                result = self.edit("mediaserver", {
                    service + ".host": saved["host"] + "/",
                    service + ".web_host": "https://public.invalid/media",
                }, card)
                self.assertIn("观看账号绑定未变", result["message"])
                updated = cfg.save_config.call_args.args[0][service]
                self.assertEqual(updated, {**saved, "web_host": "https://public.invalid/media"})
                self.assertEqual(ViewingProfiles.server_key(service, updated), ViewingProfiles.server_key(service, saved))

    def test_record_roundtrips_and_import(self):
        samples = {
            "groups": {"GROUP_NAME": "first"},
            "filterrule": {"ROLE_NAME": "HD", "INCLUDE": "1080p"},
            "customwords": {"REPLACED": "Tag", "REPLACE": "Name"},
            "download_setting": {"NAME": "Slow", "DOWNLOAD_LIMIT": "12", "RATIO_LIMIT": "1.25"},
            "notification": {"NAME": "TG", "CONFIG.token": "saved-secret", "CONFIG.chat_id": "25"},
            "site": {
                "NAME": "Station",
                "SIGNURL": "https://site.invalid",
                "RSSURL": "https://site.invalid/feed",
                "COOKIE": "saved-secret",
            },
            "userdownloader": {"NAME": "Local", "HOST": "localhost", "SAVE_DIR": str(self.download)},
            "torrent_remove": {"NAME": "Disabled"},
        }
        for section, fields in samples.items():
            with self.subTest(section=section):
                self.edit(section, fields)
                row = self.cards(section)[-1]
                self.assertTrue(row["remove"])
                self.assertNotIn("saved-secret", str(row))
        self.assertEqual(self.cards("download_setting")[-1]["values"]["RATIO_LIMIT"], "1.25")
        self.edit("brushtask", dict(NAME="Test", SITE="1", DOWNLOADER="1"))
        task = self.cards("brushtask")[-1]
        self.assertEqual(task["values"]["REMOVE_RULE.time"], "72")
        self.edit("brushtask", {"RSS_RULE.window_start": "19:00"}, task, 400)
        body = dict(
            raw=json.dumps(dict(name="new", rules=[dict(name="uhd", pri=1, include="2160p")])), confirm=True
        )
        preview = self.post("studio/groups", dict(body, action="import-preview"))
        self.post("studio/groups", dict(body, action="import", preview=preview["preview"]))
        with Session(self.engine) as db:
            self.assertEqual(db.query(CONFIGFILTERRULES).count(), 2)

    def test_removal_preview_obeys_task_tag_and_does_not_submit(self):
        from app.downloader import Downloader
        from app.utils.types import DownloaderType
        from config import PT_TAG

        client = Mock()
        client.get_remove_torrents.return_value = []
        dl = object.__new__(inspect.getclosurevars(Downloader).nonlocals["cls"])
        dl._pt_monitor_only = False
        dl.clients = {DownloaderType.QB.value: client}
        dl.get_remove_torrents(DownloaderType.QB, dict(tags=["movie"], onlynastool=1), preview=True)
        config = client.get_remove_torrents.call_args.kwargs["config"]
        self.assertEqual(config["filter_tags"], ["movie", PT_TAG])
        client.delete_torrents.assert_not_called()
        client.get_status.return_value = False
        with self.assertRaises(ValueError):
            dl.get_remove_torrents(DownloaderType.QB, dict(tags=[]), preview=True)

    def test_douban_exact_record_precedes_title_matching(self):
        helper = self.mock("web.backend.film_search.DbHelper").return_value
        helper.search_subscriptions.return_value = [
            SimpleNamespace(ID=6, TMDBID="DB:42", STATE="R", FILTER_PIX="", OVER_EDITION=0)
        ]
        resolver = self.mock("web.backend.web_utils.WebUtils.get_mediainfo_from_id")
        status = self.get("films/MOV/DB:42/subscriptions")
        self.assertEqual(status["items"][0]["id"], 6)
        self.assertEqual(status["mid"], "DB:42")
        resolver.assert_not_called()
        helper.search_subscriptions.return_value = []
        resolver.return_value = None
        self.assertIsNone(self.get("films/MOV/DB:42/subscriptions")["mid"])

    def test_new_download_path_preserves_an_existing_rule(self):
        old = {"container_path": str(self.download), "save_path": "/old", "category": "old", "note": "keep"}
        cfg = self.mock("web.backend.studio.Config").return_value
        cfg.get_config.return_value = {"downloaddir": [old]}
        self.mock("app.downloader.Downloader")
        self.edit("downloaddir", {"save_path": "/new", "container_path": str(self.library), "type": "电影"})
        rules = cfg.save_config.call_args.args[0]["downloaddir"]
        self.assertEqual(rules[0], old)
        self.assertEqual(rules[1]["save_path"], "/new")
        self.assertTrue(self.source.is_file())

    def test_time_window(self):
        rule = {"window_start": "23:00", "window_end": "06:00"}
        self.assertTrue(in_brush_window(rule, datetime(2026, 1, 1, 23)))
        self.assertFalse(in_brush_window(rule, datetime(2026, 1, 1, 6)))

    def test_previews_are_read_only(self):
        src = self.root / "new"
        src.mkdir()
        fields = dict(SOURCE=str(src), DEST=str(self.library))
        before = self.cards("directorysync")
        r = self.edit("directorysync", fields, action="preview")
        self.assertEqual(before, self.cards("directorysync"))
        self.edit("directorysync", fields, status=409, preview="other")
        self.edit("directorysync", fields, preview=r["preview"])
        client = self.mock("web.backend.studio_records.Downloader").return_value
        client.get_remove_torrents.return_value = [dict(id="a", name="fixture")]
        rule = dict(NAME="task", ENABLED=True)
        sample = self.edit("torrent_remove", rule, action="preview")
        self.assertEqual(sample["hits"], ["fixture"])
        client.get_remove_torrents.return_value = []
        self.edit("torrent_remove", rule, status=409, preview=sample["preview"])

    def test_feeds_and_referenced_templates(self):
        template = dict(title="JSON", mode="json", listPath="data.items", params="key=hidden")
        sample = dict(
            template, sample=json.dumps(dict(data=dict(items=[{"title": "film", "url": "secret"}])))
        )
        result = self.post("subscriptions/preview", sample)
        self.assertEqual(result["items"], [dict(title="film", linked=True)])
        self.post("subscriptions/parser", template)
        detail = self.get("subscriptions/feeds")
        self.assertNotIn("hidden", str(detail))
        row = detail["formats"][0]
        self.post(
            "subscriptions/feed",
            dict(title="Direct", url="https://example.invalid", interval=60, parser=str(row["id"]), uses="D"),
        )
        self.assertEqual(self.get("subscriptions/feeds")["items"][0]["uses"], "D")
        self.post("subscriptions/remove-parser", row, 409)
        self.post("subscriptions/parser", dict(row, title="Updated"))
        self.post("subscriptions/parser", dict(row, title="Stale"), 409)

    def test_scope_and_stale_selection(self):
        helper = self.mock("web.backend.resource_actions.DbHelper").return_value
        helper.get_search_result_by_id.return_value = []
        self.post("searches/my-search/item/10", dict(action="details"), 404)
        helper.get_search_result_by_id.assert_called_once_with(
            10, search_id="my-search", owner=self.user.account_key
        )
        index = self.mock("web.backend.site_actions.Indexer").return_value
        index.get_builtin_indexers.return_value = [SimpleNamespace(id="1", name="Site")]
        index.list_builtin_resources.return_value = [
            dict(
                title="clip",
                enclosure="https://example.invalid/token",
                page_url="https://example.invalid/?passkey=secret",
            )
        ]
        info = self.get("manage/sitelist?site=1")
        self.assertNotIn("secret", str(info))
        self.assertNotIn("/token", str(info))
        post = dict(action="site-download", confirm=True, site="1", ids=[info["rows"][0]["id"]], page=0, q="")
        action = self.mock("web.backend.site_actions.WebAction").return_value
        action.action.return_value = {"code": 0}
        self.post("manage/sitelist", post)
        action.action.assert_called_once()
        index.list_builtin_resources.return_value = []
        self.post("manage/sitelist", post, 409)
        action.action.assert_called_once()

    def test_recovery_only_on_startup_and_exact_upload(self):
        config = self.root / "config.yaml"
        config.write_text("app:\n  marker: old\n")
        dbfile = self.root / "user.db"
        with closing(sqlite3.connect(dbfile)) as db:
            db.execute("CREATE TABLE CONFIG_USERS (name TEXT)")
            db.execute("INSERT INTO CONFIG_USERS VALUES ('old')")
            db.commit()
        self.mock("web.backend.management_backup.Config").return_value.get_config_path.return_value = str(
            self.root
        )
        with patch.dict(os.environ, NASTOOL_CONFIG=str(config)):

            def op(action, **kwargs):
                return self.post("manage/backups", dict(action=action, confirm=True, **kwargs))

            backup = op("create")
            z = self.root / "backup_file" / backup["id"]
            blob = z.read_bytes()
            z.unlink()

            def upload(b):
                return self.client.post(
                    "/api/web/backup-upload",
                    data=b,
                    content_type="application/zip",
                    headers={"X-UI-CSRF": "test"},
                )

            self.assertEqual(upload(b"bad").status_code, 409)
            self.assertEqual(upload(blob).status_code, 200)
            config.write_text("app:\n  marker: current\n")
            with closing(sqlite3.connect(dbfile)) as db:
                db.execute("UPDATE CONFIG_USERS SET name='current'")
                db.commit()
            prep = op("prepare", id=backup["id"], checksum=backup["checksum"])
            op("restore", ticket=prep["ticket"])
            self.assertTrue((self.root / PENDING).is_file())
            self.assertIn("current", config.read_text())
            op("cancel-restore")
            self.assertFalse(apply_pending(config))
            op("restore", ticket=prep["ticket"])
            self.assertTrue(apply_pending(config))
            self.assertIn("old", config.read_text())
            with closing(sqlite3.connect(dbfile)) as db:
                self.assertEqual(db.execute("SELECT name FROM CONFIG_USERS").fetchone(), ("old",))
            self.assertFalse(apply_pending(config))
        with ZipFile(self.root / "bad.zip", "w") as archive:
            archive.writestr("../config.yaml", "x")
        with self.assertRaises(ValueError):
            unpack(self.root / "bad.zip", self.root)

    def test_link_discovery_rename_and_record_cleanup(self):
        self.target.parent.mkdir()
        os.link(self.source, self.target)
        loc = self.post("files/locate", {"from": "unknown", "ids": [1]})
        self.assertEqual(loc["chosen"], [self.source.name])
        self.target.with_suffix(".zh.srt").write_text("test")
        folder = self.post("files/links", dict(source=loc["source"], key="."))
        self.assertEqual(folder["count"], 2)
        info = self.post("files/links", dict(source=loc["source"], key=self.source.name))
        self.assertEqual(len(info["items"]), 2)
        item = next(r for r in info["items"] if r["library"])
        self.assertIn(self.side.name, next(r for r in info["items"] if not r["library"])["subtitles"])
        self.post("files/rename", dict(item, name="../x.mkv"), 409)
        body = dict(item, name="x.mkv", subtitles=True)
        self.post("files/rename", body, 409)
        plan = self.post("files/rename-preview", body)
        self.assertEqual(len(plan["moves"]), 2)
        self.post("files/rename", dict(body, ticket=plan["ticket"]))
        self.assertTrue((self.target.parent / "x.zh.srt").is_file())
        self.assertTrue((self.target.parent / "x.mkv").samefile(self.source))
        body = dict(ids=[1], mode="unknown")
        r = self.post("files/remove-preview", body)
        self.post("files/remove", dict(body, ticket=r["ticket"]))
        with Session(self.engine) as db:
            self.assertIsNone(db.get(TRANSFERUNKNOWN, 1))
        self.assertTrue(self.source.exists())

    def test_deletion_checks_every_path_and_revision(self):
        self.mock("web.backend.file_tools.load_path_audit").return_value = ({}, {})
        self.target.parent.mkdir()
        os.link(self.source, self.target)
        with self.store.writer() as db:
            db.add(
                TRANSFERHISTORY(
                    SOURCE_PATH=str(self.source.parent),
                    SOURCE_FILENAME=self.source.name,
                    DEST_PATH=str(self.target.parent),
                    DEST_FILENAME=self.target.name,
                )
            )
        self.post("files/locate", {"from": "history", "ids": [1]})
        body = dict(ids=[1], mode="del_dest")
        check = self.post("files/remove-preview", body)
        self.assertEqual(check["paths"], [str(self.target)])
        self.target.unlink()
        self.target.write_text("new")
        self.post("files/remove", dict(body, ticket=check["ticket"]), 409)
        self.assertTrue(self.target.is_file())
        updated = self.post("files/remove-preview", body)
        self.post("files/remove", dict(body, ticket=updated["ticket"]))
        self.assertTrue(self.source.is_file())
        self.assertFalse(self.target.exists())
