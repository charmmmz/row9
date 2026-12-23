"""CloudDrive2 mount contract. No cloud credentials or video contents are needed."""

import json
import tempfile
from pathlib import Path
from unittest import TestCase
from unittest.mock import Mock, patch
from xml.etree import ElementTree

from sqlalchemy import create_engine
from sqlalchemy.orm import scoped_session, sessionmaker

from app.db.media_db import MediaDb
from app.db.models import BaseMedia
from app.media.tmdbv3api.as_obj import AsObj
from app.mediaserver import MediaServer
from app.mediaserver.client.clouddrive import CloudDrive, check_mount
from app.utils.types import MediaServerType
from web.backend import studio, studio_checks
from web.backend.film_detail import holdings
from web.backend.library import shelf
from web.backend.user import User
from web.main import App


class MountedLibraryTest(TestCase):
    def mock(self, name, *args):
        scope = patch(name, *args)
        self.addCleanup(scope.stop)
        return scope.start()

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.movies = self.home / "Movies"
        self.tv = self.home / "TV"
        self.movies.mkdir()
        self.movie = self.movies / "Forrest Gump (1994).mkv"
        self.movie.write_bytes(b"original")
        self.season = self.tv / "Mr. Robot (2015)" / "Season 01"
        self.season.mkdir(parents=True)
        for number in (1, 2):
            (self.season / f"S01E0{number}.mkv").write_bytes(b"episode")
        self.config = {"movie_path": [str(self.movies)], "tv_path": [str(self.tv)]}
        engine = create_engine("sqlite://")
        self.addCleanup(engine.dispose)
        BaseMedia.metadata.create_all(engine)
        session = scoped_session(sessionmaker(bind=engine))
        self.addCleanup(session.remove)
        self.mock("app.db.media_db._Session", session)
        self.mock("app.db.media_db._Engine", engine)
        self.mock("app.activity_monitor.library_synced")
        self.mock("app.subtitle_index.library_synced")
        self.server = CloudDrive(self.config)
        self.service = object.__new__(type(MediaServer()))
        self.service._server = self.server
        self.service._server_type = MediaServerType.CLOUDDRIVE
        self.service.progress = Mock()
        self.service.mediadb = self.db = MediaDb()
        self.mock("web.backend.film_detail.MediaServer").return_value = self.service
        self.media = self.mock("app.mediaserver.client.clouddrive.Media").return_value
        self.media.tmdb.language = "en-US"
        self.film = AsObj(id=13, title="Forrest Gump", release_date="1994-07-06", poster_path="/poster.jpg",
                          backdrop_path="/backdrop.jpg", images={"logos": [{"file_path": "/logo.png"}]})
        self.show = AsObj(id=62560, name="Mr. Robot", first_air_date="2015-06-24")
        self.media.search.identity_candidates.side_effect = lambda title, tv, year: ([self.show if tv else self.film], True)
        self.media.get_tmdb_info.side_effect = lambda kind, mid, **kw: self.film if mid == "13" else self.show
        self.media.get_tmdb_tv_season_detail.return_value = AsObj(
            id=10001, episodes=[{"episode_number": n, "name": str(n), "id": 12344 + n} for n in (1, 2)])
        self.media.get_tmdb_directors_actors.return_value = ([], [])
        self.mock("app.media.scraper.Media").return_value = self.media
        self.art = self.mock("app.media.cloud_sidecars.tmdb_cache").return_value.image
        self.art.side_effect = lambda url: ("image/png" if url.endswith(".png") else "image/jpeg", b"artwork")

    def scan(self, write=False):
        return self.service.sync_mediaserver(include_specs=True, export_mount=self.server if write else None)

    def rows(self):
        return self.db.shelf_rows("CloudDrive", ["Movie", "Series"])

    def test_scan_shelf_and_episode_details_without_streaming_or_writing(self):
        (self.movies / "movie.strm").write_text("ignored")
        (self.movies / "sample.mkv").write_bytes(b"skip")
        (self.movies / "other.mkv").symlink_to(self.movie)
        with patch.object(Path, "open", side_effect=AssertionError("must not open video")):
            self.assertEqual(self.scan()["added_count"], 2)
        self.assertEqual(self.media.search.identity_candidates.call_count, 2)
        self.assertEqual(self.scan()["unchanged_count"], 2)
        self.assertEqual(self.media.search.identity_candidates.call_count, 2)
        self.assertFalse(list(self.home.rglob("*.nfo")))
        self.art.assert_not_called()
        view = shelf(self.rows(), "CloudDrive", ["Movie"])
        self.assertNotIn(str(self.home), json.dumps(view))
        movies = {x["tmdbid"]: x for x in view["items"]}
        self.assertTrue(movies["13"]["image"].endswith("/poster.jpg"))
        self.assertEqual(movies["62560"]["seasons"], {1: 2})
        with patch("web.backend.film_detail.local_video", side_effect=AssertionError("no media probe")):
            movie = holdings("MOV", "13", None, None, False, ["Movie"])
            show = holdings("TV", "62560", None, 1, False, ["Series"])
        self.assertNotIn(str(self.home), json.dumps([movie, show]))
        self.assertEqual(movie["versions"][0]["file"], self.movie.name)
        self.assertEqual(movie["url"], "")
        self.assertEqual(set(show["episodes"]), {"1", "2"})
        self.assertNotIn("stream_probe", show["episodes"]["1"][0])
        (self.season / "S01E03.mkv").write_bytes(b"next")
        self.assertEqual(self.scan()["updated_count"], 1)
        self.assertEqual(self.media.search.identity_candidates.call_count, 2)
        self.media.tmdb.language = "zh-CN"
        self.scan()
        self.assertEqual(self.media.search.identity_candidates.call_count, 4)

    def test_disconnect_or_empty_root_does_not_purge_or_export(self):
        self.scan()
        self.tv.rename(self.home / "offline")
        self.assertIsNone(self.scan(True))
        self.tv.mkdir()
        self.assertIsNone(self.scan(True))
        self.assertEqual(len(self.rows()), 2)
        self.assertFalse(list(self.home.rglob("*.nfo")))

    def test_only_authorized_interval_job_automatically_writes_missing_files(self):
        for value in (False, "false"):
            self.config["auto_writeback"] = value
            self.assertEqual(self.service.sync_mediaserver(scheduled=True)["total_count"], 2)
        self.config["auto_writeback"] = True
        self.scan()  # A reader's sync, an activity refresh or the first-run backfill.
        self.assertFalse(list(self.home.rglob("*.nfo")))
        self.art.assert_not_called()

        self.service.sync_mediaserver(scheduled=True)
        self.assertEqual(self.server.last_export, {"written": 7, "skipped": 0, "failed": 0})
        self.assertTrue((self.season / "S01E02.nfo").exists())
        self.movie.with_suffix(".nfo").write_bytes(b"hand edited")
        self.movie.with_suffix(".jpg").unlink()
        self.service.sync_mediaserver(scheduled=True)
        self.assertEqual(self.server.last_export["written"], 1)
        self.assertEqual(self.movie.with_suffix(".nfo").read_bytes(), b"hand edited")
        self.assertEqual(self.movie.with_suffix(".jpg").read_bytes(), b"artwork")
        self.config["auto_writeback"] = False
        self.movie.with_suffix(".jpg").unlink()
        self.service.sync_mediaserver(scheduled=True)
        self.assertFalse(self.movie.with_suffix(".jpg").exists())

    def test_lookup_error_preserves_catalog_and_does_not_expose_request_url(self):
        self.scan()
        (self.movies / "Dune (2021).mkv").write_bytes(b"example")
        self.media.search.identity_candidates.side_effect = OSError("server?api_key=private")
        with patch("app.mediaserver.media_server.log.error") as error:
            self.assertIsNone(self.scan(True))
        self.assertNotIn("private", str(error.call_args))
        self.assertEqual(len(self.rows()), 2)
        self.assertFalse(list(self.home.rglob("*.nfo")))

    def test_admin_export_only_creates_missing_sidecars_and_uses_episode_id(self):
        self.movie.with_suffix(".jpg").write_bytes(b"my poster")
        self.assertEqual(self.scan(True)["total_count"], 2)
        self.assertEqual(self.server.last_export["failed"], 0)
        self.assertEqual(self.movie.read_bytes(), b"original")
        self.assertEqual(self.movie.with_suffix(".jpg").read_bytes(), b"my poster")
        self.assertEqual(self.movie.with_name("Forrest Gump (1994)-fanart.jpg").read_bytes(), b"artwork")
        self.assertEqual(self.movie.with_name("Forrest Gump (1994)-logo.png").read_bytes(), b"artwork")
        for path, mid in [(self.movie.with_suffix(".nfo"), "13"), (self.season.parent / "tvshow.nfo", "62560"),
                          (self.season / "S01E01.nfo", "12345"), (self.season / "S01E02.nfo", "12346")]:
            node = ElementTree.parse(path)
            self.assertEqual(node.findtext("tmdbid"), mid)
            self.assertEqual(node.findtext("uniqueid[@type='tmdb']"), mid)
        self.media.get_tmdb_tv_season_detail.assert_called_once_with("62560", 1)
        self.movie.with_suffix(".nfo").write_text("manual edit")
        self.scan(True)
        self.assertEqual(self.server.last_export["written"], 0)
        self.assertEqual(self.movie.with_suffix(".nfo").read_text(), "manual edit")

    def test_ambiguous_results_never_write_or_pick_the_first(self):
        self.media.search.identity_candidates.side_effect = None
        self.media.search.identity_candidates.return_value = (
            [self.film, AsObj(id=88, title="Forrest Gump", release_date="1994-01-01")], True)
        self.scan(True)
        self.assertTrue(all(not r.TMDBID for r in self.rows()))
        self.assertFalse(list(self.home.rglob("*.nfo")))
        self.assertEqual(self.server.last_export["skipped"], 2)

    def test_explicit_tmdb_id_on_folder_and_conflicting_file_tags(self):
        self.config.pop("tv_path")
        directory = self.movies / "阿甘正传 {tmdb-13}"
        directory.mkdir()
        self.movie.rename(directory / "movie.mkv")
        (directory / "Other [tmdbid-21].mp4").write_bytes(b"conflict")
        self.assertEqual(self.scan(True)["added_count"], 2)
        self.media.search.identity_candidates.assert_not_called()
        self.assertEqual(ElementTree.parse(directory / "movie.nfo").findtext("tmdbid"), "13")
        self.assertEqual(self.server.last_export["skipped"], 1)
        self.assertFalse((directory / "Other [tmdbid-21].nfo").exists())

    def test_image_error_does_not_block_other_art_or_episode_files(self):
        self.art.side_effect = lambda url: None if url.endswith("poster.jpg") else ("image/jpeg", b"test")
        self.scan(True)
        self.assertEqual(self.server.last_export["failed"], 1)
        self.assertFalse(self.movie.with_suffix(".jpg").exists())
        self.assertTrue(self.movie.with_name("Forrest Gump (1994)-fanart.jpg").is_file())
        self.assertTrue((self.season / "S01E01.nfo").is_file())

    def test_change_during_export_stops_before_writing(self):
        def change(*args, **kwargs):
            self.service._server = CloudDrive(self.config)
            return self.film

        self.media.get_tmdb_info.side_effect = change
        self.assertIsNone(self.scan(True))
        self.assertFalse(list(self.home.rglob("*.nfo")))

    def test_replaced_video_and_symlinked_sidecars_are_not_written(self):
        self.config.pop("tv_path")
        target = self.home / "outside.nfo"
        self.movie.with_suffix(".nfo").symlink_to(target)
        self.scan(True)
        self.assertFalse(target.exists())
        self.movie.with_suffix(".nfo").unlink()

        def replace(*args, **kwargs):
            self.movie.write_bytes(b"new version")
            return self.film

        self.media.get_tmdb_info.side_effect = replace
        self.scan(True)
        self.assertEqual(self.server.last_export["failed"], 1)
        self.assertFalse(self.movie.with_suffix(".nfo").exists())

    def test_mount_settings_check_is_read_only(self):
        cfg = {"media": {"media_server": "jellyfin"}}
        with App.app_context():
            card = next(c for c in studio.config_list("mediaserver", cfg) if c["id"] == "clouddrive")
        changes = {"clouddrive.movie_path": str(self.movies), "media.media_server": "clouddrive"}
        draft = studio.config_changes("mediaserver", card, {"changes": changes})
        self.assertEqual(draft["clouddrive.movie_path"], [str(self.movies)])
        self.assertIn("可读取", studio_checks.service(card, cfg, draft)["message"])
        self.assertFalse(card["values"]["clouddrive.auto_writeback"])
        changes["clouddrive.auto_writeback"] = True
        enabled = studio.config_changes("mediaserver", card, {"changes": changes})
        with patch("app.mediaserver.client.clouddrive.os.access", return_value=False):
            with self.assertRaisesRegex(studio_checks.ManagementError, "不可写"):
                studio_checks.service(card, cfg, enabled)
            self.assertIn("可读取", studio_checks.service(card, cfg, draft)["message"])
        self.assertIn("没有创建文件", studio_checks.service(card, cfg, enabled)["message"])
        self.assertEqual(cfg, {"media": {"media_server": "jellyfin"}})
        self.assertEqual(list(self.movies.iterdir()), [self.movie])
        self.media.search.identity_candidates.assert_not_called()

    def test_reject_overlap_and_symlinked_roots(self):
        link = self.home / "link"
        link.symlink_to(self.movies)
        for config in ({}, {"movie_path": ["/"]}, {"tv_path": [str(link)]},
                       {"movie_path": str(self.home), "tv_path": str(self.tv)}):
            with self.assertRaises(ValueError):
                check_mount(config)

    def test_readers_cannot_write_and_mount_change_cancels_export(self):
        self.config["auto_writeback"] = True
        client = App.test_client()
        user = User({"id": 5, "name": "reader", "account_key": "reader", "pris": "我的媒体库"})
        users = self.mock("web.main.User").return_value
        users.get.return_value = users.get_user.return_value = user
        with client.session_transaction() as sess:
            sess["_user_id"], sess["account_key"], sess["_ui_csrf"] = user.id, "reader", "csrf"
        self.mock("web.ui.MediaServer").return_value = self.service
        self.mock("web.ui.ProgressHelper").return_value.get_process.return_value = {}
        starter = self.mock("web.ui._start_sync")

        def submit(**body):
            return client.post("/api/web/library/sync", json=body, headers={"X-UI-CSRF": "csrf"}).status_code

        self.assertNotIn("auto_writeback", client.get("/api/web/library/sync").get_json())
        self.assertEqual(submit(export_missing=True), 403)
        starter.assert_not_called()
        self.assertEqual(submit(), 202)
        starter.assert_called_once_with(True)
        user.id = 0
        self.assertTrue(client.get("/api/web/library/sync").get_json()["auto_writeback"])
        self.assertEqual(submit(export_missing=True), 202)
        starter.assert_called_with(True, self.server)
        self.service._server = CloudDrive(self.config)
        self.assertIsNone(self.scan(True))
        self.assertFalse(list(self.home.rglob("*.nfo")))
