import io
import os
import tempfile
import threading
import time
import zipfile
from pathlib import Path
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import patch

from app.helper.assrt import Assrt, AssrtError
from app.mediaserver.client.jellyfin import Jellyfin
from app.subtitle_candidates import _fetch, _episode_matches
from app.subtitle_files import SubtitleError, local_video
from web.backend.film_detail import _versions
from web.backend.user import User
from web.main import App


class WebSubtitles(TestCase):
    content = b"1\n00:00:02,000 --> 00:00:04,000\nTest\n"

    def mock(self, name):
        stub = patch(name)
        self.addCleanup(stub.stop)
        return stub.start()

    def setUp(self):
        self.client = App.test_client()
        self.user = User({"id": 81, "account_key": "viewer-a", "name": "viewer",
                          "pris": "我的媒体库,下载管理,媒体整理"})
        users = self.mock("web.main.User").return_value
        users.get.return_value = users.get_user.return_value = self.user
        self.login()
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve() / "library" / "movies"
        self.root.mkdir(parents=True)
        self.video = self.root / "Demo.2024.2160p.Remux.mkv"
        self.video.write_bytes(b"video")
        self.old = self.video.with_suffix(".zh-CN.assrt.srt")
        self.other = self.root / "Demo.2024.1080p.mkv"
        self.other.write_bytes(b"second")
        self.settings = {"server": "assrt", "assrt": {"token": "never-expose"}}
        self.media_roots = {"movie_path": [str(self.root)], "tv_path": str(self.root)}
        self.mock("app.subtitle_files.Config").return_value.get_config.return_value = self.media_roots
        self.mock("app.subtitle_candidates.Config").return_value.get_config.return_value = self.settings
        self.row = SimpleNamespace(ITEM_ID="item", TITLE="Demo", ORGIN_TITLE="Demo", YEAR="2024",
                                   SERVER="Jellyfin", PATH=str(self.video))
        self.db = self.mock("web.backend.subtitles.MediaDb").return_value
        self.db.film_rows.return_value = [self.row]
        self.media = self.mock("web.backend.subtitles.MediaServer").return_value
        self.media.get_type.return_value.value = "Jellyfin"
        self.streams = [{"Type": "Subtitle", "Language": "eng", "Codec": "subrip",
                         "DisplayTitle": "English", "IsDefault": True}]
        self.info = {"Id": "item", "MediaSources": [
            {"Path": str(self.video), "Id": "a", "MediaStreams": self.streams},
            {"Path": str(self.other), "Id": "b", "MediaStreams": []}]}
        self.media.get_iteminfo.return_value = self.info
        self.a, self.b = _versions(self.info, "", "", False)
        self.target = dict(kind="MOV", item="item", mid="12", season=0, episode=0, key=self.a["file_key"])
        self.search = self.mock("app.helper.assrt.Assrt.search_candidates")
        self.search.return_value = [dict(id=42, name="Demo", video_name=self.video.name,
                                         language="简体中文", format="SRT")]
        self.downloads = self.mock("app.helper.assrt.Assrt.get_downloads")
        self.downloads.return_value = [dict(filename="Demo.chs.srt", url="https://files.assrt.net/s?token=private")]
        self.fetch = self.mock("app.subtitle_candidates._fetch")
        self.fetch.return_value = self.content

    def login(self):
        with self.client.session_transaction() as sess:
            sess["_user_id"] = self.user.id
            sess["account_key"] = self.user.account_key
            sess["_ui_csrf"] = "csrf"

    def center_setup(self, *, worker=False):
        from web.backend import subtitle_center
        if not worker:
            self.schedule = self.mock("app.subtitle_index.schedule")
        self.mock("app.subtitle_index.Config").return_value.get_config.return_value = {"media_server": "jellyfin"}
        current = patch.object(subtitle_center, "_current", None)
        current.start()
        self.addCleanup(current.stop)
        self.index_scope = self.mock("web.backend.subtitle_center.subtitle_automation._scope")
        self.index_scope.return_value = "scope"
        self.mock("web.backend.subtitle_center.MediaServer").return_value = self.media
        self.mock("app.subtitle_sync.Config").return_value.get_config_path.return_value = str(self.root.parent)
        self.mock("app.subtitle_index.path").return_value = self.root.parent / "index.sqlite3"
        self.row.ID, self.row.ITEM_TYPE, self.row.TMDBID = 5, "Movie", "12"
        self.shelf = self.mock("web.backend.subtitle_center.MediaDb").return_value.shelf_rows
        self.shelf.return_value = [self.row]
        self.info["Type"] = "Movie"
        self.media.server.library_tracks.return_value = {"Items": [self.info], "TotalRecordCount": 1}
        self.mock("web.security.is_api_key_authorized").return_value = False
        self.mock("web.security.token_user").return_value = self.user
        self.user.mobile_session_id = "phone-session"

    def center(self, native=False, **query):
        path = "/api/v1/mobile/companion" if native else "/api/web"
        for _ in range(100):
            response = self.client.get(path + "/library/subtitle-center", query_string=query,
                                       headers={"Authorization": "phone"} if native else {})
            query.pop("refresh", None)
            self.assertEqual(response.status_code, 200, response.text[:250])
            self.assertNotIn(str(self.root), response.text)
            self.assertNotIn("ticket", response.text)
            if not response.json["scanning"] and not response.json.get("updating"):
                self.assertFalse(response.json["warning"])
                return response.json
            time.sleep(.01)
        self.fail("inventory was not published")

    def test_inventory_survives_restart_and_idle_time_without_rescanning(self):
        from web.backend import subtitle_center as center
        self.center_setup()
        page = self.center()
        self.assertTrue(page["indexed"])
        center._current = None
        with patch.object(center.File, "inspect", side_effect=AssertionError("unexpected file probe")):
            self.assertEqual(self.center(native=True)["items"], page["items"])
            self.assertEqual(self.center()["items"], page["items"])
            center.maintain()
            self.assertEqual(self.center()["items"], page["items"])
        self.media.server.library_tracks.assert_called_once()
        self.index_scope.return_value = "different-server"
        self.shelf.return_value = []
        self.media.server.library_tracks.return_value = dict(Items=[], TotalRecordCount=0)
        self.assertEqual(self.center(native=True)["total"], 0)
        center._current = None
        self.assertTrue(self.center()["indexed"])
        self.assertEqual(self.media.server.library_tracks.call_count, 2)

    def test_inventory_idle_and_browsing_never_probe_media_and_smb_needs_manual_refresh(self):
        from web.backend import subtitle_center as center
        self.center_setup()
        self.assertEqual(self.center()["issues"], 1)
        self.old.write_bytes(self.content)
        with patch.object(center, "_stamp", side_effect=AssertionError("idle stat")), \
             patch.object(center, "local_video", side_effect=AssertionError("idle resolve")), \
             patch.object(center, "_shelf", side_effect=AssertionError("idle shelf")):
            self.assertTrue(center.maintain())
            self.assertEqual(self.center()["issues"], 1)
            self.assertEqual(self.center(native=True, tab="all", filter="external")["total"], 0)
            self.schedule.assert_not_called()
        self.assertEqual(self.center(native=True, refresh="changes")["issues"], 0)
        first = self.center(tab="all", filter="external")["items"][0]["id"]
        self.old.write_bytes(self.content + b"changed")
        self.center(native=True, refresh="changes")
        center._current = None
        self.assertNotEqual(self.center(tab="all", filter="external")["items"][0]["id"], first)
        self.old.unlink()
        self.assertEqual(self.center(native=True, refresh="changes")["issues"], 1)
        self.media.server.library_tracks.assert_called_once()
        self.assertEqual(self.center(refresh="1")["issues"], 1)
        self.assertEqual(self.media.server.library_tracks.call_count, 2)

    def test_inventory_targets_movie_changes_and_drops_removed_owner(self):
        from app import subtitle_index, subtitle_automation
        from web.backend import subtitle_center as center
        self.center_setup()
        self.center()
        remote = self.media.server.library_tracks
        second = SimpleNamespace(**{**vars(self.row), "ITEM_ID": "new", "ID": 7, "TMDBID": "15"})
        self.shelf.return_value.append(second)
        remote.return_value = dict(Items=[dict(self.info, Id="new")], TotalRecordCount=1)
        subtitle_index.library_synced("Jellyfin")
        center.maintain()
        self.assertEqual(remote.call_args.args[0]["Ids"], "new")
        self.assertEqual(self.center(native=True)["issues"], 2)
        self.shelf.return_value.remove(second)
        subtitle_index.library_synced("Jellyfin")
        center.maintain()
        self.assertEqual(self.center()["issues"], 1)
        self.assertEqual(remote.call_count, 2)
        self.video.write_bytes(b"new version")
        remote.return_value = dict(Items=[self.info], TotalRecordCount=1)
        self.streams[0]["Language"] = "zho"
        with patch.object(subtitle_automation, "_record"):
            subtitle_automation.transferred([self.video])
        center.maintain()
        self.assertEqual(remote.call_args.args[0]["Ids"], "item")
        self.assertEqual(self.center()["issues"], 0)
        self.row.SPEC_ETAG = "modified"
        subtitle_index.library_synced("Jellyfin")
        center.maintain()
        self.assertEqual(remote.call_count, 4)
        self.assertEqual(remote.call_args.args[0]["Ids"], "item")

    def test_inventory_webhook_wakes_worker_once_and_coalesces_identical_notifications(self):
        from app import subtitle_index
        from app.mediaserver import WebhookEvent
        from web.backend import subtitle_center as center
        self.center_setup(worker=True)
        self.assertEqual(self.center()["issues"], 1)
        self.streams[0]["Language"] = "zho"
        handler = object.__new__(WebhookEvent)
        drain = center.maintain
        done = threading.Event()

        def worker():
            ok = drain()
            if ok:
                done.set()
            return ok

        with patch.object(handler, "_WebhookEvent__schedule_library_sync"), \
                patch.object(center.subtitle_automation, "added"), \
                patch.object(center, "maintain", side_effect=worker) as calls, \
                patch.object(subtitle_index, "_delays", (0.15, 0.2)), \
                patch.object(center.Inventory, "_manual_changes", side_effect=AssertionError("background scan")):
            for _ in range(2):
                handler.jellyfin_action(dict(NotificationType="ItemAdded", ItemType="Movie", ItemId="item"))
            self.assertTrue(done.wait(4))
            calls.assert_called_once()
        self.assertIsNone(subtitle_index._timer)
        self.assertFalse(subtitle_index.pending("scope"))
        self.assertEqual(self.media.server.library_tracks.call_args.args[0]["Ids"], "item")
        self.assertEqual(self.center(native=True)["issues"], 0)

    def test_inventory_episode_webhooks_survive_restart_and_retry_failed_requests(self):
        from app import subtitle_index
        from web.backend import subtitle_center as center
        self.center_setup()
        self.row.ITEM_TYPE = "Series"
        remote = self.media.server.library_tracks
        episode = dict(self.info, Type="Episode", Id="ep1", SeriesId="item", ParentIndexNumber=1, IndexNumber=1)
        remote.return_value = dict(Items=[episode], TotalRecordCount=1)
        self.assertEqual(self.center()["issues"], 1)
        with patch("app.subtitle_index.Config") as config:
            config.return_value.get_config.return_value = {"media_server": "jellyfin"}
            subtitle_index.notify("emby", "wrong")
            subtitle_index.notify("jellyfin", "../path")
            subtitle_index.notify("jellyfin", "ep2")
            subtitle_index.notify("jellyfin", "ep2")
        center._current = None
        remote.return_value = dict(Items=[], TotalRecordCount=1)
        center.maintain()
        self.assertTrue(center._current.error)
        self.assertEqual(remote.call_args.args[0]["Ids"], "ep2")
        self.assertEqual(list(subtitle_index.pending("scope").values()), ["ep2"])
        self.assertEqual(self.client.get("/api/web/library/subtitle-center").json["issues"], 1)
        remote.return_value = dict(Items=[dict(episode, Id="ep2", IndexNumber=2)], TotalRecordCount=1)
        center.maintain()
        self.assertEqual(self.center(native=True)["issues"], 2)
        self.assertFalse(subtitle_index.pending("scope"))
        with patch("app.subtitle_index.Config") as config:
            config.return_value.get_config.return_value = {"media_server": "jellyfin"}
            subtitle_index.notify("jellyfin", "ep1")
        remote.return_value = dict(Items=[], TotalRecordCount=0)
        center.maintain()
        self.assertEqual(self.center()["items"][0]["entries"][0]["episode"], 2)

    def test_inventory_uses_existing_shelf_response_to_discover_missing_episode_events(self):
        from app import subtitle_index
        from app.library_specs import index_tracks
        from web.backend import subtitle_center as center
        self.center_setup()
        self.row.ITEM_TYPE = "Series"
        remote = self.media.server.library_tracks
        first = dict(self.info, Type="Episode", Id="first", SeriesId="item", ParentIndexNumber=1, IndexNumber=1)
        second = dict(first, Id="second", ParentIndexNumber=2)
        remote.return_value = dict(Items=[first], TotalRecordCount=1)
        self.assertEqual(self.center()["issues"], 1)
        rows = {"item": {"type": "Series"}}
        revisions = index_tracks(rows, lambda _: dict(Items=[first, second], TotalRecordCount=2), self.media)
        with patch("app.subtitle_index.Config") as config:
            config.return_value.get_config.return_value = {"media_server": "jellyfin"}
            subtitle_index.library_synced("Jellyfin", revisions)
        self.assertEqual(set(subtitle_index.pending("scope").values()), {"second", "shelf:"})
        remote.return_value = dict(Items=[second], TotalRecordCount=1)
        center.maintain()
        self.assertEqual(remote.call_args.args[0]["Ids"], "second")
        self.assertEqual(self.center(native=True)["issues"], 2)

    def test_inventory_recovers_finished_job_without_an_open_client(self):
        from app import subtitle_index, subtitle_sync
        from web.backend import subtitle_center as center
        self.center_setup()
        self.old.write_bytes(self.content)
        key = subtitle_sync.pair_key(self.video, self.old)
        with patch.dict(subtitle_sync._active, {key: "running"}):
            self.assertTrue(self.center()["active"])
        center._current = None
        self.assertFalse(self.center(native=True)["active"])
        subtitle_sync._history(key, ({"state": "review", "offset_ms": 1125}, None))
        subtitle_index.modified(self.video)
        center._current = None
        self.assertEqual(self.center(filter="review")["issues"], 1)
        self.media.server.library_tracks.assert_called_once()

    def test_inventory_ignores_unrelated_files_and_updates_only_matching_sibling(self):
        from app import subtitle_sync
        from web.backend import subtitle_center as center
        self.center_setup()
        self.center()
        with patch.object(center.subtitles, "_sidecars", wraps=center.subtitles._sidecars) as inspect:
            self.video.with_suffix(".nfo").touch()
            center.maintain()
            inspect.assert_not_called()
            self.old.write_bytes(self.content)
            subtitle_sync.record_download(self.video, self.old)
            self.schedule.assert_called_once()
            with patch.object(center.Inventory, "_manual_changes", side_effect=AssertionError("background scan")):
                self.assertTrue(center.maintain())
            inspect.assert_called_once_with(self.video)
        self.assertEqual(self.center()["issues"], 0)

    def test_inventory_recovers_from_damaged_database(self):
        from app import subtitle_index
        from web.backend import subtitle_center as center
        self.center_setup()
        path = subtitle_index.path()
        path.write_bytes(b"not a sqlite inventory")
        self.assertEqual(self.center()["issues"], 1)
        center._current = None
        self.assertEqual(self.center(native=True)["issues"], 1)
        self.media.server.library_tracks.assert_called_once()

    def test_inventory_failed_rebuild_keeps_snapshot_and_refresh_modes_are_distinct(self):
        from web.backend import subtitle_center as center
        from web.ui import LIBRARY_TYPES
        self.center_setup()
        expected = self.center()["items"]
        remote = self.media.server.library_tracks
        remote.side_effect = RuntimeError("offline")
        result = center.read({"refresh": "changes"}, LIBRARY_TYPES, True)
        self.assertFalse(result["scanning"])
        self.assertEqual(result["items"], expected)
        self.center()
        remote.assert_called_once()
        result = center.read({"refresh": "1"}, LIBRARY_TYPES, True)
        self.assertTrue(result["scanning"])
        self.assertEqual(result["items"], expected)
        for _ in range(100):
            if not center._current.scanning:
                break
            time.sleep(.01)
        self.assertTrue(center._current.error)
        center._current = None
        self.assertEqual(self.center(native=True)["items"], expected)
        self.assertEqual(remote.call_count, 2)

    def test_center_exact_episode_movie_versions_access_and_unknown_languages(self):
        self.center_setup()
        self.info["MediaSources"][1]["MediaStreams"] = [dict(Type="Subtitle", Language="und")]
        self.assertEqual(self.center()["counts"]["missing"], 1)
        self.assertEqual(self.center(tab="all", source="internal")["total"], 2)
        self.assertEqual(self.center(native=True, q="demo")["items"][0]["others"][0]["state"], "internal")
        self.assertEqual(self.center(format="SRT")["items"][0]["entries"][0]["version"]["file_key"],
                         self.a["file_key"])
        self.assertEqual(self.center(language="und")["total"], 0)
        self.user.pris = "我的媒体库"
        self.assertFalse(self.center(native=True)["items"][0]["entries"][0]["writable"])
        self.native("batch", 403)
        self.user.pris = "下载管理"
        self.assertEqual(self.client.get("/api/web/library/subtitle-center").status_code, 403)
        self.assertEqual(self.media.server.library_tracks.call_count, 1)
        self.search.assert_not_called()
        self.media.server.has_open_subtitles.assert_not_called()

    def test_center_uses_series_parent_and_episode_owner_and_groups_by_season(self):
        self.center_setup()
        self.row.ITEM_TYPE = "Series"
        episodes = [dict(self.info, Type="Episode", Id=f"episode-{n}", SeriesId="item",
                         ParentIndexNumber=season, IndexNumber=n) for n, season in [(3, 2), (2, 2), (1, 1)]]
        self.media.server.library_tracks.return_value = {"Items": episodes, "TotalRecordCount": 3}
        page = self.center(native=True, type="TV")
        self.assertEqual((page["total"], page["issues"]), (2, 3))
        entries = page["items"][0]["entries"]
        self.assertEqual([e["episode"] for e in entries], [2, 3])
        self.assertEqual(entries[0]["version"]["item_id"], "item")
        self.media.server.film_episodes.return_value = {"Items": episodes[:2]}
        self.target.update(kind="TV", season=2, episode=2, key=entries[0]["version"]["file_key"])
        self.assertFalse(self.native("list")["chinese"])

    def test_center_missing_batch_is_explicit_scoped_and_rechecks_disk(self):
        self.center_setup()
        selected = self.center()["items"][0]["entries"][0]
        params = dict(selection=selected["id"], task="fill", source="assrt", auto=False, confirmed=True)
        self.call("batch", 400, **params, path="/tmp/no")
        self.call("batch", 409, **params, key=self.b["file_key"])
        self.call("batch", 403, **params, csrf="incorrect")
        with patch("web.backend.subtitles.original_filename", return_value=self.video.name):
            self.assertEqual(self.native("batch", **params)["file"], self.old.name)
        self.assertEqual(self.old.read_bytes(), self.content)
        self.assertEqual(self.center()["issues"], 0)
        self.assertEqual(self.center(tab="tasks")["items"][0]["entries"][0]["state"], "saved")
        self.call("batch", 409, **params)
        self.fetch.assert_called_once()

    def test_center_ambiguous_search_does_not_download(self):
        self.center_setup()
        selected = self.center()["items"][0]["entries"][0]
        self.search.return_value[0]["video_name"] = "Demo 2024 1080p Blu-ray"
        result = self.call("batch", selection=selected["id"], task="fill", source="assrt", auto=True,
                           confirmed=True)
        self.assertIn("skipped", result)
        self.fetch.assert_not_called()
        self.assertFalse(self.old.exists())

    def test_center_batch_will_not_guess_between_two_matching_releases(self):
        self.center_setup()
        selected = self.center()["items"][0]["entries"][0]
        self.search.return_value.append(dict(self.search.return_value[0], id=43))
        with patch("web.backend.subtitles.original_filename", return_value=self.video.name):
            result = self.call("batch", selection=selected["id"], task="fill", source="assrt", auto=True,
                               confirmed=True)
        self.assertIn("skipped", result)
        self.fetch.assert_not_called()
        self.downloads.assert_not_called()

    def test_center_copy_avoids_ambiguous_video_and_skips_unavailable_files(self):
        self.center_setup()
        self.video.with_suffix(".mp4").write_bytes(b"another version")
        self.old.write_bytes(self.content)
        result = self.center(tab="all")
        self.assertEqual(result["skipped"], 1)
        self.assertEqual(result["items"][0]["entries"][0]["state"], "unknown")
        self.assertEqual(result["issues"], 0)

    def test_center_stop_requires_the_active_job_and_download_rights(self):
        from app import subtitle_sync
        self.center_setup()
        self.old.write_bytes(self.content)
        key = subtitle_sync.pair_key(self.video, self.old)
        token = "job-1"
        with patch.dict(subtitle_sync._active, {key: "running"}), patch.dict(subtitle_sync._stoppable, {key: token}):
            entry = self.center(tab="tasks")["items"][0]["entries"][0]
            self.assertNotEqual(entry["stop"], token)
            self.assertEqual(entry["state"], "running")
            args = dict(task="stop", source="", auto=False, confirmed=True)
            self.call("batch", 409, selection=entry["id"], **args)
            self.user.pris = "我的媒体库"
            self.assertNotIn("stop", self.center(tab="tasks")["items"][0]["entries"][0])
            self.call("batch", 403, selection=entry["stop"], **args)
            self.user.pris += ",下载管理"
            self.native("batch", selection=entry["stop"], **args)
            self.assertEqual(subtitle_sync._active[key], "stopping")
            self.native("batch", 409, selection=entry["stop"], **args)

    def test_center_duplicate_check_never_deletes_or_processes_a_replaced_file(self):
        self.center_setup()
        other = self.video.with_suffix(".chs.srt")
        for sub in [self.old, other]:
            sub.write_bytes(self.content)
        rows = self.center(tab="all", source="assrt")
        self.assertEqual(rows["total"], 1)
        selected = rows["items"][0]["entries"][0]
        params = dict(selection=selected["id"], task="duplicates", source="", auto=False, confirmed=True)
        self.assertEqual(set(self.call("batch", **params)["duplicates"][0]), {self.old.name, other.name})
        self.assertTrue(other.is_file())
        self.old.write_bytes(b"replaced")
        self.native("batch", 409, **params)

    def test_center_review_requires_live_signed_ticket_and_explicit_confirmation(self):
        from app import subtitle_sync
        self.center_setup()
        self.old.write_bytes(self.content)
        self.mock("app.subtitle_sync.available").return_value = True
        refresh = self.mock("app.subtitle_sync._refresh")
        pair = subtitle_sync.pair_key(self.video, self.old)
        subtitle_sync._history(pair, ({"state": "review", "offset_ms": 1200}, None))
        self.assertEqual(self.center(filter="review")["issues"], 1)
        track = self.native("list")["tracks"][0]
        self.assertEqual(track["cue_ms"], [2000])
        ticket = track["sync_ticket"]
        self.native("adjust", 400, ticket=ticket, offset_ms=1200, confirmed=False)
        self.native("adjust", 400, ticket=ticket, offset_ms=True, confirmed=True)
        self.call("adjust", 409, ticket=ticket, offset_ms=1200, confirmed=True)
        result = self.native("adjust", ticket=ticket, offset_ms=1200, confirmed=True)
        self.assertEqual(result["sync"]["state"], "queued")
        with subtitle_sync._idle:
            self.assertTrue(subtitle_sync._idle.wait_for(lambda: pair not in subtitle_sync._active, 5))
        self.assertEqual(self.old.read_bytes(), self.content)
        corrected = self.center(tab="all", filter="copy")["items"][0]["entries"][0]["track"]["file"]
        self.assertIn(b"00:00:03,200", (self.root / corrected).read_bytes())
        self.assertEqual(self.center(tab="tasks", filter="done")["total"], 1)
        self.native("adjust", 400, ticket=ticket, offset_ms=1200, confirmed=True)
        refresh.assert_called_once()

    def call(self, operation, expected=200, csrf="csrf", **args):
        result = self.client.post("/api/web/library/subtitles/" + operation, json={**self.target, **args},
                                  headers={"X-UI-CSRF": csrf})
        self.assertEqual(result.status_code, expected, result.text[:120])
        for secret in (str(self.root), "never-expose", "token=private"):
            self.assertNotIn(secret, result.text)
        return result.json

    def candidate(self):
        return self.call("search")["results"][0]["candidate"]

    def plan(self):
        return self.call("preview", candidate=self.candidate())["options"][0]

    def save(self, plan, expected=200, replace=False, **args):
        return self.call("save", expected, ticket=plan["ticket"], mode="replace" if replace else "copy",
                         confirmed=replace, **args)

    def native(self, operation, expected=200, token="phone", **args):
        response = self.client.post("/api/v1/mobile/companion/library/subtitles/" + operation,
                                    headers={"Authorization": token}, json={**self.target, **args})
        self.assertEqual(response.status_code, expected, response.text[:120])
        for secret in (str(self.root), "never-expose", "token=private"):
            self.assertNotIn(secret, response.text)
        return response.get_json()

    def test_native_tickets_are_bound_to_file_and_login_and_survive_token_renewal(self):
        self.mock("web.security.is_api_key_authorized").return_value = False
        self.mock("web.security.token_user").return_value = self.user
        self.user.mobile_session_id = "phone-session"
        candidate = self.native("search")["results"][0]["candidate"]
        self.call("preview", 409, candidate=candidate)
        self.native("preview", 409, candidate=self.candidate())
        plan = self.native("preview", token="renewed", candidate=candidate)["options"][0]
        fields = dict(ticket=plan["ticket"], mode="copy", confirmed=False)
        self.native("save", 409, key=self.b["file_key"], **fields)
        self.call("save", 409, **fields)
        self.user.mobile_session_id = "tv-session"
        self.native("save", 409, **fields)
        self.fetch.assert_not_called()
        self.user.mobile_session_id = "phone-session"
        self.info["MediaSources"].reverse()
        self.native("save", token="renewed", **fields)
        self.assertEqual(self.native("list")["tracks"][0]["file"], self.old.name)
        self.native("save", 409, **fields)
        self.fetch.assert_called_once()

    def test_native_capabilities_and_rights_ignore_browser_and_shared_key(self):
        # The cookie has all rights. The app must use only its own account.
        app_user = User({"id": 82, "name": "phone", "account_key": "phone", "pris": "我的媒体库"})
        self.mock("web.security.is_api_key_authorized").side_effect = lambda t: t == "shared"
        self.mock("web.security.token_user").side_effect = lambda t: app_user if t == "phone" else None
        profiles = self.mock("web.ui.ViewingProfiles").return_value

        def enabled():
            return self.client.get("/api/v1/mobile/companion/capabilities",
                                   headers={"Authorization": "phone"}).json["subtitleManagement"]

        profiles.kind = "plex"
        self.assertFalse(enabled())
        profiles.kind = "emby"
        self.assertTrue(enabled())
        self.assertEqual(self.native("list", token="").get("error"), "invalid_session")
        self.native("list", 401, token="shared")
        self.assertIn("只能查看", self.native("list")["reason"])
        self.native("search", 403)
        app_user.pris = "下载管理"
        self.assertFalse(enabled())
        self.native("list", 403)
        self.search.assert_not_called()
        app_user.pris += ",我的媒体库"
        self.old.write_bytes(b"old")
        candidate = self.native("search")["results"][0]["candidate"]
        plan = self.native("preview", candidate=candidate)["options"][0]
        self.assertFalse(plan["can_replace"])
        self.native("save", 403, ticket=plan["ticket"], mode="replace", confirmed=True)
        self.fetch.assert_not_called()
        self.assertEqual(self.old.read_bytes(), b"old")

    def test_native_per_version_owner_with_no_requested_item_or_mediainfo(self):
        self.mock("web.security.is_api_key_authorized").return_value = False
        self.mock("web.security.token_user").return_value = self.user
        media = self.mock("web.backend.film_detail.MediaServer").return_value
        media.get_type.return_value.value = "Jellyfin"
        media.get_web_item_url.return_value = ""
        db = self.mock("web.backend.film_detail.MediaDb").return_value
        rows = [self.row, SimpleNamespace(ITEM_ID="second", PATH=str(self.other))]
        db.film_rows.return_value = rows
        self.mock("web.backend.film_detail.shutil.which").return_value = None
        media.get_iteminfo.side_effect = lambda item: {"Id": item, "Path": str(self.other), "MediaStreams": []}
        media.server.film_episodes.side_effect = lambda item, season: {"Items": [
            {"Id": item + "-episode", "Path": str(self.other), "IndexNumber": 4, "ParentIndexNumber": season}
        ]}
        for kind in ("MOV", "TV"):
            result = self.client.get(f"/api/v1/mobile/companion/films/{kind}/12/library?season=2",
                                     headers={"Authorization": "phone"}).json
            self.assertFalse(result["item_id"])
            files = result["versions"] if kind == "MOV" else result["episodes"]["4"]
            self.assertEqual([v["item_id"] for v in files], ["item", "second"])
            self.assertNotIn("stream_probe", files[0])
            self.assertNotEqual(files[0]["file_key"], files[1]["file_key"])

    def test_mobile_requires_the_file_owner_even_for_identical_tmdb_ids(self):
        self.mock("web.security.is_api_key_authorized").return_value = False
        self.mock("web.security.token_user").return_value = self.user
        second = SimpleNamespace(**{**vars(self.row), "ITEM_ID": "second", "PATH": str(self.other)})
        self.db.film_rows.return_value = [self.row, second]
        info = {"Id": "second", "Path": str(self.other), "MediaStreams": self.streams}
        self.media.get_iteminfo.side_effect = lambda item: info if item == "second" else self.info
        key = next(_versions(info, "", "", False))["file_key"]
        self.native("search", 409, key=key)
        self.search.assert_not_called()
        self.assertTrue(self.native("search", item="second", key=key)["results"])
        self.assertEqual(self.search.call_args.args[0]["file"], self.other.name)
        # The Web client can still specify the first shelf item and second file.
        self.assertTrue(self.call("list", key=key)["tracks"])

    def test_merge_existing_sidecar_and_embedded_without_mutating_files(self):
        self.old.write_bytes(b"original")
        self.streams.append({"Type": "Subtitle", "Language": "zho", "IsExternal": True,
                             "Path": str(self.old), "Codec": "subrip"})
        listing = self.call("list")
        self.assertEqual(len(listing["tracks"]), 2)
        self.assertEqual(listing["tracks"][0]["file"], self.old.name)
        self.assertTrue(listing["tracks"][0]["indexed"])
        self.assertTrue(listing["chinese"])
        self.assertTrue(listing["tracks"][1]["default"])
        self.assertFalse(self.call("list", key=self.b["file_key"])["known"])
        self.assertEqual(self.call("list", key=self.b["file_key"])["tracks"], [])
        self.fetch.assert_not_called()

    def test_mobile_reopen_distinguishes_disk_from_index_and_only_refreshes_one_copy(self):
        self.mock("web.security.is_api_key_authorized").return_value = False
        self.mock("web.security.token_user").return_value = self.user
        self.assertIs(self.native("list")["chinese"], False)
        self.old.write_bytes(self.content)
        pending = self.native("list")
        self.assertTrue(pending["chinese"])
        self.assertIs(pending["tracks"][0]["indexed"], False)
        self.assertEqual([t["file"] for t in self.native("list")["tracks"]],
                         [t["file"] for t in pending["tracks"]])
        other = self.native("list", key=self.b["file_key"])
        self.assertIsNone(other["chinese"])
        self.assertEqual(other["tracks"], [])
        self.streams.append({"Type": "Subtitle", "Language": "zho", "IsExternal": True,
                             "Path": str(self.old), "Codec": "subrip"})
        updated = self.native("list")
        self.assertTrue(updated["chinese"])
        self.assertEqual(len(updated["tracks"]), 2)
        self.assertIs(updated["tracks"][0]["indexed"], True)
        self.search.assert_not_called()
        self.fetch.assert_not_called()

    def timing_engine(self):
        backend = self.mock("web.backend.subtitles.timing.engine").return_value
        backend.status.return_value = None
        backend.submit.return_value = {"state": "queued"}
        return backend

    def plugin(self, **values):
        client = self.media.server
        client.has_open_subtitles.return_value = True
        row = {"Id": "provider_srt-zho-42", "ProviderName": "Open Subtitles", "Name": "Demo.2024.2160p.Remux.Chs",
               "Format": "srt", "ThreeLetterISOLanguageName": "zho", "IsHashMatch": True, **values}
        client.search_chinese_subtitles.return_value = [row]
        client.read_remote_subtitle.return_value = self.content
        return row

    def test_original_release_is_server_resolved_only_for_search_and_bound_to_selected_copy(self):
        original = "Demo.2024.2160p.UHD.BluRay-GROUP.mkv"
        history = self.mock("web.backend.subtitles.original_filename")
        history.side_effect = lambda file, *_: original if file == self.video else None
        self.call("list")
        self.call("search", 400, original_file="../other.mkv")
        history.assert_not_called()
        result = self.call("search")
        self.assertNotIn("original_file", result)
        self.assertNotIn(original, str(result))
        self.assertEqual(self.search.call_args.args[0]["original_file"], original)
        self.assertEqual(self.search.call_args.args[0]["file"], self.video.name)
        self.mock("web.security.is_api_key_authorized").return_value = False
        self.mock("web.security.token_user").return_value = self.user
        self.user.mobile_session_id = "phone-session"
        self.native("search", key=self.b["file_key"])
        self.assertIsNone(self.search.call_args.args[0]["original_file"])
        self.assertEqual(self.search.call_args.args[0]["file"], self.other.name)

    def test_manual_search_loads_translations_only_for_a_known_library_id(self):
        media = self.mock("app.subtitle_candidates.Media").return_value
        media.get_tmdb_info.return_value = {
            "original_title": "Demo",
            "translations": {"translations": [
                {"iso_639_1": "zh", "iso_3166_1": "TW", "data": {"title": "範例"}},
                {"iso_639_1": "zh", "iso_3166_1": "CN", "data": {"title": "示例"}},
            ]},
        }
        self.call("search")
        media.get_tmdb_info.assert_not_called()
        self.row.TMDBID = "12"
        self.call("list")
        media.get_tmdb_info.assert_not_called()
        self.call("search")
        self.assertIn("示例", self.search.call_args.args[0]["aliases"])
        media.get_tmdb_info.side_effect = RuntimeError()
        self.assertTrue(self.call("search")["results"])
        self.assertEqual(self.search.call_args.args[0]["aliases"], [])

    def test_open_subtitles_source_is_bound_to_preview_and_only_reads_on_save(self):
        engine = self.timing_engine()
        self.info["Path"] = str(self.video)
        row = self.plugin(FrameRate=23.976)
        client = self.media.server
        client.search_chinese_subtitles.return_value += [
            row, dict(row, ProviderName="Other", Id="unknown"), dict(row, Id="../path"),
            dict(row, Id="wrong", ThreeLetterISOLanguageName="eng"), dict(row, Id="zip", Format="zip"),
        ]
        self.assertEqual(self.call("list")["sources"], ["assrt", "opensubtitles"])
        client.search_chinese_subtitles.assert_not_called()
        rows = self.call("search")["results"]
        self.assertEqual([r["source"] for r in rows], ["opensubtitles", "assrt"])
        self.assertTrue(rows[0]["hash_match"])
        self.assertEqual(rows[0]["rate"], "23.976 fps")
        self.call("preview", 400, candidate=rows[0]["candidate"], source="assrt")
        self.call("preview", 409, candidate=rows[0]["candidate"], key=self.b["file_key"])
        plan = self.call("preview", candidate=rows[0]["candidate"])["options"][0]
        self.assertTrue(plan["can_sync"])
        self.assertTrue(plan["copy"].endswith(".zh-CN.opensubtitles.srt"))
        client.read_remote_subtitle.assert_not_called()
        client.has_open_subtitles.return_value = False
        self.save(plan, 409)
        client.read_remote_subtitle.assert_not_called()
        client.has_open_subtitles.return_value = True
        saved = self.save(plan, sync=True)
        destination = self.root / saved["file"]
        self.assertEqual(destination.read_bytes(), self.content)
        self.assertFalse(self.old.exists())
        client.read_remote_subtitle.assert_called_once()
        self.downloads.assert_not_called()
        engine.submit.assert_called_once_with(self.video, destination, item_id="item", server="Jellyfin")
        self.assertEqual(self.call("list")["tracks"][0]["source"], "opensubtitles")
        self.save(plan, 409)

    def test_alternate_version_never_claims_primary_hash_or_unspecified_script(self):
        self.settings["server"] = None
        self.info["Path"] = str(self.other)
        self.streams.append({"Type": "Video", "AverageFrameRate": 23.976025})
        self.plugin(Name="Demo.2024.2160p.Remux", FrameRate=24)
        self.assertEqual(self.call("list")["sources"], ["opensubtitles"])
        row = self.call("search")["results"][0]
        self.assertEqual(row["language"], "中文")
        self.assertTrue(row["rate_mismatch"])
        self.assertEqual(row["video_rate"], "23.976 fps")
        self.assertFalse(row["hash_match"] or row["match"])
        self.search.assert_not_called()
        plan = self.call("preview", candidate=row["candidate"])["options"][0]
        self.assertTrue(plan["copy"].endswith(".zho.opensubtitles.srt"))
        self.media.server.read_remote_subtitle.return_value = b"<html>error</html>"
        self.save(plan, 422)
        self.media.server.read_remote_subtitle.side_effect = RuntimeError()
        self.save(plan, 502)
        self.assertFalse((self.root / plan["copy"]).exists())

    def test_partial_outage_and_episode_scope(self):
        self.target.update(kind="TV", season=2, episode=3)
        self.info.update(Id="episode-3", ParentIndexNumber=2, IndexNumber=3)
        self.target["key"] = next(_versions(self.info, "", "", False))["file_key"]
        self.media.server.film_episodes.return_value = {"Items": [self.info]}
        row = self.plugin(Name="Demo.S02E03.Cht")
        client = self.media.server
        client.search_chinese_subtitles.return_value.append(dict(row, Id="other", Name="Demo.S02E04"))
        self.search.side_effect = AssrtError()
        result = self.call("search")
        self.assertIn("Assrt", result["warnings"][0])
        client.search_chinese_subtitles.assert_called_once_with("episode-3")
        self.assertEqual([r["language"] for r in result["results"]], ["繁体中文"])
        client.search_chinese_subtitles.side_effect = RuntimeError()
        self.call("search", 503)
        self.search.side_effect = None
        self.search.return_value = [dict(id=4, name="Demo.S02E03")]
        result = self.call("search")
        self.assertIn("OpenSubtitles", result["warnings"][0])
        self.assertEqual([r["source"] for r in result["results"]], ["assrt"])

    def test_sync_only_after_confirmed_download_uses_actual_copy_name(self):
        engine = self.timing_engine()
        self.old.write_bytes(b"original")
        option = self.plan()
        self.assertTrue(option["can_sync"])
        engine.submit.assert_not_called()
        self.save(option, 400, sync="true")
        self.fetch.assert_not_called()
        saved = self.save(option, sync=True)
        self.assertEqual(saved["sync"], {"state": "queued"})
        self.assertNotEqual(saved["file"], self.old.name)
        self.assertEqual(self.old.read_bytes(), b"original")
        engine.submit.assert_called_once_with(self.video, self.root / saved["file"], item_id="item", server="Jellyfin")
        self.save(option, 409, sync=True)
        self.save(self.plan())
        engine.submit.assert_called_once()

    def test_queue_failure_never_undoes_a_successful_download(self):
        engine = self.timing_engine()
        engine.submit.side_effect = RuntimeError("private queue details")
        saved = self.save(self.plan(), sync=True)
        self.assertEqual(saved["sync"], {"state": "failed"})
        self.assertEqual(self.old.read_bytes(), self.content)
        self.fetch.assert_called_once()
        self.downloads.return_value[0]["filename"] = "Demo.eng.srt"
        english = self.plan()
        self.assertFalse(english.get("can_sync"))
        self.save(english, 400, sync=True)
        self.fetch.assert_called_once()

    def test_manual_sync_is_local_scoped_and_independent_of_assrt(self):
        engine = self.timing_engine()
        self.settings["server"] = "disabled"
        self.old.write_bytes(b"original")
        for suffix in (".eng.srt", ".zh-CN.idx", ".srt", ".校时版.zh-CN.srt"):
            self.video.with_suffix(suffix).write_bytes(b"not eligible")
        self.video.with_suffix(".chs.srt").symlink_to(self.old)
        listing = self.call("list")
        self.assertIn("Assrt", listing["reason"])
        track, = [t for t in listing["tracks"] if t.get("sync_ticket")]
        self.assertEqual(track["file"], self.old.name)
        self.assertTrue(any(t.get("synced_copy") for t in listing["tracks"]))
        engine.submit.assert_not_called()
        token = track["sync_ticket"]
        self.call("sync", 400, ticket=token, path=str(self.old))
        self.call("sync", 409, ticket=token, key=self.b["file_key"])
        self.call("sync", 403, ticket=token, csrf="wrong")
        self.assertEqual(self.call("sync", ticket=token)["sync"]["state"], "queued")
        engine.submit.assert_called_once_with(self.video, self.old, item_id="item", server="Jellyfin")
        engine.status.return_value = {"state": "running"}
        self.assertEqual(self.call("sync", ticket=token)["sync"]["state"], "running")
        engine.submit.assert_called_once()
        self.user.pris = "我的媒体库"
        self.call("sync", 403, ticket=token)
        engine.status.return_value = {"state": "synced", "offset_ms": 23946, "confidence": 0.97,
                                      "output": str(self.old), "stderr": "never-expose"}
        result = next(t for t in self.call("list")["tracks"] if t["file"] == self.old.name)
        self.assertNotIn("sync_ticket", result)
        self.assertEqual(result["sync"], {"state": "synced", "offset_ms": 23946, "confidence": 0.97})
        self.search.assert_not_called()

    def test_existing_segmented_history_is_measured_only_for_the_matching_pair(self):
        from app import subtitle_sync
        from app.subtitle_files import fingerprint
        from web.backend import subtitle_timing
        self.mock("app.subtitle_sync.Config").return_value.get_config_path.return_value = str(self.root.parent)
        self.mock("web.backend.subtitles.timing.engine").return_value = subtitle_sync
        self.mock("web.security.is_api_key_authorized").return_value = False
        self.mock("web.security.token_user").return_value = self.user
        self.user.mobile_session_id = "phone-session"
        self.old.write_bytes(self.content + b"\n2\n00:00:05,000 --> 00:00:06,000\nTest\n")
        copy = self.video.with_suffix(".校时版.zh-CN.assrt.srt")
        copy.write_bytes(self.old.read_bytes().replace(b",000", b",120", 2))
        key = subtitle_sync.pair_key(self.video, self.old)
        subtitle_sync._history(key, ({"state": "synced", "confidence": .755239, "output": copy.name},
                                     fingerprint(copy)))

        def status(response):
            return next(t for t in response["tracks"] if t["file"] == self.old.name).get("sync")

        with patch.object(subtitle_timing, "compare_times", wraps=subtitle_timing.compare_times) as compare:
            result = status(self.call("list"))
            self.assertEqual(result, status(self.native("list")))
            self.assertEqual(result["adjustment"]["changed"], 1)
            self.assertEqual(result["adjustment"]["max_ms"], 120)
            self.assertEqual(result["adjustment"]["segments"][1]["offset_ms"], 0)
            self.assertNotIn("offset_ms", result)
            self.assertNotIn("Test", str(result))
            compare.assert_called_once()
            copy.write_bytes(self.old.read_bytes())
            self.assertIsNone(status(self.call("list")))

    def test_manual_sync_checks_identity_session_expiry_and_disk_again(self):
        self.mock("web.security.is_api_key_authorized").return_value = False
        self.mock("web.security.token_user").side_effect = lambda token: self.user if token == "phone" else None
        engine = self.timing_engine()
        self.old.write_bytes(b"before")
        self.user.mobile_session_id = "phone"
        ticket = self.native("list")["tracks"][0]["sync_ticket"]
        self.call("sync", 409, ticket=ticket)
        self.assertEqual(self.native("sync", token="", ticket=ticket)["error"], "invalid_session")
        self.user.mobile_session_id = "other"
        self.native("sync", 409, ticket=ticket)
        self.user.mobile_session_id = "phone"
        with patch("itsdangerous.timed.time.time", return_value=time.time() + 360):
            self.native("sync", 409, ticket=ticket)
        self.old.write_bytes(b"changed")
        self.native("sync", 409, ticket=ticket)
        fresh = self.native("list")["tracks"][0]["sync_ticket"]
        self.old.unlink()
        self.old.symlink_to(self.other)
        self.native("sync", 409, ticket=fresh)
        engine.submit.assert_not_called()

    def test_sync_episode_passes_real_episode_id_and_rejects_cross_episode(self):
        self.mock("web.security.is_api_key_authorized").return_value = False
        self.mock("web.security.token_user").return_value = self.user
        engine = self.timing_engine()
        self.old.write_bytes(b"original")
        self.info.update(Id="episode-3", ParentIndexNumber=2, IndexNumber=3, IndexNumberEnd=4)
        self.media.server.film_episodes.return_value = {"Items": [self.info]}
        key = next(_versions(self.info, "", "", False))["file_key"]
        self.target.update(kind="TV", season=2, episode=3, key=key)
        ticket = self.native("list")["tracks"][0]["sync_ticket"]
        self.native("sync", 409, episode=4, ticket=ticket)
        self.native("sync", ticket=ticket)
        engine.submit.assert_called_once_with(self.video, self.old, item_id="episode-3", server="Jellyfin")

    def test_no_sync_engine_preserves_legacy_download_contract(self):
        self.mock("web.backend.subtitles.timing.engine").return_value = None
        plan = self.plan()
        self.assertNotIn("can_sync", plan)
        self.assertEqual(self.save(plan), {"file": self.old.name, "replaced": False})
        self.assertNotIn("sync_ticket", self.call("list")["tracks"][0])

    def test_sync_engine_disappears_after_preview_preserves_saved_copy(self):
        engine = self.timing_engine()
        plan = self.plan()
        self.assertTrue(plan["can_sync"])
        with patch("web.backend.subtitles.timing.engine", return_value=None):
            saved = self.save(plan, sync=True)
        self.assertEqual(saved["sync"]["state"], "failed")
        engine.submit.assert_not_called()
        self.assertEqual(self.old.read_bytes(), self.content)

    def test_manual_sync_validates_supported_chinese_sidecars_before_media_indexing(self):
        engine = self.timing_engine()
        files = [self.video.with_suffix(ext) for ext in (".zho.0.srt", ".zh_TW.ssa", ".chi.ass")]
        for file in files:
            file.write_bytes(self.content)
        self.video.with_suffix(".zh-CN.vtt").write_bytes(b"unsupported")
        tracks = self.call("list")["tracks"]
        self.assertEqual({t["file"] for t in tracks if t.get("sync_ticket")}, {p.name for p in files})
        engine.submit.assert_not_called()
        engine.status.return_value = {"state": "aligned", "offset_ms": 0}
        self.assertFalse(any(t.get("sync_ticket") for t in self.call("list")["tracks"]))

    def test_version_with_longer_shared_prefix_does_not_leak_its_sidecar(self):
        self.video.with_suffix(".Extended.mkv").write_bytes(b"extended edition")
        self.video.with_suffix(".Extended.zh-CN.assrt.srt").write_bytes(b"extended subtitles")
        self.assertEqual(len(self.call("list")["tracks"]), 1)
        self.old.write_bytes(self.content)
        self.assertEqual(len(self.call("list")["tracks"]), 2)

    def test_copy_uses_next_filename_and_does_not_overwrite_or_replay(self):
        self.old.write_bytes(b"preserve")
        plan = self.plan()
        self.assertTrue(plan["can_replace"])
        self.assertEqual(plan["replace"], self.old.name)
        self.assertTrue(plan["copy"].endswith(".assrt.1.srt"))
        self.fetch.assert_not_called()
        self.info["MediaSources"].reverse()
        saved = self.save(plan)
        self.assertEqual(self.old.read_bytes(), b"preserve")
        self.assertEqual((self.root / saved["file"]).read_bytes(), self.content)
        self.assertEqual(len(self.call("list")["tracks"]), 3)
        self.save(plan, 409)
        self.assertEqual(self.fetch.call_count, 1)

    def test_confirmed_atomic_replacement_does_not_modify_other_links(self):
        self.old.write_bytes(b"old")
        duplicate = self.root / "backup"
        os.link(self.old, duplicate)
        plan = self.plan()
        self.call("save", 400, ticket=plan["ticket"], mode="replace", confirmed="yes")
        self.call("save", 400, ticket=plan["ticket"], mode="replace", confirmed=False)
        self.user.pris = "我的媒体库,下载管理"
        self.save(plan, 403, True)
        self.user.pris += ",媒体整理"
        self.assertTrue(self.save(plan, replace=True)["replaced"])
        self.assertEqual(self.old.read_bytes(), self.content)
        self.assertEqual(duplicate.read_bytes(), b"old")
        self.assertEqual(self.video.read_bytes(), b"video")
        self.assertFalse(list(self.root.glob(".row9-*")))

    def test_permissions_csrf_and_untrusted_inputs(self):
        self.call("list", 403, csrf="wrong")
        self.call("list", 400, path=str(self.video))
        self.call("list", 400, item="../abc")
        self.call("list", 400, season=True)
        self.call("preview", 409, candidate="42")
        self.call("save", 409, mode="copy", ticket="fake", confirmed=False)
        self.user.pris = "我的媒体库"
        self.assertIn("只能查看", self.call("list")["reason"])
        self.call("search", 403)
        self.user.pris = "下载管理,媒体整理"
        self.call("list", 403)
        self.search.assert_not_called()
        self.fetch.assert_not_called()

    def test_video_account_and_confirmation_cannot_be_swapped(self):
        plan = self.plan()
        self.save(plan, 409, key=self.b["file_key"])
        self.user.account_key = "viewer-b"
        self.login()
        self.save(plan, 409)
        self.user.account_key = "viewer-a"
        self.login()
        self.video.write_bytes(b"new video")
        self.save(plan, 409)
        self.fetch.assert_not_called()

    def test_preview_expires_and_non_conflict_cannot_be_changed_to_replace(self):
        plan = self.plan()
        self.save(plan, 409, True)
        with patch("itsdangerous.timed.TimestampSigner.get_timestamp", return_value=int(time.time()) + 310):
            self.save(plan, 409)
        self.fetch.assert_not_called()

    def test_download_permission_without_organize_can_only_add_a_copy(self):
        self.user.pris = "我的媒体库,下载管理"
        self.old.write_bytes(b"original")
        plan = self.plan()
        self.assertFalse(plan["can_replace"])
        self.save(plan, 403, True)
        self.save(plan)
        self.assertEqual(self.old.read_bytes(), b"original")

    def test_unconfirmed_episode_or_unsupported_file_does_not_produce_a_ticket(self):
        self.target.update(kind="TV", season=1, episode=9)
        self.info.update(ParentIndexNumber=1, IndexNumber=9)
        self.media.server.film_episodes.return_value = {"Items": [self.info]}
        self.search.return_value = [dict(id=7, name="Demo.S01")]
        self.downloads.return_value = [{"url": "https://files.assrt.net/sub", "filename": "Demo.S01E08.srt"}]
        self.call("preview", 422, candidate=self.candidate())
        self.fetch.assert_not_called()

    def test_files_changed_during_confirmation_are_protected(self):
        plan = self.plan()
        self.old.write_bytes(b"newly created")
        self.save(plan, 409)
        plan = self.plan()
        self.old.write_bytes(b"changed after review")
        self.save(plan, 409, True)
        self.fetch.assert_not_called()
        plan = self.plan()

        def conflict(*_):
            self.old.write_bytes(b"changed during transfer")
            return self.content

        self.fetch.side_effect = conflict
        self.save(plan, 409, True)
        self.assertEqual(self.old.read_bytes(), b"changed during transfer")

    def test_ambiguous_mapping_symlinks_and_unavailable_files(self):
        server_path = "/server/movies/" + self.video.name
        self.assertEqual(local_video(server_path, "MOV"), self.video)
        other_root = self.root.parent / "second" / "movies"
        other_root.mkdir(parents=True)
        (other_root / self.video.name).write_bytes(b"other")
        self.media_roots["movie_path"].append(str(other_root))
        self.assertIsNone(local_video(server_path, "MOV"))
        self.assertEqual(local_video(str(self.video), "MOV"), self.video)
        self.old.symlink_to(self.other)
        self.call("preview", 409, candidate=self.candidate())
        self.video.unlink()
        self.video.symlink_to(self.other)
        self.assertIn("无法定位", self.call("list")["reason"])
        self.call("search", 409)

    def test_tv_pack_only_saves_the_selected_language_and_episode(self):
        self.target.update(kind="TV", season=1, episode=9)
        self.info.update(ParentIndexNumber=1, IndexNumber=9)
        self.media.server.film_episodes.return_value = {"Items": [self.info]}
        self.search.return_value = [dict(id=2, name="Demo S01E08"), dict(id=3, name="Demo S01E09")]
        self.downloads.return_value = [dict(filename="pack.zip", url="https://files.assrt.net/sub")]
        data = io.BytesIO()
        with zipfile.ZipFile(data, "w") as z:
            z.writestr("Demo.S01E08.chs.srt", b"wrong")
            z.writestr("dir/Demo.S01E09.chs.srt", self.content)
            z.writestr("dir/Demo.S01E09.cht.srt", self.content + b"other")
            z.writestr("other.txt", b"ignore")
        self.fetch.return_value = data.getvalue()
        results = self.call("search")["results"]
        self.assertEqual(len(results), 1)
        self.assertEqual(self.search.call_args.args[0]["episode_code"], "S01E09")
        options = self.call("preview", candidate=results[0]["candidate"])["options"]
        self.assertEqual([o["file"] for o in options], ["Demo.S01E09.chs.srt", "Demo.S01E09.cht.srt"])
        self.save(options[0], 409, episode=8)
        self.save(options[0])
        self.assertEqual(self.old.read_bytes(), self.content)
        self.assertEqual(len(list(self.root.glob("*.srt"))), 1)

    def test_member_failure_saves_only_the_confirmed_subtitle_from_its_parent(self):
        url = "https://file1.assrt.net/pack?token=private"
        self.downloads.return_value[0]["archive_url"] = url
        data = io.BytesIO()
        with zipfile.ZipFile(data, "w") as archive:
            archive.writestr("Demo.cht.srt", self.content + b"other")
            archive.writestr("pack/Demo.chs.srt", self.content)
        plan = self.plan()
        self.fetch.assert_not_called()
        self.fetch.side_effect = [SubtitleError("missing", 502), data.getvalue()]
        self.save(plan)
        self.assertEqual(self.fetch.call_args.args[0], url)
        self.assertEqual(self.old.read_bytes(), self.content)
        self.assertEqual(list(self.root.glob("*.srt")), [self.old])

    def test_malformed_payload_or_changed_provider_file_is_not_written(self):
        plan = self.plan()
        self.fetch.return_value = b"<html>unavailable</html>"
        self.save(plan, 422)
        self.downloads.return_value[0]["filename"] = "other.srt"
        self.save(plan, 409)
        self.assertFalse(self.old.exists())
        self.assertEqual(self.video.read_bytes(), b"video")

    def test_provider_offline_and_unconfigured(self):
        self.search.side_effect = AssrtError()
        self.call("search", 503)
        self.settings["server"] = "opensubtitles"
        self.assertIn("Assrt", self.call("list")["reason"])
        self.call("search", 409)
        self.db.film_rows.return_value = []
        self.call("list", 409)

    def test_provider_host_and_episode_matching(self):
        with self.assertRaises(SubtitleError):
            _fetch("https://invalid.example/file", None)
        self.assertTrue(_episode_matches("Title.S01E09.chs.srt", "S01E09"))
        self.assertFalse(_episode_matches("Title.S01E08.chs.srt", "S01E09", "Title.S01E09"))
        self.assertFalse(_episode_matches("Title.S02E09.chs.srt", "S01E09"))
        self.assertFalse(_episode_matches("Title.chs.srt", "S01E09"))
        self.assertTrue(_episode_matches("第1季第9集.chs.srt", "S01E09"))
        self.assertTrue(_episode_matches("09.chs.srt", "S01E09", "Show.S01"))
        self.assertFalse(_episode_matches("08.chs.srt", "S01E09", "Show.S01E09"))
        self.assertTrue(_episode_matches("Show_S01_E09.chs.srt", "S01E09"))


