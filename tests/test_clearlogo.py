from concurrent.futures import ThreadPoolExecutor
from io import BytesIO
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase
from unittest.mock import Mock, patch

from PIL import Image
from cacheout import Cache
from requests.exceptions import SSLError

from app.media.tmdbv3api.as_obj import AsObj
from app.media.logo_cache import LogoCache
from tests import test_web_ui as webcase
from web.action import WebAction
from web.backend import logo_warmup
from web.backend.clearlogo import prepare_logo


def artwork(size=(500, 140), color=(255, 125, 70, 255)):
    canvas = Image.new("RGBA", size)
    canvas.paste(color, (10, 10, size[0] - 10, size[1] - 10))
    canvas.paste((0, 0, 0, 0), (14, 14, 19, 19))
    buf = BytesIO()
    canvas.save(buf, "PNG")
    return buf.getvalue()


class ClearLogoTest(TestCase):
    def setUp(self):
        folder = TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.cache = LogoCache(Path(folder.name) / "logos.sqlite3")
        store = patch("web.backend.clearlogo.logo_cache", return_value=self.cache)
        store.start()
        self.addCleanup(store.stop)
        hints = patch("web.backend.logo_warmup.logo_cache", return_value=self.cache)
        hints.start()
        self.addCleanup(hints.stop)
        self.web = webcase.WebUiTest()
        self.web.setUp()
        self.addCleanup(self.web.doCleanups)
        self.get = self.web.client.get

    def test_only_readable_transparent_marks_are_returned_with_original_colors(self):
        for bad in (b"not an image", artwork((50, 40)), artwork((200, 400)), artwork((1200, 50))):
            self.assertIsNone(prepare_logo(bad))
        self.assertIsNone(prepare_logo(artwork(color=(10, 10, 10, 255))))
        for alpha in (0, 255):
            buf = BytesIO()
            Image.new("RGBA", (400, 160), (255, 255, 255, alpha)).save(buf, "PNG")
            self.assertIsNone(prepare_logo(buf.getvalue()))
        with Image.open(BytesIO(prepare_logo(artwork()))) as image:
            self.assertEqual(image.size, (480, 120))
            self.assertEqual(image.getpixel((0, 0)), (255, 125, 70, 255))
            self.assertEqual(image.getpixel((5, 5))[3], 0)

    @patch("web.backend.clearlogo.tmdb_cache")
    @patch("web.backend.clearlogo.Media")
    @patch("web.backend.film_detail.Media")
    def test_logo_lookup_is_lazy_and_uses_the_original_then_server_language(self, catalog, media, cache):
        self.web.login()
        catalog.return_value.tmdb.language = "zh-CN"
        catalog.return_value.get_tmdb_info.return_value = AsObj(id=42, original_language="ja", title="Movie")
        path = self.get("/api/web/films/MOV/42/info").json["logo"]
        self.assertIn("lang=zh", path)
        media.assert_not_called()
        source = media.return_value.movie
        source.language = "zh-CN"
        source.images.return_value = AsObj(id=42, logos=[
            {"iso_639_1": "en", "file_path": "/English.png"},
            {"iso_639_1": "ja", "file_path": "https://invalid.test/wrong.png"},
            {"iso_639_1": "zh", "file_path": "/Chinese.png"},
            {"iso_639_1": "ja", "file_path": "/Japanese.png"},
        ])
        cache.return_value.image.side_effect = [("image/png", b"broken"), ("image/png", artwork())]
        response = self.get(path)
        self.assertEqual(response.mimetype, "image/png")
        self.assertEqual(response.status_code, 200)
        source.images.assert_called_once_with("42", include_image_language="ja,zh,en,null")
        self.assertEqual([c.args[0] for c in cache.return_value.image.call_args_list],
                         ["https://image.tmdb.org/t/p/w500/Japanese.png", "https://image.tmdb.org/t/p/w500/Chinese.png"])
        media.return_value.tv.images.assert_not_called()

    @patch("web.backend.clearlogo.tmdb_cache")
    @patch("web.backend.clearlogo.Media")
    def test_series_rejects_other_titles_and_survives_missing_art(self, media, cache):
        url = "/tmdb/logo?kind=TV&id=12&original=en&lang=en"
        self.assertEqual(self.get(url).json["code"], 403)
        media.assert_not_called()
        with patch("web.security.token_user", return_value=self.web.user):
            headers = {"Authorization": "personal"}
            self.web.user.pris = "探索"
            self.assertEqual(self.get(url.replace("12", "DB:12"), headers=headers).status_code, 400)
            source = media.return_value.tv
            source.language = "en-US"
            source.images.side_effect = [AsObj(id=13, logos=[{"file_path": "/other.png"}]),
                                         AsObj(id=12, logos=[]), TimeoutError]
            for _ in range(3):
                self.assertEqual(self.get(url, headers=headers).status_code, 204)
            source.images.assert_called_with("12", include_image_language="en,null")
            media.return_value.movie.images.assert_not_called()
            cache.assert_not_called()

    @patch("web.backend.clearlogo.RequestUtils")
    @patch("web.main.Config")
    def test_library_logo_requires_library_permission_and_does_not_use_framing(self, config, network):
        self.web.login()
        url = "/mediaserver/image?item_id=s1&image_type=Logo&tag=v1&framing=1"
        self.web.user.pris = "探索"
        self.assertEqual(self.get(url).status_code, 403)
        network.assert_not_called()
        self.web.user.pris = "我的媒体库"
        config.return_value.get_config.side_effect = {
            "media": {"media_server": "jellyfin"}, "jellyfin": {"host": "https://jf.example", "api_key": "test"}
        }.get
        network.return_value.get_res.return_value = Mock(status_code=200, content=artwork())
        response = self.get(url)
        self.assertEqual(response.mimetype, "image/png")
        self.assertIn("private", response.headers["Cache-Control"])
        self.assertNotIn("X-Row9-Frame", response.headers)
        network.return_value.get_res.assert_called_once_with(
            url="https://jf.example/Items/s1/Images/Logo",
            params={"format": "Png", "maxWidth": 780, "quality": 88})
        network.return_value.get_res.return_value.content = b"bad image"
        self.assertEqual(self.get(url).data, response.data)
        self.assertEqual(network.return_value.get_res.call_count, 1)
        self.web.user.pris = "探索"
        self.assertEqual(self.get(url).status_code, 403)
        self.web.user.pris = "我的媒体库"
        self.assertEqual(self.get(url.replace("tag=v1", "tag=v2")).status_code, 204)
        self.assertEqual(network.return_value.get_res.call_count, 2)

    def test_prepared_art_survives_restart_but_failures_and_expired_entries_retry(self):
        now = 1000
        cache = LogoCache(self.cache.path, clock=lambda: now)
        load = Mock(side_effect=[None, b"", b"first", b"updated"])
        self.assertIsNone(cache.resolve("key", load))
        self.assertEqual(cache.resolve("key", load), b"")
        self.assertEqual(cache.resolve("key", load), b"")
        now += 3 * 3600
        with ThreadPoolExecutor(max_workers=6) as pool:
            self.assertEqual(list(pool.map(lambda _: cache.resolve("key", load), range(12))), [b"first"] * 12)
        cache = LogoCache(self.cache.path, clock=lambda: now)
        self.assertEqual(cache.resolve("key", load), b"first")
        now += 7 * 86400
        self.assertEqual(cache.resolve("key", load), b"updated")
        self.assertEqual(load.call_count, 4)

    def test_storage_is_bounded_and_unavailable_storage_does_not_break_reads(self):
        cache = LogoCache(self.cache.path, limit=5)
        self.assertEqual(cache.resolve("one", lambda: b"abc"), b"abc")
        self.assertEqual(cache.resolve("two", lambda: b"xyz"), b"xyz")
        self.assertEqual(cache.resolve("one", lambda: b"new"), b"new")
        blocked = LogoCache(self.cache.path / "unwritable")
        self.assertEqual(blocked.resolve("one", lambda: b"abc"), b"abc")

    @patch("web.backend.logo_warmup.Config")
    @patch("web.backend.logo_warmup._workers")
    def test_queue_is_bounded_deduplicated_and_strips_personal_fields(self, workers, config):
        config.return_value.get_config.side_effect = {"app": {"rmt_tmdbkey": "configured"},
                                                      "media": {"media_server": "jellyfin"}}.get
        items = [{"item_id": "abc", "tmdbid": "42", "media_server": "jellyfin", "progress_percent": 70,
                  "account": "private", "key": "local:abc"}, {"type": "TV", "tmdbid": 42},
                 {"type": "person", "tmdbid": 13}, {"tmdbid": "DB:14"}, {"item_id": "../file"}]
        with patch.object(logo_warmup, "_pending", set()), patch.object(logo_warmup, "_recent", Cache()):
            logo_warmup.warm_logos(items, library=True)
            logo_warmup.warm_logos(items, library=True)
            workers.submit.assert_called_once()
            self.assertEqual(workers.submit.call_args.args[1], [("MOV", "42", "abc"), ("TV", "42", "")])
            logo_warmup.warm_logos(items, library=False)
            self.assertEqual(workers.submit.call_args.args[1], [("MOV", "42", ""), ("TV", "42", "")])
            self.assertFalse(workers.submit.call_args.args[2][-1])
            for start in (100, 200, 300, 400):
                logo_warmup.warm_logos([{"tmdbid": n} for n in range(start, start + 50)])
            self.assertEqual(len(logo_warmup._pending), 96)
            self.assertNotIn("private", str(workers.submit.call_args_list))

    def test_discovery_and_mobile_only_schedule_returned_recommendations(self):
        items = [{"item_id": "abc", "tmdbid": "42", "media_server": "jellyfin"}]
        with patch("web.action.ViewingProfiles"), patch("web.action.ForYouService") as service, \
                patch("web.action.warm_logos") as warm, patch("web.action.request_user", return_value=self.web.user):
            service.return_value.get_page.return_value = {"code": 0, "sections": [{"items": items}]}
            WebAction.get_for_you()
            warm.assert_called_once_with(items, library=True)
            self.web.user.pris = "探索"
            WebAction.get_mobile_for_you()
            warm.assert_called_with(items, library=False)
        with patch("web.action.RecommendationService") as service, patch("web.action.warm_logos") as warm:
            service.return_value.get_recommend.return_value = {"code": 0, "Items": items}
            WebAction().get_recommend({"type": "TRENDING", "page": 1})
            WebAction().get_recommend({"type": "TRENDING", "page": 2})
            WebAction().get_recommend({"type": "SEARCH", "page": 1})
            warm.assert_called_once_with(items, library=True)

    @patch("web.backend.logo_warmup.MediaDb")
    def test_public_charts_match_by_type_and_keep_explicit_library_copies(self, database):
        database.return_value.search_candidates.return_value = [
            Mock(ITEM_TYPE="Movie", TMDBID="42", ITEM_ID="first"),
            Mock(ITEM_TYPE="Movie", TMDBID="42", ITEM_ID="other"),
            Mock(ITEM_TYPE="Episode", TMDBID="42", ITEM_ID="episode"),
            Mock(ITEM_TYPE="Series", TMDBID="42", ITEM_ID="series"),
        ]
        cards = [("MOV", "42", ""), ("TV", "42", ""), ("MOV", "42", "specific")]
        matches = logo_warmup._library_copies(cards)
        self.assertEqual([matches[c] for c in cards], ["first", "series", "specific"])
        database.return_value.search_candidates.assert_called_once_with("Jellyfin", ["42"], [])

    @patch("web.backend.clearlogo.tmdb_cache")
    @patch("web.backend.clearlogo.Media")
    @patch("web.backend.logo_warmup.RequestUtils")
    @patch("web.backend.clearlogo.RequestUtils")
    def test_first_http_read_reuses_matching_jellyfin_and_tmdb_fallback_without_network(
            self, library, tags, media, cdn):
        self.web.login()
        settings = {"media": {"media_server": "jellyfin"},
                    "jellyfin": {"host": "jf.example", "api_key": "not-a-real-secret"}}
        tags.return_value.get_res.return_value.json.return_value = {"Items": [
            {"Id": "a", "Type": "Movie", "ProviderIds": {"Tmdb": "42"}, "ImageTags": {"Logo": "v1"}},
            {"Id": "b", "Type": "Series", "ProviderIds": {"Tmdb": "43"}, "ImageTags": {"Logo": "v2"}},
            {"Id": "c", "Type": "Movie", "ProviderIds": {"Tmdb": "999"}, "ImageTags": {"Logo": "v3"}},
            {"Id": "d", "Type": "BoxSet", "ProviderIds": {"Tmdb": "45"}},
        ]}
        tags.return_value.get_res.return_value.status_code = 200
        library.return_value.get_res.side_effect = [Mock(status_code=200, content=artwork()),
                                                   Mock(status_code=200, content=artwork(color=(0, 0, 0, 255)))]
        source = media.return_value.tv
        source.language = "zh-CN"
        source.details.return_value = AsObj(id=43, original_language="ja")
        source.images.return_value = AsObj(id=43, logos=[{"iso_639_1": "ja", "file_path": "/Title.png"}])
        cdn.return_value.image.return_value = ("image/png", artwork((400, 140)))
        cards = [("MOV", "42", "a"), ("TV", "43", "b"), ("MOV", "44", "c"), ("MOV", "45", "d")]
        with patch.object(logo_warmup, "_recent", Cache()), patch.object(logo_warmup, "Config") as config, \
                patch.object(logo_warmup, "Media", media), patch("web.main.Config", config):
            config.return_value.get_config.side_effect = settings.get
            logo_warmup._warm(cards, ("zh-CN", "", True))
            items = [list(card) for card in cards]
            paths = ["/mediaserver/image?item_id=a&image_type=Logo&tag=v1",
                     "/tmdb/logo?kind=TV&id=43&original=ja&lang=zh", None, None]
            self.assertEqual(self.web.post("discover/logos", {"items": items}).json["logos"], paths)
            self.web.user.pris = "探索"
            self.assertEqual(self.web.post("discover/logos", {"items": items}).json["logos"], [None, *paths[1:]])
            self.web.user.pris = "我的媒体库,探索"
            with patch("web.security.token_user", return_value=self.web.user):
                result = self.web.client.post("/api/v1/mobile/companion/discover/logos",
                                              headers={"Authorization": "personal"}, json={"items": items})
                self.assertEqual(result.json["logos"], paths)
            for path in paths[:2]:
                self.assertEqual(self.get(path + "&preload=1").status_code, 200)
            self.assertEqual(tags.return_value.get_res.call_args.kwargs["params"]["Ids"], "a,b,c,d")
            media.return_value.movie.details.assert_not_called()
            source.details.assert_called_once_with("43", logo_warmup.FILM_EXTRAS)
            self.assertEqual(self.get("/mediaserver/image?item_id=a&image_type=Logo&tag=v1").data,
                             prepare_logo(artwork()))
            self.assertEqual(self.get("/mediaserver/image?item_id=b&image_type=Logo&tag=v2").status_code, 204)
            path = "/tmdb/logo?kind=TV&id=43&original=ja&lang=zh"
            self.assertEqual(self.get(path).data, prepare_logo(artwork((400, 140))))
            self.assertEqual(library.return_value.get_res.call_count, 2)
            source.images.assert_called_once_with("43", include_image_language="ja,zh,en,null")
            cdn.return_value.image.assert_called_once()
            source.language = "en-US"
            self.assertEqual(self.get(path).status_code, 200)
            self.assertEqual(source.images.call_count, 2)
            self.assertNotIn(b"not-a-real-secret", self.cache.path.read_bytes())

    def test_transient_failure_retries_once_after_the_rest_of_the_list(self):
        cards = [("MOV", "42", ""), ("TV", "43", ""), ("MOV", "44", "")]
        with patch.object(logo_warmup, "_recent", Cache()), patch.object(logo_warmup, "Media"), \
                patch.object(logo_warmup, "_warm_online", side_effect=[SSLError(), True, False, True, False]) as work:
            logo_warmup._warm(cards, ("en-US", "", False))
        self.assertEqual([call.args[1] for call in work.call_args_list], cards + [cards[0], cards[2]])

    def test_preload_never_falls_through_to_provider_or_bypasses_permissions(self):
        self.web.login()
        settings = {"media": {"media_server": "jellyfin"},
                    "jellyfin": {"host": "jf.example", "api_key": "test"}}
        payload = {"items": [["MOV", "550", "a"]]}
        with patch("web.main.Config") as config, patch("web.backend.clearlogo.Media") as media, \
                patch("web.backend.clearlogo.RequestUtils") as network:
            config.return_value.get_config.side_effect = settings.get
            media.return_value.movie.language = "en-US"
            self.assertEqual(self.web.post("discover/logos", payload).json["logos"], [None])
            self.assertEqual(self.get("/tmdb/logo?kind=MOV&id=550&original=en&preload=1").status_code, 204)
            response = self.get("/mediaserver/image?item_id=a&image_type=Logo&tag=v2&preload=1")
            self.assertEqual(response.status_code, 404)
            network.assert_not_called()
            media.return_value.movie.images.assert_not_called()
        for invalid in ([], [["TV", "DB:12", ""]], [["MOV", "550", "../a"]], payload["items"] * 17):
            self.assertEqual(self.web.post("discover/logos", {"items": invalid}).status_code, 400)
        self.web.user.pris = "我的媒体库"
        self.assertEqual(self.web.post("discover/logos", payload).status_code, 403)

    def test_expired_missing_or_evicted_logos_are_not_offered_after_restart(self):
        now = 1
        cache = LogoCache(self.cache.path, limit=6, clock=lambda: now)
        cache.resolve("one", lambda: b"png1")
        cache.resolve("no", lambda: b"")
        cache.offer("a", "one", "/logo1")
        cache.offer("b", "no", "/missing")
        self.assertEqual(LogoCache(cache.path, clock=lambda: now).available(["a", "b"]), {"a": "/logo1"})
        cache.resolve("two", lambda: b"png2")
        cache.offer("c", "two", "/logo2")
        self.assertEqual(cache.available(["a", "b", "c"]), {"c": "/logo2"})
        cache.withdraw(["c"])
        self.assertEqual(cache.available(["c"]), {})
        cache.offer("c", "two", "/logo2")
        now += 7 * 86400
        self.assertEqual(cache.available(["c"]), {})
