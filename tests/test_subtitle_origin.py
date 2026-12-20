"""Search by release basename without mixing library copies or sending paths to providers."""
import json
import os
import tempfile
from pathlib import Path
from unittest import TestCase
from unittest.mock import patch

from sqlalchemy import create_engine
from sqlalchemy.orm import Session

from app.db.models import TRANSFERHISTORY as Transfer
from app.helper.assrt import Assrt
from app.subtitle_candidates import describe, search_sources
from app.subtitle_origin import original_filename


class OriginalNameTest(TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.video = self.root / "Film (2020) - 2160p.mkv"
        self.video.write_bytes(b"movie")
        self.downloads = self.root / "downloads"
        self.downloads.mkdir()
        self.engine = create_engine("sqlite://")
        self.addCleanup(self.engine.dispose)
        Transfer.__table__.create(self.engine)
        engine = patch("app.subtitle_origin._Engine", self.engine)
        engine.start()
        self.addCleanup(engine.stop)
        config = patch("app.subtitle_origin.Config")
        config.start().return_value.get_config_path.return_value = str(self.root)
        self.addCleanup(config.stop)
        self.release = "Film.2019.2160p.UHD.BluRay.x265-Group.mkv"

    def add(self, name, target=None, **changes):
        target = target or self.video
        fields = dict(SOURCE_FILENAME=name, SOURCE_PATH=str(self.downloads), MODE="硬链接",
                      DEST_PATH=str(target.parent), DEST_FILENAME=target.name, TYPE="电影", TMDBID=12)
        fields.update(changes)
        with Session(self.engine) as db, db.begin():
            row = Transfer(**fields)
            db.add(row)
            db.flush()
            return row.ID

    def original(self):
        return original_filename(self.video, "MOV", 12)

    def test_hard_link_disambiguates_replacements_and_ignores_wrong_volume(self):
        self.add("Wrong.mkv", self.root / "other" / self.video.name)
        self.add("WrongKind.mkv", TYPE="电视剧")
        self.add("WrongId.mkv", TMDBID=13)
        self.add("Stale.mkv")
        (self.downloads / "Stale.mkv").write_bytes(b"different")
        self.assertIsNone(self.original())
        self.add(self.release)
        self.assertEqual(self.original(), self.release)
        self.add("Old.Name.mkv")
        self.assertIsNone(self.original())
        os.link(self.video, self.downloads / self.release)
        self.assertEqual(self.original(), self.release)
        self.assertIsNone(original_filename(self.video.with_name("Other.mkv"), "MOV", 12))

    def test_migration_requires_source_destination_and_current_path(self):
        old = self.root / "old" / "Film.4K.mkv"
        key = self.add(self.release, old)
        entry = dict(id=key, source=str(self.downloads / self.release), destination=str(old),
                     jellyfin=["/movies/" + self.video.name], jellyfin_host=["/nas/" + self.video.name],
                     link_counts=[2])
        audit = self.root / "transfer-history-paths.json"
        def write(**overrides):
            audit.write_text(json.dumps(dict(mounts={"/nas": str(self.root)}, records=[{**entry, **overrides}])))
        self.assertIsNone(self.original())
        write()
        self.assertEqual(self.original(), self.release)
        for change in (dict(source="/wrong/source"), dict(destination="/wrong/destination"),
                       dict(jellyfin_host=["/nas/other/" + self.video.name])):
            write(**change)
            self.assertIsNone(self.original())

    def test_invalid_and_duplicate_names_are_not_queries(self):
        for name in (self.video.name, "../secret.mkv", "/private/a.mkv", "folder\\movie.mkv",
                     "file?token=abc.mkv", "release.srt", "folder", "a\nb.mkv"):
            self.add(name)
        self.assertIsNone(self.original())

    def test_queries_prioritize_original_and_preserve_automatic_download_behaviour(self):
        item = {"title": "Film", "name": "Film", "year": "2020", "file": str(self.video),
                "original_file": str(self.downloads / self.release)}
        queries = Assrt._Assrt__search_queries
        self.assertEqual(queries(item, merge=True),
                         [(Path(self.release).stem, True), (self.video.stem, True), ("Film 2020", False)])
        self.assertNotIn((Path(self.release).stem, True), queries(item))
        self.assertEqual(queries({**item, "file": None, "year": None}, merge=True), [("Film", False)])
        self.assertEqual(len(queries({**item, "original_file": self.video.name.upper()}, merge=True)), 2)

    def test_filename_agreement_is_distinct_from_hash_and_frame_rate(self):
        class Provider:
            partial = False
            source = "assrt"
            def search(provider, item):
                def row(name, rate=""):
                    return {**describe({"name": name, "language": "简体中文"}, self.video.name, self.release),
                            "rate": rate}
                return [("other", row("Film.2160p.BluRay.Other.mkv")), ("exact", row(self.release)),
                        ("drift", row(self.release, "25 fps"))]

        results, _ = search_sources({"assrt": Provider()}, {"video_rate": 23.976})
        self.assertEqual(results[0][0], "exact")
        by_id = dict(results)
        self.assertTrue(by_id["exact"]["filename_match"])
        self.assertFalse(by_id["exact"]["hash_match"])
        self.assertTrue(by_id["other"]["match"])
        self.assertFalse(by_id["other"]["filename_match"])
        self.assertTrue(by_id["drift"]["rate_mismatch"])
        self.assertFalse(by_id["drift"]["filename_match"] or by_id["drift"]["match"])
