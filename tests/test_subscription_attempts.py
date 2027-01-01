"""Exercise the real subscription, activity and scheduler boundaries with a fake client."""
import base64
import tempfile
import time
from pathlib import Path
from unittest import TestCase
from unittest.mock import Mock, patch

from sqlalchemy import create_engine
from sqlalchemy.orm import scoped_session, sessionmaker

from app.activity import ActivityLog, Task
from app.activity_monitor import monitor_client
from app.db.models import (
    RSSHISTORY,
    RSSMOVIES,
    Base,
    DigitalReleaseSearch,
    SubscriptionEvent,
)
from app.db.models import SubscriptionAttempt as Attempt
from app.downloader import Downloader
from app.filter import Filter
from app.helper import DbHelper
from app.media.meta import MetaInfo
from app.release_preferences import ReleasePreference, save_preference
from app.search_audio import get_search_audio_tags
from app.searcher import Searcher
from app.subscribe import Subscribe
from app.subscription_attempts import METADATA_TIMEOUT, eligible, plan_for
from app.subscription_selection import reported_seeds
from app.utils.types import DownloaderType, MediaType, SearchType

HASH = "a1" * 20
OTHER = "b2" * 20
INFO = dict(id=42, title="Example", original_title="Example", media_type=MediaType.MOVIE,
            original_language="en", release_date="2026-01-01", overview="Example")
RELEASE = "Example 2026 MA WEB-DL 2160p HDR10 DV HEVC DDPA 5.1 x265-E"


def release(digest=HASH, seeds=10, site="A", title=RELEASE):
    item = MetaInfo(title, mtype=MediaType.MOVIE)
    item.set_tmdb_info(INFO)
    item.seeders = seeds
    item.set_torrent_info(site=site, enclosure="magnet:?xt=urn:btih:" + digest)
    item.get_backdrop_image = item.get_poster_image = lambda *a, **kw: ""
    return item


