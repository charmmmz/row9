# -*- coding: utf-8 -*-

from pathlib import Path
from unittest import TestCase


ROOT_DIR = Path(__file__).resolve().parents[1]
HOME_DIR = ROOT_DIR / "ios/Row9/Row9App/Features/Home"


class IOSHomeViewSourceTest(TestCase):
    def test_app_uses_shared_indeterminate_loading_indicator(self):
        app = HOME_DIR.parents[1]
        for view in app.rglob("*.swift"):
            if view.name == "Cinema.swift":
                continue
            with self.subTest(view=view.relative_to(app)):
                # Allow native progress bars for measured values such as downloads.
                self.assertNotRegex(view.read_text(encoding="utf-8"), r"\bProgressView\s*\((?!\s*value:)")

    def test_featured_hero_opens_configured_media_server(self):
        home_view = (
            ROOT_DIR
            / "ios/Row9/Row9App/Features/Home/HomeView.swift"
        ).read_text(encoding="utf-8")

        self.assertIn("movie.mediaServerURL", home_view)
        self.assertIn('MediaServerBrandLabel(mediaServer: movie.mediaServer)', home_view)
        self.assertIn('("Emby", "mark-emby")', home_view)
        self.assertIn('("Jellyfin", "jellyfin-logo")', home_view)
        self.assertIn("onOpenMediaServer", home_view)

    def test_featured_hero_uses_authenticated_image_loader(self):
        home_view = (
            ROOT_DIR
            / "ios/Row9/Row9App/Features/Home/HomeView.swift"
        ).read_text(encoding="utf-8")

        self.assertIn("imageAPI: authenticatedImageAPI", home_view)
        self.assertIn(
            """HomeAuthenticatedRemoteImage(
                path: movie.backdropPath ?? movie.posterPath""",
            home_view,
        )

    def test_authenticated_image_is_constrained_to_parent_geometry(self):
        home_view = (
            ROOT_DIR
            / "ios/Row9/Row9App/Features/Home/HomeView.swift"
        ).read_text(encoding="utf-8")

        loader = home_view.split(
            "struct HomeAuthenticatedRemoteImage: View",
            1,
        )[1]

        self.assertIn("GeometryReader { proxy in", loader)
        self.assertIn("width: proxy.size.width", loader)
        self.assertIn("height: proxy.size.height", loader)
        self.assertIn(".clipped()", loader)

    def test_tonight_toolbar_opens_empty_deck_and_supports_retry(self):
        workspace = (HOME_DIR.parents[1] / "AppRootView.swift").read_text(encoding="utf-8")
        screen = (HOME_DIR / "TonightDraw.swift").read_text(encoding="utf-8")
        button, deck = screen.split("struct TonightDraw: View", 1)

        self.assertIn("TonightButton(store: recommendations, api: api)", workspace)
        self.assertIn("TicketIcon()", button)
        self.assertNotIn("die.face", button)
        self.assertIn(".disabled(store.isLoading && store.cards.isEmpty)", button)
        self.assertNotIn(".disabled(store.cards.isEmpty", button)
        self.assertIn(".sheet(isPresented: $showingDeck)", button)
        self.assertIn("if store.cards.isEmpty { await store.reload() }", button)
        self.assertIn("暂时无法加载影片", deck)
        self.assertIn('Button("重试") { Task { await store.reload() } }', deck)

    def test_home_avatar_menu_keeps_account_permissions_and_settings(self):
        workspace = (HOME_DIR.parents[1] / "AppRootView.swift").read_text(encoding="utf-8")
        menu = workspace.split("private func profileMenu(", 1)[1].split("private func page(", 1)[0]
        self.assertIn('Image("Row9Portrait")', menu)
        self.assertRegex(menu, r'if companion\.canWatchLater \{\s*Button\("我的待播"')
        self.assertRegex(menu, r'if companion\.canFavorite \{\s*Button\("我的收藏"')
        self.assertRegex(menu, r'Button\("设置", systemImage: "slider.horizontal.3"\) \{'
                               r'\s*settingsAfterProfile = true\s*profileTab = nil')
        self.assertRegex(menu, r'\.onDisappear \{\s*(?://[^\n]*\s*)?if settingsAfterProfile \{'
                               r'\s*settingsAfterProfile = false\s*settings = true')
        self.assertIn("PlaybackBadge(playing: companion.playback.isPlaying)", menu)
        self.assertIn("PlaybackMenu(sessions: companion.playback.sessions", menu)
        self.assertIn(".presentationCompactAdaptation(.popover)", menu)

    def test_for_you_draw_uses_preferences_and_three_hidden_tickets(self):
        screen = (HOME_DIR / "TonightDraw.swift").read_text(encoding="utf-8")
        artwork = (HOME_DIR / "CinemaTicket.swift").read_text(encoding="utf-8")
        back = artwork.split("struct TicketBack:", 1)[1].split("struct CinemaTicket:", 1)[0]
        self.assertIn("ForEach(CinemaSeat.allCases)", screen)
        self.assertIn('Image("Row9Horizon")', back)
        self.assertNotIn("ForYouItem", back)
        self.assertIn("ForYouDrawBuilder.draw(", screen)
        self.assertIn("store.artwork.backdrop(", screen)
        self.assertIn("item.playbackLink", screen)
        self.assertIn("HomeMediaDetailView(", screen)
        self.assertIn("WatchLaterButton(store: companion.watchLater", screen)
        self.assertIn('Button("再抽一次"', screen)
        self.assertIn("accessibilityReduceMotion", screen)

    def test_featured_hero_adds_movie_to_continue_watching(self):
        home_view = (
            ROOT_DIR
            / "ios/Row9/Row9App/Features/Home/HomeView.swift"
        ).read_text(encoding="utf-8")
        api_client = (
            ROOT_DIR
            / "ios/Row9/Row9App/API/NastoolAPIClient.swift"
        ).read_text(encoding="utf-8")

        self.assertIn("onAddToContinue", home_view)
        self.assertIn('if movie.mediaServer == "emby"', home_view)
        self.assertIn('"plus"', home_view)
        self.assertIn('"checkmark"', home_view)
        self.assertIn("HStack(spacing: 0)", home_view)
        self.assertIn(".frame(width: 1, height: 20)", home_view)
        self.assertIn(
            'path: "/api/v1/mobile/home/featured/continue"',
            api_client
        )

    def test_rating_badges_link_only_when_a_url_is_available(self):
        home = (HOME_DIR / "HomeView.swift").read_text(encoding="utf-8")
        detail = (HOME_DIR / "HomeMediaDetailView.swift").read_text(encoding="utf-8")
        presentation = (HOME_DIR / "HomeDetailPresentation.swift").read_text(encoding="utf-8")
        badge = home.split("struct HomeDetailRatingBadgeView: View", 1)[1].split(
            "struct HomeRatingFlowLayout", 1
        )[0]
        score = detail.split("struct DetailScore: View", 1)[1].split("struct DetailSection", 1)[0]
        face = home.split("struct DetailRatingFace: View", 1)[1].split("enum HomeRatingLogo", 1)[0]
        record = (HOME_DIR.parent / "Companion/TaskRecord.swift").read_text(encoding="utf-8")
        self.assertIn("RatingLink(badge: badge) { content }", badge)
        self.assertRegex(score, r"RatingLink\(badge: badge\) \{\s*DetailRatingFace\(value: badge.displayText, "
                                r"label: badge.label, asset: badge.logoAssetName\)")
        self.assertIn("DetailRatings(badges: badges, width: width)", record)
        for view, name in ((badge, "badge"), (face, "score")):
            with self.subTest(content=name):
                self.assertIn(".contentShape(Rectangle())", view)
                self.assertIn(".accessibilityLabel(", view)
        link, facts = presentation.split("struct RatingLink<", 1)[1].split("struct FilmScoreFacts", 1)
        self.assertIn("RatingLink(badge: badge) { Text(badge.displayText) }", facts)
        self.assertIn("if let destination = RatingDestination(badge)", link)
        self.assertIn("Link(destination: destination.webURL", link)
        self.assertIn(".universalLinksOnly: true", link)
        self.assertRegex(link, r"else\s*\{\s*label\(\)\s*\}")
        self.assertIn('.accessibilityHint("打开评分详情")', link)

    def test_detail_rating_badges_do_not_use_horizontal_scroll(self):
        home = (HOME_DIR / "HomeView.swift").read_text(encoding="utf-8")
        detail = (HOME_DIR / "HomeMediaDetailView.swift").read_text(encoding="utf-8")
        ratings = detail.split("struct DetailRatings: View", 1)[1].split("struct DetailScore", 1)[0]
        self.assertIn("HomeRatingFlowLayout", home)
        self.assertIn("LazyVGrid", ratings)
        self.assertIn("badges.prefix(4)", ratings)
        self.assertIn("CinemaDisclosureButton(", ratings)
        self.assertNotIn("ScrollView(.horizontal", ratings)

    def test_extra_ratings_expand_in_place_and_stay_inactive_when_collapsed(self):
        detail = (HOME_DIR / "HomeMediaDetailView.swift").read_text(encoding="utf-8")
        ratings = detail.split("struct DetailRatings: View", 1)[1].split("struct DetailScore", 1)[0]
        self.assertNotIn("selectedDetent = .large", detail)
        shared = (HOME_DIR.parents[1] / "Cinema.swift").read_text(encoding="utf-8")
        self.assertIn("accessibilityReduceMotion", shared)
        self.assertIn("badges.dropFirst(4)", ratings)
        self.assertIn(".cinemaReveal(expanded)", ratings)
        self.assertIn(".allowsHitTesting(expanded)", shared)
        self.assertIn(".accessibilityHidden(!expanded)", shared)

    def test_detail_rating_badges_wait_for_lazy_detail_when_missing(self):
        detail = (HOME_DIR / "HomeMediaDetailView.swift").read_text(encoding="utf-8")
        self.assertIn('companion.libraryMetadata && companion.can("我的媒体库") && item.libraryItemID != nil', detail)
        self.assertIn(".task(id: detailKey)", detail)
        self.assertIn("if !useLibrary { await loadDetail() }", detail)
        self.assertIn("seed.catalogID == nil || useLibrary ? nil : HomeDetailStatus(", detail)
        summary = (HOME_DIR.parent / "Companion/FilmSummary.swift").read_text(encoding="utf-8")
        self.assertIn("FilmSummary(", detail)
        self.assertNotIn("legacyDetail", detail)
        self.assertIn("homeStatus.failed || badges.isEmpty", summary)
        self.assertIn("loading: detail == nil", detail)
        self.assertIn('CinemaLoading("正在获取影片资料")', detail)

    def test_detail_rating_badges_prefer_loaded_detail_and_keep_fallback_on_failure(self):
        detail = (HOME_DIR / "HomeMediaDetailView.swift").read_text(encoding="utf-8")
        summary = (HOME_DIR.parent / "Companion/FilmSummary.swift").read_text(encoding="utf-8")
        self.assertIn("let film = useLibrary ? item : detail.map(item.merged) ?? item", detail)
        self.assertIn("home: film, detail: detail", detail)
        self.assertIn("detail = result", detail)
        self.assertIn("loadFailed = true", detail)
        ratings = summary.split("private var ratings:", 1)[1].split("private var available:", 1)[0]
        self.assertLess(ratings.index("DetailRatings(badges:"), ratings.index("if let homeStatus"))
        self.assertIn("Task { await loadDetail() }", detail)
        self.assertIn("影片资料加载失败，轻点重试", detail)
        self.assertIn("暂无评分", detail)

    def test_detail_view_uses_in_memory_detail_cache(self):
        home = (HOME_DIR / "HomeView.swift").read_text(encoding="utf-8")
        detail = (HOME_DIR / "HomeMediaDetailView.swift").read_text(encoding="utf-8")
        self.assertIn("@State private var detailCache = HomeMediaDetailCache()", home)
        self.assertIn("detailCache: $detailCache", home)
        self.assertIn("@Binding var detailCache: HomeMediaDetailCache", detail)
        self.assertIn("HomeMediaDetailCacheKey(item: item, language: companion.tmdbPreferences?.effectiveLanguage)", detail)
        self.assertIn("let key = detailKey", detail)
        self.assertLess(detail.index("detailCache.detail(for: key)"), detail.index("api.fetchHomeMediaDetail("))
        self.assertIn("detail = cached", detail)
        self.assertIn("detailCache.store(result, for: key)", detail)
