import time
import base64

from bencode import bencode
from sqlalchemy.orm import Session

from app.activity import Task
from app.db.models import RSSTVEPISODES, RSSTVS
from app.downloader.client.qbittorrent import Qbittorrent, qbittorrentapi
from app.utils.types import DownloaderType
from tests.test_activity_review import ReviewFixture
from web.backend.download_manager import QB, TR, normalize


class QueueTest(ReviewFixture):
    path = "/api/web/downloads/manager"

    def setUp(self):
        super().setUp()
        self.user.pris += ",下载管理"
        dl = self.mock("web.ui.Downloader").return_value
        self.downloader = dl
        dl.get_default_client_type.return_value = QB
        self.client_api = api = dl.activity_client.return_value
        self.mock("web.backend.download_manager.Config").return_value.get_config.return_value = {}
        self.mock("web.backend.download_manager._profiles").return_value = ({"a": (QB, {}, "QB")}, "a")
        folder = str(self.download)
        self.mock("web.backend.download_manager._locations").return_value = [
            ({"id": "disk", "label": "测试盘", "free": 100}, folder, folder)
        ]
        self.row = dict(
            name="Movie.4K",
            hash="a" * 40,
            save_path=folder,
            added_on=int(time.time()),
            state="downloading",
            progress=0.35,
            dlspeed=1024,
        )
        api.get_torrents.return_value = ([self.row], False)
        api.get_files.return_value = [{"name": "Movie.mkv", "size": 99}]
        api.get_replace_path.side_effect = lambda path: path
        self.source = dict(disk="disk", magnet="magnet:?xt=urn:btih:" + "b" * 40 + "&dn=Test")

    def post(self, op, body, expected=200):
        r = self.client.post(self.path + "/" + op, json=body, headers={"X-UI-CSRF": "test"})
        self.assertEqual(r.status_code, expected, r.text)
        return r.json

    def payload(self):
        r = self.client.get(self.path)
        self.assertEqual(r.status_code, 200, r.text)
        self.assertNotIn(str(self.download), r.text)
        t = r.json["items"][0]
        self.assertEqual(t["progress"], 35)
        return {k: t[k] for k in ("id", "identity", "client")}

    def test_web_queue_recovers_activity_link_after_qb_startup_failure(self):
        activity = self.store.create(self.user.account_key, {"title": "Movie", "subscription": True})
        self.store.bind(activity, QB.value, self.row["hash"])
        self.store.submitted(activity, True)
        self.row.update(state="queuedDL", progress=0, size=0)
        clock = self.mock("app.downloader.client.qbittorrent.time")
        clock.monotonic.return_value = 0
        api = self.mock("app.downloader.client.qbittorrent.qbittorrentapi.Client").return_value
        api.auth_log_in.side_effect = [qbittorrentapi.APIConnectionError("DNS unavailable"), None]
        api.app_version.return_value = "v5.3.2"
        api.torrents_info.return_value = [dict(self.row, hash="b" * 40), self.row]
        self.downloader.activity_client.return_value = Qbittorrent({"qbhost": "qbittorrent", "qbport": 8080})

        self.assertEqual(self.client.get(self.path).status_code, 503)
        api.auth_log_in.assert_called_once()
        clock.monotonic.return_value = 30
        response = self.client.get(self.path)
        self.assertEqual(response.status_code, 200, response.text)
        other, job = response.json["items"]
        self.assertNotIn("activity", other)
        self.assertEqual((job["activity"], job["id"], job["client"], job["added"], job["state"]),
                         (activity, self.row["hash"], QB.value, self.row["added_on"], "Queued"))
        self.assertEqual(api.auth_log_in.call_count, 2)

    def test_mobile_queue_preserves_files_and_binds_remove_to_personal_session(self):
        url = "/api/v1/mobile/companion/downloads/manager"
        self.mock("web.security.token_user").return_value = self.user
        headers = {"Authorization": "personal-1"}
        self.client_api.get_torrents.return_value = ([self.row, dict(self.row, hash="b"*40, progress=1)], False)
        response = self.client.get(url, headers=headers)
        self.assertEqual(response.status_code, 200, response.text)
        task, = response.json["items"]
        self.assertEqual(task["id"], self.row["hash"])
        self.assertNotIn(str(self.download), response.text)
        body = {key: task[key] for key in ("identity", "client", "id")}

        def send(operation, fields, token=headers):
            return self.client.post(url + "/" + operation, json=fields, headers=token)

        self.assertEqual(send("pause", body).status_code, 200)
        self.assertEqual(send("add", self.source).status_code, 400)
        self.assertEqual(send("review-remove", dict(body, erase=True)).status_code, 400)
        body["erase"] = False
        body["ticket"] = send("review-remove", body).json["ticket"]
        self.assertEqual(send("remove", body, {"Authorization": "personal-2"}).status_code, 409)
        self.assertEqual(send("remove", dict(body, erase=True)).status_code, 400)
        self.client_api.delete_torrents.assert_not_called()
        self.assertEqual(send("remove", body).status_code, 200)
        self.client_api.delete_torrents.assert_called_once_with(ids=self.row["hash"], delete_file=False)
        self.user.pris = "订阅管理"
        self.assertEqual(self.client.get(url, headers=headers).status_code, 403)
        self.assertEqual(send("pause", body).status_code, 403)

    def test_mobile_seeds_paged_separately_from_live_queue(self):
        url = "/api/v1/mobile/companion/downloads/manager"
        self.mock("web.security.token_user").return_value = self.user
        headers = {"Authorization": "personal-1"}
        seeds = [dict(self.row, hash=f"{n:040x}", progress=1, state="uploading", upspeed=n)
                 for n in range(31)]
        self.client_api.get_torrents.return_value = ([self.row, *seeds], False)
        self.assertEqual(len(self.client.get(url, headers=headers).json["items"]), 1)
        first = self.client.get(url + "?view=seed", headers=headers).json
        last = self.client.get(url + "?view=seed&page=2", headers=headers).json
        self.assertTrue(first["more"])
        self.assertFalse(last["more"])
        self.assertEqual(len(first["items"]), 30)
        self.assertEqual([i["up"] for i in first["items"] + last["items"]], list(range(31)))
        self.assertTrue(all(i["complete"] and "_dir" not in i for i in first["items"]))
        self.assertEqual(len(self.client.get(self.path).json["items"]), 32)
        self.assertEqual(self.client.get(url + "?view=seed&page=-1", headers=headers).status_code, 400)

    def test_mobile_manual_confirmation_and_scoped_history(self):
        self.mock("web.security.token_user").return_value = self.user
        url = "/api/v1/mobile/companion/downloads/"
        headers = {"Authorization": "personal-1"}

        def send(action, body, token=headers):
            return self.client.post(url + "manager/" + action, headers=token, json=body)

        self.assertEqual(send("choices", {}).json["setting"], "a")
        source = dict(self.source, paused=True, category="TV", setting="a")
        preview = send("review-add", source)
        self.assertEqual(preview.json["title"], "Test")
        body = dict(source, ticket=preview.json["ticket"])
        self.assertEqual(send("add", dict(body, category="MOV")).status_code, 409)
        self.assertEqual(send("add", body, {"Authorization": "personal-2"}).status_code, 409)
        self.client_api.add_torrent.assert_not_called()
        reply = send("add", body)
        self.assertTrue(reply.json["submitted"])
        self.assertTrue(self.client_api.add_torrent.call_args.kwargs["is_paused"])
        self.assertEqual(send("add", body).status_code, 409)
        self.client_api.add_torrent.assert_called_once()
        tasks = self.client.get(url + "history?scope=tasks", headers=headers).json
        self.assertEqual(tasks["items"][0]["activity"], reply.json["activity"])
        self.assertEqual(self.client.get(url + "history?page=1", headers=headers).status_code, 200)
        self.user.pris = "订阅管理"
        self.assertEqual(send("choices", {}).status_code, 403)
        self.assertEqual(self.client.get(url + "history", headers=headers).status_code, 403)

    def test_recent_downloads_only_include_confirmed_personal_transfers(self):
        self.mock("web.security.token_user").return_value = self.user
        for kind, owner in [("submitted", self.user.account_key), ("complete", self.user.account_key),
                            ("missing", self.user.account_key), ("ready", "someone-else")]:
            rid = self.store.create(owner, {"title": kind, "subscription": False})
            with self.store.writer() as db:
                task = db.get(Task, rid)
                task.client = QB.value
                self.store.append(db, task, kind)
        url = "/api/v1/mobile/companion/activity?tab=completed"
        r = self.client.get(url, headers={"Authorization": "personal"})
        self.assertEqual([item["title"] for item in r.json["items"]], ["complete"])

    def test_web_and_mobile_transfer_specs_describe_the_release_only(self):
        self.mock("web.security.token_user").return_value = self.user
        self.row["name"] = "Interstellar.2014.2160p.UHD.BluRay.REMUX.HEVC.HDR10.DTS-HD.MA.5.1.mkv"
        self.client_api.get_torrents.return_value = ([
            self.row, dict(self.row, hash="b"*40, name="No metadata"),
            dict(self.row, hash="c"*40, name="Series.S01E02.1080p.TrueHD.Atmos.DD5.1"),
            dict(self.row, hash="d"*40, progress=1),
        ], False)
        url = "/api/v1/mobile/companion/downloads/manager"
        movie, unknown, multi = self.client.get(url, headers={"Authorization": "personal"}).json["items"]
        self.assertEqual(movie["name"], self.row["name"])
        self.assertEqual(movie["specs"]["basis"], "release")
        self.assertEqual(movie["specs"]["res"], "2160p")
        self.assertEqual(movie["specs"]["hdr"], "HDR10")
        self.assertEqual(movie["specs"]["audio"], "DTS-HD MA 5.1")
        self.assertFalse(any(unknown["specs"][key] for key in ("res", "hdr", "audio")))
        self.assertIn(" / ", multi["specs"]["audio"])
        web = self.client.get(self.path).json["items"]
        self.assertEqual([task["specs"] for task in web[:3]], [movie["specs"], unknown["specs"], multi["specs"]])
        self.assertNotIn("specs", web[3])
        self.assertNotIn("trackingID", web[0])

    def test_mobile_tracking_and_command_ids_are_distinct_on_transmission(self):
        self.mock("web.security.token_user").return_value = self.user
        self.downloader.get_default_client_type.return_value = TR
        self.client_api.get_torrents.return_value = (
            [dict(id=123, hashString="c"*40, name="Series", percentDone=0.2, status=4)], False)
        url = "/api/v1/mobile/companion/downloads/manager"
        item, = self.client.get(url, headers={"Authorization": "personal"}).json["items"]
        self.assertEqual(item["trackingID"], "123")
        self.assertEqual(item["id"], "c"*40)

    def test_mobile_qb_control_rechecks_identity_state_and_queue_support(self):
        self.mock("web.security.token_user").return_value = self.user
        url = "/api/v1/mobile/companion/downloads/manager"
        headers = {"Authorization": "personal"}
        self.row.update(priority=4, state="queuedDL", force_start=False)
        task, = self.client.get(url, headers=headers).json["items"]
        self.assertEqual(task["queuePosition"], 4)
        self.assertFalse(task["forced"])
        body = {key: task[key] for key in ("identity", "client", "id")}

        def send(action, expected=200, **fields):
            response = self.client.post(url + "/" + action, headers=headers, json={**body, **fields})
            self.assertEqual(response.status_code, expected, response.text)
            if expected == 200:
                self.assertTrue(response.json["submitted"])

        qb = self.client_api.qbc
        for action, method in [("top", "top"), ("up", "increase"), ("down", "decrease"), ("bottom", "bottom")]:
            self.assertIn("priority-" + action, task["controls"])
            send("priority-" + action)
            getattr(qb, "torrents_" + method + "_priority").assert_called_once_with(torrent_hashes=self.row["hash"])
        send("priority-top", 409, id="all")
        send("priority-top", 409, identity="replaced")
        send("priority-top", 409, client="Transmission")
        send("priority-all", 400)
        send("start-now", 409)
        send("cancel-force", 409)
        send("force-start")
        qb.torrents_set_force_start.assert_called_once_with(enable=True, torrent_hashes=self.row["hash"])
        self.row.update(state="forcedDL", force_start=True)
        send("force-start", 409)
        send("cancel-force")
        qb.torrents_set_force_start.assert_called_with(enable=False, torrent_hashes=self.row["hash"])
        self.row.update(priority=0, state="downloading", force_start=False)
        send("priority-top", 409)
        self.assertIsNone(normalize(QB, self.row)["queuePosition"])
        self.row.update(priority=1)
        send("priority-up", 409)
        for state in ("checkingDL", "moving", "error", "missingFiles"):
            self.row.update(priority=4, state=state)
            send("priority-top", 409)
            send("force-start", 409)
        self.row.update(state="uploading", progress=1)
        send("priority-top", 409)
        send("force-start", 409)
        self.user.pris = "订阅管理"
        send("priority-top", 403)
        qb.torrents_top_priority.assert_called_once()
        self.assertEqual(qb.torrents_set_force_start.call_count, 2)

    def test_transmission_position_and_start_now_are_hash_scoped(self):
        self.downloader.get_default_client_type.return_value = TR
        row = dict(id=7, hashString="1"*40, name="Series", percentDone=0.35, status=3, queuePosition=2)
        self.client_api.get_torrents.return_value = ([row], False)
        task = self.payload()
        item = normalize(TR, row)
        self.assertEqual(item["queuePosition"], 3)
        self.assertIn("start-now", item["controls"])
        tr = self.client_api.trc
        for action in ("top", "up", "down", "bottom"):
            self.post("priority-" + action, task)
            getattr(tr, "queue_" + action).assert_called_once_with(ids=row["hashString"])
        self.post("start-now", task)
        tr.start_torrent.assert_called_once_with(ids=row["hashString"], bypass_queue=True)
        self.post("force-start", task, 409)
        self.post("cancel-force", task, 409)
        row.update(status=4, queuePosition=0)
        self.assertEqual(normalize(TR, row)["queuePosition"], 1)
        self.post("priority-up", task, 409)
        self.post("start-now", task, 409)
        tr.queue_up.assert_called_once()
        tr.start_torrent.assert_called_once()
        tr.queue_bottom.return_value = False
        self.post("priority-bottom", task, 503)

    def test_web_schedule_rechecks_csrf_and_current_force_mode(self):
        self.row.update(priority=3, state="queuedDL", force_start=False)
        task = self.payload()
        self.assertEqual(self.client.post(self.path + "/force-start", json=task).status_code, 403)
        self.post("force-start", task)
        self.row.update(force_start=True, state="forcedDL")
        self.post("force-start", task, 409)
        self.post("cancel-force", task)
        self.client_api.qbc.torrents_set_force_start.assert_called_with(enable=False, torrent_hashes=task["id"])
        self.row["added_on"] += 1
        self.post("priority-top", task, 409)
        self.client_api.qbc.torrents_top_priority.assert_not_called()

    def test_pause_identity_csrf_and_disconnect(self):
        task = self.payload()
        self.assertEqual(self.client.post(self.path + "/pause", json=task).status_code, 403)
        self.post("pause", task)
        self.client_api.stop_torrents.assert_called_once_with(ids=self.row["hash"])
        self.row["state"] = "stoppedDL"
        self.post("pause", task, 409)
        self.post("resume", task)
        self.row["added_on"] += 50
        self.post("pause", task, 409)
        self.client_api.get_torrents.return_value = ([], True)
        self.post("files", task, 503)
        self.user.pris = "探索"
        self.assertEqual(self.client.get(self.path).status_code, 403)
        self.post("resume", task, 403)

    def test_limited_client_exposes_names_without_sensitive_client_data_or_controls(self):
        self.downloader.get_default_client_type.return_value = DownloaderType.PikPak
        self.downloader.get_web_download_progress.return_value = [
            dict(id="task1", name="Example", file_id="private", url="https://example.invalid/?token=hidden")
        ]
        response = self.client.get(self.path)
        self.assertTrue(response.json["read_only"])
        item, = response.json["items"]
        self.assertTrue(item["nomenu"])
        self.assertNotIn("private", response.text)
        self.assertNotIn("hidden", response.text)
        msg = self.post("pause", {"client": item["client"], "id": item["id"]}, 422)
        self.assertIn("下载器客户端", msg["msg"])
        self.client_api.stop_torrents.assert_not_called()

    def test_metadata_and_actionable_errors(self):
        metadata = normalize(QB, dict(self.row, state="metaDL", size=0))
        self.assertEqual(metadata["state"], "Metadata")
        self.assertTrue(metadata["noprogress"])
        self.assertTrue(normalize(QB, dict(self.row, state="queuedDL", size=0, progress=0))["noprogress"])
        tr = {"hashString": "a" * 40, "status": 4, "metadataPercentComplete": 0.4}
        self.assertEqual(normalize(TR, tr)["state"], "Metadata")
        self.row.update(state="error", errorString="no space on device /private/file")
        row = self.client.get(self.path).json["items"][0]
        self.assertIn("空间不足", row["failure"])
        self.assertNotIn("/private", str(row))
        task = self.payload()
        self.post("retry", task)
        self.client_api.start_torrents.assert_called_once_with(ids=self.row["hash"])
        self.row.update(state="missingFiles")
        self.post("retry", task, 409)
        self.row.update(state="downloading")
        self.post("retry", task, 409)
        self.client_api.start_torrents.assert_called_once()

    def test_task_history_is_personal_and_has_no_legacy_title_match(self):
        media = {"title": "Movie", "subscription": False, "type": "MOV", "tmdbid": "213"}
        other = self.store.create("different-user", media)
        self.store.bind(other, QB.value, "c" * 40)
        ids = []
        for i in range(31):
            key = self.store.create(self.user.account_key, media)
            self.store.bind(key, QB.value, f"{i:040x}")
            self.store.submitted(key, True)
            ids.append(key)
        url = "/api/web/downloads/history?scope=tasks"
        page = self.client.get(url).json
        self.assertTrue(page["more"])
        self.assertEqual((page["items"][0]["type"], page["items"][0]["tmdbid"]), ("MOV", "213"))
        self.assertEqual([r["activity"] for r in page["items"]], ids[:0:-1])
        self.user.pris = "下载管理,我的媒体库"
        last = self.client.get(url + "&before=" + str(ids[1])).json
        self.assertFalse(last["more"])
        self.assertNotIn("tmdbid", last["items"][0])
        self.assertNotIn("type", last["items"][0])
        self.assertEqual([r["activity"] for r in last["items"]], [ids[0]])
        self.assertEqual(self.client.get(url + "&before=-1").status_code, 400)
        self.user.pris = "媒体整理"
        self.assertEqual(self.client.get(url).status_code, 403)

    def test_removal_restores_only_uncovered_episodes_after_downloader_accepts(self):
        with self.store.writer() as db:
            db.add(RSSTVS(ID=4, TMDBID="124101", SEASON="S04", CURRENT_EP=3, TOTAL=10, LACK=1, STATE="R"))
            db.add(RSSTVEPISODES(RSSID="4", EPISODES="8"))
        for code, digest in (("S04E02-E05", self.row["hash"]), ("S04E04", "b" * 40)):
            key = self.store.create(self.user.account_key, dict(
                type="TV", tmdbid="124101", episode=code, title="Hacks", subscription=True))
            self.store.bind(key, QB.value, digest)
            self.store.submitted(key, True)
        body = dict(self.payload(), erase=False)
        body["ticket"] = self.post("review-remove", body)["ticket"]
        self.client_api.delete_torrents.return_value = False
        self.post("remove", body, 503)
        with Session(self.engine) as db:
            self.assertEqual(db.query(RSSTVEPISODES).one().EPISODES, "8")
        self.client_api.delete_torrents.return_value = True
        self.post("remove", body)
        with Session(self.engine) as db:
            row = db.get(RSSTVS, 4)
            self.assertEqual((row.LACK, row.STATE), (3, "R"))
            self.assertEqual(db.query(RSSTVEPISODES).one().EPISODES, "3,5,8")
            self.assertEqual(db.query(Task).filter_by(digest=self.row["hash"]).one().state, "handled")

    def test_keep_data_recheck_and_unauthorized_erase(self):
        t = self.payload()
        self.post("review-remove", {**t, "erase": True}, 409)
        t["erase"] = False
        receipt = self.post("review-remove", t)
        self.client_api.delete_torrents.assert_not_called()
        t["ticket"] = receipt["ticket"]
        self.client_api.get_files.return_value[0]["size"] += 1
        self.post("remove", t, 409)
        t["ticket"] = self.post("review-remove", t)["ticket"]
        self.post("remove", t)
        self.client_api.delete_torrents.assert_called_once_with(ids=t["id"], delete_file=False)

    def test_add_replay_and_isolated_erase(self):
        receipt = self.post("review-add", self.source)
        self.client_api.add_torrent.assert_not_called()
        body = dict(self.source, ticket=receipt["ticket"])
        self.post("add", dict(body, paused=True), 409)
        result = self.post("add", body)
        self.post("add", body, 409)
        self.assertEqual(self.client_api.add_torrent.call_count, 1)
        with Session(self.engine) as db:
            task = db.get(Task, result["activity"])
            self.assertEqual(task.state, "submitted")
            self.assertEqual(task.owner, self.user.account_key)
        folder = self.client_api.add_torrent.call_args.kwargs["download_dir"]
        events = "/api/web/activity?item=" + str(result["activity"])
        plan = self.client.get(events).json["items"][0]["plan"]
        self.assertEqual(plan["method"], "save")
        self.assertEqual(plan["directory"], folder)
        self.user.pris = "下载管理"
        self.assertNotIn("directory", self.client.get(events).json["items"][0]["plan"])
        self.user.pris += ",媒体整理"
        self.row.update(hash=result["id"], save_path=folder)
        t = dict(self.payload(), erase=True)
        t["ticket"] = self.post("review-remove", t)["ticket"]
        self.client_api.get_torrents.return_value[0].append(dict(self.row, hash="c" * 40))
        self.post("remove", t, 409)
        self.client_api.get_torrents.return_value[0].pop()
        self.post("remove", t)
        self.client_api.delete_torrents.assert_called_once_with(ids=t["id"], delete_file=True)
        history = self.client.get("/api/web/downloads/history?scope=tasks").json["items"]
        self.assertTrue(history[0]["removal"]["erase"])
        self.assertEqual(history[0]["stage"], "handled")
        self.assertNotIn(folder, str(history))

    def test_torrent_validation_and_duplicates(self):
        def submit(name):
            raw = bencode({"info": {"name": name, "length": 12, "pieces": b"a" * 20, "piece length": 16}})
            return {"disk": "disk", "torrent": base64.b64encode(raw).decode()}

        self.post("review-add", submit("../unsafe"), 400)
        self.assertEqual(self.post("review-add", submit("safe.mkv"))["size"], 12)
        self.post("review-add", {"disk": "disk", "magnet": "magnet:?xt=urn:btih:" + "a" * 40}, 409)
        self.client_api.add_torrent.assert_not_called()

    def test_transmission_controls_keep_numeric_hashes_distinct_from_queue_ids(self):
        from app.downloader.client.transmission import Transmission

        digest = "0" * 38 + "42"
        tr = Transmission.__new__(Transmission)
        tr.trc = self.client_api
        tr.start_torrents(digest)
        tr.stop_torrents(["42", digest])
        tr.delete_torrents(False, digest)
        self.client_api.start_torrent.assert_called_once_with(ids=digest)
        self.client_api.stop_torrent.assert_called_once_with(ids=[42, digest])
        self.client_api.remove_torrent.assert_called_once_with(ids=digest, delete_data=False)
        with self.assertRaises(ValueError):
            tr._control_ids([])

    def test_transmission_hash_and_completed_seeds(self):
        from web.backend.download_manager import _files

        self.client_api.trc.get_torrent.return_value = {
            "hashString": "d" * 40,
            "files": [{"name": "Movie.mkv", "length": 73}],
        }
        self.assertEqual(_files(self.client_api, "d" * 40, TR), [{"name": "Movie.mkv", "size": 73}])
        row = normalize(TR, dict(hashString="d" * 40, percentDone=1, status=6, rateUpload=777))
        self.assertTrue(row["complete"])
        self.assertEqual((row["up"], row["state"]), (777, "Seeding"))