class JellyfinSubtitleTest(TestCase):
    def setUp(self):
        with patch.object(Jellyfin, "get_admin_user", return_value="admin"):
            self.client = Jellyfin({"host": "https://media.invalid/base/", "api_key": "test-key"})

    @patch("app.mediaserver.client.jellyfin.requests.get")
    def test_plugin_discovery_is_cached_and_search_never_writes(self, get):
        response = get.return_value
        response.status_code = 200
        response.json.return_value = [{"Name": "Open Subtitles", "Status": "Active"}]
        self.assertTrue(self.client.has_open_subtitles())
        self.assertTrue(self.client.has_open_subtitles())
        self.assertEqual(get.call_count, 1)
        response.json.return_value = []
        self.assertEqual(self.client.search_chinese_subtitles("episode-3"), [])
        self.assertEqual(get.call_args.args[0], "https://media.invalid/base/Items/episode-3/RemoteSearch/Subtitles/zho")
        self.assertNotIn("test-key", get.call_args.args[0])
        self.assertFalse(get.call_args.kwargs["allow_redirects"])
        self.assertIn("Authorization", get.call_args.kwargs["headers"])
        response.status_code = 503
        with self.assertRaises(RuntimeError):
            self.client.search_chinese_subtitles("episode-3")

    @patch("app.mediaserver.client.jellyfin.requests.get")
    def test_inactive_plugin_and_invalid_ids_are_not_requested(self, get):
        get.return_value.status_code = 200
        get.return_value.json.return_value = [{"Name": "Open Subtitles", "Status": "Disabled"}]
        self.assertFalse(self.client.has_open_subtitles())
        get.reset_mock()
        for value in ("../foo", "foo?url=bad", "http://example.com", ""):
            with self.assertRaises(ValueError):
                self.client.read_remote_subtitle(value, 8)
        get.assert_not_called()

    @patch("app.mediaserver.client.jellyfin.requests.get")
    def test_only_reads_stream_from_jellyfin_with_size_limit_and_no_redirect(self, get):
        response = get.return_value.__enter__.return_value
        response.status_code = 200
        response.iter_content.return_value = [b"test", b"data"]
        self.assertEqual(self.client.read_remote_subtitle("p_srt-zho-42", 8), b"testdata")
        self.assertEqual(get.call_args.args[0], "https://media.invalid/base/Providers/Subtitles/Subtitles/p_srt-zho-42")
        self.assertFalse(get.call_args.kwargs["allow_redirects"])
        with self.assertRaises(ValueError):
            self.client.read_remote_subtitle("p_srt-zho-42", 7)
        response.status_code = 302
        with self.assertRaises(RuntimeError):
            self.client.read_remote_subtitle("p_srt-zho-42", 8)


