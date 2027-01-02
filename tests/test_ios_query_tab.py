# -*- coding: utf-8 -*-

from pathlib import Path
from unittest import TestCase


APP = Path(__file__).resolve().parents[1] / "ios/Row9/Row9App"


class IOSQueryTabSourceTest(TestCase):
    def test_keyboard_shortcut_still_opens_film_search(self):
        app_root = (APP / "AppRootView.swift").read_text(encoding="utf-8")
        self.assertIn('case .search: "搜索"', app_root)
        self.assertIn('case .search: "magnifyingglass"', app_root)
        self.assertIn('KeyboardShortcut("k", modifiers: .command)', app_root)
        self.assertIn('Button("搜索影片") { selected = .search }', app_root)

    def test_film_search_does_not_interpret_page_commands(self):
        for path in ("Features/Companion/FilmBrowser.swift", "Features/Search/SearchView.swift"):
            with self.subTest(path=path):
                source = (APP / path).read_text(encoding="utf-8")
                self.assertIn("搜索电影或剧集", source)
                for obsolete in ('hasPrefix(">")', 'query = ">"', "AppTab.allCases", "查找页面",
                                 "影片与命令", "页面命令", "没有匹配页面"):
                    self.assertNotIn(obsolete, source)

    def test_resource_history_keeps_its_own_title_and_navigation(self):
        browser = (APP / "Features/Companion/FilmBrowser.swift").read_text(encoding="utf-8")
        search_view = (APP / "Features/Search/SearchView.swift").read_text(encoding="utf-8")
        self.assertIn('.navigationTitle(film?.title ?? "资源搜索历史")', browser)
        self.assertNotIn('.navigationTitle("Query")', search_view)
        self.assertIn("store.submitSearch()", search_view)
        self.assertIn("store.showHistory()", search_view)
        self.assertIn('ContentUnavailableView(emptyTitle, systemImage: "clock.arrow.circlepath")', search_view)
        self.assertIn('review = VersionStore(session: reviewSession, entry: entry)', search_view)
        self.assertIn('VersionFlow(store: review)', search_view)
        self.assertIn('store.openHistoryResultCard(history)', search_view)
        self.assertIn('return "暂无搜索记录"', search_view)
