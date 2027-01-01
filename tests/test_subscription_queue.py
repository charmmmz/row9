"""Exercise the same shared season through direct search, RSS and removal without a real client."""
import json
import tempfile
from pathlib import Path
from unittest import TestCase
from unittest.mock import Mock, patch

from sqlalchemy import create_engine
from sqlalchemy.orm import scoped_session, sessionmaker

from app.activity import ActivityLog, Task, begin_download
from app.db.models import Base, DOWNLOADMEDIAIDENTITY, RSSHISTORY, RSSTVEPISODES, RSSTVS
from app.downloader import Downloader
from app.helper import DbHelper
from app.media.meta import MetaInfo
from app.rss import Rss
from app.searcher import Searcher
from app.subscribe import Subscribe, season_need
from app.subscription_queue import pending_episodes
from app.utils.types import DownloaderType, MediaType, SearchType


MID = 124101
INFO = dict(id=MID, name="Hacks", original_name="Hacks", media_type=MediaType.TV,
            first_air_date="2021-05-13", seasons=[dict(season_number=4, episode_count=10)],
            last_episode_to_air=dict(season_number=5, episode_number=1, air_date="2026-05-01"))


def release(scope):
    item = MetaInfo(f"Hacks.{scope}.2160p.WEB-DL", mtype=MediaType.TV)
    item.set_tmdb_info(INFO)
    item.set_torrent_info(enclosure="test", rssid=4)
    item._activity_subscription = "viewer"
    return item


