"""Directory imports, legacy movies and account boundaries in isolated SQLite databases."""
import json
import tempfile
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from pathlib import Path
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import patch

from sqlalchemy import create_engine
from sqlalchemy.orm import Session

from app.activity import ActivityLog, Task, media_fields
from app.activity_directory import backfill_directory_activity, directory_transferred
from app.activity_monitor import library_synced
from app.db.models import (Base, BaseMedia, DOWNLOADHISTORY, DOWNLOADMEDIAIDENTITY,
                           MEDIASYNCITEMS, SYSTEMDICT, TRANSFERHISTORY)
from app.utils.types import MediaType


class DirectoryActivityTest(TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        for dbname, base, module in (("user", Base, "app.activity"), ("media", BaseMedia, "app.db.media_db")):
            engine = create_engine("sqlite:///" + str(Path(folder.name) / (dbname + ".db")))
            self.addCleanup(engine.dispose)
            base.metadata.create_all(engine)
            mock = patch(module + "._Engine", engine)
            mock.start()
            self.addCleanup(mock.stop)
        self.library = engine
        self.store = ActivityLog()
        self.film = SimpleNamespace(type=MediaType.MOVIE, title="Arrival", year="2016", tmdb_id=42)
        self.source, self.target = "/in/release/movie.mkv", "/library/Arrival/movie.mkv"
        self.item = dict(type="Movie", tmdbid="42", id="movie", path="/remote/Arrival/movie.mkv")
        self.server = SimpleNamespace(server_type="Jellyfin")
        self.digest = "a" * 40
        config = patch("app.activity_directory.Config")
        config.start().return_value.get_config.return_value = {"media_server": "jellyfin"}
        self.addCleanup(config.stop)
        roots = patch("app.torrent_metadata._roots", {})
        roots.start()
        self.addCleanup(roots.stop)

    def feed(self, **kwargs):
        return self.store.inbox("admin", True, files=True, **kwargs)

    def transfer(self):
        directory_transferred(self.source, self.target, self.film)

    def test_parallel_notifications_and_rescans_do_not_claim_a_download(self):
        with ThreadPoolExecutor(max_workers=3) as workers:
            list(workers.map(lambda _: self.transfer(), range(3)))
        record, = self.feed()["items"]
        self.assertEqual((record["origin"], record["state"]), ("目录同步", "sorted"))
        self.assertEqual(record["files"], ["movie.mkv"])
        self.assertNotIn("/in/", json.dumps(record))
        self.assertFalse(self.store.inbox("admin", True)["items"])
        self.assertFalse(self.store.inbox("viewer", False, files=True)["items"])
        library_synced(self.server, [dict(self.item, path="/remote/Arrival/other.mkv"),
                                     dict(self.item, type="Series"), dict(self.item, tmdbid="43")])
        self.assertEqual(self.feed()["items"][0]["state"], "sorted")
        library_synced(self.server, [self.item])
        self.source = "/other/import.mkv"
        self.transfer()
        record, = self.feed()["items"]
        self.assertEqual([e["kind"] for e in record["events"]], ["ready", "sorted"])
        self.assertFalse(record["unread"] or record["watchable"])
        self.assertFalse(self.feed(tab="watchable")["items"])

    def test_new_version_is_independent_and_episodes_keep_their_number(self):
        self.transfer()
        self.source, self.target = "/in/alt.mkv", "/library/Arrival/alt.mkv"
        self.transfer()
        self.film.type = MediaType.TV
        self.source, self.target = "/in/show.mkv", "/tv/Show/Show.S01E03.mkv"
        self.film.get_season_episode_string = lambda: "S01"
        self.transfer()
        self.assertEqual(len(self.feed()["items"]), 2)
        self.film.get_season_episode_string = lambda: "S01 E03"
        self.transfer()
        episode, = self.feed(film=("TV", "42"))["items"]
        self.assertEqual(episode["episode"], "S01E03")
        library_synced(self.server, [self.item])
        rows = self.feed(film=("MOV", "42"))["items"]
        self.assertEqual({r["files"][0]: r["state"] for r in rows}, {"movie.mkv": "ready", "alt.mkv": "sorted"})

    def test_existing_personal_download_owns_parent_and_waits_for_completion(self):
        task = self.store.create("viewer", media_fields(self.film, False))
        self.store.observe(task, "running", "/in/release")
        self.transfer()
        library_synced(self.server, [self.item])
        self.assertFalse(self.feed()["items"])
        self.assertEqual(self.store.inbox("viewer", False)["items"][0]["state"], "running")
        self.store.observe(task, "complete", "/in/release")
        self.transfer()
        self.transfer()
        self.assertFalse(self.feed()["items"])
        self.assertFalse(self.store.inbox("viewer", False, tab="watchable")["items"])
        library_synced(self.server, [self.item])
        row, = self.store.inbox("viewer", False, tab="watchable")["items"]
        self.assertEqual(row["id"], task)
        self.assertEqual([e["kind"] for e in row["events"]].count("sorted"), 1)
        self.assertTrue(row["watchable"] and row["unread"])

    def test_save_only_and_ambiguous_owners_never_become_admin_imports(self):
        task = self.store.create("viewer", dict(media_fields(self.film, False), delivery="save"))
        self.store.observe(task, "complete", self.source)
        self.transfer()
        another = self.store.create("other", media_fields(self.film, False))
        self.store.observe(another, "complete", self.source)
        self.transfer()
        self.assertFalse(self.feed()["items"])
        for user in ("viewer", "other"):
            self.assertEqual(self.store.inbox(user, False)["items"][0]["state"], "complete")

    def test_live_hash_and_exact_library_file_are_both_required(self):
        with self.store.writer() as db:
            db.add(DOWNLOADMEDIAIDENTITY(DOWNLOAD_ID=self.digest, TYPE="MOV", TMDBID="42"))
        with patch("app.torrent_metadata.watch_matches", return_value={(self.source, self.digest)}):
            self.transfer()
        self.assertFalse(self.feed(tab="watchable")["items"])
        library_synced(self.server, [dict(self.item, path="/library/Arrival/alt.mkv")])
        self.assertFalse(self.feed(tab="watchable")["items"])
        library_synced(self.server, [self.item])
        row, = self.feed(tab="watchable")["items"]
        self.assertTrue(row["unread"] and row["directory"])
        self.assertEqual([e["kind"] for e in row["events"]], ["ready", "indexed", "sorted", "complete"])
        self.assertNotIn(self.digest, json.dumps(row))

    def test_hash_without_live_completion_is_not_evidence(self):
        with self.store.writer() as db:
            db.add(DOWNLOADMEDIAIDENTITY(DOWNLOAD_ID=self.digest, TYPE="MOV", TMDBID="42"))
        with patch("app.torrent_metadata._roots", {self.source: {self.digest}}), \
                patch("app.torrent_metadata.Config") as config, patch("app.downloader.Downloader") as dl:
            config.return_value.get_config.return_value = {"qbhost": "configured"}
            client = dl.return_value.activity_client.return_value
            client.get_torrents.return_value = ([], True)
            self.transfer()
            client.get_torrents.assert_called_once_with(ids=[self.digest])
        library_synced(self.server, [self.item])
        row, = self.feed()["items"]
        self.assertFalse(row["unread"] or row["watchable"])

    @staticmethod
    def stamp(day):
        return int(datetime(2026, 12, day, 12).timestamp())

    def legacy(self, mid, *, day=17, sent=8, server="Jellyfin", path=None, source="目录同步"):
        target = f"/library/Film{mid}/movie.mkv"
        with self.store.writer() as db:
            db.add(DOWNLOADHISTORY(TYPE="电影", TMDBID=str(mid), DATE=f"2026-12-{sent:02} 12:00:00"))
            db.add(TRANSFERHISTORY(SOURCE=source, TYPE="电影", TMDBID=mid, TITLE=f"Film{mid}",
                                   SOURCE_PATH="/original", SOURCE_FILENAME=f"{mid}.mkv",
                                   DEST_PATH=str(Path(target).parent), DEST_FILENAME="movie.mkv",
                                   DATE=f"2026-12-{day:02} 12:00:00"))
        with Session(self.library) as db, db.begin():
            db.add(MEDIASYNCITEMS(SERVER=server, ITEM_TYPE="Movie", TMDBID=str(mid), ITEM_ID=str(mid),
                                  PATH=path or target, DATE_CREATED=datetime.fromtimestamp(
                                      self.stamp(day) + 60).astimezone().isoformat()))

    def test_historical_scope_order_cursor_dedup_and_unread(self):
        for day in (15, 19):
            with patch("time.time", return_value=self.stamp(day)):
                self.store.create("admin", dict(media_fields(self.film, True), title=f"New{day}"))
        self.legacy(1)
        self.legacy(1)
        self.legacy(2, day=18)
        self.legacy(3, sent=16)
        self.legacy(4, day=14)
        self.legacy(5, path="/different/Film5/other.mkv")
        self.legacy(6, server="Emby")
        self.legacy(7, source="手动整理")
        self.legacy(8)
        with self.store.writer() as db:
            db.add(Task(owner="another", created=self.stamp(16), source="/original/8.mkv", media="{}"))
        self.assertEqual(backfill_directory_activity(), 2)
        self.assertEqual(backfill_directory_activity(), 0)
        page = self.feed(limit=2)
        self.assertTrue(page["more"])
        self.assertEqual(page["unread"], 2)
        new, second = page["items"]
        first, old = self.feed(limit=2, before=second["revision"])["items"]
        self.assertEqual([r["title"] for r in (new, second, first, old)], ["New19", "Film2", "Film1", "New15"])
        self.assertFalse(first["unread"] or second["unread"] or self.feed(tab="watchable")["items"])
        self.assertEqual([(e["kind"], e["time"]) for e in first["events"]],
                         [("ready", self.stamp(17) + 60), ("sorted", self.stamp(17))])
        self.assertFalse(self.feed(film=("MOV", "1"), history=True)["history"])
        with self.store.writer() as db:
            db.query(SYSTEMDICT).filter_by(TYPE="activity").delete()
        self.assertEqual(backfill_directory_activity(), 0)

    def test_ambiguous_library_item_is_not_imported(self):
        with patch("time.time", return_value=self.stamp(15)):
            self.store.create("admin", media_fields(self.film, False))
        self.legacy(42)
        with Session(self.library) as db, db.begin():
            db.add(MEDIASYNCITEMS(SERVER="Jellyfin", ITEM_TYPE="Movie", TMDBID="42",
                                  ITEM_ID="other", PATH="/second/Film42/movie.mkv",
                                  DATE_CREATED="2026-12-17T04:00:00Z"))
        self.assertEqual(backfill_directory_activity(), 0)
        self.assertFalse([r for r in self.feed()["items"] if r.get("directory")])

    def test_missing_snapshot_can_retry_and_early_index_does_not_claim_playback(self):
        with patch("time.time", return_value=self.stamp(15)):
            self.store.create("admin", media_fields(self.film, False))
        self.legacy(42, server="Emby")
        self.assertEqual(backfill_directory_activity(), 0)
        with Session(self.library) as db, db.begin():
            db.add(MEDIASYNCITEMS(SERVER="Jellyfin", ITEM_TYPE="Movie", TMDBID="42",
                                  ITEM_ID="42", PATH="/remote/Film42/movie.mkv",
                                  DATE_CREATED=datetime.fromtimestamp(self.stamp(17) - 60).astimezone().isoformat()))
        self.assertEqual(backfill_directory_activity(), 1)
        record = self.feed()["items"][0]
        self.assertEqual(record["events"][0]["time"], self.stamp(17))
        self.assertFalse(record["watchable"] or record["unread"])
