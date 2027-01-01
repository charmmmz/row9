import json
from copy import deepcopy
from datetime import date
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock, patch

from sqlalchemy.orm import scoped_session, sessionmaker

from app.db.models import RSSMOVIES
from app.douban_wish import DEFAULTS, edited_rule, library_check, match_release, stored_rule
from app.doubansync import DoubanSync
from app.downloader import Downloader
from app.helper import DbHelper
from app.rss import Rss
from app.searcher import Searcher
from app.subscribe import Subscribe
from app.utils.types import MediaType, SearchType
from tests.test_activity_review import ReviewFixture
from web.backend.douban_wish import preview


def release(name, seeders=10):
    item = Mock(org_string=name, resource_pix="", title="Coast", year="2025", type=MediaType.MOVIE,
                tmdb_id="42", tmdb_info={"id": 42}, seeders=seeders, res_order=0, site_order=0,
                begin_season=None, keyword=None, en_name="Coast", cn_name="Coast", overview="Coast",
                vote_average="8", douban_id="44")
    item.get_episode_list.return_value = []
    item.set_torrent_info.side_effect = lambda **fields: vars(item).update(fields)
    item.get_season_list.return_value = []
    item.get_name.return_value = item.title
    item.get_title_string.return_value = "Coast (2025)"
    item.get_message_image.return_value = item.get_poster_image.return_value = ""
    return item


class WishRules(TestCase):
    def test_alternate_title_before_fallback(self):
        searcher = object.__new__(Searcher)
        searcher.message = Mock()
        searcher.message.get_search_types.return_value = []
        searcher.progress = Mock()
        searcher.dbhelper = Mock()
        searcher.downloader = Mock()
        searcher.downloader.batch_download.return_value = [], {}
        first, second = release("Coast.1080p"), release("Coast.2160p")
        searcher.search_medias = Mock(side_effect=[[first], [second]])
        movie = release("Coast")
        movie.cn_name = "海岸"
        rule = dict(DEFAULTS["film"], fallback="lower")
        searcher.search_one_media(movie, SearchType.RSS, {}, filters={"wish_rule": rule})
        self.assertEqual(searcher.search_medias.call_count, 2)
        self.assertEqual(searcher.downloader.batch_download.call_args.kwargs["media_list"], [first, second])

    def test_target_episodes_win_over_lower_season_pack(self):
        rule = dict(DEFAULTS["film"], fallback="lower")
        pack, episode = release("Coast.S01.1080p"), release("Coast.S01E01.2160p")
        for item in (pack, episode):
            item.type = MediaType.TV
            item.get_season_list.return_value = [1]
            self.assertTrue(match_release(item, rule))
        episode.get_episode_list.return_value = [1]
        cls = Downloader.__closure__[0].cell_contents
        dl = object.__new__(cls)
        dl.message = Mock()
        dl.download = Mock(return_value=(True, None))
        dl.get_torrent_episodes = Mock(return_value=([1], None))
        needs = {"42": [dict(season=1, episodes=[], total_episodes=1)]}
        items, left = dl.batch_download(SearchType.RSS, [pack, episode], needs)
        self.assertEqual(items, [episode])
        self.assertEqual(left, {})
        dl.get_torrent_episodes.assert_not_called()

    def test_target_before_preferences_then_existing_tiebreaker(self):
        rule = dict(DEFAULTS["film"], fallback="lower")
        items = [release("Coast.1080p.BluRay.TrueHD.DV", 500), release("Coast.4K.WEB-DL", 200),
                 release("Coast.2160p.Blu-ray.DV.DTS-HD.MA", 10), release("Coast.2160p.BluRay.DV.TrueHD", 20)]
        self.assertTrue(all(match_release(item, rule) for item in items))
        self.assertEqual([item._wish_rank for item in items], [(0, 3), (1, 0), (1, 3), (1, 3)])
        cls = Downloader.__closure__[0].cell_contents
        downloader = object.__new__(cls)
        downloader._download_order = "seeder"
        self.assertEqual(downloader.get_download_list(items), [items[-1]])
        self.assertFalse(match_release(release("Coast.720p"), rule))
        self.assertFalse(match_release(release("Coast.1080p"), DEFAULTS["film"]))
        self.assertFalse(match_release(release("Coast.1080p"), rule, 1080))
        self.assertFalse(match_release(release("Coast.BluRay"), rule))
        self.assertTrue(match_release(release("Coast.BluRay"), dict(rule, target="0")))
        self.assertFalse(match_release(release("Coast.4k"), stored_rule("invalid")))

    def test_manual_changes_are_not_ignored(self):
        row = RSSMOVIES(FILTER_PIX="4k", WISH_RULE=json.dumps(dict(DEFAULTS["film"], fallback="lower")))
        rule = stored_rule(edited_rule(row, "1080p", True))
        self.assertEqual((rule["target"], rule["fallback"], rule["library"]), ("1080", "wait", "upgrade"))
        self.assertEqual(stored_rule(edited_rule(row, "4k"))["fallback"], "lower")

    def test_upgrade_requires_verified_resolution_per_file_and_complete_season(self):
        item, dl = release("Coast"), Mock()
        dl.check_exists_medias.return_value = True, {}, []
        rule = dict(DEFAULTS["film"], library="upgrade")
        specs = [dict(basis="server", resolution="1080p", inferred=[])]
        row = SimpleNamespace(ITEM_TYPE="Movie")
        with patch("app.db.media_db.MediaDb.film_rows", return_value=[row]):
            row.SHELF_SPECS = json.dumps(specs)
            self.assertEqual(library_check(dl, item, rule), (False, {}, 1080))
            self.assertTrue(library_check(dl, item, DEFAULTS["film"])[0])
            for additional in (dict(basis="server", resolution="4K"), dict(basis="filename", resolution="720p")):
                row.SHELF_SPECS = json.dumps(specs + [additional])
                self.assertTrue(library_check(dl, item, rule)[0])
            row.ITEM_TYPE = "Series"
            row.SHELF_SPECS = json.dumps([dict(specs[0], season=2, episode=n) for n in (1, 2)])
            self.assertTrue(library_check(dl, item, rule, 2, 3)[0])
            exists, need, floor = library_check(dl, item, rule, 2, 2)
            self.assertFalse(exists)
            self.assertEqual((need["42"][0]["season"], floor), (2, 1080))

    def test_preview_scenarios(self):
        prefs = deepcopy(dict(DEFAULTS, enabled=True))
        self.assertEqual(preview(prefs, "film", "hd")["status"], "wait")
        prefs["film"]["fallback"] = "lower"
        self.assertTrue(preview(prefs, "film", "hd")["items"][0]["chosen"])
        self.assertEqual(preview(prefs, "film", "in")["status"], "skip")
        prefs["film"]["library"] = "upgrade"
        self.assertEqual(preview(prefs, "film", "in")["status"], "take")
        self.assertEqual(preview(prefs, "tv", "all")["items"][0]["title"], "1080p · WEB-DL")
        prefs["enabled"] = False
        self.assertFalse(any(i["chosen"] for i in preview(prefs, "film", "all")["items"]))