class SubscriptionQueueTest(TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        engine = create_engine("sqlite:///" + str(Path(tmp.name) / "user.db"))
        self.addCleanup(engine.dispose)
        Base.metadata.create_all(engine)
        self.db = scoped_session(sessionmaker(bind=engine, expire_on_commit=False))
        self.addCleanup(self.db.remove)
        for target, value in (("app.db.main_db._Session", self.db), ("app.activity._Engine", engine)):
            change = patch(target, value)
            change.start()
            self.addCleanup(change.stop)
        self.store = ActivityLog(engine)
        self.db.add(RSSTVS(ID=4, NAME="Hacks", YEAR="2021", TMDBID=str(MID), SEASON="S04", STATE="R",
                          TOTAL=10, LACK=4, OVER_EDITION=0, FUZZY_MATCH=0, FILTER_PIX="4k", ACTIVITY_OWNER="viewer",
                          SELECTION='{"mode":"score","weight":15}'))
        self.db.add(RSSTVEPISODES(RSSID="4", EPISODES="8,2,5,6"))
        self.db.commit()
        sub = self.sub = object.__new__(Subscribe)
        sub.dbhelper = DbHelper()
        sub.sites, sub.indexer, sub.downloader, sub.message, sub.searcher = (Mock() for _ in range(5))
        sub.sites.get_site_names.return_value = sub.indexer.get_indexer_names.return_value = []
        sub._Subscribe__get_media_info = Mock(side_effect=lambda *args: release("S04"))
        self.missing = {MID: [dict(season=4, episodes=[], total_episodes=10)]}
        sub.downloader.check_exists_medias.return_value = False, self.missing, []
        sub.searcher.search_one_media.side_effect = lambda **kw: (None, kw["no_exists"], 0, 0)

    def task(self, scope, state="queued", *, title="", **extra):
        media = dict(title="Hacks", type="TV", tmdbid=str(MID), episode=scope, subscription=False)
        media.update(extra)
        key = self.store.create("another-viewer", media)
        digest = f"{key:040x}"
        self.store.bind(key, DownloaderType.QB.value, digest)
        self.store.submitted(key, True)
        if state != "submitted":
            self.store.observe(key, state)
        if title:
            self.db.add(DOWNLOADMEDIAIDENTITY(DOWNLOAD_ID=digest, TYPE="TV", TMDBID=str(MID), TORRENT_NAME=title))
            self.db.commit()
        return key

    def assert_cache(self, numbers, state="R"):
        self.db.expire_all()
        row = self.db.get(RSSTVS, 4)
        self.assertEqual((row.STATE, row.LACK), (state, len(numbers)))
        self.assertEqual(self.sub.get_subscribe_tv_episodes(4), numbers)

    def test_queued_blacktv_pack_defers_search_and_old_gaps_recover_when_removed(self):
        key = self.task("S04", title="绝望写手.第四季[全10集].2160p-BlackTV")
        self.task("S04E10", "missing", subscription=True)
        self.sub.subscribe_search_tv(rssid=4)
        self.sub.searcher.search_one_media.assert_not_called()
        self.assert_cache([])
        self.assertEqual(self.db.query(RSSHISTORY).count(), 0)
        self.store.observe(key, "missing")
        self.assert_cache(list(range(1, 11)))
        self.sub.subscribe_search_tv(rssid=4)
        request = self.sub.searcher.search_one_media.call_args.kwargs
        self.assertEqual(request["no_exists"], season_need(MID, 4, 10, 1, None, tv_info=INFO))
        self.assertTrue(request["no_exists"][MID][0]["prefer_pack"])
        self.assertEqual(request["filters"]["selection"], {"mode": "score", "weight": 15})
        self.assertEqual(request["filters"]["pix"], "4k")

    def test_existing_stale_cache_rebuilt_from_library_start_and_live_range(self):
        self.db.get(RSSTVS, 4).CURRENT_EP = 3
        self.db.commit()
        self.missing[MID][0]["episodes"] = [1, 2, 3, 4, 6, 7, 9, 10]
        self.task("S04E03-E04", "paused")
        self.task("S04E09", "submitted")
        self.task("S04E06", "download_error")
        self.task("S04E07", "missing")
        self.task("S04", "running", tmdbid="99")
        self.task("S04", "running", type="MOV")
        self.task("S03", "running")
        self.task("S03-S04")
        self.task("S04", title="Hacks.S04.Part.1")
        self.sub.subscribe_search_tv(rssid=4)
        need = self.sub.searcher.search_one_media.call_args.kwargs["no_exists"]
        self.assertEqual(need[MID][0]["episodes"], [6, 7, 10])
        self.assertNotIn("prefer_pack", need[MID][0])
        self.assert_cache([6, 7, 10])

    def test_last_match_does_not_archive_until_library_is_complete(self):
        self.missing[MID][0]["episodes"] = [10]
        def submit(**kwargs):
            self.task("S04E10", "submitted", subscription=True)
            return release("S04E10"), {}, 1, 1
        self.sub.searcher.search_one_media.side_effect = submit
        self.sub.subscribe_search_tv(rssid=4)
        self.assert_cache([])
        self.sub.subscribe_search_tv(rssid=4)
        self.sub.searcher.search_one_media.assert_called_once()
        self.sub.message.send_rss_finished_message.assert_not_called()
        self.sub.downloader.check_exists_medias.return_value = True, {}, []
        self.sub.subscribe_search_tv(rssid=4)
        self.assertEqual(self.db.query(RSSTVS).count(), 0)
        self.assertEqual(self.db.query(RSSHISTORY).count(), 1)
        self.sub.message.send_rss_finished_message.assert_called_once()

    def test_rss_does_not_consume_blocked_single_and_waits_for_newly_queued_pack(self):
        key = self.task("S04")
        rss = object.__new__(Rss)
        rss._sites = [dict(name="A", rssurl="test")]
        rss.subscribe, rss.downloader = self.sub, self.sub.downloader
        rss.dbhelper, rss.media, rss.filter = Mock(), Mock(), Mock()
        rss.dbhelper.is_torrent_rssd.return_value = False
        rss.media.get_cache_info.return_value = {}
        rss.media.get_media_info.side_effect = lambda title: release("S04E10")
        rss.parse_rssxml = Mock(return_value=[dict(title="Hacks.S04E10", enclosure="test", seeders=10)])
        rss.check_torrent_rss = Mock(return_value=(True, [], self.sub.get_subscribe_tvs(with_owner=True)["4"]))
        rss.rssdownload()
        rss.dbhelper.insert_rss_torrents.assert_not_called()
        rss.downloader.batch_download.assert_not_called()
        self.assert_cache([])
        self.store.observe(key, "missing")
        def submit(source, items, needs):
            self.assertTrue(needs[MID][0]["prefer_pack"])
            self.task("S04", "submitted", subscription=True)
            needs.clear()
            return items, {}
        rss.media.get_media_info.side_effect = lambda title: release("S04")
        rss.downloader.batch_download.side_effect = submit
        rss.rssdownload()
        rss.downloader.batch_download.assert_called_once()
        self.assert_cache([])
        self.sub.message.send_rss_finished_message.assert_not_called()

    @patch("app.searcher.media_search_titles", return_value=("Hacks", None))
    def test_pack_appears_while_indexer_is_searching(self, titles):
        needs = season_need(MID, 4, 10, 1, None, tv_info=INFO)
        searcher = object.__new__(Searcher)
        searcher.progress, searcher.dbhelper, searcher.message = Mock(), Mock(), Mock()
        searcher.message.get_search_types.return_value = []
        def found(**kwargs):
            self.task("S04", "running")
            return [release("S04E10"), release("S04")]
        searcher.search_medias = found
        dl = object.__new__(Downloader.__closure__[0].cell_contents)
        dl.download, dl.message = Mock(), Mock()
        searcher.downloader = dl
        chosen, left, _, count = searcher.search_one_media(release("S04"), SearchType.RSS, needs)
        self.assertEqual((chosen, left, count), (None, {}, 0))
        dl.download.assert_not_called()

    def test_awaiting_library_sync_only_covers_recent_imported_episodes(self):
        key = self.store.create("viewer", dict(title="Hacks", type="TV", tmdbid=MID,
                                                episode="S04E10", subscription=False))
        self.store.observe(key, "complete")
        self.store.transfer(key, files=["/library/Hacks.S04E10.mkv"])
        self.assertIsNone(self.db.get(Task, key).digest)
        self.task("S04E09", "complete", delivery="save")
        self.assertEqual(pending_episodes(MID, 4, 10), {10})
        with patch("app.subscription_queue.time.time", return_value=4_000_000_000):
            self.assertEqual(pending_episodes(MID, 4, 10), set())

    def test_selective_download_covers_only_wanted_files(self):
        item = release("S04")
        item._requested_episodes = [3, 6]
        key = begin_download(item)
        self.store.bind(key, DownloaderType.TR.value, "a" * 40)
        self.store.submitted(key, True)
        self.assertEqual(pending_episodes(MID, 4, 10), {3, 6})
        self.assertNotIn("_requestedEpisodes", json.dumps(self.store.inbox("viewer", False)))
        self.store.observe(key, "missing")
        self.assert_cache([2, 3, 5, 6, 8])

    def test_ignore_ambiguous_hash_and_respect_file_selection_on_split_pack(self):
        key = self.task("S04", title="Hacks.S04")
        self.db.add(DOWNLOADMEDIAIDENTITY(DOWNLOAD_ID=f"{key:040x}", TYPE="TV", TMDBID="99"))
        self.db.commit()
        self.task("S04", title="Hacks.S04.Part.1", _requestedEpisodes=[1, 3])
        self.assertEqual(pending_episodes(MID, 4, 10), {1, 3})

    def test_upgrade_and_paused_settings_are_preserved(self):
        row = self.db.get(RSSTVS, 4)
        row.STATE, row.OVER_EDITION = "P", 1
        self.db.commit()
        key = self.task("S04")
        work = self.sub.get_subscribe_tvs(with_owner=True)["4"]
        need, waiting = self.sub.tv_search_need(work, release("S04"), 4, None, upgrading=True)
        self.assertFalse(waiting)
        self.assertEqual(need[MID][0]["episodes"], [2, 5, 6, 8])
        self.store.observe(key, "missing")
        self.db.expire_all()
        self.assertEqual((row.STATE, row.LACK, row.OVER_EDITION), ("P", 4, 1))
