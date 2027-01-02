"""Management can only operate on configured resources, under an authenticated browser account."""
import os
import sqlite3
import tempfile
from contextlib import closing
from pathlib import Path
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import patch
from zipfile import ZipFile

from sqlalchemy import create_engine
from sqlalchemy.orm import Session, scoped_session, sessionmaker

from web.backend import management as settings
from web.backend.user import User
from web.main import App


class ManagementTest(TestCase):
    def setUp(self):
        self.client = App.test_client()
        self.account = User({"id": 0, "name": "admin", "pris": ""})
        users = patch("web.main.User")
        loader = users.start().return_value
        self.addCleanup(users.stop)
        loader.get.return_value = loader.get_user.return_value = self.account

    def login(self, permission=None):
        if permission is not None:
            self.account.id = 23
            self.account.pris = permission
            self.account.account_key = "staff"
        with self.client.session_transaction() as session:
            session["_user_id"] = self.account.id
            session["account_key"] = self.account.account_key
            session["_ui_csrf"] = "csrf"

    def read(self, key):
        return self.client.get("/api/web/manage/" + key)

    def write(self, key, action, **body):
        return self.client.post("/api/web/manage/" + key, json={"action": action, **body},
                                headers={"X-UI-CSRF": "csrf"})

    def test_roles_are_enforced_on_each_resource_and_all_writes(self):
        self.assertEqual(self.read("logs").status_code, 401)
        self.login("站点管理")
        with patch.object(settings, "_read", return_value={"rows": []}) as read:
            self.assertEqual(self.read("site").status_code, 200)
            for key in ("users", "mediaserver", "logs", "activity", "messages", "backups",
                        "library", "tmdbcache", "torrent_remove", "schedule"):
                self.assertEqual(self.read(key).status_code, 403, key)
            self.assertEqual(self.read("other").status_code, 404)
            read.assert_called_once_with("site")
        with patch.object(settings, "_operate") as run:
            self.assertEqual(self.write("site", "test", id=1).status_code, 403)
            self.assertEqual(self.write("backups", "download", confirm=True).status_code, 403)
            run.assert_not_called()

    @patch.object(settings, "WebAction")
    def test_dispatch_requires_csrf_confirmation_and_allowlist(self, web):
        self.login()
        self.assertEqual(self.client.post("/api/web/manage/schedule", json={}).status_code, 403)
        self.assertEqual(self.write("schedule", "run", id="sync").status_code, 400)
        self.assertEqual(self.write("schedule", "run", id="autoremovetorrents", confirm=True).status_code, 400)
        self.assertEqual(self.write("schedule", "interval", hours=True, confirm=True).status_code, 400)
        web.assert_not_called()
        web.return_value.action.return_value = {"item": "sync"}
        self.assertEqual(self.write("schedule", "run", id="sync", confirm=True, command="ignored").status_code, 200)
        web.return_value.action.assert_called_once_with("sch", {"item": "sync"})

    def test_log_and_activity_redaction(self):
        self.login()
        with patch.object(settings.log, "LOG_QUEUE", [
            {"source": "Jellyfin", "text": "Authorization: Bearer abc123"},
            {"source": "站点", "text": "连接 https://domain.invalid/s?credential=hidden"},
            {"source": "搜索", "text": "检查 http://user:pass@local.invalid/item?x=credential"},
            {"source": "下载", "text": "成功", "level": "INFO"},
        ]):
            reply = self.read("logs").json
            self.assertEqual(reply["rows"][0]["detail"], "成功")
            self.assertNotIn("abc123", str(reply))
            self.assertNotIn("hidden", str(reply))
            self.assertNotIn("pass@", str(reply))
        with patch.object(settings.WebAction, "get_library_playhistory",
                          return_value={"result": [{"type": "PL", "event": "播放 192.0.2.3"},
                                                   {"type": "other", "event": "secret"}]}):
            rows = self.read("activity").json["rows"]
            self.assertEqual(len(rows), 1)
            self.assertEqual(rows[0]["name"], "播放")
            self.assertNotIn("192.0.", str(rows))

    def setup_db(self, model, *items):
        db = create_engine("sqlite://")
        self.addCleanup(db.dispose)
        model.__table__.create(db)
        with Session(db) as session, session.begin():
            session.add_all(items)
        engine = patch.object(settings, "_Engine", db)
        engine.start()
        self.addCleanup(engine.stop)
        return db

    @patch.object(settings, "Sites")
    @patch("app.brushtask.BrushTask")
    def test_site_batch_is_atomic_and_only_changes_rss(self, brush, sites):
        self.login()
        model = settings.CONFIGSITE
        db = self.setup_db(model, model(ID=1, NAME="A", RSSURL="https://host.test/feed?passkey=secret",
                                        COOKIE="test_secret", INCLUDE="SB"),
                           model(ID=2, NAME="B", INCLUDE="S"))
        items = self.read("site").json["rows"]
        self.assertNotIn("secret", str(items))
        self.assertEqual(items[0]["detail"], "host.test")
        self.assertEqual(self.write("site", "edit", confirm=True, rows=items, enabled=True).status_code, 400)
        with Session(db) as session:
            self.assertEqual(session.get(model, 1).INCLUDE, "SB")
        self.assertEqual(self.write("site", "edit", confirm=True, rows=items[:1], enabled=True).status_code, 200)
        with Session(db) as session:
            first = session.get(model, 1)
            self.assertEqual(first.INCLUDE, "SBD")
            self.assertEqual(first.COOKIE, "test_secret")
        self.assertEqual(self.write("site", "edit", confirm=True, rows=items[:1], enabled=False).status_code, 409)
        sites.return_value.init_config.assert_called_once()
        brush.assert_not_called()

    @patch.object(settings, "Filter")
    def test_rule_edit_validates_before_commit(self, filters):
        self.login()
        filters.return_value.get_rule_groups.return_value = [{"id": 1, "name": "视频", "default": "Y"}]
        model = settings.CONFIGFILTERRULES
        self.setup_db(model, model(ID=1, ROLE_NAME="High", GROUP_ID="1", PRIORITY="1", INCLUDE="4K"))
        rows = self.read("filterrule").json["rows"]
        self.assertEqual(self.write("filterrule", "edit", confirm=True, rows=rows, priority=2,
                                    include="(", exclude="").status_code, 400)
        self.assertEqual(self.write("filterrule", "edit", confirm=True, rows=rows, priority=3,
                                    include="4K|UHD", exclude="1080p").status_code, 200)
        changed = self.read("filterrule").json["rows"][0]
        self.assertEqual(changed["priority"], "3")
        self.assertEqual(changed["exclude"], "1080p")

    @patch.object(settings, "DbHelper")
    @patch.object(settings, "ViewingProfiles")
    def test_assignments_are_mapped_without_returning_credentials(self, profiles, db):
        self.login()
        p = profiles.return_value
        p.server, p.kind = "test", "jellyfin"
        p.users.return_value = {"viewer": "User"}
        p.assignments.return_value = {self.account.account_key: "viewer"}
        db.return_value.get_users.return_value = [
            SimpleNamespace(ACCOUNT_KEY="second", NAME="Private", PRIS="探索", PASSWORD="private-hash")]
        response = self.read("users").json
        self.assertEqual(response["rows"][0]["value"], "viewer")
        self.assertEqual(response["rows"][1]["value"], "")
        self.assertNotIn("private-hash", str(response))

    @patch.object(settings, "Filter")
    def test_service_reload_sees_committed_rules_even_in_same_worker(self, filters):
        self.login()
        model = settings.CONFIGFILTERRULES
        db = self.setup_db(model, model(ID=1, ROLE_NAME="Movie", GROUP_ID="1", PRIORITY="1"))
        scoped = scoped_session(sessionmaker(bind=db, expire_on_commit=False))
        self.addCleanup(scoped.remove)
        before = scoped.get(model, 1)
        loaded = []
        filters.return_value.get_rule_groups.return_value = []
        filters.return_value.init_config.side_effect = lambda: loaded.append(scoped.get(model, 1).PRIORITY)
        with patch.object(settings, "_Session", scoped):
            rows = self.read("filterrule").json["rows"]
            result = self.write("filterrule", "edit", confirm=True, rows=rows, priority=7)
        self.assertEqual(result.status_code, 200)
        self.assertEqual(before.PRIORITY, "1")
        self.assertEqual(loaded, ["7"])

    @patch.object(settings, "WebAction")
    @patch.object(settings, "download_disks", return_value={"B": {}})
    def test_download_disk_rechecks_server_path(self, disks, web):
        self.login()
        action = web.return_value.action
        action.return_value = {"code": 0, "path": "/A"}
        self.assertEqual(self.write("downloader", "disk", disk="X", confirm=True).status_code, 409)
        action.assert_not_called()
        self.assertEqual(self.write("downloader", "disk", disk="B", version="stale", confirm=True).status_code, 409)
        response = self.write("downloader", "disk", disk="B", version=settings._version("/A"),
                              expected_path="/other", confirm=True)
        self.assertEqual(response.status_code, 200)
        action.assert_called_with("qbittorrent_storage", {"disk": "B", "expected_path": "/A"})

    @patch.object(settings, "WebAction")
    def test_device_code_stays_on_server_and_expires(self, web):
        self.login()
        client = patch.object(settings, "_config", return_value={"client_id": "test-client"})
        client.start()
        self.addCleanup(client.stop)
        action = web.return_value.action
        action.return_value = {"code": 0, "data": {"user_code": "show", "device_code": "private", "expires_in": 10}}
        with patch.object(settings.time, "monotonic", return_value=420):
            reply = self.write("trakt", "authorize", confirm=True)
        self.assertEqual(reply.json["code"], "show")
        self.assertNotIn("private", reply.text)
        with self.client.session_transaction() as session:
            self.assertNotIn("private", str(dict(session)))
        with patch.object(settings.time, "monotonic", return_value=430):
            self.assertEqual(self.write("trakt", "verify", confirm=True).status_code, 400)
        action.assert_called_once_with("trakt_device_code", {})

    @patch("app.sync.restart_monitor")
    @patch("app.sync.Sync")
    def test_directory_toggle_reloads_watchers_and_preserves_mode(self, sync, restart):
        self.login()
        model = settings.CONFIGSYNCPATHS
        with tempfile.TemporaryDirectory() as source:
            db = self.setup_db(model, model(ID=1, SOURCE=source, MODE="link", RENAME=1, ENABLED=0))
            rows = self.read("directorysync").json["rows"]
            result = self.write("directorysync", "edit", rows=rows, confirm=True, enabled=True, mode="move")
            self.assertEqual(result.status_code, 200)
            sync.return_value.init_config.assert_called_once()
            restart.assert_called_once()
            with Session(db) as session:
                saved = session.get(model, 1)
                self.assertEqual((saved.MODE, saved.ENABLED, saved.RENAME), ("link", 1, 1))

    @patch.object(settings, "WebAction")
    @patch.object(settings.SystemUtils, "is_docker", return_value=True)
    def test_system_restart_is_admin_only_and_must_be_confirmed(self, docker, web):
        self.login()
        self.assertTrue(self.read("system").json["restart"])
        self.assertEqual(self.write("system", "restart").status_code, 400)
        web.restart_server.assert_not_called()
        self.assertEqual(self.write("system", "restart", confirm=True).status_code, 200)
        self.login("服务")
        self.assertEqual(self.read("system").status_code, 403)
        self.assertEqual(self.write("system", "restart", confirm=True).status_code, 403)
        web.restart_server.assert_called_once()

    def test_backup_snapshot_integrity_and_download_guard(self):
        self.login()
        with tempfile.TemporaryDirectory() as tmp, patch("web.backend.management_backup.Config") as cfg:
            root = Path(tmp)
            config = root / "config.yaml"
            config.write_text("app: {}")
            cfg.return_value.get_config_path.return_value = tmp
            with closing(sqlite3.connect(root / "user.db")) as db:
                db.execute("CREATE TABLE sample (x INTEGER)")
                db.execute("INSERT INTO sample VALUES(42)")
                db.commit()
            with patch.dict(os.environ, {"NASTOOL_CONFIG": str(config)}):
                backup = self.write("backups", "create", confirm=True).json
            name = backup["id"]
            row = self.read("backups").json["rows"][0]
            self.assertEqual(name, row["id"])
            result = self.write("backups", "verify", confirm=True, id=name).json
            self.assertEqual(result["checksum"], backup["checksum"])
            with patch.dict(os.environ, {"NASTOOL_CONFIG": str(config)}):
                self.assertEqual(self.write("backups", "prepare", confirm=True, id=name,
                                            checksum="outdated").status_code, 409)
                self.assertEqual(self.write("backups", "prepare", confirm=True, id=name,
                                            checksum=result["checksum"]).status_code, 200)
            self.assertEqual(len(self.read("backups").json["rows"]), 2)
            self.assertEqual(config.read_text(), "app: {}")
            self.assertEqual(set(result["files"]), {"user.db", "config.yaml"})
            file = root / "backup_file" / name
            with ZipFile(file) as archive:
                self.assertEqual(archive.read("config.yaml"), b"app: {}")
            self.assertEqual(self.write("backups", "download", confirm=True, id="../"+name).status_code, 400)
            with self.write("backups", "download", confirm=True, id=name) as response:
                self.assertEqual(response.mimetype, "application/zip")
                self.assertIn("attachment", response.headers["Content-Disposition"])
            file.with_suffix(".sha256").write_text("invalid")
            self.assertEqual(self.write("backups", "download", confirm=True, id=name).status_code, 409)
            self.assertEqual(self.write("backups", "restore", confirm=True, id=name).status_code, 400)
