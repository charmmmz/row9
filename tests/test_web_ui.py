"""Contract tests for the Vue interface, independent of a Node build."""

import json
import tempfile
from pathlib import Path
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock, patch

from app.filetransfer import FileTransfer
from app.media import Media
from app.media.tmdbv3api.as_obj import AsObj
from app.utils import StringUtils
from app.utils.types import MediaType
from web.action import WebAction
from web.backend.user import User
from web.main import App
from web.ui import ui_assets


class WebUiTest(TestCase):
    def setUp(self):
        self.client = App.test_client()
        self.user = User(
            {"id": 17, "name": "viewer", "account_key": "test-viewer",
             "pris": "我的媒体库,探索,下载管理,订阅管理,媒体整理,资源搜索"}
        )
        users = patch("web.main.User")
        self.users = users.start().return_value
        self.addCleanup(users.stop)
        self.users.get.return_value = self.user
        self.users.get_user.return_value = self.user

    def login(self):
        with self.client.session_transaction() as session:
            session["_user_id"] = self.user.id
            session["account_key"] = self.user.account_key
            session["_ui_csrf"] = "csrf"

    def post(self, path, body, csrf="csrf"):
        return self.client.post("/api/web/" + path, json=body, headers={"X-UI-CSRF": csrf})

    def test_login_routes_to_full_page_instead_of_classic_fragment(self):
        response = self.client.get("/library")
        self.assertEqual(response.status_code, 302)
        self.assertEqual(response.location, "/login?next=%2Flibrary")
        self.assertEqual(self.client.get("/api/web/discover").status_code, 401)
        with patch.object(self.user, "verify_password", return_value=True):
            response = self.client.post("/login", data={"username": "viewer", "password": "test", "next": "/library"})
        self.assertEqual(response.location, "/library")
        with (patch("web.ui.ui_assets", return_value={"file": "main.js", "css": ["main.css"]}),
              patch("web.ui.ViewingProfiles.revision", return_value="test-version")):
            response = self.client.get(response.location)
        self.assertIn("/static/ui/main.js", response.text)
        self.assertIn("/static/ui/main.css", response.text)
        self.assertIn("<title>Row 9</title>", response.text)
        self.assertIn('/static/img/row9/icon-180.png', response.text)
        self.assertIn('/static/site.webmanifest', response.text)
        self.assertIn("data-session", response.text)
        self.assertIn("no-store", response.cache_control)
        self.assertNotIn("layout-navbar", response.text)

    def test_remembered_session_is_renewed_by_navigation_not_background_responses(self):
        with (
            patch.object(self.user, "verify_password", return_value=True),
            patch("web.ui.ui_assets", return_value={"file": "main.js", "css": ["main.css"]}),
            patch("web.ui.ViewingProfiles.revision", return_value="same-account"),
        ):
            login = self.client.post("/login", data={"username": "viewer", "password": "test",
                                                "remember": "on", "next": "/library"})
            self.assertIn("Expires=", login.headers["Set-Cookie"])
            for _ in range(2):
                page = self.client.get("/library")
                self.assertEqual(page.status_code, 200)
                self.assertIn("Expires=", page.headers["Set-Cookie"])
            for url in ("/api/web/account-version", "/static/js/account-session.js"):
                with self.client.get(url) as response:
                    self.assertEqual(response.status_code, 200)
                    self.assertNotIn("Set-Cookie", response.headers)
            with self.client.session_transaction() as session:
                csrf = session["_ui_csrf"]
            logout = self.post("logout", {}, csrf=csrf)
            self.assertIn("Max-Age=0", logout.headers["Set-Cookie"])
            self.assertEqual(self.client.get("/api/web/account-version").status_code, 401)

    def test_missing_or_incomplete_build_reports_recovery_without_redirecting(self):
        self.login()
        with (
            tempfile.TemporaryDirectory() as folder,
            patch.object(App, "_static_folder", folder),
            App.app_context(),
        ):
            self.assertFalse(ui_assets())
            root = Path(folder) / "ui"
            root.mkdir()
            (root / "manifest.json").write_text(
                json.dumps({"src/main.ts": {"file": "ui.js", "css": ["ui.css"]}})
            )
            (root / "ui.js").touch()
            self.assertFalse(ui_assets())
            response = self.client.get("/library")
            self.assertEqual(response.status_code, 503)
            self.assertIn('href="/"', response.text)
            self.assertIn("npm run build", response.text)
            self.assertNotIn("/static/ui/", response.text)
            (root / "ui.css").touch()
            self.assertTrue(ui_assets())

    def test_incomplete_lazy_page_serves_recovery_until_ready(self):
        self.login()
        with (
            tempfile.TemporaryDirectory() as folder,
            patch.object(App, "_static_folder", folder),
            patch("web.ui.ViewingProfiles.revision", return_value="ok"),
        ):
            root = Path(folder) / "ui"
            root.mkdir()
            manifest = {"src/main.ts": {"file": "ui.js", "css": ["ui.css"], "dynamicImports": ["page.vue"]}}
            path = root / "manifest.json"
            path.write_text(json.dumps(manifest))
            for file in ("ui.js", "ui.css", "page.js"):
                (root / file).touch()
            self.assertEqual(self.client.get("/library").status_code, 503)
            manifest["page.vue"] = {"file": "page.js", "css": ["page.css"], "assets": ["logo.svg"]}
            path.write_text(json.dumps(manifest))
            (root / "logo.svg").touch()
            response = self.client.get("/library")
            self.assertEqual(response.status_code, 503)
            self.assertIn('href="/"', response.text)
            self.assertIn("npm run build", response.text)
            self.assertNotIn("/static/ui/", response.text)
            (root / "page.css").touch()
            response = self.client.get("/library")
            self.assertEqual(response.status_code, 200)
            self.assertNotIn("page.css", response.text)
            (root / "logo.svg").unlink()
            self.assertEqual(self.client.get("/library").status_code, 503)

    def test_combined_navigation_does_not_expand_permissions(self):
        self.login()
        self.user.pris = "站点管理"
        with (patch("web.ui.ui_assets", return_value={"file":"entry.js","css":["entry.css"]}),
              patch("web.ui.ViewingProfiles.revision",return_value="site-only")):
            self.assertEqual(self.client.get("/library").status_code, 200)
        for path in ("downloads/manager", "activity", "library", "discover", "history", "searches"):
            self.assertEqual(self.client.get("/api/web/" + path).status_code, 403)
        self.user.pris = ""
        self.assertEqual(self.client.get("/library").status_code, 403)
        self.user.pris = "订阅管理"
        for name in [
            "discover",
            "downloads",
            "library",
            "history",
            "unknown",
            "unknown/count",
            "suggestions",
            "films",
            "films/version/1",
            "searches",
            "searches/demo",
            "resource-titles",
            "resource-preferences",
        ]:
            with self.subTest(name=name):
                self.assertEqual(self.client.get("/api/web/" + name).status_code, 403)
        self.assertEqual(self.post("discover/hide", {"key": "local:7", "section": "recent"}).status_code, 403)
        self.assertEqual(self.post("resource-titles", {"layout": "mobile", "mode": "release"}).status_code, 403)
        self.assertEqual(self.post("resource-preferences", {"weight": 5}).status_code, 403)
        self.assertEqual(self.post("searches", {}).status_code, 403)
        self.assertEqual(self.post("films/subscription", {}).status_code, 403)
        self.assertEqual(self.post("downloads/control", {"id": "1", "operation": "pause"}).status_code, 403)
        self.assertEqual(self.post("downloads/display", {"ids": ["1"]}).status_code, 403)
        self.assertEqual(self.post("unknown/preview", {}).status_code, 403)
        self.user.pris = "媒体整理"
        self.assertEqual(self.post("unknown/preview", {}).status_code, 403)

    def test_sign_out_checks_csrf_and_invalidates_browser_login(self):
        self.login()
        self.assertEqual(self.client.post("/api/web/logout", json={}).status_code, 403)
        self.assertEqual(self.post("logout", {}).status_code, 200)
        self.assertEqual(self.client.get("/api/web/history").status_code, 401)
        with self.client.session_transaction() as session:
            self.assertFalse({"account_key", "_ui_csrf", "_user_id"}.intersection(session))

    @patch("web.ui.DbHelper")
    def test_recent_history_only_returns_display_fields(self, helper):
        self.login()
        row = SimpleNamespace(
            ID=1,
            TITLE="Arrival",
            YEAR=2016,
            SEASON_EPISODE="",
            DEST_FILENAME="Arrival.mkv",
            MODE="硬链接",
            DATE="2026-12-12",
            SOURCE_PATH="/private",
        )
        helper.return_value.get_transfer_history.return_value = (300, [row])
        response = self.client.get("/api/web/history")
        helper.return_value.get_transfer_history.assert_called_once_with("", 1, 20)
        self.assertEqual(response.json["items"][0]["filename"], "Arrival.mkv")
        self.assertNotIn("/private", response.text)

    @patch("web.main.WebAction")
    @patch("web.ui.DbHelper")
    @patch("web.ui.FileTransfer")
    def test_preview_checks_selection_but_a_bookmark_never_replays_a_transfer(
        self, transfer, db, classic
    ):
        self.login()
        item = {"id": 7, "path": "/test.mkv", "to": "/movies", "sync_mode": "硬链接", "tmdbid": 42}
        row = SimpleNamespace(ID=7, STATE="N", PATH=item["path"], DEST=item["to"], MODE="硬链接")
        db.return_value.get_unknown_path_by_id.return_value = [row]
        plan = {"identity": [12, 5, 10000], "conflict": "", "destination": "/movies/Test.mkv"}
        reader = transfer.return_value.preview_movie_destination
        reader.side_effect = lambda *_: plan.copy()
        self.assertEqual(self.post("unknown/preview", item, "").status_code, 403)
        self.assertEqual(self.post("unknown/preview", dict(item, tmdbid="DB:1")).status_code, 400)
        self.assertEqual(self.post("unknown/preview", dict(item, path="/other")).status_code, 409)
        reader.assert_not_called()
        response = self.post("unknown/preview", item)
        reader.assert_called_once_with("/test.mkv", "/movies", "42")
        self.assertNotIn("identity", response.json)
        handoff = "/unidentification?focus=7&preview=" + response.json["ticket"]
        result = self.client.get(handoff)
        self.assertEqual(result.status_code, 404)
        self.assertNotIn(response.json["ticket"], result.text)
        reader.assert_called_once()
        plan["conflict"] = "/movies/Test.mp4"
        self.assertNotIn("ticket", self.post("unknown/preview", item).json)
        row.STATE = "Y"
        self.assertEqual(self.post("unknown/preview", item).status_code, 409)
        classic.return_value.action.assert_not_called()
        transfer.return_value.transfer_media.assert_not_called()
        db.return_value.update_transfer_unknown_state.assert_not_called()

    @patch("app.media.meta.metainfo.WordsHelper")
    def test_single_file_preview_uses_naming_rules_without_writing_or_caching(self, words):
        words.return_value.process.side_effect = lambda title: (title, [], {})
        transfer = object.__new__(FileTransfer)
        transfer.media = Mock()
        transfer.media.get_tmdb_info.return_value = {
            "id": 42,
            "title": "Arrival",
            "release_date": "2016-10-01",
            "media_type": MediaType.MOVIE,
        }
        transfer._movie_dir_rmt_format = "{title} ({year})"
        transfer._movie_file_rmt_format = "{title}"
        transfer._min_filesize = 0
        with tempfile.TemporaryDirectory() as root, patch("app.filetransfer.Media") as media:
            media.return_value.get_tmdb_en_title.return_value = "Arrival"
            transfer.media.get_episode_title.return_value = ""
            source = Path(root) / "Unknown.2016.mkv"
            source.write_bytes(b"movie")
            destination = Path(root) / "Arrival (2016)" / "Arrival.mkv"
            with self.assertRaises(ValueError):
                transfer.preview_movie_destination(root, root, 42)
            transfer.media.get_tmdb_info.assert_not_called()
            result = transfer.preview_movie_destination(str(source), root, 42)
            self.assertEqual(result["destination"], str(destination))
            self.assertFalse(result["conflict"])
            self.assertFalse(destination.parent.exists())
            old = destination.with_suffix(".mp4")
            old.parent.mkdir()
            old.write_bytes(b"old")
            result = transfer.preview_movie_destination(str(source), root, 42)
            self.assertEqual(result["conflict"], str(old))
            self.assertEqual(old.read_bytes(), b"old")
            self.assertFalse(destination.exists())
            self.assertEqual(source.read_bytes(), b"movie")
            transfer.media.save_rename_cache.assert_not_called()
            transfer.media.get_media_info_on_files.assert_not_called()

    @patch("web.ui.DbHelper")
    def test_badge_does_not_send_file_paths(self, helper):
        self.login()
        helper.return_value.count_transfer_unknown_paths.return_value = 3
        self.assertEqual(self.client.get("/api/web/unknown/count").json, {"count": 3})

    @patch("app.media.meta.metainfo.WordsHelper")
    def test_preview_matches_classic_hardlink_in_an_isolated_folder(self, words):
        words.return_value.process.side_effect = lambda title: (title, [], {})
        media = object.__new__(Media)
        media.tmdb = Mock()
        media.get_tmdb_info = Mock(
            return_value={
                "id": 42,
                "title": "Arrival",
                "release_date": "2016-10-01",
                "media_type": MediaType.MOVIE,
            }
        )
        media.get_tmdb_en_title = Mock(return_value="Arrival")
        media.save_rename_cache = Mock()
        transfer = object.__new__(FileTransfer)
        transfer._movie_dir_rmt_format = "{title} ({year})"
        transfer._movie_file_rmt_format = "{title}.{year}"
        transfer._min_filesize = 0
        transfer.media = media
        transfer.progress, transfer.message, transfer.threadhelper, transfer.dbhelper = (
            Mock(),
            Mock(),
            Mock(),
            Mock(),
        )
        action = object.__new__(WebAction)
        action.dbhelper = transfer.dbhelper
        with (
            tempfile.TemporaryDirectory() as root,
            patch("web.action.Media", return_value=media),
            patch("web.action.FileTransfer", return_value=transfer),
            patch("app.filetransfer.Media", return_value=media),
            patch("app.filetransfer.Subtitle"),
        ):
            source = Path(root) / "test.mkv"
            source.write_bytes(b"isolated")
            action.dbhelper.get_unknown_path_by_id.return_value = [
                SimpleNamespace(PATH=str(source), DEST=root)
            ]
            plan = transfer.preview_movie_destination(str(source), root, "42")
            destination = Path(plan["destination"])
            self.assertFalse(destination.exists())
            media.save_rename_cache.assert_not_called()
            result = action._WebAction__rename(
                {"unknown_id": "7", "tmdb": "42", "type": "MOV", "syncmod": "link"}
            )
            self.assertEqual(result["retcode"], 0)
            self.assertTrue(destination.samefile(source))
            self.assertEqual(source.read_bytes(), b"isolated")
            action.dbhelper.update_transfer_unknown_state.assert_called_once_with(str(source))
            action.dbhelper.insert_transfer_history.assert_called_once()
            self.assertEqual(
                action.dbhelper.insert_transfer_history.call_args.kwargs["out_path"], str(destination)
            )

    @patch("web.ui.WebAction")
    def test_visible_task_metadata_is_bounded(self, action):
        self.login()
        self.assertEqual(self.post("downloads/display", {"ids": ["a"] * 13}).status_code, 400)
        action.assert_not_called()
        action.return_value.get_download_display.return_value = {"code": 0, "result": [{"title": "Sample"}]}
        response = self.post("downloads/display", {"ids": ["abc"]})
        self.assertEqual(response.json, {"result": [{"title": "Sample"}]})
        action.return_value.get_download_display.assert_called_once_with({"ids": ["abc"]})

    @patch("web.ui.WebAction.get_for_you")
    def test_discover_preserves_real_sources_and_omits_internal_scope(self, read):
        self.login()
        sections = [{"id": "top_picks", "items": [{"key": "local:18", "title": "天水围的日与夜"}]}]
        read.return_value = {"code": 0, "scope": "private", "personalized": True, "sections": sections}
        response = self.client.get("/api/web/discover")
        read.assert_called_once_with({"limit": 10})
        self.assertEqual(response.json, {"personalized": True, "sections": sections})
        read.return_value = {"code": 1, "msg": "推荐暂不可用"}
        self.assertEqual(self.client.get("/api/web/discover").status_code, 503)
        read.return_value = {"code": 0, "personalized": False, "sections": []}
        self.assertEqual(self.client.get("/api/web/discover").json["sections"], [])

    @patch("web.ui.WebAction.undo_for_you_feedback")
    @patch("web.ui.WebAction.hide_for_you_item")
    def test_feedback_checks_session_token_and_forwards_only_known_fields(self, hide, undo):
        self.login()
        payload = {"key": "local:7", "section": "top_picks", "scope": "other"}
        self.assertEqual(self.post("discover/hide", payload, "").status_code, 403)
        self.assertEqual(self.post("discover/hide", payload, "stale").status_code, 403)
        hide.assert_not_called()
        hide.return_value = {"code": 0, "undo_token": "token"}
        undo.return_value = {"code": 0}
        self.assertEqual(self.post("discover/hide", payload).json, {"undo_token": "token"})
        hide.assert_called_once_with({"item_key": "local:7", "section": "top_picks"})
        self.assertEqual(self.post("discover/undo", {"token": "token"}).status_code, 200)
        undo.assert_called_once_with({"undo_token": "token"})

    @patch("web.ui.MediaDb")
    @patch("web.ui.MediaServer")
    def test_library_selects_active_server_and_does_not_return_paths(self, media, db):
        self.login()
        media.return_value.get_type.return_value.value = "Jellyfin"
        media.return_value.get_web_item_url.return_value = "https://example.test/item"
        row = SimpleNamespace(
            ID=10,
            TITLE="Arrival",
            ORGIN_TITLE="Arrival",
            ITEM_ID="19",
            ITEM_TYPE="Movie",
            LIBRARY="电影",
            PATH="/private/movies",
            YEAR="2016",
            TMDBID="33",
        )
        db.return_value.list_synced_items.return_value = [row], 42
        response = self.client.get("/api/web/library?type=movie&page=2&q=arr")
        self.assertEqual(response.status_code, 200)
        db.return_value.list_synced_items.assert_called_once_with(
            server_type="Jellyfin",
            item_type=["Movie", "movie"],
            keyword="arr",
            page=2,
            sort_by="date_created",
            page_size=30,
        )
        self.assertNotIn("private", response.text)
        self.assertEqual(response.json["pages"], 2)
        self.assertIn("item_id=19", response.json["items"][0]["image"])

    @patch("web.ui.MediaDb")
    @patch("web.ui.MediaServer")
    def test_library_shelf_only_uses_allowed_server_and_does_not_expose_paths(self, media, db):
        self.login()
        self.user.pris = "资源搜索"
        self.assertEqual(self.client.get("/api/web/library/shelf").status_code, 403)
        db.assert_not_called()
        self.user.pris = "我的媒体库"
        media.return_value.get_type.return_value.value = "Jellyfin"
        db.return_value.shelf_rows.return_value = [SimpleNamespace(
            ID=17, TITLE="Demo", ORGIN_TITLE=None, ITEM_TYPE="Movie", ITEM_ID="a", YEAR="2025",
            TMDBID="5", PATH="/private/Demo.2160p.REMUX.mkv", SHELF_SPECS=None)]
        response = self.client.get("/api/web/library/shelf?server=Emby")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(db.return_value.shelf_rows.call_args.args[0], "Jellyfin")
        self.assertEqual(response.json["items"][0]["choices"][0]["resolution"], "4K")
        self.assertNotIn("private", response.text)
        media.return_value.get_iteminfo.assert_not_called()

    @patch("web.ui.ProgressHelper")
    @patch("web.ui.MediaServer")
    @patch("web.ui.ThreadHelper")
    def test_shelf_sync_is_permission_checked_single_flight_and_redacts_errors(self, threads, media, helper):
        self.login()
        self.user.pris = "订阅管理"
        self.assertEqual(self.post("library/sync", {}).status_code, 403)
        self.user.pris = "我的媒体库"
        self.assertEqual(self.post("library/sync", {}, "bad").status_code, 403)
        threads.assert_not_called()
        progress = {"enable": False, "value": 54, "text": "secret/path"}
        helper.return_value.get_process.return_value = progress
        media.return_value.get_mediasync_status.return_value = {}
        response = self.client.get("/api/web/library/sync")
        self.assertNotIn("secret", response.text)
        self.assertEqual(response.json["state"], "failed")
        self.assertEqual(self.post("library/sync", {}).status_code, 202)
        worker, args = threads.return_value.start_thread.call_args.args
        try:
            self.assertEqual(self.post("library/sync", {}).status_code, 202)
            threads.return_value.start_thread.assert_called_once()
            progress["enable"] = True
            self.assertEqual(self.client.get("/api/web/library/sync").json["percent"], 54)
        finally:
            worker(*args)
        media.return_value.sync_mediaserver.assert_called_once_with(include_specs=True)

    @patch("web.ui.WebAction.get_movie_rss_list")
    @patch("web.ui.WebAction.get_tv_rss_list")
    def test_following_uses_distinct_keys_and_omits_download_configuration(self, tv, movie):
        self.login()
        tv.return_value = {"code": 0, "result": {"1": {"name": "剧集", "total": 6, "lack": 0}}}
        movie.return_value = {"code": 0, "result": {"1": {"name": "电影", "save_path": "/private"}}}
        items = self.client.get("/api/web/following").json["items"]
        self.assertEqual([item["key"] for item in items], ["TV:1", "MOV:1"])
        self.assertEqual(items[0]["lack"], 0)
        self.assertNotIn("save_path", items[1])

    @patch("web.action.Downloader")
    @patch("web.action.download_feed.read", side_effect=ConnectionError)
    def test_offline_downloader_reports_a_recoverable_error(self, read, downloader):
        self.login()
        response = self.client.get("/api/web/downloads")
        self.assertEqual(response.status_code, 503)
        self.assertIn("暂时无法读取下载进度", response.json["msg"])

    @patch("web.action.WebUtils.search_media_infos", return_value=[])
    @patch("web.action.WebUtils.build_media_search_suggestions", return_value=[{"title": "Arrival"}])
    @patch("web.action.MediaServer", side_effect=ConnectionError)
    def test_search_keeps_suggestions_when_library_check_fails(self, media, suggestions, search):
        self.login()
        response = self.client.get("/api/web/suggestions?q=Arrival&source=tmdb")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json["result"][0]["title"], "Arrival")

    @patch("web.ui.WebAction.get_download_progress")
    @patch("web.backend.film_search.DbHelper")
    def test_film_tasks_match_exact_identity_without_leaking_search_records(self, helper, read):
        self.login()
        helper.return_value.get_download_media_identities.return_value = [
            SimpleNamespace(DOWNLOAD_ID="abc", TORRENT_NAME="release", TYPE="MOV", TMDBID="7",
                            RESPIX="2160p", SEARCH_ID="private"),
            SimpleNamespace(DOWNLOAD_ID="", TORRENT_NAME="Show.S01E09", TYPE="ANI", TMDBID="7",
                            RESPIX="1080p", SEARCH_ID="private"),
        ]
        delta = [
            {"id": "abc", "name": "renamed", "progress": 36, "state": "Downloading"},
            {"id": "def", "name": "Show.S01E09", "progress": 62, "state": "Stoped"},
            {"id": "other", "name": "release", "state": "Downloading"},
        ]
        read.return_value = dict(code=0, cursor="new", reset=False, changed=delta, removed=[])
        response = self.client.get("/api/web/downloads?media=1&cursor=old")
        movie, show, unrelated = response.json["changed"]
        self.assertEqual((movie["film_key"], movie["target"], movie["progress"]), ("MOV:7", "4K", 36))
        self.assertEqual((show["film_key"], show["target"], show["state"]), ("TV:7", "E09", "Stoped"))
        self.assertNotIn("film_key", unrelated)
        self.assertNotIn("film_key", delta[0])
        self.assertNotIn("private", response.text)

    @patch("web.ui.WebAction.get_download_progress")
    @patch("web.backend.film_search.DbHelper")
    def test_transmission_uses_hash_for_movie_but_queue_id_for_controls(self, helper, read):
        self.login()
        digest = "ab" * 20
        helper.return_value.get_download_media_identities.return_value = [
            SimpleNamespace(DOWNLOAD_ID=digest, TORRENT_NAME="old", TYPE="MOV", TMDBID="42", RESPIX="2160p"),
        ]
        delta = [{"id": "12", "name": "renamed", "_digest": digest.upper()}]
        read.return_value = dict(code=0, cursor="new", reset=False, changed=delta, removed=[])
        row = self.client.get("/api/web/downloads?media=1").json["changed"][0]
        self.assertEqual((row["id"], row["film_key"]), ("12", "MOV:42"))
        self.assertNotIn("_digest", row)
        self.assertEqual(helper.return_value.get_download_media_identities.call_args.kwargs["download_ids"], [digest])

    @patch("web.ui.WebAction.get_download_progress")
    @patch("web.backend.film_search.DbHelper")
    def test_search_only_links_unambiguous_automatic_downloads(self, helper, read):
        self.login()
        helper.return_value.get_download_media_identities.return_value = []
        helper.return_value.search_task_history.return_value = [
            ("Auto.S02E04", "电视剧", "9"), ("Same", "电视剧", "7"), ("Same", "电影", "7"),
        ]
        delta = [{"id": str(i), "name": name} for i, name in enumerate(["Auto.S02E04", "Same", "Other"])]
        read.return_value = dict(code=0, cursor="abc", reset=True, changed=delta, removed=[])
        auto, ambiguous, other = self.client.get("/api/web/downloads?media=1").json["changed"]
        self.assertEqual((auto["film_key"], auto["season"], auto["target"]), ("TV:9", 2, "E04"))
        self.assertNotIn("film_key", ambiguous)
        self.assertNotIn("film_key", other)

    @patch("web.backend.film_search.WebUtils.search_media_infos")
    @patch("web.backend.film_search.MediaServer")
    @patch("web.backend.film_search.DbHelper")
    def test_full_search_does_not_require_or_reveal_other_permissions(self, helper, server, search):
        self.login()
        self.user.pris = "资源搜索"
        for params in ["source=other&q=test", "q=test&source=tmdb&page=0", "source=tmdb", "q=" + "a"*121 + "&source=tmdb"]:
            self.assertEqual(self.client.get("/api/web/films?" + params).status_code, 400)
        search.assert_not_called()
        search.return_value = [self.film(i) for i in range(1, 21)]
        response = self.client.get("/api/web/films?q=Film&source=tmdb&page=2")
        search.assert_called_once_with(keyword="Film", source="tmdb", page=2)
        self.assertTrue(response.json["more"])
        self.assertEqual(len(response.json["items"]), 20)
        item = response.json["items"][0]
        self.assertNotIn("local", item)
        self.assertNotIn("subscriptions", item)
        self.assertEqual(self.client.get("/api/web/films/version/3").status_code, 403)
        self.assertEqual(self.post("films/subscription", {}).status_code, 403)
        self.assertEqual(self.client.get("/api/web/downloads?media=1").status_code, 403)
        server.assert_not_called()
        helper.assert_not_called()

    @staticmethod
    def film(mid, kind=MediaType.MOVIE):
        item = SimpleNamespace(title="Film", original_title="Original", type=kind, begin_season=None,
                               backdrop_path="backdrop", tmdb_info={"genre_ids": [878]})
        item.to_dict = lambda: {"id": mid, "title": "Film", "year": 2015, "image": "poster"}
        return item

    @patch("web.backend.film_search.WebUtils.search_media_infos")
    @patch("web.backend.film_search.MediaDb")
    @patch("web.backend.film_search.MediaServer")
    @patch("web.backend.film_search.DbHelper")
    def test_full_search_keeps_title_and_type_alongside_library_and_series_status(self, helper, server, db, search):
        self.login()
        server.return_value.get_type.return_value.value = "Jellyfin"
        server.return_value.get_web_item_url.return_value = "https://example.com/item"
        def row(kind, mid, path):
            return SimpleNamespace(ID=1, ITEM_ID="abc", ITEM_TYPE=kind, TITLE="Film", ORGIN_TITLE="Original",
                                   YEAR="2015", TMDBID=mid, PATH=path)
        db.return_value.search_candidates.return_value = [
            row("Movie", "7", "/private/4K/Movie.1080p.mkv"), row("Series", "7", "/private/TV"),
            row("Movie", "9", "/private/4K/Movie.mkv"),
        ]
        helper.return_value.search_subscriptions.side_effect = lambda kind, ids: [
            SimpleNamespace(ID=1, TMDBID="7", SEASON="S01", TOTAL=10, LACK=2)
        ] if kind == "TV" else []
        helper.return_value.get_rss_tv_episodes.return_value = [10, 9]
        search.return_value = [self.film(7), self.film(7, MediaType.TV), self.film(7),
                               self.film(8), self.film(9), self.film(9, MediaType.TV)]
        response = self.client.get("/api/web/films?q=Film&source=tmdb")
        self.assertNotIn("private", response.text)
        movie, show, other, unknown, absent = response.json["items"]
        self.assertEqual((movie["key"], movie["year"], movie["title"]), ("MOV:7", "2015", "Film"))
        self.assertEqual((movie["resolution"], movie["subscriptions"]), ("1080p", []))
        self.assertEqual(movie["genres"], ["科幻"])
        self.assertTrue(show["local"])
        self.assertEqual(show["key"], "TV:7")
        self.assertEqual(show["subscriptions"][0]["missing"], [9, 10])
        self.assertFalse(other["local"])
        self.assertTrue(unknown["local"])
        self.assertEqual(unknown["resolution"], "")
        self.assertFalse(absent["local"])
        db.return_value.search_candidates.assert_called_once()
        search.return_value = [self.film("DB:7")]
        response = self.client.get("/api/web/films?q=Film&source=douban")
        self.assertEqual(response.json["items"][0]["key"], "MOV:DB:7")
        self.assertNotIn("local", response.json["items"][0])
        self.assertNotIn("subscriptions", response.json["items"][0])

    @patch("web.ui.MediaDb")
    @patch("web.ui.MediaServer")
    def test_search_version_limits_metadata_to_synced_movie_on_active_server(self, server, db):
        self.login()
        server.return_value.get_type.return_value.value = "Jellyfin"
        record = SimpleNamespace(ITEM_TYPE="Movie", ITEM_ID="abc", SERVER="Emby")
        db.return_value.get_synced_item.return_value = record
        self.assertEqual(self.client.get("/api/web/films/version/1").status_code, 404)
        server.return_value.get_iteminfo.assert_not_called()
        record.SERVER = "Jellyfin"
        server.return_value.get_iteminfo.return_value = {
            "MediaSources": [{"Path": "/private", "Size": 2**30,
                              "MediaStreams": [{"Type": "Video", "Width": 1920, "Height": 804, "Codec": "hevc"}]}],
            "UserData": {"Played": True},
        }
        self.assertEqual(self.client.get("/api/web/films/version/1").json,
                         {"resolution": "1080p", "codec": "HEVC", "size": "1.0 GB"})
        server.return_value.get_iteminfo.return_value["MediaSources"][0]["Size"] = 8 * 1024**2
        self.assertEqual(self.client.get("/api/web/films/version/1").json["size"], "8 MB")

    @patch("web.ui.Subscribe")
    @patch("web.ui.DbHelper")
    def test_search_subscription_checks_csrf_and_revalidates_the_exact_season(self, helper, service):
        self.login()
        path = "films/subscription"
        body = dict(operation="add", title="Film", type="TV", id="7", season=1)
        self.assertEqual(self.post(path, body, csrf="old").status_code, 403)
        self.assertEqual(self.post(path, {**body, "season": True}).status_code, 400)
        self.assertEqual(self.post(path, {**body, "id": "DB:7"}).status_code, 400)
        service.assert_not_called()
        service.return_value.add_rss_subscribe.return_value = (0, "", None)
        with patch("web.backend.following.DbHelper") as prefs:
            prefs.return_value.resource_preferences.return_value = {"weight": 10}
            self.assertEqual(self.post(path, body).status_code, 201)
        service.return_value.add_rss_subscribe.assert_called_once_with(
            mtype=MediaType.TV, name="Film", year=None, mediaid="7", season=1,
            selection={"mode": "score", "weight": 10})
        helper.return_value.search_subscriptions.return_value = [SimpleNamespace(ID=8, SEASON="S02")]
        remove = {**body, "operation": "remove", "subscription": 8, "season": "S01"}
        self.assertEqual(self.post(path, remove).status_code, 409)
        helper.return_value.delete_rss_tv.assert_not_called()
        self.assertEqual(self.post(path, {**remove, "season": "S02"}).status_code, 200)
        helper.return_value.delete_rss_tv.assert_called_once_with(rssid=8)

    @patch("web.ui.WebAction.get_download_progress")
    def test_queue_preserves_cursor_and_only_returns_display_data(self, read):
        self.login()
        read.return_value = {
            "code": 0,
            "cursor": "new",
            "reset": False,
            "removed": ["4"],
            "changed": [{"id": "5", "name": "Sample", "secret": "private"}],
        }
        response = self.client.get("/api/web/downloads?cursor=old")
        read.assert_called_once_with({"cursor": "old"})
        self.assertEqual(response.json["changed"], [{"id": "5", "name": "Sample"}])
        self.assertEqual(response.json["removed"], ["4"])

    @patch("web.ui.Downloader")
    @patch("web.ui.download_feed")
    def test_control_only_allows_a_single_unchanged_task(self, feed, downloader):
        self.login()
        payload = {"id": "abc123", "name": "Sample", "operation": "pause"}
        feed.tasks.return_value = []
        self.assertEqual(self.post("downloads/control", payload).status_code, 409)
        feed.tasks.return_value = [{"id": "abc123", "name": "Sample", "state": "Downloading"}]
        for key, value in (("id", "all"), ("id", ["abc123"]), ("operation", "delete"), ("name", "changed")):
            self.assertIn(self.post("downloads/control", {**payload, key: value}).status_code, (400, 409))
        downloader.assert_not_called()
        self.assertEqual(self.post("downloads/control", payload).status_code, 202)
        downloader.return_value.stop_torrents.assert_called_once_with(ids="abc123")
        downloader.return_value.start_torrents.assert_not_called()

    @patch("web.ui.fetch_external_ratings")
    @patch("web.ui.fetch_douban_ratings")
    def test_douban_ratings_are_independent_and_optional(self, douban, external):
        route = "/api/web/films/MOV/ratings/tt0111161"
        self.assertEqual(self.client.get(route + "?source=douban").status_code, 401)
        self.login()
        self.assertEqual(self.client.get(route + "?source=unknown").status_code, 400)
        douban.assert_not_called()
        douban.return_value = [{"source": "douban", "display": "9.7"}]
        self.assertEqual(self.client.get(route + "?source=douban").json, {"ratings": douban.return_value})
        douban.assert_called_once_with("tt0111161", "MOV")
        with patch("web.security.token_user", return_value=self.user):
            mobile = self.client.get("/api/v1/mobile/companion/films/MOV/ratings/tt0111161?source=douban",
                                     headers={"Authorization": "personal-test"})
        self.assertEqual(mobile.json, {"ratings": douban.return_value})
        douban.side_effect = TimeoutError
        self.assertEqual(self.client.get(route + "?source=douban").json, {"ratings": []})
        external.assert_not_called()

    @patch("app.media.doubanapi.DoubanApi")
    def test_web_and_mobile_share_persistent_douban_ratings(self, api):
        from app.media.douban_ratings import douban_ratings

        self.login()
        route = "films/TV/ratings/tt0944947?source=douban"
        target = {"id": "3010671", "rating": {"value": 9.5, "max": 10, "count": 42}}
        api.return_value.rating_search.return_value = {
            "total": 1, "items": [{"target_type": "tv", "target_id": target["id"], "target": target}]}
        with tempfile.TemporaryDirectory() as folder, patch("app.media.douban_ratings.Config") as config:
            config.return_value.get_config_path.return_value = folder
            douban_ratings.cache_clear()
            self.addCleanup(douban_ratings.cache_clear)
            web = self.client.get("/api/web/" + route)
            self.assertEqual(web.json["ratings"][0]["display"], "9.5")
            douban_ratings.cache_clear()
            with patch("web.security.token_user", return_value=self.user):
                mobile = self.client.get("/api/v1/mobile/companion/" + route,
                                         headers={"Authorization": "personal-test"})
            self.assertEqual(mobile.json, web.json)
            api.return_value.rating_search.assert_called_once_with("tt0944947")
            api.return_value.rating_detail.assert_not_called()

    @patch("web.ui.fetch_external_ratings")
    def test_film_scores_require_permission_and_valid_provider_identity(self, fetch):
        route = "/api/web/films/TV/ratings/tt1234567"
        self.assertEqual(self.client.get(route).status_code, 401)
        self.login()
        self.user.pris = "系统设置"
        self.assertEqual(self.client.get(route).status_code, 403)
        self.user.pris = "我的媒体库"
        for invalid in ("TV/ratings/xx1234567", "MOV/ratings/0", "OTHER/ratings/tt1234567"):
            self.assertEqual(self.client.get("/api/web/films/" + invalid).status_code, 400)
        fetch.assert_not_called()
        fetch.return_value = [{"source": "imdb", "display": "8.3"}]
        self.assertEqual(self.client.get(route).json, {"ratings": fetch.return_value})
        fetch.assert_called_once_with("tt1234567", "TV")
        fetch.side_effect = TimeoutError
        self.assertEqual(self.client.get(route).json, {"ratings": []})

    @patch("web.backend.film_detail.Media")
    def test_film_catalog_exposes_display_data_and_checks_identity(self, media):
        self.login()
        self.user.pris = "资源搜索"
        details = media.return_value.get_tmdb_info
        details.return_value = AsObj(**{
            "external_ids": {"imdb_id": "tt1234567", "other": "private-id"},
            "id": 21, "name": "Series", "episode_run_time": [40], "genres": [{"name": "科幻"}],
            "seasons": [{"season_number": 0}, {"season_number": 1, "episode_count": 10}],
            "last_episode_to_air": {"season_number": 1, "episode_number": 8},
            "created_by": [{"name": "Creator"}], "credits": {"cast": [{"name": "Actor"}]},
            "recommendations": {"results": [{"id": 21, "name": "Series"}, {"id": 12, "name": "Related"}]},
            "other": "not-for-display",
        })
        response = self.client.get("/api/web/films/TV/21/info")
        self.assertEqual(response.status_code, 200)
        self.assertNotIn("not-for-display", response.text)
        self.assertEqual(response.json["imdb_id"], "tt1234567")
        self.assertNotIn("private-id", response.text)
        self.assertEqual(response.json["seasons"], [{"number": 1, "total": 10, "date": None}])
        self.assertEqual(response.json["last_aired"], {"season": 1, "episode": 8})
        self.assertEqual(response.json["related"][0]["key"], "TV:12")
        self.assertEqual(response.json["directors"], ["Creator"])
        self.assertEqual(response.json["cast"], ["Actor"])
        self.assertEqual(self.client.get("/api/web/films/TV/12/info").status_code, 503)
        self.assertEqual(self.client.get("/api/web/films/TV/DB:0/info").status_code, 400)

    @patch("web.backend.film_detail.MediaDb")
    @patch("web.backend.film_detail.MediaServer")
    def test_web_and_mobile_show_movie_cuts_without_exposing_private_history(self, server, db):
        self.login()
        db.return_value.film_rows.return_value = [
            SimpleNamespace(ITEM_ID="film", PATH="/movies/Film.mkv", TMDBID="42", TITLE="Film")]
        media = server.return_value
        media.get_type.return_value.value = "Jellyfin"
        media.get_web_item_url.return_value = ""
        media.get_iteminfo.return_value = {"Id": "film", "Path": "/movies/Film.mkv"}
        path = "/films/MOV/42/library?item=film"
        release = "Film.1979.Final.Cut.2160p.private-group.mkv"
        with patch("web.backend.film_detail.local_video", return_value="/movies/Film.mkv"), \
                patch("web.backend.film_detail.original_filename", return_value=release), \
                patch("web.security.token_user", return_value=self.user):
            for organize in (False, True):
                self.user.pris = "媒体整理,我的媒体库" if organize else "我的媒体库"
                web = self.client.get("/api/web" + path).json["versions"][0]
                app = self.client.get("/api/v1/mobile/companion" + path,
                                      headers={"Authorization": "personal-test"}).json["versions"][0]
                self.assertEqual(web, app)
                self.assertEqual(web["cut"]["name"], "Final Cut")
                if organize:
                    self.assertEqual(web["original_file"], release)
                    self.assertEqual(web["cut"]["matched"], "Final.Cut")
                else:
                    self.assertNotIn("original_file", web)
                    self.assertNotIn("matched", web["cut"])
                    self.assertNotIn("private-group", str(web))

    @patch("web.backend.film_detail.MediaDb")
    @patch("web.backend.film_detail.MediaServer")
    def test_task_cover_only_reads_the_selected_series_logo(self, server, db):
        self.login()
        path = "/films/TV/42/library?metadata=1&fields=logo"
        self.user.pris = "下载管理"
        self.assertEqual(self.client.get("/api/web" + path).status_code, 403)
        server.assert_not_called()
        with patch("web.backend.film_detail.Media") as media:
            media.return_value.get_tmdb_info.return_value = {"id": 42, "original_language": "ja"}
            media.return_value.tmdb.language = "zh-CN"
            self.assertEqual(self.client.get("/api/web/films/TV/42/info?fields=logo").json,
                             {"logo": "/tmdb/logo?kind=TV&id=42&original=ja&lang=zh"})
        self.user.pris = "我的媒体库"
        db.return_value.film_rows.return_value = [SimpleNamespace(ITEM_ID="series"), SimpleNamespace(ITEM_ID="other")]
        ms = server.return_value
        ms.get_type.return_value.value = "Jellyfin"
        ms.get_web_item_url.return_value = "https://library.test/series"
        ms.get_iteminfo.return_value = {"Id": "series", "Type": "Series", "Name": "private",
                                        "ProviderIds": {"Tmdb": "42"}, "ImageTags": {"Logo": "L1"}}
        expected = {"metadata": {"logo": "/mediaserver/image?item_id=series&image_type=Logo&tag=L1"}}
        with patch("web.backend.film_detail._episode_items") as episodes:
            self.assertEqual(self.client.get("/api/web" + path).json, expected)
            ms.get_iteminfo.assert_called_once_with("series")
            with patch("web.security.token_user", return_value=self.user):
                response = self.client.get("/api/v1/mobile/companion" + path, headers={"Authorization": "personal-test"})
                self.assertEqual(response.json, expected)
            ms.get_iteminfo.return_value["ProviderIds"]["Tmdb"] = "43"
            self.assertEqual(self.client.get("/api/web" + path).json, {"metadata": {}})
            episodes.assert_not_called()

    @patch("web.backend.film_detail.MediaDb")
    @patch("web.backend.film_detail.MediaServer")
    def test_jellyfin_metadata_reuses_movie_request_and_is_scoped_to_selected_version(self, server, db):
        self.login()
        path = "/films/MOV/42/library?item=b&metadata=1"
        self.user.pris = "资源搜索"
        self.assertEqual(self.client.get("/api/web" + path).status_code, 403)
        server.assert_not_called()
        self.user.pris = "我的媒体库"
        db.return_value.film_rows.side_effect = lambda *a, **kw: [
            SimpleNamespace(ITEM_ID="a", PATH="/private/a.mkv"), SimpleNamespace(ITEM_ID="b", PATH="/private/b.mkv")]
        ms = server.return_value
        ms.get_type.return_value.value = "Jellyfin"
        ms.get_web_item_url.side_effect = lambda i: "https://library.test/" + i
        version = {"Id": "b", "Type": "Movie", "Name": "自定片名", "Overview": "馆藏简介",
                   "ProductionYear": 2002, "RunTimeTicks": 72000000000, "Etag": "version1",
                   "Genres": ["动画", "冒险"], "ProviderIds": {"Tmdb": "42", "Imdb": "tt1234567"},
                   "UserData": {"IsFavorite": True}, "Path": "/private/b.mkv", "ImageTags": {"Primary": "P1"},
                   "BackdropImageTags": ["B1"], "People": [
                       {"Type": "Actor", "Id": "99999", "Name": "成龙", "Role": "主角"},
                       {"Type": "Director", "Name": "导演甲", "ProviderIds": {"Tmdb": "12"}}]}
        ms.get_iteminfo.side_effect = lambda i: version if i == "b" else {"Name": "other copy", "OriginalTitle": "other"}
        result = self.client.get("/api/web" + path).json
        self.assertEqual(ms.get_iteminfo.call_count, 2)
        data = result["metadata"]
        self.assertEqual(data["title"], "自定片名")
        self.assertEqual(data["overview"], "馆藏简介")
        self.assertEqual(data["year"], "2002")
        self.assertEqual(data["runtime_minutes"], 120)
        self.assertEqual(data["imdb_id"], "tt1234567")
        self.assertEqual(data["people"][0]["id"], "12")
        self.assertEqual(data["people"][1]["id"], "name:成龙")
        self.assertEqual(data["people"][1]["character"], "主角")
        self.assertEqual(data["image"], "/mediaserver/image?item_id=b&image_type=Primary&tag=P1")
        self.assertTrue(data["backdrop"].endswith("&tag=B1"))
        for key in ("private", "UserData", "99999", "other"):
            self.assertNotIn(key, str(data))
        with patch("web.security.token_user", return_value=self.user):
            def mobile():
                return self.client.get("/api/v1/mobile/companion" + path, headers={"Authorization": "personal-test"}).json
            self.assertEqual(mobile()["metadata"], data)
            version.update(Overview="新版简介", Etag="version2")
            self.assertEqual(mobile()["metadata"]["overview"], "新版简介")
        self.assertNotIn("metadata", self.client.get("/api/web" + path.replace("item=b", "item=gone")).json)
        self.assertNotIn("metadata", self.client.get("/api/web" + path.replace("&metadata=1", "")).json)
        ms.get_type.return_value.value = "Emby"
        self.assertNotIn("metadata", self.client.get("/api/web" + path).json)

    @patch("web.backend.film_detail.MediaDb")
    @patch("web.backend.film_detail.MediaServer")
    def test_series_metadata_is_independent_of_episode_data_and_tmdb(self, server, db):
        self.login()
        self.user.pris = "我的媒体库"
        path = "/api/web/films/TV/local/library?item=series&season=2&metadata=1"
        db.return_value.film_rows.return_value = [SimpleNamespace(ITEM_ID="series")]
        ms = server.return_value
        ms.get_type.return_value.value = "Jellyfin"
        ms.get_web_item_url.side_effect = lambda i: "https://library.test/" + i
        ms.server.film_episodes.return_value = {"Items": [
            {"Id": "ep1", "ParentIndexNumber": 2, "IndexNumber": 1, "Overview": "分集简介", "Path": "/tv/E01.mkv"}]}
        ms.get_iteminfo.return_value = {"Id": "series", "Type": "Series", "Overview": "全剧简介"}
        result = self.client.get(path).json
        self.assertEqual(result["metadata"], {"overview": "全剧简介"})
        ms.get_iteminfo.assert_called_once_with("series")
        self.assertIn("1", result["episodes"])
        ms.get_iteminfo.side_effect = TimeoutError
        offline = self.client.get(path).json
        self.assertNotIn("metadata", offline)
        self.assertEqual(offline["episodes"], result["episodes"])

    @patch("web.backend.film_detail.MediaDb")
    @patch("web.backend.film_detail.MediaServer")
    def test_episode_details_follow_the_first_file_without_per_episode_requests(self, server, db):
        self.login()
        path = "/films/TV/42/library?item=chosen&season=2"
        self.user.pris = "资源搜索"
        self.assertEqual(self.client.get("/api/web" + path + "&metadata=1").status_code, 403)
        with patch("web.security.token_user", return_value=self.user):
            def mobile():
                return self.client.get("/api/v1/mobile/companion" + path + "&metadata=1",
                                       headers={"Authorization": "personal-test"})

            self.assertEqual(mobile().status_code, 403)
            server.assert_not_called()
            self.user.pris = "我的媒体库"
            db.return_value.film_rows.side_effect = lambda *args, **kw: [
                SimpleNamespace(ITEM_ID="other"), SimpleNamespace(ITEM_ID="chosen")]
            ms = server.return_value
            ms.get_web_item_url.side_effect = lambda i: "https://library.test/" + i
            ms.get_iteminfo.return_value = {"Id": "chosen", "Type": "Series", "Name": "末班来信"}
            read = ms.server.film_episodes

            def season(series, number, *, images=False):
                if series == "other":
                    return {"Items": [{"Id": "extra", "IndexNumber": 4, "Name": "另一副本",
                                       "ImageTags": {"Primary": "other-version-art"}}]}
                return {"Items": [
                    {"Id": "e3", "SeriesId": series, "Name": "山间邮局", "ParentIndexNumber": number,
                     "Overview": "  邮差收到了寄给自己的信。 ",
                     "IndexNumber": 3, "RunTimeTicks": 67 * 600_000_000, "ImageTags": {"Primary": "v1"},
                     "UserData": {"Played": True}, "MediaSources": [
                         {"Path": "/private/A.mkv", "RunTimeTicks": 42 * 600_000_000},
                         {"Path": "/private/B.mkv", "RunTimeTicks": 67 * 600_000_000}]},
                    {"Id": "e4", "IndexNumber": 4, "Name": "车站", "SeriesPrimaryImageTag": "series-art"},
                    {"Id": "e5", "IndexNumber": 5, "Name": "缺集", "IsMissing": True},
                    {"Id": "e6", "IndexNumber": 6, "Name": "虚拟", "LocationType": "Virtual"},
                    {"Id": "e7", "IndexNumber": 7, "IndexNumberEnd": 8, "Name": "两集合并", "Overview": "合并简介"}]}

            read.side_effect = season
            for provider in ("Emby", "Jellyfin"):
                ms.get_type.return_value.value = provider
                baseline = self.client.get("/api/web" + path).json
                self.assertNotIn("episode_details", baseline)
                for query in (mobile, lambda: self.client.get("/api/web" + path + "&metadata=1")):
                    ms.reset_mock()
                    result = query().json
                    self.assertTrue(result["complete"])
                    self.assertEqual(result["episodes"], baseline["episodes"])
                    self.assertEqual(set(result["episodes"]), {"3", "4", "7", "8"})
                    self.assertEqual(result["episodes"]["4"][0]["item_id"], "chosen")
                    self.assertEqual(result["episode_details"], {
                        "3": {"title": "山间邮局", "runtime_minutes": 42,
                              "overview": "邮差收到了寄给自己的信。",
                              "still": "/mediaserver/image?item_id=e3&image_type=Primary&tag=v1"},
                        "4": {"title": "车站"}})
                    self.assertEqual(read.call_count, 2)
                    for args, kw in read.call_args_list:
                        self.assertEqual((args[1], kw), (2, {"images": True}))
                    if provider == "Jellyfin":
                        ms.get_iteminfo.assert_called_once_with("chosen")
                    else:
                        ms.get_iteminfo.assert_not_called()

    @patch("web.backend.film_detail.MediaDb")
    @patch("web.backend.film_detail.MediaServer")
    def test_movie_files_filter_paths_stream_urls_and_playback_history(self, server, db):
        self.login()
        path = "/api/web/films/MOV/1/library"
        self.user.pris = "资源搜索"
        self.assertEqual(self.client.get(path).status_code, 403)
        server.assert_not_called()
        self.user.pris = "我的媒体库"
        db.return_value.film_rows.return_value = [SimpleNamespace(ITEM_ID="abc", PATH="/private/old.mkv")]
        ms = server.return_value
        ms.get_type.return_value.value = "Jellyfin"
        ms.get_web_item_url.return_value = "https://example.test/abc"
        ms.get_iteminfo.return_value = {
            "UserData": {"Played": True}, "MediaSources": [
                {"Path": "/private/Film.mkv", "MediaStreams": [
                    {"Type": "Video", "Codec": "hevc", "Width": 3840, "VideoRangeType": "HDR10"},
                    {"Type": "Audio", "DisplayTitle": "Japanese"},
                    {"Type": "Subtitle", "DisplayTitle": "简中", "Path": "/private/a.srt", "IsExternal": True},
                ]},
                {"Path": "https://example.test/movie?token=secret", "DirectStreamUrl": "secret"},
            ],
        }
        response = self.client.get(path)
        self.assertEqual(response.status_code, 200)
        for token in ("private", "secret", "Played", "UserData"):
            self.assertNotIn(token, response.text)
        first, second = response.json["versions"]
        self.assertEqual((first["file"], first["resolution"], first["range"]), ("Film.mkv", "4K", "HDR10"))
        self.assertEqual(first["audio"], ["Japanese"])
        self.assertEqual(first["subtitles"], [{"label": "简中", "external": True}])
        self.assertEqual(second["file"], "")
        self.assertIsNone(second["subtitles"])
        self.user.pris = "媒体整理,我的媒体库"
        self.assertEqual(self.client.get(path).json["versions"][0]["folder"], "/private")
        ms.get_iteminfo.side_effect = TimeoutError()
        offline = self.client.get(path).json
        self.assertFalse(offline["complete"])
        self.assertEqual(offline["versions"][0]["file"], "old.mkv")

    @patch("web.ui.inspect_streams")
    def test_stream_inspector_is_shared_by_authorized_accounts_only(self, probe):
        key = "b" * 64
        route = "films/MOV/abc/streams?key=" + key
        self.login()
        self.user.pris = "探索"
        self.assertEqual(self.client.get("/api/web/" + route).status_code, 403)
        self.user.pris = "我的媒体库"
        self.assertEqual(self.client.get("/api/web/" + route + "&season=2").status_code, 400)
        self.assertEqual(self.client.get("/api/web/films/MOV/abc/streams?key=/tmp/movie.mkv").status_code, 400)
        probe.assert_not_called()
        probe.return_value = {"video": [], "audio": {"0": [{"label": "动态对象", "value": "13", "unit": "个"}]}}
        browser = self.client.get("/api/web/" + route)
        with patch("web.security.token_user", return_value=self.user):
            mobile = self.client.get("/api/v1/mobile/companion/" + route, headers={"Authorization": "personal-test"})
        self.assertEqual(browser.json, {"key": key, "details": probe.return_value})
        self.assertEqual(mobile.json, browser.json)

    @patch("web.backend.film_detail.MediaDb")
    @patch("web.backend.film_detail.MediaServer")
    def test_series_uses_actual_episode_range_and_never_confirms_incomplete_lists(self, server, db):
        self.login()
        path = "/api/web/films/TV/23/library?season="
        self.assertEqual(self.client.get(path + "0").status_code, 400)
        self.assertEqual(self.client.get("/api/web/films/TV/local/library").status_code, 400)
        db.return_value.film_rows.return_value = [SimpleNamespace(ITEM_ID="xyz")]
        ms = server.return_value
        ms.get_type.return_value.value = "Emby"
        ms.get_web_item_url.side_effect = lambda i: "https://example.test/" + i
        read = ms.server.film_episodes
        read.return_value = {"Items": [
            {"Id": "one", "ParentIndexNumber": 2, "IndexNumber": 1, "IndexNumberEnd": 2, "Path": "/tv/A.mkv"},
            {"Id": "skip", "IndexNumber": 3, "IsMissing": True},
            {"Id": "skip", "IndexNumber": 4, "LocationType": "Virtual"},
        ]}
        result = self.client.get(path + "2").json
        read.assert_called_once_with("xyz", 2)
        self.assertTrue(result["complete"])
        self.assertEqual(set(result["episodes"]), {"1", "2"})
        self.assertEqual(result["episodes"]["2"][0]["url"], "https://example.test/one")
        for payload in ({"Items": [], "TotalRecordCount": 10}, {"Items": [{"IndexNumber": None}]},
                        {"Items": [{"ParentIndexNumber": 3, "IndexNumber": 1}]}, {}):
            read.return_value = payload
            self.assertFalse(self.client.get(path + "2").json["complete"])
        read.side_effect = TimeoutError()
        self.assertFalse(self.client.get(path + "2").json["complete"])

    @patch("web.backend.film_search.DbHelper")
    def test_details_omit_private_subscription_rules_and_require_permission(self, helper):
        self.login()
        path = "/api/web/films/TV/2/subscriptions"
        self.user.pris = "我的媒体库"
        self.assertEqual(self.client.get(path).status_code, 403)
        helper.assert_not_called()
        self.user.pris = "订阅管理"
        db = helper.return_value
        db.search_subscriptions.return_value = [
            SimpleNamespace(ID=9, TMDBID="2", SEASON="S02", STATE="R", FILTER_PIX="1080p",
                            OVER_EDITION=1, TOTAL=10, LACK=2, SAVE_PATH="/private")
        ]
        db.get_rss_tv_episodes.return_value = [10, 9]
        item = self.client.get(path).json["items"][0]
        self.assertEqual(item, dict(id=9, season="S02", total=10, lack=2, missing=[9, 10],
                                    state="R", resolution="1080p", upgrade=True))

    @patch("web.ui.WebAction")
    def test_explicit_episode_is_preserved_by_resource_search_parser(self, action):
        self.login()
        body = dict(title="苍穹浩瀚 第一季", id="2", type="TV", season=2, episode=10)
        start = action.return_value.action
        start.return_value = dict(code=0, search_id="mock")
        for override in ({"type": "MOV"}, {"season": None}, {"season": True}, {"episode": 0},
                         {"episode": "10"}, {"episode": 10000}):
            self.assertEqual(self.post("searches", {**body, **override}).status_code, 400)
        start.assert_not_called()
        self.assertEqual(self.post("searches", body).json["search_id"], "mock")
        params = start.call_args.args[1]
        self.assertEqual(params["tmdbid"], "2")
        self.assertEqual(StringUtils.get_keyword_from_string(params["search_word"])[1:4], ("苍穹浩瀚", 2, 10))
