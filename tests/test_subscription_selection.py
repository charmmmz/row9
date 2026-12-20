"""Rank the same qualified releases as the search results, without downloading files."""
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock, patch

from app.downloader import Downloader
from app.rss import Rss
from app.searcher import Searcher
from app.subscription_selection import score_release, stored_selection, valid_selection
from app.utils.types import MediaType, SearchType


def release(name, seeds, site=100, episodes=None):
    tv = episodes is not None
    return SimpleNamespace(
        org_string="Example." + name, title="Example", tmdb_id="42", resource_pix=None,
        resource_effect=None, resource_type=None, get_audio_encode_string=lambda: "",
        seeders=seeds, res_order=0, site_order=site, type=MediaType.TV if tv else MediaType.MOVIE,
        get_title_string=lambda: "Example (2026)", get_season_episode_string=lambda: "S01" + str(episodes),
        get_season_list=lambda: [1] if tv else [], get_episode_list=lambda: episodes or [],
        enclosure="", page_url="", save_path=None, download_setting=None,
    )


class SubscriptionSelectionTest(TestCase):
    def setUp(self):
        self.dl = object.__new__(Downloader.__closure__[0].cell_contents)
        self.dl._download_order = "seeder"
        self.dl.message = Mock()
        self.dl.download = Mock(return_value=(True, None))
        self.web = release("2160p.WEB-DL.HDR10.DDP5.1", "50", 90)
        self.remux = release("2160p.UHD.Remux.DV.TrueHD.7.1.Atmos", 10, 85)
        self.local = release("2160p.WEBRip.AAC", 2)
        self.items = [self.web, self.remux, self.local]
        self.score = {"mode": "score", "weight": 15}

    def best(self, selection):
        for item in self.items:
            item._subscription_selection = selection
        result, = self.dl.get_download_list(self.items)
        return result

    def test_three_modes_and_existing_filters(self):
        self.assertEqual([score_release(item) for item in self.items], [78, 91, 49])
        self.assertIs(self.best(self.score), self.remux)
        self.assertIs(self.best({"mode": "site"}), self.local)
        self.assertIs(self.best({"mode": "seeder"}), self.web)
        self.assertIs(self.best(None), self.web)
        self.dl._download_order = "site"
        self.assertIs(self.best(None), self.local)
        self.web.res_order = 99
        self.assertIs(self.best(self.score), self.web)
        self.remux._wish_rank = (1, 3)
        self.assertIs(self.best(self.score), self.remux)

    def test_score_matches_search_rounding_weight_thresholds_and_unknowns(self):
        a = release("2160p.UHD.Remux.DV.HDR10.HEVC.TrueHD.7.1.Atmos", 42)
        b = release("2160p.UHD.BluRay.DV.HDR10.DTS-X.7.1", 75)
        self.assertEqual([score_release(a), score_release(b)], [97, 98])
        self.assertEqual([score_release(a, 5), score_release(b, 5)], [99, 96])
        self.assertEqual(score_release(release("1080p.WEB-DL.DDP5.1.CHS", 42)), 53)
        self.assertEqual(score_release(release("TrueHD.DTS-HD.MA.AAC", None)), 32)
        self.assertEqual(score_release(release("Unknown", None)), 0)
        for n, points in [(None, 0), ("bad", 0), (0, 0), (1, 3), (4, 3), (5, 6), (19, 6),
                          (20, 12), (49, 12), (50, 15), (1000, 15)]:
            self.assertEqual(score_release(release("2160p", n)), 25 + points)
        self.items = [a, b]
        self.assertIs(self.best(self.score), b)
        self.assertIs(self.best(dict(self.score, weight=5)), a)
        self.items = [release("2160p", 20, 99), release("2160p", 21, 80)]
        self.assertIs(self.best(self.score), self.items[1])
        self.items[1].seeders = "20"
        self.assertIs(self.best(self.score), self.items[0])

    def test_season_pack_stays_first_and_scores_compete_within_the_pack(self):
        pack = release("S01.2160p.WEB-DL.DDP", 32, episodes=[])
        better = release("S01.2160p.Remux.HDR10.TrueHD", 5, episodes=[])
        episode = release("S01E01.2160p.Remux.DV.TrueHD.Atmos", 100, episodes=[1])
        for item in [pack, better, episode]:
            item._subscription_selection = self.score
        self.dl.get_torrent_episodes = Mock(return_value=([1, 2], None))
        need = {"42": [dict(season=1, episodes=[], total_episodes=2)]}
        chosen, remaining = self.dl.batch_download(SearchType.RSS, [episode, pack, better], need)
        self.assertEqual((chosen, remaining), ([better], {}))

    def test_automatic_search_passes_the_strategy_only_to_download(self):
        searcher = object.__new__(Searcher)
        searcher.progress = searcher.message = searcher.dbhelper = Mock()
        searcher.message.get_search_types.return_value = []
        searcher.search_medias = Mock(return_value=self.items)
        searcher.downloader = self.dl
        target = Mock(begin_season=None, keyword="Example", type=MediaType.MOVIE, tmdb_id="42")
        target.get_episode_list.return_value = []
        target.title, target.year = "Example", "2026"
        target.get_poster_image.return_value = target.get_backdrop_image.return_value = ""
        chosen, _, _, _ = searcher.search_one_media(target, SearchType.RSS, {},
                                                     filters={"selection": self.score, "pix": "4k"})
        self.assertIs(chosen, self.remux)
        filters = searcher.search_medias.call_args.kwargs["filter_args"]
        self.assertNotIn("selection", filters)
        self.assertEqual(filters["pix"], "4k")

    def test_malformed_options_never_override_server_order(self):
        for bad in ({"mode": "score"}, {"mode": "score", "weight": True},
                    {"mode": "score", "weight": 12}, {"mode": "seeder", "weight": 10},
                    {"mode": "site", "secret": 1}, {"mode": []}, "score", None):
            self.assertFalse(valid_selection(bad))
            self.assertIs(self.best(bad), self.web)
        self.assertIsNone(stored_selection("broken"))

    @patch("app.rss.RequestUtils")
    def test_rss_seeds_only_from_explicit_counts(self, request):
        fields = ['<seeders>19</seeders>', '<torznab:attr name="seeders" value="45"/>',
                  '<seeders>0</seeders>', '<seeders>-1</seeders>', '']
        body = ''.join(f'<item><title>Example</title><link>example</link>{attr}</item>' for attr in fields)
        request.return_value.get_res.return_value.text = f'<rss xmlns:torznab="urn:example">{body}</rss>'
        rows = Rss.parse_rssxml("https://example.invalid/feed")
        self.assertEqual([row.get("seeders") for row in rows], [19, 45, 0, None, None])
