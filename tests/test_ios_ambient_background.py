from pathlib import Path
from unittest import TestCase


APP = Path(__file__).resolve().parents[1] / "ios/Row9/Row9App"


class IOSAppearanceSourceTest(TestCase):
    def test_workspace_uses_shared_palette_and_user_appearance(self):
        root = (APP / "AppRootView.swift").read_text()
        palette = (APP / "Cinema.swift").read_text()
        settings = (APP / "Features/Settings/SettingsView.swift").read_text()
        for source in (root, settings):
            self.assertIn('@AppStorage("row9.appearance")', source)
        for mode in ("system", "light", "dark"):
            self.assertIn(f'option("{mode}",', settings)
        self.assertIn('appearance == "system" ? nil : appearance == "dark" ? .dark : .light', root)
        self.assertIn("traits.userInterfaceStyle == .dark", palette)
        self.assertIn("isDark ? dark : light", palette)
        self.assertIn("traits.accessibilityContrast == .high", palette)
        self.assertIn("isDark ? increased.dark : increased.light", palette)
        self.assertIn(".background(Cinema.paper.ignoresSafeArea())", root)

    def test_native_tabs_keep_selection_and_personal_badge_on_both_platforms(self):
        root = (APP / "AppRootView.swift").read_text()
        self.assertIn("TabView(selection: $selected)", root)
        self.assertIn("Tab(tab.title, systemImage: tab.systemImage, value: tab,", root)
        self.assertIn("role: tab == .search && !companion.legacy ? .search : nil", root)
        self.assertIn(".tabViewSearchActivation(.searchTabSelection)", root)
        self.assertIn(".searchable(text: $search.text", root)
        self.assertIn(".tabItem", root)  # iOS 17
        self.assertIn(".badge(tab == .downloads ? companion.unread : 0)", root)
        self.assertIn('.accessibilityIdentifier("tab." + tab.rawValue)', root)
        self.assertNotIn("CinemaDock", root)
        self.assertNotIn("FilmTabBar", root)
        self.assertNotRegex(root, r"\.toolbar\(\.hidden, for:[^)]*\.tabBar")
        self.assertNotIn("UITabBar.appearance()", root)

    def test_hero_has_image_fallback_and_continue_rail_retains_progress(self):
        home = (APP / "Features/Home/HomeView.swift").read_text()
        lineup = (APP / "Features/Home/CinemaLineup.swift").read_text()
        self.assertIn("CinemaLineup(store: forYouStore", home)
        resume = home.split("case .resume:", 1)[1].split("case .", 1)[0]
        self.assertIn("let items = forYouStore.inProgress", resume)
        self.assertIn("ContinueRail(items: items", resume)
        self.assertIn("HomeSectionFilms(source: .continueWatching(items)", resume)
        self.assertIn("backdropPath?.nilIfEmpty", lineup)
        self.assertIn("path: item.heroPath", lineup)
        self.assertIn("fallbackPath: item.imagePath", lineup)
        rail = lineup.split("struct ContinueRail: View", 1)[1]
        self.assertIn("ProgressView(value: min(100, max(0, item.progressPercent))", rail)
        self.assertIn(".scrollTargetBehavior(.viewAligned)", rail)
        self.assertIn(".scrollIndicators(.hidden)", rail)

    def test_secondary_lists_preserve_workspace_background(self):
        for tab in ("Downloads", "Search", "Subscriptions", "Settings"):
            with self.subTest(tab=tab):
                source = (APP / f"Features/{tab}/{tab}View.swift").read_text()
                if tab == "Settings":
                    self.assertIn(".background(Cinema.paper.ignoresSafeArea())", source)
                    self.assertIn("AppearanceOptions(choice: $appearance)", source)
                elif tab == "Subscriptions":
                    self.assertIn(".scrollContentBackground(.hidden)", source)
                    self.assertIn(".background(Cinema.paper.ignoresSafeArea())", source)
                else:
                    self.assertIn(".scrollContentBackground(.hidden)", source)
                    self.assertIn(".background(Cinema.paper)", source)