class AttemptTests(TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.engine = engine = create_engine("sqlite:///" + str(Path(tmp.name) / "user.db"))
        self.addCleanup(engine.dispose)
        Base.metadata.create_all(engine)
        self.db = scoped_session(sessionmaker(bind=engine, expire_on_commit=False))
        self.addCleanup(self.db.remove)
        self.now = int(time.time())
        for change in [patch("app.db.main_db._Session", self.db), patch("app.activity._Engine", engine),
                       patch("time.time", side_effect=lambda: self.now),
                       patch("app.searcher.media_search_titles", return_value=("Example", None))]:
            change.start()
            self.addCleanup(change.stop)
        self.db.add(RSSMOVIES(ID=1, NAME="Example", TMDBID="42", YEAR="2026", STATE="R",
                              FILTER_PIX="4k", FILTER_AUDIO='["Atmos"]', ACTIVITY_OWNER="viewer",
                              SELECTION='{"mode":"score","weight":15}'))
        self.db.commit()
        self.store = ActivityLog(engine)
        self.torrents = {}
        self.client = Mock()
        self.client.get_replace_path.side_effect = lambda path: path
        self.client.get_torrents.side_effect = lambda ids: ([self.torrents[h] for h in ids if h in self.torrents], False)
        self.client.add_torrent.side_effect = self.add
        self.client.stop_torrents.side_effect = self.stop
        dl = self.dl = object.__new__(Downloader.__closure__[0].cell_contents)
        dl._default_client_type, dl._download_order = DownloaderType.QB, "site"
        dl._Downloader__get_client = Mock(return_value=self.client)
        dl._Downloader__get_client_type = Mock(return_value=DownloaderType.QB)
        dl._Downloader__get_download_dir_info = Mock(return_value={"path": "/test"})
        dl.get_download_setting = Mock(return_value={})
        dl.check_exists_medias = Mock(return_value=(False, {}, None))
        dl.sites = dl.message = dl.dbhelper = Mock()
        search = self.search = object.__new__(Searcher)
        search.downloader = dl
        search.progress = search.message = search.dbhelper = Mock()
        search.message.get_search_types.return_value = []
        search.search_medias = Mock(side_effect=lambda **kw: [release()])
        sub = self.sub = object.__new__(Subscribe)
        sub.dbhelper = DbHelper()
        sub.message, sub.sites, sub.indexer, sub.media = Mock(), Mock(), Mock(), Mock()
        sub.media.get_tmdb_movie_release_dates.return_value = {"results": []}
        sub.searcher, sub.downloader = search, dl
        sub._Subscribe__get_media_info = Mock(side_effect=lambda *a: release())

    def add(self, url, **kwargs):
        digest = url.split("btih:")[1]
        self.torrents[digest] = dict(hash=digest, state="queuedDL", added_on=self.now,
                                     downloaded=0, progress=0, has_metadata=False)
        return True

    def stop(self, ids):
        self.torrents[ids[0]]["state"] = "stoppedDL"
        return True

    def movie(self):
        self.db.remove()
        return self.db.get(RSSMOVIES, 1)

    def run_search(self, state="R"):
        self.db.remove()
        self.sub.subscribe_search_movie(state=state)
        self.db.remove()

    def tick(self, state, delta=12, digest=HASH, **updates):
        self.now += delta
        self.torrents[digest].update(state=state, **updates)
        self.db.remove()
        task = self.db.query(Task).filter_by(digest=digest).one()
        monitor_client(self.store, self.client, DownloaderType.QB.value, [task])
        self.db.remove()

    def attempt(self):
        self.db.remove()
        return self.db.query(Attempt).one()

    def nearly_expired(self):
        self.run_search()
        self.tick("metaDL")
        with self.store.writer() as db:
            db.query(Attempt).one().seconds = METADATA_TIMEOUT - 12

    def test_release_claim_requires_atmos_and_4k(self):
        for label, ok in (("DDPA 5.1", True), ("DDPA.7.1", True), ("DDP5.1 Atmos", True),
                          ("DDP 5.1", False), ("DDP5.1", False), ("DDPAudio", False)):
            title = RELEASE.replace("DDPA 5.1", label)
            item = MetaInfo(title, mtype=MediaType.MOVIE)
            self.assertEqual(item.org_string, title)
            self.assertEqual("DD+ Atmos" in get_search_audio_tags(title), ok, label)
            for res in ("2160p", "1080p"):
                item = MetaInfo(title.replace("2160p", res), mtype=MediaType.MOVIE)
                self.assertEqual(Filter().check_torrent_filter(
                    meta_info=item, filter_args={"audio": ["Atmos"], "pix": "4k", "rule": -1}
                )[0], ok and res == "2160p", label)

    def test_floor_before_ranking_and_manual_unchanged(self):
        self.assertIsNone(reported_seeds("Magnet Cat", 1))
        for site, count in (("magnetcat", 100), ("A", None), ("B", 0), ("C", 1), ("D", 4)):
            self.assertFalse(eligible(release(seeds=count, site=site)))
        weak = release(seeds=4)
        weak.res_order = 100
        strong = release(OTHER, "5")
        self.dl.download = Mock(return_value=(True, None))
        for selection in (None, {"mode": "site"}, {"mode": "seeder"}, {"mode": "score", "weight": 15}):
            strong._subscription_selection = weak._subscription_selection = selection
            self.assertEqual(self.dl.batch_download(SearchType.RSS, [weak, strong], {})[0], [strong])
        self.assertEqual(self.dl.batch_download(SearchType.RSS, [weak], {})[0], [])
        self.assertEqual(self.dl.batch_download(SearchType.WEB, [weak], {})[0], [weak])

    def test_only_placeholder_keeps_watching_then_another_title_works(self):
        self.search.search_medias.side_effect = lambda **kw: [release(seeds=1, site="Magnet Cat")]
        self.run_search()
        self.assertEqual(self.movie().STATE, "R")
        self.client.add_torrent.assert_not_called()
        self.search.search_medias.side_effect = [[release(seeds=1)], [release(OTHER)]]
        with patch("app.searcher.media_search_titles", return_value=("Example", "Alias")):
            self.run_search()
        self.assertIn(OTHER, self.torrents)

    def test_queue_and_outage_do_not_expire_then_failover_and_finish(self):
        self.run_search()
        self.assertEqual(self.movie().STATE, "R")
        self.assertEqual(self.attempt().status, "waiting")
        self.assertEqual(self.db.query(RSSHISTORY).count(), 0)
        self.tick("queuedDL", 24 * 3600)
        self.run_search()
        self.assertEqual(self.search.search_medias.call_count, 1)
        self.tick("forcedMetaDL")
        self.tick("forcedMetaDL", 12)
        self.tick("queuedDL")
        self.tick("metaDL", 30)
        self.tick("stoppedDL")
        self.tick("metaDL", 60)
        self.tick("metaDL", 3600)
        self.assertEqual(self.attempt().seconds, 12)
        self.client.stop_torrents.assert_not_called()
        for _ in range(METADATA_TIMEOUT // 60):
            self.tick("metaDL", 60)
        self.client.stop_torrents.assert_called_once_with(ids=[HASH])
        self.client.delete_torrents.assert_not_called()
        self.assertEqual(self.attempt().status, "failed")
        self.assertEqual(self.movie().STATE, "D")
        old = base64.b32encode(bytes.fromhex(HASH)).decode()
        self.assertFalse(eligible(release(old), plan_for(self.movie())))
        self.search.search_medias.side_effect = lambda **kw: [release(HASH, 500), release(OTHER, 7)]
        self.run_search("D")
        self.assertEqual(set(self.torrents), {HASH, OTHER})
        self.assertEqual(self.torrents[HASH]["state"], "stoppedDL")
        filters = self.search.search_medias.call_args.kwargs["filter_args"]
        self.assertEqual((filters["pix"], filters["audio"]), ("4k", ["Atmos"]))
        self.tick("stalledDL", digest=OTHER, has_metadata=True)
        self.assertEqual(self.movie().STATE, "R")
        self.tick("downloading", digest=OTHER, downloaded=1, has_metadata=True)
        self.assertEqual(self.movie().STATE, "D")
        self.run_search("D")
        self.assertIsNone(self.movie())
        self.assertEqual(self.db.query(RSSHISTORY).count(), 1)
        self.assertEqual(self.client.add_torrent.call_count, 2)

    def test_pause_and_cancel_never_interrupt_torrent(self):
        self.nearly_expired()
        self.movie().STATE = "P"
        self.db.commit()
        self.tick("forcedMetaDL")
        self.assertEqual(self.movie().STATE, "P")
        self.movie().STATE = "R"
        self.db.add(SubscriptionEvent(TYPE="MOV", TMDBID="42", ACTION="edit"))
        self.db.commit()
        self.tick("forcedMetaDL")
        self.assertEqual(self.attempt().status, "detached")
        self.client.stop_torrents.assert_not_called()

    def test_readded_hash_is_not_stopped(self):
        self.nearly_expired()
        self.tick("metaDL", added_on=self.now + 1)
        self.client.stop_torrents.assert_not_called()
        self.assertEqual(self.attempt().status, "detached")

    def test_failed_stop_does_not_allow_duplicate_and_same_day_retry(self):
        self.nearly_expired()
        self.client.stop_torrents.side_effect = lambda ids: False
        self.tick("metaDL")
        self.assertEqual(self.movie().STATE, "R")
        self.assertEqual(self.attempt().status, "waiting")
        self.client.stop_torrents.side_effect = self.stop
        self.tick("metaDL")
        self.db.add(DigitalReleaseSearch(DAY="2026-12-30", TMDBID="42", STATUS="matched"))
        self.db.commit()
        self.search.search_medias.side_effect = lambda **kw: [release(HASH, 999)]
        with patch("app.subscribe.server_day", return_value="2026-12-30"):
            self.run_search("D")
        self.assertEqual(self.movie().STATE, "R")
        self.assertEqual(self.search.search_medias.call_count, 2)
        self.client.add_torrent.assert_called_once()

    def test_existing_client_entry_is_never_adopted(self):
        self.add("magnet:?xt=urn:btih:" + HASH)
        self.run_search()
        self.assertEqual(self.db.query(Attempt).count(), 0)
        self.assertEqual(self.movie().STATE, "R")
        self.client.add_torrent.assert_not_called()

    def test_async_stop_requires_readback_and_survives_restart(self):
        self.nearly_expired()
        self.client.stop_torrents.side_effect = lambda ids: True
        self.tick("forcedMetaDL")
        self.assertEqual(self.movie().STATE, "R")
        self.assertEqual(self.attempt().status, "stopping")
        self.run_search()
        self.client.add_torrent.assert_called_once()
        self.store = ActivityLog(self.engine)
        self.tick("stoppedDL")
        self.assertEqual(self.movie().STATE, "D")
        self.assertEqual(self.attempt().status, "failed")
        self.client.stop_torrents.assert_called_once()

    def test_metadata_arrives_at_deadline(self):
        self.nearly_expired()
        original = self.client.get_torrents.side_effect
        self.client.get_torrents.side_effect = [
            ([dict(self.torrents[HASH], state="metaDL")], False),
            ([dict(self.torrents[HASH], state="downloading", has_metadata=True)], False),
        ]
        self.tick("metaDL")
        self.client.stop_torrents.assert_not_called()
        self.client.get_torrents.side_effect = original
        self.tick("downloading", has_metadata=True, downloaded=2048)
        self.assertEqual(self.attempt().status, "started")

    def test_rss_weak_entry_is_not_consumed_and_can_be_selected_later(self):
        from app.rss import Rss
        rss = object.__new__(Rss)
        rss._sites = [dict(name="Example", rssurl="test")]
        rss.subscribe, rss.downloader = self.sub, self.dl
        rss.dbhelper, rss.media, rss.filter = Mock(), Mock(), Mock()
        rss.dbhelper.is_torrent_rssd.return_value = False
        rss.media.get_cache_info.return_value = {}
        rss.media.get_media_info.side_effect = lambda title: release()
        rss.check_torrent_rss = Mock(side_effect=lambda **kw: (True, [], kw["rss_movies"]["1"]))
        article = dict(title=RELEASE, enclosure=release().enclosure)
        rss.parse_rssxml = Mock(side_effect=lambda *a, **kw: [article])
        rss.rssdownload()
        self.client.add_torrent.assert_not_called()
        rss.dbhelper.insert_rss_torrents.assert_not_called()
        article["seeders"] = 5
        rss.rssdownload()
        self.client.add_torrent.assert_called_once()
        self.assertEqual(self.movie().STATE, "R")
        self.assertTrue(plan_for(self.movie()).pending)
        rss.dbhelper.insert_rss_torrents.assert_called_once()
        self.tick("downloading", has_metadata=True, downloaded=64)
        self.run_search("D")
        self.assertIsNone(self.movie())

    def test_tmdb_reuse_and_manual_jobs_are_not_managed(self):
        self.nearly_expired()
        row = self.movie()
        self.db.delete(row)
        self.db.commit()
        self.db.add(RSSMOVIES(ID=1, NAME="Other", TMDBID="73", STATE="R"))
        self.db.commit()
        self.tick("metaDL")
        self.client.stop_torrents.assert_not_called()
        self.assertFalse(plan_for(self.movie()).pending)
        self.assertEqual(self.attempt().status, "detached")

    def test_failed_hash_is_excluded_for_an_indexer_redirect_too(self):
        self.nearly_expired()
        self.tick("metaDL")
        item = release()
        item.enclosure = "https://example.invalid/redirect"
        item._indexer_hash = HASH.upper()
        self.assertFalse(eligible(item, plan_for(self.movie())))

    def test_tv_timeout_restores_just_the_failed_episode(self):
        from app.db.models import RSSTVEPISODES, RSSTVS
        from app.subscription_queue import pending_episodes
        row = RSSTVS(ID=7, NAME="Series", TMDBID="72", SEASON="S02", TOTAL=8, CURRENT_EP=2,
                     LACK=0, STATE="R", ACTIVITY_OWNER="viewer", FILTER_PIX="4k")
        self.db.add(row)
        self.db.add(RSSTVEPISODES(RSSID="7", EPISODES=""))
        self.db.commit()
        scope = plan_for(row).scope
        task = self.store.create("viewer", dict(type="TV", tmdbid="72", episode="S02E06", subscription=True))
        self.store.bind(task, DownloaderType.QB.value, HASH)
        self.store.submitted(task, True)
        self.add("magnet:?xt=urn:btih:" + HASH)
        self.db.add(Attempt(task_id=task, scope=scope, movie=False, rss_id=7, priority=0, seconds=METADATA_TIMEOUT-12))
        self.db.commit()
        self.tick("metaDL")
        self.assertEqual(pending_episodes(72, 2, 8), {6})
        self.tick("metaDL")
        self.assertEqual(self.attempt().status, "failed")
        self.assertEqual(pending_episodes(72, 2, 8), set())
        self.assertEqual(self.db.get(RSSTVS,7).STATE, "D")
        self.assertEqual(self.db.query(RSSTVEPISODES).one().EPISODES, "6")
        self.assertEqual(self.movie().STATE, "R")

    def test_transmission_real_rpc_fields_and_stop_by_hash(self):
        from transmission_rpc import Torrent
        self.dl._Downloader__get_client_type.return_value = DownloaderType.TR
        status = 3
        def get():
            if HASH not in self.torrents:
                return [], False
            fields = dict(id=123, name="Example", downloadDir="/test", hashString=HASH, status=status,
                          addedDate=self.torrents[HASH]["added_on"], percentDone=0,
                          metadataPercentComplete=0, rateDownload=0, downloadedEver=0)
            return [Torrent(Mock(rpc_version=17), fields)], False

        def stop(ids):
            nonlocal status
            self.assertEqual(ids, [HASH])
            status = 0

        self.client.get_torrents.side_effect = get
        self.client.stop_torrents.side_effect = stop
        self.client.add_torrent.side_effect = lambda url, **kw: self.add(url) and Mock(id=123)
        self.run_search()
        self.assertTrue(plan_for(self.movie()).pending)
        def poll():
            self.now += 12
            self.db.remove()
            monitor_client(self.store, self.client, DownloaderType.TR.value, self.db.query(Task).all())

        poll()
        self.assertEqual(self.attempt().seconds, 0)
        status = 4
        poll()
        with self.store.writer() as db:
            db.query(Attempt).one().seconds = METADATA_TIMEOUT - 12
        poll()
        self.client.stop_torrents.assert_called_once_with(ids=[HASH])
        self.assertEqual(self.attempt().status, "failed")
        self.assertEqual(self.movie().STATE, "D")

    def prefer(self):
        save_preference(self.db(), "viewer", ReleasePreference(True, ("BTM",)))
        self.db.commit()
        return plan_for(self.movie())

    def test_4k_audio_tiers_are_track_specific(self):
        plan = self.prefer()
        for audio, tier in (("DDP5.1 Atmos",2), ("TrueHD.7.1.Atmos",2), ("DDPA 5.1",2),
                            ("DDP5.1",1), ("DD+ 5.1",1), ("E-AC-3.5.1",1), ("EAC3 5 1",1),
                            ("Dolby Digital Plus 5.1",1), ("AC3 5.1",0), ("DDP",0),
                            ("DDP2.0.DTS.5.1",0), ("DDP7.1",0), ("AAC5.1",0)):
            item = release(title=RELEASE.replace("DDPA 5.1",audio))
            self.assertEqual(plan.preference.item_tier(item),tier,audio)
            self.assertEqual(eligible(item, plan),tier>0,audio)
            self.assertEqual(eligible(item, plan, primary_only=True),tier==2,audio)
            self.assertEqual(Filter().check_torrent_filter(
                meta_info=item,filter_args={"prefer_atmos":True,"audio":["Atmos"],"pix":"4k","rule":-1}
            )[0],tier>0,audio)
        self.assertFalse(eligible(release(title=RELEASE.replace("2160p","1080p")),plan))

    def test_alternate_title_can_supply_atmos_after_4k_fallback(self):
        self.prefer()
        fallback = release(seeds=1500,title="Example.2026.2160p.WEB-DL.DV.DDP5.1.H265-BTM")
        primary = release(OTHER,seeds=5,title="Example.2026.2160p.WEB-DL.DDPA.5.1.H265-E")
        self.search.search_medias.side_effect = [[fallback],[primary]]
        with patch("app.searcher.media_search_titles",return_value=("Original","Alternative")):
            self.run_search()
        self.assertEqual(self.search.search_medias.call_count,2)
        self.assertEqual(list(self.torrents),[OTHER])

    def test_btm_wins_equal_score_after_failed_atmos_without_a_hard_group_filter(self):
        self.prefer()
        self.nearly_expired()
        self.tick("forcedMetaDL")
        fallback="Example.2026.2160p.WEB-DL.DV.DDP5.1.H265-"
        self.search.search_medias.side_effect=lambda **kw: [
            release(seeds=500), release('cd'*20, seeds=4),
            release("cc"*20, seeds=9999, title=fallback.replace("2160p","1080p")+"BTM"),
            release("dd"*20, seeds=9999, title=fallback.replace("DDP5.1","AAC5.1")+"BTM"),
            release("ee"*20, seeds=1500, title=fallback+"Other"),
            release(OTHER,seeds=55,title=fallback+"btm.mkv"),
        ]
        self.run_search("D")
        self.assertEqual(list(self.torrents),[HASH,OTHER])
        self.assertIsNone(self.movie().FILTER_TEAM)

    def test_non_preferred_5_1_survives_when_btm_is_missing(self):
        self.prefer()
        self.search.search_medias.side_effect=lambda **kw: [
            release(seeds=500,site="Magnet Cat"),
            release(OTHER,title="Example.2026.2160p.WEB-DL.EAC3.5.1-Other"),
        ]
        self.run_search()
        self.assertEqual(list(self.torrents),[OTHER])

    def test_exact_group_names_and_unrelated_subscription_rules(self):
        pref = ReleasePreference(True,("BTM","New.Group+1"))
        self.assertEqual(pref.group_priority("Film.2160p-btm.mkv"),2)
        self.assertEqual(pref.group_priority("[BTM] Film"),2)
        self.assertEqual(pref.group_priority("Film.2160p-New.Group+1"),1)
        self.assertEqual(pref.group_priority("Film.2160p-NewXGroup111"),0)
        self.assertEqual(pref.group_priority("BTM.2026.2160p-BTMPro"),0)
        self.assertEqual(pref.group_priority("Film.2160p-NotBTM"),0)
        self.prefer()
        row=self.movie()
        row.FILTER_AUDIO='["TrueHD"]'
        self.assertFalse(plan_for(row).preference.four_k_atmos)
        row.FILTER_AUDIO=None
        row.FILTER_PIX="1080p"
        self.assertFalse(plan_for(row).preference.four_k_atmos)