class WishFlow(ReviewFixture):
    def setUp(self):
        super().setUp()
        self.cfg = {"douban": dict(users=[""], interval="1", days="2", types="wish", cookie="cookie-private")}
        self.config = self.mock("web.backend.douban_wish.Config").return_value
        self.config.get_config.side_effect = lambda node=None: self.cfg[node] if node else self.cfg
        self.config.save_config.side_effect = self.cfg.update
        self.mock("web.security.token_user").side_effect = lambda token: self.user if token == "test-token" else None
        self.mock("web.security.is_api_key_authorized").return_value = False
        self.path = "/api/web/douban-wish"
        self.native = "/api/v1/mobile/companion/douban-wish"
        self.headers = {"Authorization": "test-token"}
        self.csrf = {"X-UI-CSRF": "test"}

    def test_admin_round_trip_across_clients_and_stale_write(self):
        response = self.client.get(self.path)
        self.assertEqual(response.status_code, 200)
        self.assertNotIn("cookie-private", response.text)
        self.assertIn("用户 ID", response.json["warning"])
        data = response.json
        prefs = data["preferences"]
        prefs["tv"]["target"] = "2160"
        prefs["enabled"] = True
        body = dict(action="save", confirm=True, preferences=prefs, revision=data["revision"])
        self.assertEqual(self.client.post(self.path, json=body).status_code, 403)
        result = self.client.post(self.native, json=body, headers=self.headers)
        self.assertEqual(result.status_code, 200, result.text)
        self.assertEqual(self.client.get(self.path).json["preferences"], prefs)
        self.assertEqual(self.client.post(self.path, json=body, headers=self.csrf).status_code, 409)
        self.assertEqual(self.cfg["douban"]["cookie"], "cookie-private")
        self.assertEqual(self.config.save_config.call_count, 1)
        self.user.id = 42
        self.assertEqual(self.client.get(self.native, headers=self.headers).status_code, 403)
        self.assertEqual(self.client.post(self.native, headers=self.headers, json=body).status_code, 403)

    def test_preview_and_invalid_drafts_cannot_save(self):
        data = self.client.get(self.path).json
        body = dict(action="preview", preferences=data["preferences"], kind="film", scene="all")
        self.assertEqual(self.client.post(self.path, json=body, headers=self.csrf).json["status"], "skip")
        body.update(action="save", confirm=True, revision=data["revision"])
        for patch_value in ({"enabled": "false"}, {"users": ["oops"]},
                            {"film": dict(DEFAULTS["film"], audio=["unknown"])}, {"tv": None}):
            request = dict(body, preferences={**data["preferences"], **patch_value})
            self.assertEqual(self.client.post(self.path, json=request, headers=self.csrf).status_code, 400)
        self.config.save_config.assert_not_called()

    def test_wish_to_subscription_to_search_and_rss(self):
        sessions = scoped_session(sessionmaker(bind=self.engine, expire_on_commit=False))
        self.addCleanup(sessions.remove)
        for target, value in (("app.db.main_db._Session", sessions), ("app.doubansync._Engine", self.engine)):
            p = patch(target, value)
            p.start()
            self.addCleanup(p.stop)
        self.mock("app.doubansync.sleep")
        film = release("Coast.2025")
        self.mock("app.doubansync.MetaInfo").return_value = film
        self.mock("app.subscribe.WebUtils.get_mediainfo_from_id").return_value = film
        sync = object.__new__(DoubanSync)
        sync.dbhelper = DbHelper()
        sync.subscribe = sub = object.__new__(Subscribe)
        sub.dbhelper = sync.dbhelper
        sub.sites, sub.indexer = Mock(), Mock()
        sub.gen_rss_note = Mock(return_value=None)
        sync.message, sync.douban = Mock(), Mock()
        sync.douban.get_douban_wish.side_effect = lambda **kw: [] if kw["start"] else [
            dict(id=44, date=date.today().isoformat())]
        sync.douban.get_douban_detail.return_value = dict(title="Coast", year="2025")
        sync._wish = deepcopy(dict(DEFAULTS, enabled=False))
        sync._interval, sync._types, sync._days, sync._users = 1, ["wish"], 2, ["account"]
        sync._auto_search = sync._auto_rss = True
        sync.sync()
        self.assertEqual(sync.dbhelper.get_douban_search_state("Coast", "2025")[0], "NEW")
        sync._wish["enabled"] = True
        sync.sync()
        sync._wish["film"]["target"] = "1080"
        sync.sync()
        sync.message.send_rss_success_message.assert_called_once()
        self.assertEqual(sync.dbhelper.get_douban_search_state("Coast", "2025")[0], "RSS")
        queued = sub.get_subscribe_movies(state="D", with_owner=True)
        self.assertEqual(len(queued), 1)
        self.assertEqual(next(iter(queued.values()))["wish_rule"]["target"], "2160")
        sub._Subscribe__get_media_info = Mock(return_value=film)
        sub.downloader = Mock()
        sub.downloader.check_exists_medias.return_value = False, {}, []
        sub.searcher = searcher = object.__new__(Searcher)
        searcher.progress = Mock()
        searcher.dbhelper = Mock()
        searcher.search_medias = Mock(return_value=[release("Coast.1080p")])
        searcher.downloader = sub.downloader
        sub.subscribe_search_movie()
        sub.downloader.batch_download.assert_not_called()
        self.assertEqual(len(sub.get_subscribe_movies(state="R")), 1)
        rss = object.__new__(Rss)
        rss._sites = [dict(name="example", rssurl="example")]
        rss.subscribe, rss.downloader = sub, sub.downloader
        rss.dbhelper, rss.media, rss.filter = Mock(), Mock(), Mock()
        rss.dbhelper.is_torrent_rssd.return_value = False
        rss.media.get_cache_info.return_value = {}
        rss.media.get_media_info.side_effect = lambda title: release(title)
        rss.filter.check_torrent_filter.return_value = True, 0, ""
        rss.parse_rssxml = Mock(return_value=[dict(title="Coast." + q, enclosure=q, seeders=10)
                                             for q in ("1080p", "2160p")])
        rss.downloader.batch_download.return_value = [], {}
        rss.rssdownload()
        rss.downloader.batch_download.assert_called_once()
        self.assertEqual([v.org_string for v in rss.downloader.batch_download.call_args.args[1]], ["Coast.2160p"])
