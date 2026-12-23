"""Season subscriptions, using the real title parser and no live downloads."""
from unittest import TestCase
from unittest.mock import Mock, patch

from app.downloader import Downloader
from app.media.meta import MetaInfo
from app.media.tmdbv3api.as_obj import AsObj
from app.rss import Rss
from app.searcher import Searcher
from app.subscribe import Subscribe, season_need
from app.subscription_selection import SeasonPack, season_finished
from app.utils.types import MediaType, SearchType


def series(last_season=2, last_episode=4, status="Returning Series", episode_type="standard"):
    return AsObj(id=42, status=status, name="Example", media_type=MediaType.TV,
                 first_air_date="2020-01-01", original_language="en", original_name="Example",
                 seasons=[{"season_number": n, "episode_count": 4} for n in (1, 2)],
                 last_episode_to_air=dict(season_number=last_season, episode_number=last_episode,
                                          air_date="2021-05-01", episode_type=episode_type))


def release(tag, seeds=10, name="Example"):
    item = MetaInfo(f"{name}.2020.{tag}.2160p.WEB-DL.DDP5.1", mtype=MediaType.TV)
    item.set_tmdb_info(series())
    item.set_torrent_info(seeders=seeds, enclosure=item.org_string)
    return item


class SeasonPackTest(TestCase):
    def setUp(self):
        self.dl = object.__new__(Downloader.__closure__[0].cell_contents)
        self.dl._download_order = "seeder"
        self.dl.message = Mock()
        self.dl.download = Mock(return_value=(True, None))
        self.dl.get_torrent_episodes = Mock(return_value=([], None))
        self.need = season_need(42, 1, 4, 1, None, tv_info=series())

    def test_finished_season_is_not_just_the_series_status_or_announced_count(self):
        self.assertTrue(season_finished(series(last_episode=1), 1, 4))
        self.assertTrue(season_finished(series(episode_type="finale"), 2, 4))
        self.assertTrue(season_finished(series(status="Ended"), 2, 4))
        self.assertFalse(season_finished(series(status="Canceled", last_episode=3), 2, 4))
        self.assertFalse(season_finished(series(), 2, 4))
        self.assertFalse(season_finished(series(), 1, 3))
        self.assertFalse(season_finished({}, 1, 4))
        info = series(episode_type="finale")
        info.next_episode_to_air = {"season_number": 2}
        self.assertFalse(season_finished(info, 2, 4))
        info.next_episode_to_air = None
        for date in ("", None, "2999-12-31"):
            info.last_episode_to_air.air_date = date
            self.assertFalse(season_finished(info, 2, 4))

    def test_only_the_full_missing_range_qualifies(self):
        self.assertIsNotNone(SeasonPack.from_needs(self.need))
        for start, remaining, library in [(2, None, None), (1, [1, 2, 4], None),
                                           (1, None, {42: [dict(season=1, episodes=[2, 3, 4])]})]:
            need = season_need(42, 1, 4, start, remaining, library, tv_info=series())
            self.assertIsNone(SeasonPack.from_needs(need))

    def test_search_and_rss_share_the_same_season_scope(self):
        row = dict(id=17, name="Example", year="2020", season="S01", total=4, tmdbid="42")
        sub = object.__new__(Subscribe)
        sub.dbhelper, sub.downloader, sub.searcher = Mock(), Mock(), Mock()
        sub.get_subscribe_tvs = Mock(return_value={"17": row})
        sub.get_subscribe_movies = Mock(return_value={})
        sub.get_subscribe_tv_episodes = Mock(return_value=None)
        sub._Subscribe__get_media_info = Mock(return_value=release("S01"))
        sub.downloader.check_exists_medias.return_value = False, {42: [dict(season=1, episodes=[])]}, []
        sub.searcher.search_one_media.return_value = None, self.need, 0, 0
        sub.subscribe_search_tv()
        self.assertEqual(sub.searcher.search_one_media.call_args.kwargs["no_exists"], self.need)

        rss = object.__new__(Rss)
        rss._sites = [dict(name="A", rssurl="example")]
        rss.subscribe, rss.downloader = sub, sub.downloader
        rss.dbhelper, rss.media = Mock(), Mock()
        rss.dbhelper.is_torrent_rssd.return_value = False
        rss.media.get_cache_info.return_value = {}
        rss.media.get_media_info.return_value = release("S01E01-E04")
        rss.parse_rssxml = Mock(return_value=[dict(title="Example.S01E01-E04", enclosure="test")])
        rss.check_torrent_rss = Mock(return_value=(True, [], row))
        rss.download_subscription_batches = Mock()
        rss.rssdownload()
        self.assertEqual(rss.download_subscription_batches.call_args.args[1], {17: self.need})

    def test_recognizes_complete_ranges_and_rejects_partial_or_other_seasons(self):
        pack = SeasonPack.from_needs(self.need)
        for tag in ("S01", "S01.Complete", "Season.1", "S01E01-E04", "S01E01-04"):
            self.assertTrue(pack.matches(release(tag)), tag)
        for tag in ("S01E01-E03", "S01E01-E05", "S02", "S01-S02", "S01.Part.1", "S01.Vol.2", "Complete"):
            self.assertFalse(pack.matches(release(tag)), tag)

    def test_fully_numbered_pack_beats_popular_singles_and_competes_by_strategy(self):
        single, numbered, plain = release("S01E01", 100), release("S01E01-E04", 10), release("S01", 1)
        for item in (single, numbered, plain):
            item._subscription_selection = {"mode": "score", "weight": 15}
        chosen, left = self.dl.batch_download(SearchType.RSS, [single, plain, numbered], self.need)
        self.assertEqual((chosen, left), ([numbered], {}))
        self.dl.download.assert_called_once()

    def test_wrong_file_numbers_and_failed_pack_fall_through_to_another_pack(self):
        bad, failed, valid = release("S01E01-E04", 90), release("S01", 70), release("S01.Complete", 1)
        self.dl.get_torrent_episodes.side_effect = [([1, 2, 3, 5], "bad"), ([1, 2, 3, 4], "first"),
                                                    ([1, 2, 3, 4], "second")]
        self.dl.download.side_effect = [(False, "unavailable"), (True, None)]
        chosen, left = self.dl.batch_download(SearchType.RSS, [bad, failed, valid, release("S01E02", 100)], self.need)
        self.assertEqual((chosen, left), ([valid], {}))
        self.assertEqual([c.kwargs["torrent_file"] for c in self.dl.download.call_args_list], ["first", "second"])

    @patch("app.downloader.downloader.Torrent")
    def test_another_seasons_files_cannot_fill_a_gap(self, torrent):
        del self.dl.get_torrent_episodes
        self.dl.sites = Mock()
        self.dl.sites.get_site_attr.return_value = {"cookie": "test"}
        files = ["Example.S01E01.mkv", "Example.S01E02.mkv", "Example.S01E03.mkv",
                 "Example.S02E04.mkv", "Example.S01E04.srt"]
        torrent.return_value.get_torrent_info.return_value = ("test", None, None, files, "")
        chosen, left = self.dl.batch_download(SearchType.RSS, [release("S01")], self.need)
        self.assertFalse(chosen)
        self.assertTrue(left)
        self.dl.download.assert_not_called()

    def test_partial_packs_then_singles_only_fill_uncovered_episodes(self):
        multi, last = release("S01E01-E02", 1), release("S01E04", 40)
        options = [release("S01.Part.1", 150), release("S01E01", 100), release("S01E02", 90), multi, last]
        chosen, left = self.dl.batch_download(SearchType.RSS, options, self.need)
        self.assertEqual(chosen, [multi, last])
        self.assertEqual(left[42][0]["episodes"], [3])
        self.assertIsNone(SeasonPack.from_needs(left))

    def test_current_season_does_not_gain_pack_preference(self):
        need = season_need(42, 2, 4, 1, None, tv_info=series(last_episode=2))
        single, partial = release("S02E01", 100), release("S02E01-E02", 1)
        selected, left = self.dl.batch_download(SearchType.RSS, [single, partial], need)
        self.assertEqual(selected, [single])
        self.assertEqual(left[42][0]["episodes"], [2, 3, 4])

    def test_target_resolution_remains_above_lower_quality_pack(self):
        episode, pack = release("S01E04"), release("S01E01-E04", 100)
        episode._wish_rank, pack._wish_rank = (1, 0), (0, 3)
        chosen, left = self.dl.batch_download(SearchType.RSS, [pack, episode], self.need)
        self.assertEqual(chosen, [episode])
        self.assertEqual(left[42][0]["episodes"], [1, 2, 3])

    @patch("app.searcher.media_search_titles", return_value=("示例", "Example"))
    def test_active_search_retries_for_a_pack_before_using_a_single(self, titles):
        searcher = object.__new__(Searcher)
        searcher.progress, searcher.dbhelper, searcher.message = Mock(), Mock(), Mock()
        searcher.message.get_search_types.return_value = []
        searcher.downloader = self.dl
        target = release("S01")
        numbered = release("S01E01-E04")
        searcher.search_medias = Mock(side_effect=[[release("S01E01", 100)], [numbered]])
        result, _, _, count = searcher.search_one_media(target, SearchType.RSS, self.need, sites=["A"],
                                                        filters={"pix": "4k", "selection": {"mode": "seeder"}})
        self.assertEqual((result, count), (numbered, 1))
        calls = searcher.search_medias.call_args_list
        self.assertEqual([c.kwargs["key_word"] for c in calls], ["Example S01", "示例"])
        for call in calls:
            filters = call.kwargs["filter_args"]
            self.assertEqual((filters["site"], filters["pix"], filters["season"]), (["A"], "4k", [1]))