class AssrtEpisodeTest(TestCase):
    def test_missing_assrt_member_after_redirect_suggests_another_candidate(self):
        with patch("app.subtitle_candidates.requests.get") as get:
            first = SimpleNamespace(is_redirect=True, headers={"Location": "https://assrt.net/member"})
            missing = SimpleNamespace(is_redirect=False, status_code=404)
            get.return_value.__enter__.side_effect = [first, missing]
            with self.assertRaisesRegex(SubtitleError, "换一个候选") as error:
                _fetch("http://file1.assrt.net/link", None)
            self.assertEqual(error.exception.status, 502)
            self.assertEqual(get.call_count, 2)

    def test_assrt_file_links_are_upgraded_before_contact(self):
        with patch("app.subtitle_candidates.requests.get") as get:
            response = get.return_value.__enter__.return_value
            response.is_redirect = False
            response.status_code = 200
            response.iter_content.return_value = [b"subtitle"]
            self.assertEqual(_fetch("http://file0.assrt.net/a%20b?sig=x%2By", None), b"subtitle")
            self.assertEqual(get.call_args.args[0], "https://file0.assrt.net/a%20b?sig=x%2By")
            for host in ("file0.assrt.net.invalid", "user@file0.assrt.net", "file1.assrt.net:88", "other.assrt.net"):
                with self.assertRaises(SubtitleError):
                    _fetch(f"http://{host}/a", None)
            self.assertEqual(get.call_count, 1)

    def test_skip_unusable_archives_but_keep_exposed_members(self):
        api = Assrt("test")
        archive = {"filename": "demo.7z", "url": "https://file0.assrt.net/a"}
        member = {"f": "demo.srt", "url": "http://file1.assrt.net/b"}
        with patch.object(api, "search_subtitles", return_value=[{"id": 1}, {"id": 2}]), \
                patch.object(api, "get_subtitle_detail", side_effect=[[archive], [{**archive, "filelist": [member]}]]):
            rows = api.search_candidates({"name": "demo"}, downloadable_only=True)
        self.assertEqual([r["id"] for r in rows], [2])

    def test_transport_checks_download_origin_after_redirect(self):
        with patch("app.subtitle_candidates.requests.get") as get:
            response = get.return_value.__enter__.return_value
            response.is_redirect = True
            response.headers = {"Location": "https://invalid.example/file"}
            with self.assertRaises(SubtitleError):
                _fetch("https://files.assrt.net/sample.srt", None)
            self.assertEqual(get.call_count, 1)
            response.is_redirect = False
            response.status_code = 200
            response.iter_content.return_value = [b"one", b"two"]
            self.assertEqual(_fetch("https://files.assrt.net/sample.srt", None), b"onetwo")

    def test_filelist_after_eighth_episode_is_available_for_tv(self):
        request = SimpleNamespace(get_res=lambda **kw: SimpleNamespace(
            status_code=200, json=lambda: {"status": 0, "sub": {"subs": [{
                "id": 1, "sub_name": "Demo S01",
                "filelist": [{"f": f"Demo.S01E{n:02}.srt"} for n in range(1, 12)]
            }]}}
        ))
        api = Assrt("test", request=request, strict=True)
        self.assertEqual(len(api.search_candidates({"name": "Demo"})[0]["files"]), 8)
        self.assertIn("Demo.S01E09.srt", api.search_candidates({"name": "Demo", "episode_code": "S01E09"})[0]["files"])

    def test_failed_provider_is_distinct_from_no_results_in_new_workflow(self):
        request = SimpleNamespace(get_res=lambda **kw: None)
        with self.assertRaises(AssrtError):
            Assrt("test", request=request, strict=True).search_candidates({"name": "Example"})
        self.assertEqual(Assrt("test", request=request).search_candidates({"name": "Example"}), [])
