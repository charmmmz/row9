"""Real task records and recognition parser. Downloader and TMDB calls stay local."""
import base64
import json
import time
from unittest.mock import patch

from bencode import bencode
from sqlalchemy.orm import Session

from app import torrent_metadata as metadata
from app.activity import Task, hash_media
from app.activity_monitor import collection_identities, transfer_identity
from app.db.models import DOWNLOADMEDIAIDENTITY, DownloadFileIdentity, DownloadOrder
from app.media.tmdbv3api.objs.search import Search
from app.torrent_metadata import QB, TR, scan_client
from app.torrent_recognition import Hint, resolve, video_members
from tests.test_activity_review import ReviewFixture
from web.backend.download_manager import associations


def movie(mid=42, title="Arrival", year="2016"):
    return dict(id=mid, title=title, original_title=title, release_date=year + "-01-01",
                poster_path="/poster.jpg", backdrop_path="/scene.jpg")


class MetadataTest(ReviewFixture):
    def setUp(self):
        super().setUp()
        self.user.pris += ",下载管理"
        self.dl = self.mock("web.ui.Downloader").return_value
        self.api = self.dl.activity_client.return_value
        self.api.get_replace_path.side_effect = lambda path: path
        self.row = dict(hash="b" * 40, name="Arrival.2016", added_on=int(time.time()),
                        state="downloading", size=5, progress=0.05, content_path=str(self.source))
        self.api.get_torrents.return_value = ([self.row], False)
        self.api.get_files.return_value = [dict(name="Arrival.2016.1080p.mkv", size=5)]
        self.search = self.dl.media.search
        self.search.identity_candidates.return_value = ([movie()], True)
        self.dl.media.get_tmdb_info.return_value = movie()
        for name in ("_due", "_roots"):
            p = patch.object(metadata, name, {})
            p.start()
            self.addCleanup(p.stop)

    def scan(self, kind=QB):
        scan_client(self.store, self.api, kind, self.search)

    def saved(self):
        with Session(self.engine) as db:
            return hash_media(db, self.row["hash"])

    def issues(self):
        response = self.client.get("/api/web/activity?tab=issues")
        self.assertEqual(response.status_code, 200)
        self.assertNotIn("_torrent", response.text)
        self.assertNotIn(self.row["hash"], response.text)
        return response.json["items"]

    def test_direct_magnet_waits_for_manifest_and_links_before_completion(self):
        self.row.update(state="metaDL", name="Dune.1984")
        self.scan()
        self.row.update(state="queuedDL", size=0)
        self.scan()
        self.api.get_files.assert_not_called()
        self.row.update(state="downloading", size=5, name="Arrival.2016")
        self.api.get_files.return_value = []
        self.scan()
        self.search.identity_candidates.assert_not_called()
        self.assertFalse(self.saved())
        self.assertFalse(self.issues())
        self.api.get_files.return_value = [dict(name="Arrival.2016/movie.mkv", size=5),
                                           dict(name="Arrival.2016/Sample/sample.mp4", size=2)]
        metadata._due.clear()
        with patch("app.downloader.Downloader", return_value=self.dl), patch("app.torrent_metadata.Config") as cfg:
            cfg.return_value.get_config.return_value = {"qbhost": "configured"}
            metadata.scan_download_metadata()
            self.assertEqual(transfer_identity(self.source)[1:], ("MOV", "42"))
            self.assertFalse(metadata.watch_matches({str(self.source)}))
            self.row.update(state="uploading", progress=1)
            self.assertEqual(transfer_identity(self.source)[1:], ("MOV", "42"))
            self.assertIsNone(transfer_identity(self.side))
        self.assertEqual(self.saved()["tmdbid"], "42")
        self.search.identity_candidates.assert_called_once_with("Arrival", False, "2016")
        digest = self.row["hash"]
        view = associations(self.store, "viewer", False, QB, [{"id": digest}], True)[digest]
        self.assertEqual(view["year"], "2016")
        self.assertEqual((view["type"], view["tmdbid"]), ("MOV", "42"))
        self.assertFalse(associations(self.store, "viewer", False, QB, [{"id": digest}], False))
        self.assertTrue(view["image"].endswith("/poster.jpg"))
        self.assertNotIn("activity", view)
        self.assertEqual(transfer_identity(self.source, digest)[1:], ("MOV", "42"))
        metadata._due.clear()
        self.scan()
        with Session(self.engine) as db:
            self.assertEqual(db.query(DOWNLOADMEDIAIDENTITY).count(), 1)
            self.assertEqual(db.query(Task).count(), 0)
        self.assertEqual(self.search.identity_candidates.call_count, 1)
        self.api.add_torrent.assert_not_called()

    def add_manual(self, source):
        self.mock("web.backend.download_manager._profiles").return_value = ({"a": (QB, {}, "QB")}, "a")
        self.mock("web.backend.download_manager._locations").return_value = [
            ({"id": "disk", "label": "测试盘", "free": 100}, str(self.download), str(self.download))
        ]
        self.api.get_torrents.return_value = ([], False)
        data = dict(source, disk="disk", paused=True)
        for action in ("review-add", "add"):
            r = self.client.post("/api/web/downloads/manager/" + action, json=data, headers={"X-UI-CSRF": "test"})
            self.assertEqual(r.status_code, 200, r.text)
            if action == "review-add":
                data["ticket"] = r.json["ticket"]
        self.row.update(hash=r.json["id"], state="pausedDL")
        self.api.get_torrents.return_value = ([self.row], False)
        return r.json["activity"]

    def test_manual_magnet_enriches_activity_without_changing_order_or_controls(self):
        rid = self.add_manual(dict(magnet="magnet:?xt=urn:btih:" + self.row["hash"]))
        self.scan()
        with Session(self.engine) as db:
            task = db.get(Task, rid)
            media = json.loads(task.media)
            order = db.query(DownloadOrder).one()
            self.assertEqual(task.owner, self.user.account_key)
            self.assertEqual((task.state, media["delivery"], media["tmdbid"]), ("submitted", "save", "42"))
            self.assertEqual(order.directory, self.api.add_torrent.call_args.kwargs["download_dir"])
            self.assertEqual(json.loads(order.options)["method"], "save")
        self.assertEqual(self.client.get("/api/web/activity?item=" + str(rid)).json["items"][0]["title"], "Arrival")
        self.api.start_torrents.assert_not_called()
        self.api.stop_torrents.assert_not_called()
        self.api.add_torrent.assert_called_once()

    def test_manual_torrent_review_is_personal_and_confirmable_on_mobile(self):
        raw = bencode({"info": {"name": "Arrival.mkv", "length": 5, "pieces": b"a" * 20, "piece length": 16}})
        rid = self.add_manual(dict(torrent=base64.b64encode(raw).decode()))
        self.search.identity_candidates.return_value = ([], True)
        self.scan()
        review, = self.issues()
        self.assertEqual(review["torrentChoices"], [])
        self.assertFalse(self.store.inbox("someone-else", True, downloads=True)["items"])
        self.assertFalse(metadata.confirm_metadata(self.store, self.dl, "other", True,
                                                  review["id"], review["revision"], "MOV", "42"))
        with patch("web.security.token_user", return_value=self.user):
            r = self.client.post("/api/v1/mobile/companion/activity/identify",
                                 headers={"Authorization": "personal-test"},
                                 json=dict(id=review["id"], revision=review["revision"], type="MOV", tmdbid="42"))
        self.assertEqual(r.status_code, 200, r.text)
        self.assertFalse(self.issues())
        item, = self.store.inbox(self.user.account_key, False, item_id=rid)["items"]
        self.assertEqual((item["tmdbid"], item["delivery"]), ("42", "save"))

    def test_uncertain_match_not_guessed_no_leak_and_stale_confirmation_rejected(self):
        self.row["name"] = "Dune"
        self.api.get_files.return_value = [dict(name="private/Dune.mkv", size=11)]
        self.search.identity_candidates.return_value = ([movie(1, "Dune", "1984"), movie(2, "Dune", "2021")], True)
        self.scan()
        metadata._due.clear()
        self.scan()
        review, = self.issues()
        self.assertNotIn("private/", str(review))
        self.assertEqual(review["title"], "Dune")
        self.assertIn("Dune.mkv", review["events"][0]["detail"])
        self.assertNotIn("review", review)
        self.assertEqual([x["year"] for x in review["torrentChoices"]], ["1984", "2021"])
        self.assertFalse(self.store.inbox("a", False, downloads=True)["items"])
        self.assertFalse(self.store.inbox("a", True, downloads=False)["items"])
        self.assertFalse(self.saved())
        url = "/api/web/activity/identify"
        data = dict(id=review["id"], revision=review["revision"], type="MOV", tmdbid="2")
        headers = {"X-UI-CSRF": "test"}
        self.assertEqual(self.client.post(url, json=data).status_code, 403)
        self.assertEqual(self.client.post(url, json=dict(data, tmdbid="0"), headers=headers).status_code, 400)
        self.dl.media.get_tmdb_info.return_value = movie(2, "Dune", "2021")
        self.api.get_files.return_value[0]["size"] = 12
        self.assertEqual(self.client.post(url, json=data, headers=headers).status_code, 409)
        self.assertFalse(self.saved())
        self.api.get_files.return_value[0]["size"] = 11
        self.assertEqual(self.client.post(url, json=data, headers=headers).status_code, 200)
        self.assertEqual(self.client.post(url, json=data, headers=headers).status_code, 409)
        self.assertEqual(self.saved()["tmdbid"], "2")
        self.assertFalse(self.issues())

    def test_tmdb_outage_retries_without_inbox_noise(self):
        self.search.identity_candidates.side_effect = [TimeoutError(), ([movie()], True)]
        with patch("app.torrent_metadata.time.monotonic", return_value=50) as now:
            self.scan()
            self.scan()
            self.assertFalse(self.saved())
            self.assertFalse(self.issues())
            self.assertEqual(self.search.identity_candidates.call_count, 1)
            now.return_value = 81
            self.scan()
        self.assertEqual(self.saved()["tmdbid"], "42")

    def test_removed_or_replaced_during_lookup_cannot_write(self):
        def replace(*args):
            self.row["added_on"] += 100
            return [movie()], True
        self.search.identity_candidates.side_effect = replace
        self.scan()
        self.assertFalse(self.saved())
        self.search.identity_candidates.side_effect = None
        self.search.identity_candidates.return_value = ([], True)
        self.scan()
        self.assertEqual(len(self.issues()), 1)
        self.api.get_torrents.return_value = ([], False)
        self.scan()
        self.assertFalse(self.issues())

    def test_existing_and_concurrent_corrections_win(self):
        def correct(*args):
            with self.store.writer() as db:
                db.add(DOWNLOADMEDIAIDENTITY(DOWNLOAD_ID=self.row["hash"].upper(), TYPE="MOV", TMDBID="88"))
            return [movie()], True
        self.search.identity_candidates.side_effect = correct
        self.scan()
        metadata._due.clear()
        self.scan()
        self.assertEqual(self.saved()["tmdbid"], "88")
        self.search.identity_candidates.assert_called_once()

    def test_one_series_is_one_association(self):
        self.row["name"] = "Doctor.Who.S01"
        self.api.get_files.return_value = [dict(name=f"Doctor.Who.S01/E0{i}.mkv", size=i) for i in range(1, 4)]
        self.search.identity_candidates.return_value = ([dict(id=66, name="Doctor Who")], True)
        self.scan()
        self.assertEqual(transfer_identity(self.download, self.row["hash"])[1:], ("TV", "66"))
        self.search.identity_candidates.assert_called_once_with("Doctor Who", True, "")

    def test_disc_stream_numbers_are_not_episodes(self):
        self.api.get_files.return_value = [dict(name=f"Arrival.2016/BDMV/STREAM/0000{i}.m2ts", size=i)
                                           for i in (1, 2)]
        self.scan()
        self.assertEqual(self.saved()["type"], "MOV")
        self.search.identity_candidates.assert_called_once_with("Arrival", False, "2016")

    def test_disagreeing_years_require_review_even_for_one_search_hit(self):
        self.row["name"] = "Arrival (2015)"
        self.scan()
        self.assertFalse(self.saved())
        review, = self.issues()
        self.assertEqual(review["torrentChoices"][0]["tmdbid"], "42")
        self.user.pris = "媒体整理"
        self.assertFalse(self.issues())
        r = self.client.post("/api/web/activity/identify", headers={"X-UI-CSRF": "test"},
                             json=dict(id=review["id"], revision=review["revision"], type="MOV", tmdbid="42"))
        self.assertEqual(r.status_code, 403)

    def test_partial_identity_preserves_release_details(self):
        with self.store.writer() as db:
            db.add(DOWNLOADMEDIAIDENTITY(DOWNLOAD_ID=self.row["hash"], TYPE="MOV", TMDBID="0",
                                         RESPIX="2160p", EFFECT="HDR10"))
        self.scan()
        with Session(self.engine) as db:
            row = db.query(DOWNLOADMEDIAIDENTITY).one()
            self.assertEqual((row.TMDBID, row.RESPIX, row.EFFECT), ("42", "2160p", "HDR10"))

    def test_collection_confirmation_does_not_bind_entire_hash(self):
        self.row["name"] = "Movies"
        self.api.get_files.return_value.append(dict(name="Dune.mkv", size=7))
        self.search.identity_candidates.side_effect = [([movie()], True), ([], True)]
        self.scan()
        review, = self.issues()
        self.dl.media.get_tmdb_info.return_value = movie(7, "Dune", "2021")
        r = self.client.post("/api/web/activity/identify", headers={"X-UI-CSRF": "test"},
                             json=dict(id=review["id"], revision=review["revision"], type="MOV", tmdbid="7"))
        self.assertEqual(r.status_code, 200, r.text)
        self.assertFalse(self.saved())
        with Session(self.engine) as db:
            self.assertEqual({x.path: x.tmdbid for x in db.query(DownloadFileIdentity)},
                             {"Arrival.2016.1080p.mkv": "42", "Dune.mkv": "7"})

    def test_collection_only_applies_by_exact_member_path_and_size(self):
        self.row["name"] = "Movies"
        paths = [self.download / "Arrival.2016.mkv", self.download / "Dune.2021.mkv"]
        for path in paths:
            path.write_bytes(b"movie")
        self.api.get_files.return_value = [dict(name="video/" + path.name, size=5) for path in paths]
        self.search.identity_candidates.side_effect = [([movie()], True), ([movie(7, "Dune", "2021")], True)]
        self.scan()
        self.assertFalse(self.saved())
        self.assertFalse(self.issues())
        with Session(self.engine) as db:
            self.assertEqual(db.query(DownloadFileIdentity).count(), 2)
        self.assertIsNone(transfer_identity(self.download, self.row["hash"]))
        self.assertEqual(collection_identities(self.download, paths, self.row["hash"]),
                         {paths[0]: ("MOV", "42"), paths[1]: ("MOV", "7")})
        paths[0].write_bytes(b"x")
        self.assertEqual(collection_identities(self.download, paths, self.row["hash"]), {paths[1]: ("MOV", "7")})

    def test_transmission_uses_hash_only_for_manual_tasks(self):
        digest = self.row["hash"]
        row = dict(id=2, hashString=digest, addedDate=int(time.time()), name="Arrival", totalSize=5,
                   metadataPercentComplete=0)
        self.api.get_torrents.return_value = ([row], False)
        self.api.trc.get_torrent.return_value = dict(hashString=digest, files=[dict(name="Arrival.2016.mkv", length=5)])
        self.scan(TR)
        task = self.store.create(self.user.account_key, dict(subscription=False, title="Test", type="MOV",
                                                           origin="手动添加", delivery="save"))
        self.store.bind(task, TR.value, digest)
        self.scan(TR)
        self.api.trc.get_torrent.assert_not_called()
        row["metadataPercentComplete"] = 1
        self.scan(TR)
        self.assertEqual(self.saved()["tmdbid"], "42")
        self.assertEqual(self.api.trc.get_torrent.call_args.args[0], digest)

    def test_incomplete_or_conflicting_match_needs_review(self):
        for title, year, complete in [("Arrival", "2015", True), ("Arrivals", "2016", True),
                                      ("Arrival", "2016", False)]:
            self.search.identity_candidates.return_value = ([movie()], complete)
            self.assertFalse(resolve(Hint(title, year, "MOV"), self.search)[0])
        self.assertFalse(video_members([dict(name="../Movie.mkv", size=10)]))
        self.assertFalse(video_members([dict(name="Movie.mkv", size=10), dict(name="Other.mp4", size=0)]))
        with patch.object(Search, "_call", return_value=dict(results=[movie()], total_pages=1)) as call:
            result, _ = resolve(Hint("Arrival", "2016", "MOV"), Search())
            self.assertEqual(result["tmdbid"], "42")
            self.assertFalse(call.call_args.kwargs["call_cached"])
