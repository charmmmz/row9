import XCTest
import CoreImage

@MainActor
final class RemoteTests: XCTestCase {
    private let app = XCUIApplication()

    private func start(readOnly: Bool = false) {
        continueAfterFailure = false
        app.launchEnvironment["ROW9_UI_TESTING"] = "1"
        app.launchEnvironment["ROW9_TV_FIXTURE"] = "1"
        app.launchEnvironment["ROW9_TV_STILLS"] = Bundle(for: Self.self).path(forResource: "StillFrames", ofType: "webp")
        app.launchEnvironment["ROW9_TV_READ_ONLY"] = readOnly ? "1" : "0"
        app.launch()
        let home = app.launchEnvironment["ROW9_TV_RESUME"] == nil ? "home.featured" : "resume.MOV:901"
        let ready = readOnly ? "library.MOV:901" : home
        XCTAssertTrue(app.buttons[ready].waitForExistence(timeout: 8), app.debugDescription)
    }

    private func press(_ keys: XCUIRemote.Button...) {
        for key in keys { XCUIRemote.shared.press(key) }
    }

    private func check(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons.matching(identifier: id).firstMatch
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 4), "Missing \(id) \(app.debugDescription)", file: file, line: line)
        // A destination can be visible to accessibility before the return transition hands back focus.
        XCTAssertTrue(button.hasFocus || button.wait(for: \.hasFocus, toEqual: true, timeout: 3),
                      "Wanted \(id) \(app.debugDescription)", file: file, line: line)
    }

    private func capture(_ name: String) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func moveRight(to id: String) {
        let button = app.buttons[id]
        XCTAssertTrue(button.waitForExistence(timeout: 4))
        for _ in 0..<7 where !button.hasFocus { press(.right) }
        check(id)
    }

    private func openLayouts(from tab: String) {
        check("tab." + tab)
        moveRight(to: "account")
        press(.select)
        if app.launchEnvironment["ROW9_TV_READ_ONLY"] == "1" {
            check("layout.library")
            XCTAssertFalse(app.buttons["layout.home.all"].exists)
            XCTAssertFalse(app.buttons["layout.search"].exists)
            XCTAssertFalse(app.buttons["layout.custom"].exists)
            XCTAssertTrue(app.staticTexts["layout.preview"].label.hasPrefix("片库"))
        } else {
            check("layout.home.all")
            XCTAssertTrue(app.staticTexts["layout.preview"].label.hasPrefix("发现"))
            XCTAssertFalse(app.buttons["layout.home.picks"].exists)
        }
    }

    private func openShelfLayouts() {
        press(.down)
        check("layout.custom")
        press(.select)
        check("layout.home.picks")
        XCTAssertFalse(app.buttons["layout.library"].exists)
        XCTAssertTrue(app.staticTexts["layout.preview"].label.hasPrefix("片库精选"))
    }

    private func closeShelfLayouts() {
        press(.menu)
        check("layout.custom")
        XCTAssertFalse(app.buttons["layout.home.picks"].exists)
    }

    private func returnFromLayouts(to tab: String) {
        press(.menu)
        check("account")
        press(.menu)
        check("tab." + tab)
    }

    private func switchLayout(_ page: String, from tab: String, to value: String) {
        openLayouts(from: tab)
        let shelf = page.hasPrefix("home.") && page != "home.all"
        if shelf { openShelfLayouts() }
        let id = "layout." + page
        let button = app.buttons[id]
        for _ in 0..<12 {
            if button.exists && button.hasFocus { break }
            press(.down)
        }
        check(id)
        press(.select)
        check(id)
        XCTAssertEqual(button.value as? String, value)
        XCTAssertTrue(app.staticTexts["layout.preview"].label.hasSuffix(value))
        if shelf { closeShelfLayouts() }
        returnFromLayouts(to: tab)
    }

    private func checkExpanded(_ id: String) {
        check(id)
        let row = app.buttons[id].frame
        let viewport = app.scrollViews.matching(identifier: "films.scroll").containing(.button, identifier: id).firstMatch.frame
        XCTAssertGreaterThan(row.height, 200)
        XCTAssertGreaterThanOrEqual(row.minY, viewport.minY - 1)
        XCTAssertLessThanOrEqual(row.maxY, viewport.maxY + 1)
    }

    private func checkLibraryRow(_ id: String) {
        check(id)
        let title = app.staticTexts["library.preview.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons[id].label.contains(title.label))
        // Focus can precede the end of a page jump. Compare row and viewport at the same point.
        let row = app.buttons[id].frame
        XCTAssertLessThan(row.maxX, title.frame.minX)
        XCTAssertEqual(row.height, 138, accuracy: 2)
        let viewport = app.scrollViews.matching(identifier: "films.scroll").containing(.button, identifier: id).firstMatch.frame
        XCTAssertGreaterThanOrEqual(row.minY, viewport.minY - 1)
        XCTAssertLessThanOrEqual(row.maxY, viewport.maxY + 1)
    }

    private func checkLibraryMenu(_ key: String, _ value: String) {
        let menu = app.descendants(matching: .any)["library." + key]
        XCTAssertTrue(menu.waitForExistence(timeout: 4))
        XCTAssertEqual(menu.value as? String, value, app.debugDescription)
    }

    private func chooseLibraryFilter(_ title: String) {
        press(.select)
        let choice = app.cells.containing(.any, identifier: title).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 4), "Missing \(title) \(app.debugDescription)")
        // The menu can be visible before focus enters it. Don't press past its first option.
        let current = app.cells.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        XCTAssertTrue(current.waitForExistence(timeout: 3), app.debugDescription)
        for _ in 0..<6 {
            if choice.hasFocus { break }
            press(choice.frame.midY > current.frame.midY ? .down : .up)
        }
        XCTAssertTrue(choice.hasFocus)
        press(.select)
        XCTAssertTrue(choice.waitForNonExistence(timeout: 3))
    }

    func testSparseLibraryKeepsTitleAndVersion() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_EDGE_FILMS"] = "1"
        start()
        press(.right, .right, .right, .select, .down, .down)
        check("library.MOV:901")
        let title = app.staticTexts["library.preview.title"]
        let first = app.buttons["library.MOV:901"]
        XCTAssertTrue(title.label.hasSuffix("最后一个夏天"))
        XCTAssertTrue(first.label.contains(title.label))
        XCTAssertTrue(first.label.contains("12 个版本"))
        XCTAssertLessThan(title.frame.maxY, first.frame.minY)
        let top = first.frame.midY
        capture("library-long-title")
        press(.right)
        check("library.TV:902")
        XCTAssertEqual(title.label, "Rain Letters")
        let series = app.buttons["library.TV:902"]
        XCTAssertTrue(series.label.contains("S125E998"))
        XCTAssertTrue(series.label.contains("12 个版本"))
        XCTAssertEqual(series.frame.midY, top, accuracy: 2)
        capture("library-original")
        press(.right)
        check("library.MOV:903")
        XCTAssertEqual(title.label, "未命名作品")
        XCTAssertTrue(app.buttons["library.MOV:903"].label.contains(title.label))
        capture("library-unnamed")
    }

    func testLibraryCombinedFiltersKeepType() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .right, .right, .select, .down)
        check("library.kind.all")
        press(.right, .select, .right, .right, .right)
        chooseLibraryFilter("4K")
        chooseLibraryFilter("多版本")
        chooseLibraryFilter("无损环绕声")
        chooseLibraryFilter("缺中文字幕")
        checkLibraryMenu("filters", "4K · 多版本 · 无损环绕声 · 缺中文字幕")
        let count = app.staticTexts["library.total"]
        XCTAssertEqual(count.label, "1 部")
        XCTAssertTrue(app.buttons["library.MOV:901"].exists)
        capture("library-combined")
        chooseLibraryFilter("清空更多筛选")
        checkLibraryMenu("filters", "筛选")
        XCTAssertTrue(count.wait(for: \.label, toEqual: "5 部", timeout: 4))
        XCTAssertTrue(app.buttons["library.kind.movie"].isSelected)
        XCTAssertFalse(app.buttons["library.TV:902"].exists)
    }

    func testLibraryList() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .right, .right, .select)
        switchLayout("library", from: "片库", to: "列表")
        XCTAssertFalse(app.buttons["layout.library"].exists)
        press(.down, .down)
        checkLibraryRow("library.MOV:901")
        XCTAssertEqual(app.staticTexts["library.preview.original"].label, "Spring Line")
        capture("21-library")
        press(.down)
        checkLibraryRow("library.TV:902")
        XCTAssertEqual(app.buttons["library.MOV:901"].frame.height, app.buttons["library.TV:902"].frame.height)
        capture("22-episode")
        press(.select)
        XCTAssertTrue(app.staticTexts["S02E03"].waitForExistence(timeout: 4))
        press(.menu)
        checkLibraryRow("library.TV:902")
        press(.down)
        checkLibraryRow("library.MOV:903")
        app.launch()
        XCTAssertTrue(app.buttons["home.featured"].waitForExistence(timeout: 6))
        press(.right, .right, .right, .select, .down, .down)
        checkLibraryRow("library.MOV:901")
        press(.up)
        check("library.kind.all")
        press(.right, .right, .right, .right, .select)
        XCTAssertTrue(app.descendants(matching: .any)["4K"].waitForExistence(timeout: 3))
        press(.select)
        XCTAssertTrue(app.buttons["library.TV:902"].waitForNonExistence(timeout: 4))
        checkLibraryMenu("filters", "4K")
        press(.menu)
        switchLayout("library", from: "片库", to: "网格")
        let first = app.buttons["library.MOV:901"]
        XCTAssertTrue(first.waitForExistence(timeout: 4))
        XCTAssertLessThan(first.frame.width, first.frame.height)
        checkLibraryMenu("filters", "4K")
    }

    func testSelectedTabAndRemoteFocusStayDistinct() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        check("tab.发现")
        capture("selected-home")
        press(.right)
        check("tab.搜索")
        XCTAssertTrue(app.buttons["tab.发现"].isSelected)
        XCTAssertFalse(app.buttons["tab.搜索"].isSelected)
        capture("tab-focus")
        press(.right, .right, .select, .down)
        check("library.kind.all")
        capture("selected-filter")
        press(.right)
        check("library.kind.movie")
        XCTAssertTrue(app.buttons["tab.片库"].isSelected)
        XCTAssertTrue(app.buttons["library.kind.all"].isSelected)
        XCTAssertFalse(app.buttons["library.kind.movie"].isSelected)
        capture("filter-focus")
        press(.select, .down)
        check("library.MOV:901")
        XCTAssertTrue(app.buttons["library.kind.movie"].isSelected)
        capture("filter-result")
        press(.menu)
        check("tab.片库")
        XCTAssertTrue(app.buttons["library.kind.movie"].isSelected)
        capture("filter-return")
    }

    func testLibraryTypeFiltersAndPreview() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .right, .right, .select, .down)
        check("library.kind.all")
        let count = app.staticTexts["library.total"]
        XCTAssertTrue(count.waitForExistence(timeout: 4))
        XCTAssertEqual(count.label, "6 部")
        press(.right, .select)
        XCTAssertTrue(count.wait(for: \.label, toEqual: "5 部", timeout: 4))
        XCTAssertFalse(app.buttons["library.TV:902"].exists)
        check("library.kind.movie")
        press(.right, .select)
        XCTAssertTrue(count.wait(for: \.label, toEqual: "1 部", timeout: 4))
        XCTAssertFalse(app.buttons["library.MOV:901"].exists)
        press(.down)
        check("library.TV:902")
        XCTAssertEqual(app.staticTexts["library.preview.title"].label, "末班来信")
        press(.up)
        check("library.kind.series")
        press(.left, .left, .select)
        XCTAssertTrue(count.wait(for: \.label, toEqual: "6 部", timeout: 4))
        press(.down, .right)
        check("library.TV:902")
        press(.menu)
        check("tab.片库")
        press(.down, .down)
        check("library.TV:902")
    }

    func testLibraryPageRetryPreservesResults() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_LIBRARY_PAGES"] = "1"
        start()
        press(.right, .right, .right, .select)
        XCTAssertTrue(app.buttons["library.more"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts["library.total"].label, "3 部")
        press(.down, .down, .right)
        check("library.TV:902")
        press(.down)
        check("library.more")
        press(.select)
        check("library.retry")
        XCTAssertTrue(app.buttons["library.TV:902"].exists)
        XCTAssertFalse(app.buttons["library.MOV:903"].exists)
        press(.select)
        check("library.MOV:903")
        XCTAssertEqual(app.staticTexts["library.preview.title"].label, "长夜尽头")
        XCTAssertTrue(app.buttons["library.MOV:901"].exists)
        XCTAssertFalse(app.buttons["library.more"].exists)
    }

    func testLibraryEmptyPageCanContinue() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_LIBRARY_PAGES"] = "empty"
        start()
        press(.right, .right, .right, .select)
        XCTAssertTrue(app.buttons["library.more"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["片库暂无作品"].exists)
        press(.down, .down)
        check("library.more")
        press(.select)
        check("library.MOV:901")
        XCTAssertTrue(app.buttons["library.TV:902"].exists)
        XCTAssertFalse(app.buttons["library.more"].exists)
    }

    func testLibraryIncompleteResponseIsNotAnEmptyLibrary() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_LIBRARY_PAGES"] = "partial"
        start()
        press(.right, .right, .right, .select)
        let partial = app.staticTexts["搜索结果不完整"]
        XCTAssertTrue(partial.waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["片库暂无作品"].exists)
        press(.down)
        moveRight(to: "library.refresh")
        press(.select)
        XCTAssertTrue(app.buttons["library.TV:902"].waitForExistence(timeout: 4))
        XCTAssertFalse(partial.exists)
        check("library.refresh")
    }

    func testLibraryRefreshFailureKeepsPreview() {
        checkRefreshFailure(list: false)
    }

    func testLibraryRefreshFailureKeepsListPosition() {
        checkRefreshFailure(list: true)
    }

    private func checkRefreshFailure(list: Bool) {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_LIBRARY_PAGES"] = "refresh"
        start()
        press(.right, .right, .right, .select)
        let target = list ? "library.MOV:901" : "library.TV:902"
        let prefix = list ? "library-list-refresh" : "library-refresh"
        XCTAssertTrue(app.buttons[target].waitForExistence(timeout: 4))
        if list { switchLayout("library", from: "片库", to: "列表") }
        press(.down, .down)
        if !list { press(.right) }
        check(target)
        press(.up)
        moveRight(to: "library.refresh")
        let poster = app.buttons[target]
        let preview = app.staticTexts["library.preview.title"]
        let posterY = poster.frame.minY
        let previewY = preview.frame.minY
        capture(prefix + "-before")
        press(.select)
        let error = app.staticTexts["library.refresh.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 4))
        XCTAssertEqual(preview.label, list ? "春日环线" : "末班来信")
        XCTAssertTrue(app.buttons["library.more"].exists)
        XCTAssertFalse(app.buttons["library.retry"].exists)
        check("library.refresh")
        XCTAssertEqual(poster.frame.minY, posterY, accuracy: 1)
        XCTAssertEqual(preview.frame.minY, previewY, accuracy: 1)
        capture(prefix + "-error")
        press(.select)
        XCTAssertTrue(error.waitForNonExistence(timeout: 4))
        XCTAssertEqual(poster.frame.minY, posterY, accuracy: 1)
        XCTAssertEqual(preview.frame.minY, previewY, accuracy: 1)
        press(.down)
        check(target)
    }

    func testLibrarySearchSortAndReset() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .right, .right, .select, .down)
        check("library.kind.all")
        XCTAssertTrue(app.buttons["library.MOV:901"].label.contains("2 个版本"))
        XCTAssertFalse(app.buttons["library.MOV:901"].label.contains("已入库"))
        capture("library-grid")
        press(.right, .select, .left, .left)
        let field = app.textFields["library.term"]
        XCTAssertTrue(field.wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
        capture("library-query")
        press(.select)
        app.typeText("Spring\n")
        if app.keyboards.firstMatch.exists { press(.menu) }
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["library.MOV:903"].waitForNonExistence(timeout: 4))
        check("library.MOV:901")
        press(.up)
        check("library.kind.movie")
        checkLibraryMenu("sort", "相关性")
        press(.right, .right, .select)
        XCTAssertTrue(app.descendants(matching: .any)["上映年份"].waitForExistence(timeout: 4))
        press(.down, .select)
        checkLibraryMenu("sort", "上映年份")
        XCTAssertTrue(app.buttons["library.kind.movie"].isSelected)
        XCTAssertEqual(field.value as? String, "Spring")
        capture("library-sorted")
        press(.right, .select)
        XCTAssertTrue(app.descendants(matching: .any)["1080p"].waitForExistence(timeout: 4))
        press(.down, .select)
        XCTAssertTrue(app.buttons["library.reset"].waitForExistence(timeout: 4))
        let conditions = "「Spring」 · 电影 · 1080p"
        XCTAssertEqual(app.staticTexts["暂无符合条件的作品"].value as? String, conditions)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label == %@", conditions)).firstMatch.exists)
        capture("library-empty")
        press(.down)
        check("library.reset")
        press(.select)
        check("library.kind.all")
        XCTAssertTrue(app.buttons["library.MOV:903"].waitForExistence(timeout: 4))
        checkLibraryMenu("sort", "最近入库")
        XCTAssertFalse(app.buttons["library.clear"].exists)
    }

    func testLibraryClearingReturnsToSearchField() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .right, .right, .select, .down)
        check("library.kind.all")
        press(.left)
        let field = app.textFields["library.term"]
        XCTAssertTrue(field.wait(for: \.hasFocus, toEqual: true, timeout: 3))
        press(.select)
        app.typeText("Spring\n")
        if app.keyboards.firstMatch.exists { press(.menu) }
        XCTAssertTrue(app.buttons["library.MOV:903"].waitForNonExistence(timeout: 4))
        check("library.MOV:901")
        press(.up)
        check("library.kind.all")
        press(.left)
        check("library.clear")
        capture("library-clear-focus")
        press(.select)
        XCTAssertTrue(field.wait(for: \.hasFocus, toEqual: true, timeout: 3))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertFalse(app.buttons["library.clear"].exists)
        XCTAssertTrue(app.buttons["library.MOV:903"].waitForExistence(timeout: 4))
        capture("library-cleared")
    }

    func testLibraryPicksOmitLibraryStatus() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_PICKS"] = "1"
        start()
        XCTAssertFalse(app.buttons["home.charts"].exists)
        let featured = app.buttons["home.featured"].label
        XCTAssertTrue(featured.contains("片库精选"))
        XCTAssertFalse(featured.contains("已入库"), featured)
        let poster = app.buttons["poster.picks.TV:902"]
        XCTAssertTrue(poster.waitForExistence(timeout: 4))
        XCTAssertFalse(poster.label.contains("已入库"), poster.label)
        XCTAssertFalse(app.buttons["layout.home.picks"].exists)
        capture("picks-posters")
        switchLayout("home.picks", from: "发现", to: "列表")
        press(.down)
        checkExpanded("home.picks.MOV:901")
        for id in ["home.picks.MOV:901", "home.picks.TV:902"] {
            let row = app.buttons[id]
            XCTAssertTrue(row.exists)
            XCTAssertFalse(row.label.contains("已入库"), row.label)
        }
        XCTAssertFalse(app.buttons["home.featured"].exists)
        capture("picks-list")
        press(.menu)
        switchLayout("home.picks", from: "发现", to: "横排")
        XCTAssertTrue(app.buttons["home.featured"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["poster.picks.TV:902"].exists)
        XCTAssertFalse(app.buttons["poster.picks.MOV:901"].exists)
    }

    func testBackReturnsToActiveTabThenExits() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.down, .down, .right, .right)
        check("poster.recent.MOV:904")
        press(.menu)
        check("tab.发现")
        // Moving across the header doesn't open another tab until Select.
        press(.right)
        check("tab.搜索")
        press(.menu)
        check("tab.发现")
        press(.menu)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 4) || app.state == .runningBackgroundSuspended)
    }

    func testLayoutSettingsReturnToActiveTab() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        XCTAssertFalse(app.buttons["layout.home.recent"].exists)
        XCTAssertFalse(app.staticTexts["长按设置整个首页"].exists)
        openLayouts(from: "发现")
        capture("account-layouts")
        press(.select)
        check("layout.home.all")
        XCTAssertEqual(app.staticTexts["layout.preview"].label, "发现 · 列表")
        XCTAssertEqual(app.buttons["layout.search"].value as? String, "横排")
        XCTAssertEqual(app.buttons["layout.library"].value as? String, "网格")
        openShelfLayouts()
        XCTAssertTrue(app.buttons["layout.back"].exists)
        XCTAssertFalse(app.buttons["account.back"].exists)
        XCTAssertFalse(app.buttons["logout"].exists)
        capture("account-shelves")
        for shelf in ["picks", "recent", "saved"] {
            XCTAssertEqual(app.buttons["layout.home." + shelf].value as? String, "列表")
        }
        press(.up)
        check("layout.back")
        press(.select)
        check("layout.custom")
        XCTAssertTrue(app.buttons["logout"].exists)
        capture("account-return")
        press(.up, .select)
        check("layout.home.all")
        XCTAssertEqual(app.staticTexts["layout.preview"].label, "发现 · 横排")
        openShelfLayouts()
        XCTAssertEqual(app.buttons["layout.home.recent"].value as? String, "横排")
        closeShelfLayouts()
        returnFromLayouts(to: "发现")
        press(.down)
        check("home.featured")
    }

    func testLayoutPreviewFollowsFocusAndAccount() {
        let first = UUID().uuidString
        for (index, account) in [first, UUID().uuidString, first].enumerated() {
            app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = account
            start()
            openLayouts(from: "发现")
            press(.down, .down)
            check("layout.search")
            let preview = app.staticTexts["layout.preview"]
            XCTAssertEqual(preview.label, index == 2 ? "搜索 · 列表" : "搜索 · 横排")
            if index == 0 {
                press(.select)
                check("layout.search")
                XCTAssertEqual(preview.label, "搜索 · 列表")
            }
            press(.down)
            check("layout.library")
            XCTAssertEqual(preview.label, index == 2 ? "片库 · 列表" : "片库 · 网格")
            if index == 0 {
                press(.select)
                check("layout.library")
                XCTAssertEqual(preview.label, "片库 · 列表")
            }
            press(.down)
            check("account.back")
            press(.select)
            check("account")
            app.terminate()
        }
    }

    func testLayoutSingleShelfAndNoAvailableLayouts() {
        app.launchEnvironment["ROW9_TV_CHARTS"] = "airing"
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        moveRight(to: "account")
        press(.select)
        check("layout.home.trending")
        XCTAssertFalse(app.buttons["layout.custom"].exists)
        XCTAssertFalse(app.buttons["layout.library"].exists)
        XCTAssertEqual(app.staticTexts["layout.preview"].label, "本周热门 · 横排")
        press(.select)
        XCTAssertEqual(app.staticTexts["layout.preview"].label, "本周热门 · 列表")
        press(.menu)
        check("account")
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "ROW9_TV_CHARTS")
        app.launchEnvironment["ROW9_TV_SUBSCRIPTIONS_ONLY"] = "1"
        app.launch()
        check("tab.动态")
        moveRight(to: "account")
        press(.select)
        check("account.back")
        XCTAssertFalse(app.staticTexts["layout.preview"].exists)
        XCTAssertFalse(app.buttons["layout.search"].exists)
        XCTAssertTrue(app.buttons["logout"].exists)
        capture("account-only")
        press(.menu)
        check("account")
    }

    func testActivityOnlyUnifiedSearchLayout() {
        continueAfterFailure = false
        app.launchEnvironment["ROW9_UI_TESTING"] = "1"
        app.launchEnvironment["ROW9_TV_FIXTURE"] = "1"
        app.launchEnvironment["ROW9_TV_SUBSCRIPTIONS_ONLY"] = "search"
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launch()
        check("tab.搜索")
        moveRight(to: "account")
        press(.select)
        check("layout.search")
        XCTAssertFalse(app.buttons["layout.home.all"].exists)
        XCTAssertFalse(app.buttons["layout.library"].exists)
        XCTAssertEqual(app.buttons["layout.search"].value as? String, "横排")
        press(.select)
        check("layout.search")
        XCTAssertEqual(app.staticTexts["layout.preview"].label, "搜索 · 列表")
        returnFromLayouts(to: "搜索")
        press(.down, .select)
        app.typeText("Spring\n")
        check("result.动态.12")
        XCTAssertFalse(app.buttons["search.scope.在线"].exists)
        XCTAssertFalse(app.buttons["search.scope.片库"].exists)
        XCTAssertLessThan(app.buttons["result.动态.12"].frame.maxX, app.staticTexts["search.preview.title"].frame.minX)
        capture("search-activity-only")
        press(.menu)
        check("tab.搜索")
    }

    private func openDiscoveryLink(charts: Bool) {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_CHARTS"] = "1"
        start()
        press(.down)
        check("home.featured")
        press(.right)
        check("home.topic.picks")
        if charts {
            press(.right)
            check("home.charts")
            XCTAssertEqual(app.buttons["home.charts"].label, "榜单")
            capture("charts-link")
        }
        press(.select)
    }

    func testTopicIncludesWholeShelfAndRestoresFocus() {
        openDiscoveryLink(charts: false)
        check("topic.film.MOV:901")
        XCTAssertEqual(app.staticTexts["topic.count"].label, "11 部")
        press(.right)
        check("topic.film.TV:902")
        XCTAssertEqual(app.staticTexts["discovery.title"].label, "末班来信")
        capture("topic-second")
        press(.select)
        check("detail.player")
        press(.menu)
        check("topic.film.TV:902")
        for _ in 0..<9 { press(.right) }
        check("topic.film.MOV:911")
        XCTAssertEqual(app.staticTexts["discovery.title"].label, "海上 911")
        press(.menu)
        check("home.topic.picks")
        press(.down)
        check("poster.picks.TV:902")
        press(.left)
        check("home.topic.picks")
    }

    func testChartsPreviewPaginationRetryAndReturn() {
        openDiscoveryLink(charts: true)
        check("charts.film.MOV:901")
        let first = app.buttons["charts.film.MOV:901"]
        for fact in ["第 1 名", "春日环线", "8.4", "已入库"] { XCTAssertTrue(first.label.contains(fact), first.label) }
        XCTAssertEqual(app.staticTexts["discovery.overview"].label, "穿过小镇的列车。")
        press(.down)
        check("charts.film.MOV:903")
        XCTAssertEqual(app.staticTexts["discovery.title"].label, "长夜尽头")
        capture("charts-second")
        press(.select)
        check("detail.player")
        press(.menu)
        check("charts.film.MOV:903")
        press(.down)
        check("charts.more")
        press(.select)
        check("charts.retry")
        XCTAssertTrue(first.exists)
        press(.select)
        check("charts.film.MOV:904")
        XCTAssertTrue(app.buttons["charts.film.MOV:904"].label.contains("第 3 名"))
        XCTAssertFalse(app.staticTexts["discovery.overview"].exists)
        press(.menu)
        check("home.charts")
        press(.menu)
        check("tab.发现")
    }

    func testTrendingWithoutLibraryAndBangumiOverview() {
        app.launchEnvironment["ROW9_TV_CHARTS"] = "airing"
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.down, .right)
        check("home.topic.trending")
        press(.select)
        check("topic.film.MOV:901")
        XCTAssertEqual(app.staticTexts["topic.count"].label, "2 部")
        XCTAssertEqual(app.staticTexts["discovery.overview"].label, "穿过小镇的列车。")
        press(.menu)
        check("home.topic.trending")
        press(.right, .select)
        check("charts.film.TV:BG:24")
        XCTAssertFalse(app.buttons["charts.film.TV:BG:24"].label.contains("第 1 名"))
        press(.select)
        XCTAssertTrue(app.buttons["detail.tab.about"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["detail.tab.episodes"].exists)
        XCTAssertTrue(app.staticTexts["放送表上的简介"].waitForExistence(timeout: 4))
        press(.menu)
        check("charts.film.TV:BG:24")
    }

    // tvOS can direct focus to the inner view of a SwiftUI Menu.
    private func checkMenu(_ identifier: String) {
        let menu = app.buttons[identifier]
        XCTAssertTrue(menu.exists)
        let focused = menu.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true"))
        XCTAssertTrue(menu.hasFocus || focused.firstMatch.waitForExistence(timeout: 3), app.debugDescription)
    }

    func testChartFilters() {
        openDiscoveryLink(charts: true)
        check("charts.film.MOV:901")
        press(.up)
        checkMenu("charts.title")
        press(.right)
        checkMenu("charts.provider")
        press(.right)
        checkMenu("charts.kind")
        press(.select)
        let show = app.cells.containing(.any, identifier: "剧集").firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 4), app.debugDescription)
        for _ in 0..<3 where !show.hasFocus { press(.down) }
        XCTAssertTrue(show.hasFocus)
        press(.select)
        XCTAssertTrue(app.buttons["charts.film.TV:902"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["charts.film.MOV:901"].exists)
        if !app.buttons["charts.film.TV:902"].hasFocus { press(.down) }
        check("charts.film.TV:902")
    }

    func testHomePreviewAndReturn() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        func preview(_ title: String) {
            let matches = app.buttons.matching(NSPredicate(
                format: "identifier == %@ AND label CONTAINS %@", "home.featured", title))
            XCTAssertTrue(matches.firstMatch.waitForExistence(timeout: 4), app.debugDescription)
        }
        func openDetail(_ title: String) {
            press(.select)
            let heading = app.descendants(matching: .any)["detail.title.text"]
            XCTAssertTrue(heading.waitForExistence(timeout: 4), app.debugDescription)
            XCTAssertEqual(heading.label, title)
        }
        press(.down)
        check("home.featured")
        preview("春日环线")
        XCTAssertFalse(app.buttons["poster.recent.MOV:901"].exists)
        capture("home-lead")
        press(.down)
        check("poster.recent.TV:902")
        let card = app.buttons["poster.recent.TV:902"].frame
        XCTAssertGreaterThan(card.width, card.height)
        preview("末班来信")
        capture("home-preview")
        openDetail("末班来信")
        press(.menu)
        check("poster.recent.TV:902")
        preview("末班来信")
        press(.right)
        check("poster.recent.MOV:903")
        preview("长夜尽头")
        press(.up)
        check("home.featured")
        preview("春日环线")
        openDetail("春日环线")
        check("detail.player")
        press(.menu)
        check("home.featured")
        press(.up)
        check("tab.发现")
        press(.down)
        check("home.featured")
    }

    func testHomeColumns() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_EXTRA_SHELF"] = "full"
        start()
        press(.down, .up)
        check("tab.发现")
        press(.down, .down)
        check("poster.recent.TV:902")
        // Leave the second shelf on column 2. The next entry must follow column 3.
        press(.down, .right)
        check("poster.saved.TV:902")
        press(.up, .right)
        check("poster.recent.MOV:904")
        let third = app.buttons["poster.recent.MOV:904"].frame.midX
        capture("focus-column-start")
        press(.down)
        check("poster.saved.MOV:903")
        XCTAssertEqual(app.buttons["poster.saved.MOV:903"].frame.midX, third, accuracy: 3)
        capture("focus-same-column")
        press(.up)
        check("poster.recent.MOV:904")
        press(.right, .right)
        check("poster.recent.MOV:906")
        press(.down, .right)
        check("poster.saved.MOV:906")
        press(.up)
        check("poster.recent.MOV:906")
        press(.down)
        check("poster.saved.MOV:906")
    }

    private func openLongShelves(resume: Bool = false) {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_CHARTS"] = "1"
        app.launchEnvironment["ROW9_TV_LONG_SHELVES"] = resume ? "resume" : "full"
        start()
        press(.down, .down)
        check("poster.picks.TV:902")
    }

    func testHomeScrolledRowsKeepScreenColumn() {
        openLongShelves()
        for _ in 0..<5 { press(.right) }
        check("poster.picks.MOV:907")
        let row = app.buttons["poster.picks.MOV:907"].frame.midY
        press(.right, .right, .right)
        check("poster.picks.MOV:910")
        XCTAssertEqual(app.buttons["poster.picks.MOV:910"].frame.midY, row, accuracy: 14)
        press(.right)
        check("poster.picks.MOV:910")
        press(.down)
        check("poster.recent.MOV:906")
        press(.right, .right, .right, .right)
        check("poster.recent.MOV:910")
        press(.down)
        check("poster.trending.MOV:906")
        press(.up)
        check("poster.recent.MOV:910")
        press(.left, .left, .left, .down)
        check("poster.trending.MOV:903")
        press(.up)
        check("poster.recent.MOV:907")
    }

    private func openFestivalShelves(swipe: Bool = false, list: String? = nil) {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_CHARTS"] = "1"
        app.launchEnvironment["ROW9_TV_LONG_SHELVES"] = "festival"
        if swipe { app.launchEnvironment["ROW9_TV_SWIPE"] = "1" }
        start()
        if let list {
            switchLayout(list, from: "发现", to: "列表")
            if list == "home.all" { return }
        }
        press(.down)
        check("home.featured")
        press(.down)
        check("poster.picks.TV:902")
    }

    private func checkFestivalStop(_ id: String, at y: CGFloat? = nil) {
        check(id)
        let card = app.buttons[id]
        let viewport = app.scrollViews["films.scroll"].frame.intersection(app.frame)
        let list = id.hasPrefix("home.")
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard card.exists, card.hasFocus else { return false }
            let frame = card.frame
            guard !frame.isEmpty, viewport.insetBy(dx: -1, dy: -1).contains(frame) else { return false }
            return list ? frame.height >= 245 : abs(frame.midY - (y ?? viewport.midY)) < 12
        }, object: nil)
        wait(for: [settled], timeout: 3)
        if list { checkExpanded(id) }
    }

    func testHomeFestivalRightEdgeRoundTrip() {
        openFestivalShelves()
        let picks = "poster.picks.MOV:910"
        for _ in 0..<8 { press(.right) }
        check(picks)
        let firstY = app.buttons[picks].frame.midY
        press(.down)
        checkFestivalStop("resume.MOV:927")
        press(.down)
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'poster.festival.'"))
        XCTAssertTrue(cards.element(boundBy: 2).waitForExistence(timeout: 3))
        let festival = cards.element(boundBy: 2).identifier
        checkFestivalStop(festival)
        press(.down)
        checkFestivalStop("poster.recent.MOV:906")
        for id in [festival, "resume.MOV:927", picks] {
            press(.up)
            checkFestivalStop(id, at: id == picks ? firstY : nil)
        }
    }

    func testHomeFestivalStopsOnRepeatedSwipeProposals() {
        openFestivalShelves(swipe: true)
        let resume = "resume.MOV:925"
        press(.down)
        checkFestivalStop(resume)
        // A single simulated contact keeps producing candidates after the
        // first landing. Check the intermediate stop before any other input.
        XCUIRemote.shared.press(.down, forDuration: 1.3)
        let festival = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'poster.festival.'")).firstMatch
        checkFestivalStop(festival.identifier)
        press(.down)
        checkFestivalStop("poster.recent.MOV:901")
        XCUIRemote.shared.press(.up, forDuration: 1.3)
        checkFestivalStop(festival.identifier)
        press(.up)
        checkFestivalStop(resume)
    }

    // The festival rotates weekly. Read each numbered list entry as it comes
    // into view and check that the exact same films are reached in reverse.
    private func walkList(_ shelf: String, count: Int) -> [String] {
        (1...count).map { index in
            press(.down)
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@",
                                                       "home." + shelf + ".", "\(index) · ")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 3), app.debugDescription)
            let id = row.identifier
            checkFestivalStop(id)
            return id
        }
    }

    private func walkFestivalAndBack(to recent: String, through previous: [String]) {
        let festival = walkList("festival", count: 3)
        XCTAssertEqual(Set(festival).count, 3)
        press(.down)
        checkFestivalStop(recent)
        for id in (previous + festival).reversed() {
            press(.up)
            checkFestivalStop(id)
        }
    }

    func testHomeFestivalAllListsRoundTrip() {
        openFestivalShelves(list: "home.all")
        XCTAssertFalse(app.buttons["home.featured"].exists)
        let picks = walkList("picks", count: 10)
        let resume = walkList("continue", count: 3)
        walkFestivalAndBack(to: "home.recent.MOV:901", through: picks + resume)
    }

    func testHomeFestivalMixedRoundTrip() {
        openFestivalShelves(list: "home.festival")
        let picks = "poster.picks.TV:902"
        let firstY = app.buttons[picks].frame.midY
        press(.down)
        checkFestivalStop("resume.MOV:925")
        for _ in 0..<2 {
            walkFestivalAndBack(to: "poster.recent.MOV:901", through: ["resume.MOV:925"])
        }
        press(.up)
        checkFestivalStop(picks, at: firstY)
    }

    func testHomeStraightDownThroughResumeAndFestival() {
        openFestivalShelves()
        let picks = app.buttons["poster.picks.TV:902"]
        let start = picks.frame.midY
        let margin = (app.frame.maxY - picks.frame.maxY) / app.frame.height
        XCTAssertTrue((0.035...0.075).contains(margin), "First strip leaves \(margin) of the screen below it")
        let resume = app.buttons["resume.MOV:925"]
        let festival = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'poster.festival.'")).firstMatch
        let recent = app.buttons["poster.recent.MOV:901"]
        let center = app.scrollViews["films.scroll"].frame.midY
        func settle(_ button: XCUIElement, at y: CGFloat) {
            check(button.identifier)
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                abs(button.frame.midY - y) < 12
            }, object: nil)
            wait(for: [settled], timeout: 3)
        }
        press(.down)
        settle(resume, at: center)
        let resumeY = resume.frame.midY
        press(.down)
        settle(festival, at: center)
        let festivalY = festival.frame.midY
        press(.down)
        settle(recent, at: center)
        press(.up)
        settle(festival, at: festivalY)
        press(.up)
        settle(resume, at: resumeY)
        press(.up)
        settle(picks, at: start)
    }

    func testHomeConsecutiveSwipesThroughShortShelves() {
        openFestivalShelves(swipe: true)
        press(.down, .down, .down)
        check("poster.recent.MOV:901")
        press(.up, .up, .up)
        check("poster.picks.TV:902")
        press(.right, .right, .right, .right)
        check("poster.picks.MOV:906")
        press(.down)
        check("resume.MOV:927")
        press(.down)
        let festival = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'poster.festival.'"))
        check(festival.element(boundBy: 2).identifier)
        press(.down)
        check("poster.recent.MOV:906")
        press(.up, .up, .up)
        check("poster.picks.MOV:906")
    }

    func testHomeUpFromEachResumeCardWithoutMovingSidewaysFirst() {
        openFestivalShelves()
        for (index, id) in ["TV:902", "MOV:903", "MOV:904", "MOV:905", "MOV:906"].enumerated() {
            if index > 0 { press(.right) }
            let poster = "poster.picks." + id
            check(poster)
            let expected = app.buttons[poster].frame
            press(.down)
            let resume = "resume.MOV:" + ["925", "926", "927", "927", "927"][index]
            check(resume)
            let card = app.buttons[resume]
            let center = app.scrollViews["films.scroll"].frame.midY
            wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                abs(card.frame.midY - center) < 12
            }, object: nil)], timeout: 3)
            press(.up)
            check(poster)
            let returned = app.buttons[poster]
            wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                abs(returned.frame.midY - expected.midY) < 4
            }, object: nil)], timeout: 3)
        }
    }

    func testHomeReturnThroughShortResumeRow() {
        openLongShelves(resume: true)
        for _ in 0..<6 { press(.right) }
        check("poster.picks.MOV:908")
        press(.down)
        check("resume.MOV:926")
        press(.down, .down, .down)
        check("poster.high_rated.MOV:906")
        press(.up, .up, .up, .up)
        check("poster.picks.MOV:908")
        press(.left, .down, .up)
        check("poster.picks.MOV:907")
    }

    func testHomeUpFromSingleResumeKeepsSpotlightInPlace() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_CHARTS"] = "1"
        app.launchEnvironment["ROW9_TV_LONG_SHELVES"] = "single"
        start()
        press(.down)
        check("home.featured")
        let hero = app.buttons["home.featured"]
        let initialY = hero.frame.midY
        press(.down, .right, .right, .right)
        check("poster.picks.MOV:905")
        let poster = app.buttons["poster.picks.MOV:905"]
        let restingY = poster.frame.midY
        XCTAssertEqual(hero.frame.midY, initialY, accuracy: 4)
        press(.down)
        check("resume.MOV:925")
        XCTAssertTrue(app.buttons["home.featured"].label.contains("日落公路"))
        press(.up)
        check("poster.picks.MOV:905")
        // A reversal must take precedence over the ongoing upward animation.
        press(.down)
        check("resume.MOV:925")
        press(.up)
        check("poster.picks.MOV:905")
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            abs(poster.frame.midY - restingY) < 12
        }, object: nil)
        wait(for: [settled], timeout: 3)
        XCTAssertGreaterThan(app.buttons["home.featured"].frame.minY, app.buttons["tab.发现"].frame.maxY)
        press(.right)
        check("poster.picks.MOV:906")
        XCTAssertEqual(app.buttons["poster.picks.MOV:906"].frame.midY, restingY, accuracy: 12)
        press(.down, .up, .up)
        check("home.featured")
        let backAtTop = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            abs(hero.frame.midY - initialY) < 4
        }, object: nil)
        wait(for: [backAtTop], timeout: 3)
    }

    func testHomeRowAlignmentAndButtonReentry() {
        openLongShelves(resume: true)
        let center = app.scrollViews["films.scroll"].frame.midY
        func resumePosition() -> CGFloat {
            check("resume.MOV:926")
            let card = app.buttons["resume.MOV:926"]
            let aligned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                abs(card.frame.midY - center) < 12
            }, object: nil)
            wait(for: [aligned], timeout: 3)
            return card.frame.midY
        }

        press(.right, .right, .right)
        check("poster.picks.MOV:905")
        press(.down)
        let fromTop = resumePosition()
        press(.down)
        check("poster.recent.MOV:905")
        press(.up)
        XCTAssertEqual(resumePosition(), fromTop, accuracy: 4)
        press(.up)
        check("poster.picks.MOV:905")

        // Physical buttons must follow the same stops as a touch, even when tvOS
        // remembers a different poster directly below the active tab.
        XCUIRemote.shared.press(.right, forDuration: 1.4)
        check("poster.picks.MOV:910")
        press(.down, .up)
        check("poster.picks.MOV:910")
        press(.up)
        check("home.featured")
        press(.up)
        check("tab.发现")
        press(.down)
        check("home.featured")
        press(.down)
        check("poster.picks.MOV:910")
    }

    func testHomeOneRowPerSwipe() {
        app.launchEnvironment["ROW9_TV_SWIPE"] = "1"
        openLongShelves(resume: true)
        XCUIRemote.shared.press(.right, forDuration: 1.6)
        check("poster.picks.MOV:910")
        XCUIRemote.shared.press(.down, forDuration: 1.6)
        check("resume.MOV:926")
        XCUIRemote.shared.press(.up, forDuration: 1.6)
        check("poster.picks.MOV:910")
        press(.down, .down)
        check("poster.recent.MOV:906")
        press(.up, .up)
        check("poster.picks.MOV:910")
        XCUIRemote.shared.press(.up, forDuration: 1.2)
        check("home.featured")
        press(.up)
        check("tab.发现")
        XCUIRemote.shared.press(.down, forDuration: 1.2)
        check("home.featured")
        XCUIRemote.shared.press(.down, forDuration: 1.2)
        check("poster.picks.MOV:910")
    }

    func testHomeReleasingHeldDirectionDoesNotRewind() {
        openLongShelves()
        XCUIRemote.shared.press(.right, forDuration: 1.6)
        check("poster.picks.MOV:910")
        XCUIRemote.shared.press(.down, forDuration: 1.6)
        check("poster.high_rated.MOV:906")
        XCUIRemote.shared.press(.up, forDuration: 1.6)
        check("tab.发现")
    }

    func testSettingsKeepsHeldDirectionRepeating() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        openLayouts(from: "发现")
        XCUIRemote.shared.press(.down, forDuration: 1.6)
        check("account.back")
    }

    func testSettingsSwipeStopsAtOneChoiceAndAvoidsSignOut() {
        app.launchEnvironment["ROW9_TV_SWIPE"] = "1"
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        openLayouts(from: "发现")
        XCUIRemote.shared.press(.down, forDuration: 1.3)
        check("layout.custom")
        press(.down, .down, .down)
        check("account.back")
        press(.right)
        check("logout")
        capture("account-logout-focus")
        press(.up)
        check("layout.library")
        capture("account-library")
        press(.down)
        check("account.back")
    }

    func testHomeRefreshBelowSingleShelfAndBack() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_EXTRA_SHELF"] = "refresh"
        start()
        press(.down, .down, .right)
        let id = "poster.recent.MOV:903"
        check(id)
        let poster = app.buttons[id]
        let startY = poster.frame.midY
        let viewport = app.scrollViews["films.scroll"].frame
        press(.down)
        check("home.refresh")
        let refresh = app.buttons["home.refresh"]
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            refresh.frame.maxY <= viewport.maxY + 1 && poster.frame.midY < startY
        }, object: nil)], timeout: 3)
        press(.up)
        check(id)
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            abs(poster.frame.midY - startY) < 2
        }, object: nil)], timeout: 3)

        // A refresh can add another shelf without moving focus off the button.
        press(.down)
        check("home.refresh")
        press(.select)
        let added = app.buttons["poster.saved.MOV:924"]
        XCTAssertTrue(added.waitForExistence(timeout: 4))
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            refresh.hasFocus && refresh.frame.maxY <= viewport.maxY + 1
        }, object: nil)], timeout: 3)
        press(.up)
        check("poster.saved.MOV:924")
    }

    func testHomeShortShelf() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_EXTRA_SHELF"] = "1"
        start()
        press(.down, .down, .right, .right)
        check("poster.recent.MOV:904")
        // Keep pressing while the previous scroll is settling, as with a remote swipe.
        for _ in 0..<4 {
            press(.down)
            check("poster.saved.MOV:924")
            press(.up)
            check("poster.recent.MOV:904")
        }
        let feature = app.buttons["home.featured"]
        XCTAssertTrue(feature.waitForExistence(timeout: 3))
        XCTAssertGreaterThan(feature.frame.minY, app.buttons["tab.发现"].frame.maxY)
        press(.left, .left, .down, .up)
        check("poster.recent.TV:902")
    }

    func testHomeList() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_EXTRA_SHELF"] = "1"
        start()
        switchLayout("home.recent", from: "发现", to: "列表")
        XCTAssertFalse(app.buttons["home.featured"].exists)
        press(.down)
        checkExpanded("home.recent.MOV:901")
        press(.down)
        checkExpanded("home.recent.TV:902")
        capture("23-discover")
        // Shelves below a long list are created lazily. Reach them using the remote.
        press(.down, .down, .down, .down, .down)
        check("poster.saved.MOV:924")
        XCTAssertFalse(app.buttons["layout.home.saved"].exists)
        press(.up)
        checkExpanded("home.recent.MOV:906")
        press(.menu)
        openLayouts(from: "发现")
        XCTAssertEqual(app.buttons["layout.home.all"].value as? String, "分别设置")
        openShelfLayouts()
        XCTAssertEqual(app.buttons["layout.home.recent"].value as? String, "列表")
        XCTAssertEqual(app.buttons["layout.home.saved"].value as? String, "横排")
        closeShelfLayouts()
        press(.up, .select)
        check("layout.home.all")
        openShelfLayouts()
        XCTAssertEqual(app.buttons["layout.home.saved"].value as? String, "列表")
        closeShelfLayouts()
        returnFromLayouts(to: "发现")
        app.launch()
        XCTAssertTrue(app.buttons["home.recent.MOV:901"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["home.featured"].exists)
        press(.down)
        checkExpanded("home.recent.MOV:901")
        press(.down, .down, .down, .down, .down, .down)
        checkExpanded("home.saved.MOV:924")
    }

    func testMissingPosters() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_LONG_LIST"] = "1"
        start()
        press(.right, .right, .right, .select, .down, .down)
        for _ in 0..<5 where !app.buttons["library.MOV:901"].hasFocus { press(.left) }
        check("library.MOV:901")
        press(.down)
        check("library.MOV:908")
        XCTAssertEqual(app.staticTexts["library.preview.title"].label, "无海报电影 908")
        capture("missing-posters")
    }

    func testLibraryShortRowRestoresOriginalColumn() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_LONG_LIST"] = "1"
        app.launchEnvironment["ROW9_TV_SWIPE"] = "1"
        start(readOnly: true)
        press(.down, .down)
        check("library.MOV:901")
        for _ in 0..<6 { press(.right) }
        check("library.MOV:907")
        XCUIRemote.shared.press(.down, forDuration: 1.3)
        check("library.MOV:914")
        press(.down, .down)
        check("library.MOV:922")
        let last = app.buttons["library.MOV:922"]
        let viewport = app.scrollViews.matching(identifier: "films.scroll")
            .containing(.button, identifier: "library.MOV:922").firstMatch
        // The focus transition starts the animated scroll to the last row.
        wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            last.hasFocus && last.frame.minY >= viewport.frame.minY - 1 && last.frame.maxY <= viewport.frame.maxY + 1
        }, object: nil)], timeout: 3)
        capture("library-last-row")
        press(.up)
        check("library.MOV:921")
        press(.left, .down, .up)
        check("library.MOV:920")
        press(.up)
        check("library.MOV:913")
    }

    func testLongListNavigation() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_LONG_LIST"] = "1"
        start(readOnly: true)
        switchLayout("library", from: "片库", to: "列表")
        press(.down, .down)
        checkLibraryRow("library.MOV:901")
        for _ in 0..<9 { press(.down) }
        checkLibraryRow("library.MOV:910")
        capture("deep-list")
        press(.up)
        checkLibraryRow("library.MOV:909")
        XCTAssertFalse(app.buttons["tab.搜索"].exists)
        press(.menu)
        check("tab.片库")
    }

    func testHomeMissingArtworkAndLongList() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_HOME_MISSING"] = "1"
        app.launchEnvironment["ROW9_TV_EXTRA_SHELF"] = "1"
        start()
        press(.down, .down)
        check("poster.recent.MOV:902")
        XCTAssertTrue(app.buttons["poster.recent.MOV:902"].label.contains("第 902 站"))
        capture("home-missing-strip")
        press(.menu)
        switchLayout("home.recent", from: "发现", to: "列表")
        press(.down)
        checkExpanded("home.recent.MOV:901")
        for _ in 0..<9 { press(.down) }
        checkExpanded("home.recent.MOV:910")
        XCTAssertTrue(app.buttons["home.recent.MOV:910"].label.contains("第 910 站"))
        capture("home-missing-list")
        press(.down)
        check("poster.saved.MOV:924")
        press(.up)
        checkExpanded("home.recent.MOV:910")
    }

    func testResumeWithoutArtwork() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_RESUME"] = "missing"
        start()
        press(.down)
        check("resume.MOV:901")
        XCTAssertTrue(app.buttons["resume.MOV:901"].label.contains("春日环线"))
        XCTAssertTrue(app.buttons["resume.MOV:901"].label.contains("已看 48%"))
        press(.right)
        check("resume.MOV:903")
        XCTAssertTrue(app.buttons["resume.MOV:903"].label.contains("长夜尽头"))
        XCTAssertTrue(app.buttons["resume.MOV:903"].label.contains("已看 21%"))
        capture("resume-missing")
    }

    func testResumeAcrossTwoCards() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_RESUME"] = "two"
        start()
        XCTAssertFalse(app.buttons["home.featured"].exists)
        XCTAssertFalse(app.buttons["layout.home.continue"].exists)
        press(.down)
        check("resume.MOV:901")
        press(.right)
        check("resume.MOV:903")
        XCTAssertTrue(app.buttons["resume.MOV:903"].label.contains("已看 21%"))
        capture("resume-many")
        press(.select)
        check("detail.player")
        press(.menu)
        check("resume.MOV:903")
        let center = app.buttons["resume.MOV:903"].frame.midX
        press(.down)
        // The second wide resume card is over the third narrow poster.
        check("poster.recent.MOV:903")
        XCTAssertLessThan(abs(center - app.buttons["poster.recent.MOV:903"].frame.midX),
                          abs(center - app.buttons["poster.recent.TV:902"].frame.midX))
        press(.up)
        check("resume.MOV:903")
    }

    func testResumeProgressAndPosterFocus() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_RESUME"] = "1"
        start()
        XCTAssertFalse(app.buttons["home.featured"].exists)
        press(.down)
        check("resume.MOV:901")
        XCTAssertTrue(app.buttons["resume.MOV:901"].label.contains("已看 48%"))
        capture("31-resume")
        press(.down)
        check("poster.recent.MOV:901")
        let recent = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'poster.recent.'"))
        XCTAssertTrue(recent.firstMatch.waitForExistence(timeout: 4))
        let selected = recent.allElementsBoundByIndex.first { $0.hasFocus }
        XCTAssertNotNil(selected, app.debugDescription)
        capture("32-posters")
        press(.menu)
        switchLayout("home.continue", from: "发现", to: "列表")
        press(.down)
        checkExpanded("home.continue.MOV:901")
        XCTAssertTrue(app.buttons["home.continue.MOV:901"].label.contains("已看 48%"))
    }

    func testAllFavoritesAndRemoval() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_EXTRA_SHELF"] = "eleven"
        start()
        press(.down, .down, .down)
        check("poster.saved.TV:902")
        for _ in 0..<9 { press(.right) }
        check("poster.saved.MOV:911")
        press(.right)
        check("home.saved.all")
        capture("saved-all")
        press(.select, .down)
        check("poster.saved.MOV:911")
        press(.right)
        check("poster.saved.MOV:901")
        capture("saved-eleven")
        press(.select)
        check("detail.player")
        for _ in 0..<4 where !app.buttons["detail.favorite"].hasFocus { press(.right) }
        check("detail.favorite")
        XCTAssertEqual(app.buttons["detail.favorite"].label, "取消收藏")
        press(.select)
        XCTAssertTrue(app.buttons["detail.favorite"].wait(for: \.label, toEqual: "收藏", timeout: 4))
        press(.menu)
        check("poster.saved.MOV:911")
        XCTAssertFalse(app.buttons["home.saved.all"].exists)
    }

    private func submitSearch(_ term: String) {
        let field = app.textFields["query"]
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        XCTAssertTrue(field.wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
        press(.select)
        app.typeText(term + "\n")
        XCTAssertTrue(app.buttons["result.片库.MOV:901"].waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), app.debugDescription)
        check("result.片库.MOV:901")
        XCTAssertEqual(field.value as? String, term)
    }

    private func checkPreview(_ name: String, overview: String? = nil) {
        let title = app.staticTexts["search.preview.title"]
        XCTAssertTrue(title.wait(for: \.label, toEqual: name, timeout: 3), app.debugDescription)
        if let overview {
            let text = app.staticTexts["search.preview.overview"]
            XCTAssertTrue(text.waitForExistence(timeout: 4))
            XCTAssertTrue(text.wait(for: \.label, toEqual: overview, timeout: 4), app.debugDescription)
        }
    }

    private func checkOnlineMark() {
        let globe = app.images["search.preview.online"]
        XCTAssertTrue(globe.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertEqual(globe.label, "在线")
        XCTAssertTrue(app.buttons["result.在线.MOV:903"].label.contains("在线"))
    }

    func testSearchList() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .select)
        switchLayout("search", from: "搜索", to: "列表")
        press(.down)
        submitSearch("Mixed")
        XCTAssertFalse(app.buttons["layout.search"].exists)
        let first = app.buttons["result.片库.MOV:901"]
        XCTAssertTrue(first.label.contains("已入库"))
        checkPreview("春日环线", overview: "最后一班山间慢车，驶向樱花盛开的无人车站。")
        XCTAssertGreaterThan(first.frame.width, first.frame.height)
        XCTAssertGreaterThan(app.staticTexts["search.preview.title"].frame.minX, first.frame.maxX)
        capture("24-search")
        press(.down)
        check("result.片库.TV:902")
        checkPreview("末班来信", overview: "深夜电车上，一封迟到了十年的信把她带回故乡。")
        press(.down)
        check("result.在线.MOV:903")
        checkPreview("长夜尽头", overview: "太阳熄灭前的最后一班飞船，捎来一封来自明天的信。")
        checkOnlineMark()
        capture("search-online-list")
        press(.menu)
        switchLayout("search", from: "搜索", to: "横排")
        XCTAssertTrue(first.waitForExistence(timeout: 4))
        XCTAssertLessThan(first.frame.width, first.frame.height)
        XCTAssertEqual(app.textFields["query"].value as? String, "Mixed")
    }

    func testSearchScopeReturnKeepsSelection() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .select, .down)
        submitSearch("Mixed")
        press(.right, .right)
        check("result.在线.MOV:903")
        checkPreview("长夜尽头")
        press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["detail.title.text"].waitForExistence(timeout: 4))
        press(.menu)
        check("result.在线.MOV:903")
        capture("search-detail-return")
        press(.up, .right, .right, .select)
        check("search.scope.在线")
        press(.down)
        check("result.在线.MOV:901")
        press(.up, .left, .left, .select)
        check("search.scope.all")
        press(.down)
        check("result.在线.MOV:903")
        checkPreview("长夜尽头")
        capture("search-scope-return")
        press(.up, .right, .right, .select, .down)
        check("result.在线.MOV:901")
        checkPreview("春日环线")
    }

    func testSearchOnlineDeduplicationAndReturn() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .select, .down)
        submitSearch("Mixed")
        checkPreview("春日环线")
        XCTAssertTrue(app.buttons["result.在线.MOV:903"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["result.在线.MOV:901"].exists)
        XCTAssertFalse(app.images["search.preview.online"].exists)
        XCTAssertFalse(app.staticTexts["search.preview.overview"].exists)
        XCTAssertLessThan(app.staticTexts["search.preview.title"].frame.maxY, app.buttons["result.片库.MOV:901"].frame.minY)
        press(.right)
        check("result.片库.TV:902")
        checkPreview("末班来信")
        press(.select)
        check("detail.player")
        XCTAssertTrue(app.staticTexts["S02E03"].waitForExistence(timeout: 4))
        press(.menu)
        check("result.片库.TV:902")
        checkPreview("末班来信")
        press(.right)
        check("result.在线.MOV:903")
        checkPreview("长夜尽头")
        checkOnlineMark()
        capture("search-online-strip")
        press(.up)
        check("search.scope.all")
        press(.down)
        check("result.在线.MOV:903")
        press(.up, .right, .right)
        check("search.scope.在线")
        press(.select)
        XCTAssertTrue(app.buttons["result.在线.MOV:901"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["result.片库.MOV:901"].exists)
        XCTAssertTrue(app.buttons["search.scope.在线"].isSelected)
        // Even an online result with a matching library ID is not a library playback target.
        press(.down)
        check("result.在线.MOV:901")
        press(.playPause, .up)
        check("search.scope.在线")
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testLibraryAndSubtitles() {
        start()
        check("tab.发现")
        capture("01-home")
        press(.right, .right, .right, .select)
        XCTAssertTrue(app.buttons["library.MOV:901"].waitForExistence(timeout: 4))
        capture("02-library")
        press(.down, .down)
        for _ in 0..<5 where !app.buttons["library.MOV:901"].hasFocus { press(.left) }
        check("library.MOV:901")
        press(.select)
        XCTAssertTrue(app.buttons["detail.player"].waitForExistence(timeout: 4))
        capture("03-detail")
        check("detail.player")
        press(.select)
        check("player.detail")
        XCTAssertFalse(app.buttons["player.play"].exists)
        capture("04-player")
        press(.select)
        XCTAssertTrue(app.staticTexts["无法打开 Infuse，请检查是否已安装支持媒体库跳转的版本。"].waitForExistence(timeout: 3))
        capture("15-missing")
        press(.menu)
        check("detail.player")
        selectFiles()
        press(.right)
        check("detail.subtitles")
        press(.select)
        check("subtitle.search")
        press(.select)
        check("source.opensubtitles")
        XCTAssertTrue(app.buttons["source.assrt"].exists)
        XCTAssertTrue(app.buttons["source.opensubtitles"].label.contains("片源规格相符 · 23.976 fps"))
        XCTAssertTrue(app.buttons["source.assrt"].label.contains("帧率不同 · 视频 23.976 / 字幕 25 fps"))
        capture("05-subtitles")
        press(.select)
        check("subtitle.save")
        capture("06-save")
        press(.select)
        XCTAssertTrue(app.staticTexts["时间轴已匹配"].waitForExistence(timeout: 4))
        for field in ["简体中文", "外挂 · OpenSubtitles", "英语", "PGS", "内嵌", "Spring.zh.srt"] {
            XCTAssertTrue(app.staticTexts[field].exists, field)
        }
        XCTAssertEqual(app.staticTexts.matching(identifier: "刚添加").count, 1)
        capture("11-saved")
        press(.menu)
        check("detail.subtitles")
        checkViewedVersion(1)
        press(.left, .select)
        check("inspector.subtitles")
        XCTAssertTrue(app.buttons["inspector.caption.0"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["inspector.caption.0"].label.contains("简中"))
        XCTAssertTrue(app.descendants(matching: .any)["inspector.caption.1"].exists)
        capture("subtitle-updated-file")
        press(.menu)
        check("detail.file.0")
        press(.down)
        check("detail.file.1")
        press(.select)
        check("inspector.subtitles")
        XCTAssertEqual(app.staticTexts["inspector.filename"].label, "Spring.Line.1080p.mkv")
        XCTAssertFalse(app.descendants(matching: .any)["inspector.caption.0"].exists)
        capture("subtitle-other-version")
    }

    func testSubtitleSaveFromFileUpdatesBothScreens() {
        openFeatured()
        selectFiles()
        press(.select)
        check("inspector.subtitles")
        press(.select)
        check("subtitle.search")
        XCTAssertFalse(app.staticTexts["刚添加"].exists)
        press(.select)
        check("source.opensubtitles")
        press(.select)
        check("subtitle.save")
        press(.select)
        XCTAssertTrue(app.staticTexts["刚添加"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts.matching(identifier: "subtitle.added").allElementsBoundByIndex.contains(where: \.hasFocus))
        press(.menu)
        check("inspector.subtitles")
        XCTAssertTrue(app.buttons["inspector.caption.0"].label.contains("简中"))
        XCTAssertTrue(app.descendants(matching: .any)["inspector.caption.1"].exists)
        press(.menu)
        check("detail.file.0")
        press(.select)
        check("inspector.subtitles")
        XCTAssertTrue(app.buttons["inspector.caption.0"].label.contains("简中"))
        press(.select)
        check("subtitle.search")
        XCTAssertTrue(app.staticTexts["Spring.zh.srt"].exists)
        XCTAssertFalse(app.staticTexts["刚添加"].exists)
    }

    private func openSubtitleResults(_ mode: String) {
        app.launchEnvironment["ROW9_TV_SUBTITLE"] = mode
        openFeatured()
        selectFiles()
        press(.right, .select)
        check("subtitle.search")
        press(.select)
        check("source.opensubtitles")
    }

    func testSubtitleFilterAndReset() {
        openSubtitleResults("filtered")
        let count = app.staticTexts["subtitle.count"]
        XCTAssertEqual(count.label, "1 / 2 条")
        XCTAssertFalse(app.buttons["subtitle.format"].exists)
        XCTAssertFalse(app.buttons["source.assrt"].exists)
        let name = app.staticTexts["subtitle.candidate.name"]
        XCTAssertEqual(name.label, "Spring.Line.CHS.srt")
        press(.up)
        checkMenu("subtitle.language")
        press(.right)
        checkMenu("subtitle.source")
        capture("subtitle-filter-bar")
        press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["Assrt"].waitForExistence(timeout: 4))
        press(.down, .select)
        let reset = app.buttons["subtitle.reset"]
        XCTAssertTrue(reset.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertEqual(count.label, "0 / 2 条")
        XCTAssertFalse(name.exists)
        press(.down)
        check("subtitle.reset")
        capture("subtitle-no-match")
        press(.select)
        check("source.opensubtitles")
        XCTAssertEqual(count.label, "2 条")
        press(.down)
        check("source.assrt")
        XCTAssertEqual(name.label, "Spring.Line.CHT.srt")
        press(.select)
        check("subtitle.save")
        press(.menu)
        check("source.assrt")
        XCTAssertEqual(name.label, "Spring.Line.CHT.srt")
    }

    func testSubtitleNoResults() {
        app.launchEnvironment["ROW9_TV_SUBTITLE"] = "empty"
        openFeatured()
        selectFiles()
        press(.right, .select)
        check("subtitle.search")
        press(.select)
        check("subtitle.retry")
        XCTAssertTrue(app.staticTexts["没有找到这份视频的字幕"].exists)
        XCTAssertFalse(app.buttons["subtitle.source"].exists)
        XCTAssertFalse(app.buttons["subtitle.format"].exists)
        XCTAssertFalse(app.buttons["subtitle.reset"].exists)
        XCTAssertFalse(app.staticTexts["subtitle.candidate.name"].exists)
        press(.menu)
        check("subtitle.search")
    }

    func testSubtitleArchiveSwitchKeepsBothCopies() {
        openSubtitleResults("archive")
        press(.down)
        check("source.assrt")
        press(.select)
        check("subtitle.save")
        XCTAssertTrue(app.staticTexts["Spring.zh.1.ass"].exists)
        XCTAssertEqual(app.buttons["subtitle.autoSync"].label, "自动校准")
        XCTAssertEqual(app.buttons["subtitle.autoSync"].value as? String, "开")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "播放时可能逐渐不同步")).firstMatch.exists)
        capture("sub-archive")
        press(.right)
        check("subtitle.autoSync")
        press(.up, .select)
        XCTAssertTrue(app.descendants(matching: .any)["Spring.en.vtt"].waitForExistence(timeout: 3), app.debugDescription)
        press(.down, .select)
        XCTAssertTrue(app.staticTexts["Spring.en.1.vtt"].waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertFalse(app.buttons["subtitle.autoSync"].exists)
        XCTAssertFalse(app.staticTexts["Spring.zh.1.ass"].exists)
        press(.down)
        check("subtitle.save")
        capture("sub-alternate")
        press(.select)
        XCTAssertTrue(app.staticTexts["刚添加"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Spring.en.1.vtt"].exists)
        XCTAssertFalse(app.staticTexts["时间轴已匹配"].exists)
    }

    func testSubtitleCopyUsesReturnedNameAndPreservesEarlierTracks() {
        openSubtitleResults("renumbered")
        press(.select)
        check("subtitle.save")
        XCTAssertTrue(app.staticTexts["Spring.Line.2160p.zh.1.srt"].exists)
        press(.right, .select, .left)
        check("subtitle.save")
        XCTAssertEqual(app.buttons["subtitle.autoSync"].value as? String, "关")
        XCTAssertFalse(app.staticTexts["需要时另存，保留原字幕"].exists)
        capture("sub-sync-off")
        press(.select)
        XCTAssertTrue(app.staticTexts["已保存，等待媒体库更新"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Spring.Line.2160p.zh.2.srt"].exists)
        XCTAssertEqual(app.staticTexts.matching(identifier: "刚添加").count, 1)
        XCTAssertTrue(app.staticTexts["外挂 · zh.1.srt"].exists)
        XCTAssertTrue(app.staticTexts["外挂 · zh.2.srt"].exists)
        capture("sub-returned-copy")
        press(.right)
        check("校准时间轴")
        press(.left)
        XCTAssertTrue(app.staticTexts.matching(identifier: "subtitle.added").allElementsBoundByIndex.contains(where: \.hasFocus))
        press(.down)
        XCTAssertTrue(app.staticTexts["Spring.Line.2160p.zh.srt"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["校准时间轴"].exists)
        press(.down, .down)
        XCTAssertTrue(app.staticTexts["Spring.Line.2160p.zh.1.srt"].waitForExistence(timeout: 3))
    }

    func testSubtitleFeedbackAndSyncRecovery() {
        openSubtitleResults("delayed")
        XCTAssertTrue(app.staticTexts["Assrt 部分请求失败，结果可能不完整"].exists)
        XCTAssertTrue(app.buttons["source.assrt"].label.contains("帧率待核对"))
        let preview = app.buttons["source.opensubtitles"]
        let original = preview.label
        press(.select)
        XCTAssertTrue(preview.label.contains("正在核对字幕文件"), app.debugDescription)
        XCTAssertFalse(app.staticTexts["正在核对字幕文件"].exists)
        capture("sub-preview")
        press(.menu)
        check("source.opensubtitles")
        XCTAssertTrue(preview.wait(for: \.label, toEqual: original, timeout: 4))
        press(.down, .select)
        check("source.assrt")
        let failed = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "没有适用于当前视频的字幕文件"))
        XCTAssertTrue(failed.firstMatch.waitForExistence(timeout: 4))
        XCTAssertEqual(failed.count, 1)
        capture("sub-retry")
        press(.up, .select)
        check("subtitle.save")
        press(.select, .select)
        check("subtitle.save")
        XCTAssertTrue(app.buttons["subtitle.save"].label.contains("正在保存字幕"))
        XCTAssertFalse(app.staticTexts["正在保存字幕"].exists)
        capture("sub-saving")
        XCTAssertTrue(app.staticTexts["正在校准时间轴"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["已保存"].exists)
        XCTAssertFalse(app.buttons["重新校准"].exists)
        capture("sub-running")
        XCTAssertTrue(app.staticTexts["校准失败，原字幕已保留"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Spring.zh.srt"].exists)
        press(.right)
        check("重新校准")
        capture("sub-failed")
        press(.select)
        XCTAssertTrue(app.staticTexts["已生成校时版 · 整体延后 1.250 秒"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Spring.zh.srt"].exists)
        XCTAssertTrue(app.staticTexts["校时版"].exists)
        XCTAssertEqual(app.staticTexts.matching(identifier: "刚添加").count, 1)
        XCTAssertTrue(app.staticTexts.matching(identifier: "subtitle.added").allElementsBoundByIndex.contains(where: \.hasFocus))
        capture("sub-synced")
        press(.down, .down)
        XCTAssertTrue(app.staticTexts["Spring.sync.zh.srt"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["重新校准"].exists)
        XCTAssertFalse(app.buttons["校准时间轴"].exists)
    }

    func testSubtitleSyncFailureInSaveReceipt() {
        openSubtitleResults("failed")
        press(.select)
        check("subtitle.save")
        press(.select)
        XCTAssertTrue(app.staticTexts["校准失败，原字幕已保留"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["已保存"].exists)
        XCTAssertTrue(app.buttons["重新校准"].exists)
        XCTAssertFalse(app.buttons["subtitle.save"].exists)
    }

    func testSubtitleUncertainSaveReturnsToVerification() {
        openSubtitleResults("uncertain")
        press(.select)
        check("subtitle.save")
        press(.select)
        check("subtitle.refresh")
        XCTAssertTrue(app.staticTexts["未能确认保存结果，请核对字幕列表。"].exists)
        XCTAssertTrue(app.staticTexts["Spring.zh.srt"].exists)
        XCTAssertFalse(app.staticTexts["刚添加"].exists)
        XCTAssertFalse(app.buttons["subtitle.save"].exists)
        capture("sub-uncertain")
    }

    func testCalendarAndQueue() {
        start()
        press(.right, .right, .select)
        XCTAssertTrue(app.buttons["event.TV:902"].waitForExistence(timeout: 4), app.debugDescription)
        capture("07-calendar")
        press(.right, .right, .select)
        XCTAssertTrue(app.buttons["activity.a:12"].waitForExistence(timeout: 5))
        press(.right)
        check("queue.shortcut")
        XCTAssertTrue((app.buttons["queue.shortcut"].value as? String)?.contains("62.7") == true)
        capture("activity-ring")
        press(.select)
        XCTAssertTrue(app.buttons["transfer.toggle"].waitForExistence(timeout: 4), app.debugDescription)
        capture("08-activity")
        press(.down)
        check("activity.section.downloads")
        XCTAssertFalse(app.buttons["activity.archive.seed"].exists)
        XCTAssertFalse(app.buttons["activity.archive.tasks"].exists)
        XCTAssertFalse(app.buttons["activity.archive.submissions"].exists)
    }

    private func openInbox() {
        app.launchEnvironment["ROW9_TV_ACTIVITY"] = "1"
        start()
        press(.right, .right, .right, .right, .select)
        XCTAssertTrue(app.buttons["activity.r:MOV:905:0"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["activity.a:12"].exists)
        XCTAssertTrue(app.buttons["activity.a:88"].exists)
    }

    private func openSeasonActivity() {
        app.launchEnvironment["ROW9_TV_SEASON_FEED"] = "1"
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .right, .right, .right, .select)
        let group = app.buttons["activity.a:203"]
        XCTAssertTrue(group.waitForExistence(timeout: 5))
        XCTAssertTrue(group.label.contains("S02 · 2 集"), app.debugDescription)
        XCTAssertFalse(app.buttons["activity.a:201"].exists)
        XCTAssertTrue(app.buttons["activity.a:202"].exists)
        XCTAssertTrue(app.buttons["activity.a:103"].exists)
        press(.down, .down)
        check("activity.a:203")
    }

    func testActivitySeasonSelectionAndTimeline() {
        openSeasonActivity()
        let third = app.buttons["activity.episode.a:203"]
        XCTAssertEqual(third.value as? String, "未读")
        XCTAssertFalse(app.buttons["activity.episode.a:202"].exists)
        press(.select)
        check("activity.episode.a:203")
        press(.left)
        check("activity.episode.a:201")
        XCTAssertTrue(app.buttons["activity.episode.a:201"].isSelected)
        XCTAssertEqual(app.staticTexts["activity.preview.info"].label, "S02E01")
        XCTAssertEqual(third.value as? String, "未读")
        XCTAssertEqual(app.buttons["activity.mark"].label, "标记本集未读")
        press(.down)
        check("activity.film")
        press(.up)
        check("activity.episode.a:201")
        press(.down)
        check("activity.film")
        press(.right)
        check("activity.timeline")
        press(.select)
        let title = app.staticTexts["activity.timeline.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 4))
        XCTAssertTrue(title.label.contains("S02E01"))
        XCTAssertTrue(app.staticTexts["S02E01"].exists)
        capture("season-timeline")
        press(.down, .menu)
        check("activity.timeline")
        XCTAssertFalse(title.exists)
        press(.left, .select)
        check("detail.find")
        XCTAssertFalse(app.buttons["episode.picker"].exists)
        XCTAssertEqual(app.staticTexts["episode.seasonLabel"].label, "第 2 季")
        XCTAssertTrue(app.buttons["episode.1"].isSelected)
        press(.menu)
        XCTAssertTrue(app.buttons["activity.episode.a:201"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["activity.episode.a:201"].isSelected)
        XCTAssertEqual(third.value as? String, "未读")
        press(.menu)
        check("tab.动态")
    }

    func testActivitySeasonReadIsPerTask() {
        openSeasonActivity()
        press(.right)
        check("activity.episode.a:203")
        press(.down)
        moveRight(to: "activity.mark")
        XCTAssertEqual(app.buttons["activity.mark"].label, "标记本集已读")
        press(.select)
        let mark = app.buttons["activity.mark"]
        XCTAssertTrue(mark.wait(for: \.label, toEqual: "标记本集未读", timeout: 5))
        XCTAssertNotEqual(app.buttons["activity.a:203"].value as? String, "未读")
        XCTAssertEqual(app.buttons["activity.a:202"].value as? String, "未读")
        check("activity.mark")
        press(.select)
        XCTAssertTrue(mark.wait(for: \.label, toEqual: "标记本集已读", timeout: 5))
        XCTAssertEqual(app.buttons["activity.a:203"].value as? String, "未读")
        XCTAssertNotEqual(app.buttons["activity.episode.a:201"].value as? String, "未读")
    }

    func testActivitySeasonIncludesOlderPages() {
        openSeasonActivity()
        press(.down)
        check("activity.a:901")
        press(.down)
        check("activity.a:202")
        press(.down)
        check("activity.a:103")
        press(.down)
        check("activity.more")
        press(.select)
        check("activity.a:903")
        XCTAssertFalse(app.buttons["activity.a:209"].exists)
        press(.up, .up, .up, .up)
        check("activity.a:203")
        XCTAssertTrue(app.buttons["activity.a:203"].label.contains("S02 · 3 集"))
        press(.select, .right)
        check("activity.episode.a:209")
        XCTAssertEqual(app.staticTexts["activity.preview.info"].label, "S02E09")
        capture("season-after-more")
        press(.down)
        moveRight(to: "activity.mark")
        press(.select)
        XCTAssertTrue(app.buttons["activity.mark"].wait(for: \.label, toEqual: "标记本集已读", timeout: 5))
        XCTAssertTrue(app.buttons["activity.episode.a:209"].isSelected)
        XCTAssertEqual(app.buttons["activity.episode.a:209"].value as? String, "未读")
        XCTAssertTrue(app.buttons["activity.a:903"].exists)
    }

    func testActivityFocusUpdatesTitleBeforeDelayedStill() {
        app.launchEnvironment["ROW9_TV_SLOW_ARTWORK"] = "1"
        openInbox()
        press(.down, .down)
        check("activity.r:MOV:905:0")
        press(.down)
        check("activity.a:12")
        XCTAssertEqual(app.staticTexts["activity.preview.title"].label, "春日环线")
        XCTAssertTrue(app.buttons["activity.mark"].isEnabled)
        capture("pending-still")
        press(.down, .down, .up)
        check("activity.a:88")
        XCTAssertEqual(app.staticTexts["activity.preview.title"].label, "长夜尽头")
        press(.right)
        check("activity.film")
        XCTAssertEqual(app.staticTexts["activity.preview.title"].label, "长夜尽头")
    }

    func testEnterActivityActionsWhileStillIsLoading() {
        app.launchEnvironment["ROW9_TV_SLOW_ARTWORK"] = "1"
        openInbox()
        press(.down, .down)
        check("activity.r:MOV:905:0")
        press(.down, .right)
        check("activity.film")
        XCTAssertEqual(app.staticTexts["activity.preview.title"].label, "春日环线")
        press(.select)
        check("detail.player")
    }

    func testMovieTitleArrivingAfterFirstSecondKeepsFocus() {
        app.launchEnvironment["ROW9_TV_SLOW_ARTWORK"] = "1"
        app.launchEnvironment["ROW9_TV_TITLE"] = "local"
        openFeatured()
        let title = app.descendants(matching: .any)["detail.title.logo"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, "春日环线")
        check("detail.player")
    }

    func testActivitySections() {
        openInbox()
        capture("activity-recent")
        press(.down)
        check("activity.section.recent")
        press(.down)
        check("activity.r:MOV:905:0")
        press(.right)
        check("activity.alert.open")
        press(.left)
        check("activity.r:MOV:905:0")
        XCTAssertTrue(app.buttons["activity.alert.open"].exists)
        press(.right, .up)
        check("tab.动态")
        press(.down, .down)
        check("activity.r:MOV:905:0")
        press(.down)
        check("activity.a:12")
        XCTAssertTrue(app.buttons["activity.mark"].label.contains("标为已读"))
        press(.right)
        check("activity.film")
        press(.left)
        check("activity.a:12")
        capture("activity-ready")
        press(.down)
        check("activity.a:88")
        XCTAssertTrue(app.buttons["activity.transfer"].waitForExistence(timeout: 3))
        press(.down, .down, .down)
        check("activity.more")
        press(.select)
        check("activity.a:11")
        XCTAssertTrue(app.buttons["activity.a:88"].exists)
        press(.menu)
        check("tab.动态")
    }

    func testActivityQueueAndIssues() {
        openInbox()
        press(.down)
        check("activity.section.recent")
        press(.right, .select)
        check("activity.section.downloads")
        XCTAssertTrue(app.buttons["transfer.toggle"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["activity.a:12"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["activity.archive.seed"].exists)
        capture("activity-downloads")
        press(.down)
        check("activity.q:transfer-1")
        press(.select)
        check("task.back")
        press(.menu)
        check("activity.q:transfer-1")
        press(.up)
        check("activity.section.downloads")
        press(.right, .select)
        check("activity.section.issues")
        XCTAssertTrue(app.buttons["activity.a:18"].waitForExistence(timeout: 4))
        let file = app.staticTexts["activity.f:77"]
        XCTAssertTrue(file.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertFalse(app.buttons["activity.f:77"].exists)
        XCTAssertTrue(file.label.contains("Rising.Tide.2024.mkv"))
        XCTAssertTrue(file.label.contains("手机或网页处理"))
        XCTAssertFalse(app.buttons["transfer.toggle"].exists)
        XCTAssertTrue(app.staticTexts["目标目录空间不足"].exists)
        capture("activity-issues")
        press(.down)
        check("activity.a:18")
        XCTAssertTrue(app.buttons["activity.a:18"].label.contains("整理失败"))
        capture("activity-issue-focus")
        press(.down)
        XCTAssertTrue(file.wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
        let source = app.staticTexts["/movies/Rising.Tide.2024.mkv"]
        XCTAssertTrue(source.exists)
        XCTAssertTrue(app.staticTexts["手机或网页 · 动态 → 待处理"].exists)
        capture("issue-readonly")
        press(.select)
        XCTAssertTrue(file.hasFocus)
        press(.right)
        XCTAssertTrue(source.wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
        capture("issue-path")
        press(.left)
        XCTAssertTrue(file.wait(for: \.hasFocus, toEqual: true, timeout: 3))
        press(.up)
        check("activity.a:18")
        XCTAssertFalse(source.exists)
        press(.down, .menu)
        check("tab.动态")
    }

    func testUnlinkedQueueKeepsRightHandControls() {
        app.launchEnvironment["ROW9_TV_UNLINKED_QUEUE"] = "1"
        openInbox()
        press(.down, .right, .select)
        let row = app.staticTexts["activity.q:shared"]
        XCTAssertTrue(row.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertFalse(app.buttons["activity.q:shared"].exists)
        press(.down)
        XCTAssertTrue(row.wait(for: \.hasFocus, toEqual: true, timeout: 3))
        press(.select)
        XCTAssertTrue(row.hasFocus)
        press(.right)
        check("transfer.toggle")
        press(.left)
        XCTAssertTrue(row.wait(for: \.hasFocus, toEqual: true, timeout: 3))
    }

    func testActivitySearchWithoutMatches() {
        openInbox()
        press(.down)
        check("activity.section.recent")
        moveRight(to: "activity.search")
        press(.select)
        let term = app.textFields["activity.term"]
        XCTAssertTrue(term.wait(for: \.hasFocus, toEqual: true, timeout: 3))
        press(.select)
        app.typeText("NoMatch")
        press(.menu)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["没有匹配的结果"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["已加载 0 条匹配记录"].exists)
        capture("activity-no-hits")
        press(.down)
        check("activity.clear")
        press(.select)
        XCTAssertTrue(term.wait(for: \.hasFocus, toEqual: true, timeout: 3))
        XCTAssertTrue(app.buttons["activity.a:12"].waitForExistence(timeout: 4))
    }

    func testIssueFileRefreshKeepsSearch() {
        app.launchEnvironment["ROW9_TV_LATE_FILE"] = "1"
        openInbox()
        press(.down, .right, .right, .select)
        check("activity.section.issues")
        XCTAssertTrue(app.buttons["activity.a:18"].waitForExistence(timeout: 4))
        moveRight(to: "activity.search")
        press(.select)
        let term = app.textFields["activity.term"]
        XCTAssertTrue(term.wait(for: \.hasFocus, toEqual: true, timeout: 3))
        press(.select)
        app.typeText("Rising")
        press(.menu)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["activity.clear"].waitForExistence(timeout: 4))
        moveRight(to: "activity.refresh")
        press(.select)
        XCTAssertTrue(app.staticTexts["activity.f:77"].waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertEqual(term.value as? String, "Rising")
    }

    func testActivityReadAndUndo() {
        openInbox()
        press(.down)
        check("activity.section.recent")
        press(.right, .right, .right, .right)
        check("activity.markAll")
        press(.select)
        XCTAssertTrue(app.buttons["activity.markAll"].wait(for: \.label, toEqual: "撤销已读", timeout: 4))
        XCTAssertEqual(app.buttons["activity.r:MOV:905:0"].value as? String ?? "", "")
        press(.select)
        XCTAssertTrue(app.buttons["activity.markAll"].wait(for: \.label, toEqual: "全部已读", timeout: 4))
        XCTAssertEqual(app.buttons["activity.r:MOV:905:0"].value as? String, "未读")
    }

    private func openArchive() {
        openInbox()
        press(.down, .right, .select)
        check("activity.section.downloads")
        press(.right, .right)
        check("activity.archive.queue")
        press(.right, .select)
        check("activity.archive.seed")
        XCTAssertTrue(app.buttons["activity.q:seed-1"].waitForExistence(timeout: 4))
    }

    func testSearchAnotherSeedPage() {
        openArchive()
        press(.right, .right, .right)
        check("activity.search")
        press(.select)
        let term = app.textFields["activity.term"]
        XCTAssertTrue(term.wait(for: \.hasFocus, toEqual: true, timeout: 3))
        press(.select)
        app.typeText("Evening")
        press(.menu)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["activity.clear"].exists)
        capture("activity-seed-empty")
        press(.down)
        if app.buttons["activity.clear"].hasFocus { press(.left) }
        check("activity.next")
        press(.select)
        let shared = app.staticTexts["activity.q:seed-2"]
        XCTAssertTrue(shared.wait(for: \.hasFocus, toEqual: true, timeout: 4), app.debugDescription)
        XCTAssertTrue(shared.label.contains("共享"))
        XCTAssertFalse(app.buttons["activity.archive.open"].exists)
        XCTAssertEqual(term.value as? String, "Evening")
        capture("activity-seed-found")
    }

    private func filterAndSortDownloads() -> XCUIElement {
        openInbox()
        press(.down, .right, .select, .right, .right)
        check("activity.archive.queue")
        press(.right, .right, .right, .right, .select)
        XCTAssertTrue(app.descendants(matching: .any)["全部状态"].waitForExistence(timeout: 4))
        press(.down, .select)
        XCTAssertTrue(app.buttons["activity.sort"].staticTexts["下载中"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["activity.a:12"].exists)
        press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["下载速度"].waitForExistence(timeout: 4), app.debugDescription)
        // tvOS may open the sort menu on either the first cell or the selected filter.
        let speed = app.cells.containing(NSPredicate(format: "label == %@", "下载速度")).firstMatch
        XCTAssertTrue(speed.waitForExistence(timeout: 3), app.debugDescription)
        for _ in 0..<7 where !speed.hasFocus { press(.down) }
        XCTAssertTrue(speed.hasFocus, app.debugDescription)
        press(.select)
        let combined = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", "下载中 · 下载速度")).firstMatch
        XCTAssertTrue(combined.waitForExistence(timeout: 4), app.debugDescription)
        return combined
    }

    func testQueueWithMultipleClients() {
        app.launchEnvironment["ROW9_TV_QUEUE_CLIENTS"] = "1"
        _ = filterAndSortDownloads()
        XCTAssertTrue(app.buttons["activity.client"].exists)
        capture("activity-multiple-clients")
        press(.right)
        checkMenu("activity.client")
        press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["Transmission"].waitForExistence(timeout: 4))
    }

    func testQueueSortAndStateAreBothVisible() {
        let combined = filterAndSortDownloads()
        capture("activity-sort")
        press(.right)
        check("activity.search")
        press(.select)
        XCTAssertTrue(app.textFields["activity.term"].waitForExistence(timeout: 4))
        press(.right, .select)
        XCTAssertTrue(combined.waitForExistence(timeout: 4))
    }

    func testActivityArchiveAndFilters() {
        openInbox()
        press(.down)
        check("activity.section.recent")
        // A tvOS Menu focuses a child of its button. Check the resulting menu instead.
        press(.right, .right, .right, .select)
        XCTAssertTrue(app.descendants(matching: .any)["可观看"].waitForExistence(timeout: 3), app.debugDescription)
        press(.down, .down, .down, .select)
        XCTAssertTrue(app.buttons["activity.a:12"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["activity.a:88"].exists)
        XCTAssertFalse(app.buttons["activity.r:MOV:905:0"].exists)
        press(.left, .left, .select)
        check("activity.section.downloads")
        press(.right, .right)
        check("activity.archive.queue")
        XCTAssertTrue(app.buttons["activity.archive.queue"].isSelected)
        press(.right)
        check("activity.archive.seed")
        XCTAssertTrue(app.buttons["activity.archive.queue"].isSelected)
        press(.select)
        XCTAssertTrue(app.buttons["activity.q:seed-1"].waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(app.buttons["activity.archive.seed"].isSelected)
        XCTAssertTrue(app.buttons["activity.q:seed-1"].label.contains("春日环线"))
        XCTAssertFalse(app.buttons["transfer.toggle"].exists)
        XCTAssertTrue(app.buttons["activity.archive.open"].exists)
        capture("activity-seeding")
        press(.right, .select)
        check("activity.archive.tasks")
        XCTAssertTrue(app.buttons["activity.h:history"].waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(app.buttons["activity.h:history"].label.contains("任务记录示例"))
        XCTAssertFalse(app.buttons["transfer.toggle"].exists)
        capture("activity-history")
        press(.down)
        check("activity.h:history")
        press(.select)
        check("task.back")
        press(.menu)
        check("activity.h:history")
        press(.down)
        check("activity.more")
        press(.select)
        check("activity.h:older")
        XCTAssertTrue(app.buttons["activity.h:history"].exists)
        XCTAssertFalse(app.buttons["activity.more"].exists)
        press(.menu)
        check("tab.动态")
    }

    func testArchiveSearchAcrossLoadedPages() {
        openArchive()
        press(.right, .select)
        check("activity.archive.tasks")
        XCTAssertTrue(app.buttons["activity.h:history"].waitForExistence(timeout: 4))
        press(.right, .right)
        check("activity.search")
        press(.select)
        let term = app.textFields["activity.term"]
        XCTAssertTrue(term.wait(for: \.hasFocus, toEqual: true, timeout: 3))
        press(.select)
        app.typeText("16:25")
        press(.menu)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["activity.clear"].exists)
        press(.down)
        check("activity.more")
        press(.select)
        check("activity.h:older")
        XCTAssertFalse(app.buttons["activity.h:history"].exists)
        XCTAssertEqual(app.staticTexts["activity.archive.count"].label, "已加载 2 条 · 匹配 1 条")
        XCTAssertEqual(term.value as? String, "16:25")
        press(.menu)
        check("tab.动态")
    }

    func testArchiveSubmissionsAndReturn() {
        openArchive()
        press(.right, .right, .select)
        check("activity.archive.submissions")
        let first = app.staticTexts["activity.h:submission"]
        XCTAssertTrue(first.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(first.label.contains("Sunrise"))
        XCTAssertFalse(app.buttons["activity.archive.open"].exists)
        XCTAssertTrue(app.staticTexts["activity.archive.release"].label.contains("Spring.Line"))
        press(.down)
        XCTAssertTrue(first.wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
        capture("activity-submission")
        press(.down)
        check("activity.more")
        press(.select)
        let next = app.staticTexts["activity.h:submission-2"]
        XCTAssertTrue(next.wait(for: \.hasFocus, toEqual: true, timeout: 4), app.debugDescription)
        XCTAssertFalse(app.buttons["activity.more"].exists)
        press(.up, .up)
        check("activity.archive.submissions")
        press(.left, .select)
        XCTAssertTrue(app.buttons["activity.h:history"].waitForExistence(timeout: 4))
        XCTAssertFalse(first.exists)
        XCTAssertTrue(app.buttons["activity.archive.open"].exists)
    }

    private func dial(_ steps: String, divisions: Int) {
        app.launchEnvironment["ROW9_TV_DIAL"] = "1"
        app.launchEnvironment["ROW9_TV_TURNS"] = steps
        app.launchEnvironment["ROW9_TV_DIVISIONS"] = String(divisions)
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
    }

    func testRemoteEpisodeTurnPreviewsBeforeSelection() {
        dial("3,-1", divisions: 12)
        openSeriesEpisodes(stills: true)
        press(.playPause)
        check("episode.4")
        XCTAssertTrue(app.buttons["episode.3"].isSelected)
        XCTAssertFalse(app.buttons["episode.4"].isSelected)
        XCTAssertEqual(app.staticTexts["episode.preview.overview"].label, "第 4 集的来信。")
        capture("remote-episode")
        press(.select)
        XCTAssertTrue(app.buttons["episode.4"].isSelected)
        press(.playPause)
        check("episode.3")
        XCTAssertTrue(app.buttons["episode.4"].isSelected)
    }

    func testRemoteEpisodeGridEnd() {
        dial("12,-12", divisions: 12)
        openSeriesEpisodes(stills: false)
        press(.playPause)
        check("episode.8")
        XCTAssertTrue(app.buttons["episode.3"].isSelected)
        press(.playPause)
        check("episode.1")
    }

    func testRemoteTurnRespectsMissingEpisodeFilter() {
        dial("1,-1", divisions: 12)
        app.launchEnvironment["ROW9_TV_LONG_SEASON"] = "1"
        start()
        press(.right, .right, .select)
        XCTAssertTrue(app.buttons["event.TV:902"].waitForExistence(timeout: 4))
        press(.down, .down, .select)
        check("detail.player")
        press(.down, .down)
        for _ in 0..<2 where !app.buttons["episode.missing"].hasFocus { press(.right) }
        check("episode.missing")
        press(.select, .down)
        if app.buttons["episode.20"].hasFocus { press(.left) }
        check("episode.17")
        press(.playPause)
        check("episode.20")
        XCTAssertFalse(app.buttons["episode.18"].exists)
        XCTAssertTrue(app.staticTexts["S02E03"].exists)
        press(.playPause)
        check("episode.17")
        XCTAssertTrue(app.staticTexts["S02E03"].exists)
    }

    func testRemoteFilmTaskDial() {
        dial("1,-1", divisions: 5)
        app.launchEnvironment["ROW9_TV_SEASON_FEED"] = "1"
        openEpisodeTasks()
        press(.down)
        check("task.203")
        press(.playPause)
        let preview = app.staticTexts["task.preview.episode"]
        XCTAssertTrue(preview.wait(for: \.label, toEqual: "预览 · S02E09", timeout: 3), app.debugDescription)
        check("task.203")
        press(.select)
        check("task.episode.a:209")
        press(.playPause)
        check("task.episode.a:203")
    }

    func testRemoteActivityDialSkipsGaps() {
        dial("-1,1", divisions: 5)
        openSeasonActivity()
        press(.playPause)
        let first = app.buttons["activity.episode.a:201"]
        XCTAssertTrue(first.wait(for: \.isSelected, toEqual: true, timeout: 3), app.debugDescription)
        check("activity.a:203")
        XCTAssertEqual(app.buttons["activity.episode.a:203"].value as? String, "未读")
        capture("remote-activity")
        press(.playPause)
        XCTAssertTrue(app.buttons["activity.episode.a:203"].wait(for: \.isSelected, toEqual: true, timeout: 3))
    }

    func testRemoteLibraryTurn() {
        dial("1,-1,7", divisions: 7)
        app.launchEnvironment["ROW9_TV_LONG_LIST"] = "1"
        start(readOnly: true)
        press(.down, .down)
        check("library.MOV:901")
        for id in ["902", "901", "908"] {
            press(.playPause)
            check("library." + (id == "902" ? "TV:" : "MOV:") + id)
        }
        capture("remote-library")
        press(.up)
        check("library.MOV:901")
    }

    func testRemoteResumePlayback() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_RESUME"] = "two"
        start()
        press(.down)
        check("resume.MOV:901")
        press(.playPause)
        XCTAssertTrue(app.staticTexts["infuse://movie/901"].waitForExistence(timeout: 4), app.debugDescription)
        press(.select)
        check("resume.MOV:901")
        press(.right, .playPause)
        XCTAssertTrue(app.staticTexts["infuse://movie/903?play"].waitForExistence(timeout: 4), app.debugDescription)
        press(.select)
        check("resume.MOV:903")
        press(.select)
        check("detail.player")
    }

    func testRemoteResumeEpisode() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_RESUME"] = "episode"
        app.launchEnvironment["ROW9_TV_EPISODE_DETAILS"] = "stills"
        start()
        press(.down, .right)
        check("resume.TV:902")
        press(.playPause)
        XCTAssertTrue(app.staticTexts["infuse://series/902-2-3?play"].waitForExistence(timeout: 4), app.debugDescription)
        press(.select)
        check("resume.TV:902")
        press(.select)
        check("detail.player")
        XCTAssertTrue(app.buttons["episode.3"].isSelected)
    }

    func testRemotePosterMenu() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_WATCH"] = "1"
        start()
        press(.down)
        check("home.featured")
        XCUIRemote.shared.press(.select, forDuration: 1.1)
        let favorite = app.descendants(matching: .any)["收藏"].firstMatch
        XCTAssertTrue(favorite.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["加入待播"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["查看专题"].firstMatch.exists)
        capture("remote-menu")
        press(.select)
        check("home.featured")
        XCUIRemote.shared.press(.select, forDuration: 1.1)
        XCTAssertTrue(app.descendants(matching: .any)["取消收藏"].firstMatch.waitForExistence(timeout: 3), app.debugDescription)
        press(.down, .select)
        check("home.featured")
        press(.select)
        check("detail.player")
        XCTAssertTrue(app.buttons["detail.watchLater"].wait(for: \.label, toEqual: "已待播", timeout: 4), app.debugDescription)
    }

    func testRemoteLibraryYearPages() {
        dial("-10,10", divisions: 10)
        app.launchEnvironment["ROW9_TV_LIBRARY_PAGES"] = "dial"
        start()
        press(.right, .right, .right, .select, .down)
        check("library.kind.all")
        press(.right, .right, .right, .select)
        XCTAssertTrue(app.descendants(matching: .any)["上映年份"].firstMatch.waitForExistence(timeout: 3))
        press(.down, .select)
        checkLibraryMenu("sort", "上映年份")
        press(.down)
        check("library.MOV:901")
        press(.playPause)
        check("library.MOV:911")
        XCTAssertTrue(app.buttons["library.MOV:911"].label.contains("2016"))
        capture("remote-year")
        press(.playPause)
        check("library.MOV:901")
        XCTAssertTrue(app.buttons["library.MOV:901"].label.contains("2026"))
    }

    func testRemoteLibraryPageInList() {
        dial("7,-7", divisions: 7)
        app.launchEnvironment["ROW9_TV_LIBRARY_PAGES"] = "dial"
        start()
        press(.right, .right, .right, .select)
        switchLayout("library", from: "片库", to: "列表")
        press(.down, .down)
        checkLibraryRow("library.MOV:901")
        press(.playPause)
        checkLibraryRow("library.MOV:908")
        press(.playPause)
        checkLibraryRow("library.MOV:901")
    }

    func testRemoteHomeMovieChecksVersionAndReturnsToPoster() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.down)
        check("home.featured")
        press(.playPause)
        XCTAssertTrue(app.staticTexts["infuse://movie/901"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["infuse://movie/901?play"].exists)
        press(.select)
        check("home.featured")
        press(.down)
        check("poster.recent.TV:902")
        press(.playPause, .right)
        check("poster.recent.MOV:903")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        press(.playPause)
        XCTAssertTrue(app.staticTexts["infuse://movie/903?play"].waitForExistence(timeout: 4))
        capture("home-play")
        press(.select)
        check("poster.recent.MOV:903")
        press(.select)
        check("detail.player")
        press(.menu)
        check("poster.recent.MOV:903")
    }

    func testRemoteLibrarySingleMoviePlay() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start(readOnly: true)
        press(.down, .down, .right)
        check("library.TV:902")
        press(.playPause, .right)
        check("library.MOV:903")
        capture("quick-library")
        press(.playPause)
        XCTAssertTrue(app.staticTexts["infuse://movie/903?play"].waitForExistence(timeout: 4), app.debugDescription)
        capture("quick-library-play")
        press(.select)
        check("library.MOV:903")
        press(.select)
        check("detail.player")
    }

    func testRemoteMenuFromSearchAndLibrary() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_WATCH"] = "1"
        start()
        press(.right, .select, .down)
        submitSearch("Spring")
        check("result.片库.MOV:901")
        capture("quick-search")
        press(.playPause)
        XCTAssertTrue(app.staticTexts["infuse://movie/901"].waitForExistence(timeout: 4), app.debugDescription)
        capture("quick-search-play")
        press(.select)
        check("result.片库.MOV:901")
        XCUIRemote.shared.press(.select, forDuration: 1.1)
        XCTAssertTrue(app.descendants(matching: .any)["查看专题"].firstMatch.waitForExistence(timeout: 3), app.debugDescription)
        press(.down, .down, .select)
        check("topic.film.MOV:901")
        press(.menu)
        check("result.片库.MOV:901")
        press(.menu)
        check("tab.搜索")
        press(.right, .right, .select, .down, .down)
        check("library.MOV:901")
        XCUIRemote.shared.press(.select, forDuration: 1.1)
        XCTAssertTrue(app.descendants(matching: .any)["收藏"].firstMatch.waitForExistence(timeout: 3), app.debugDescription)
        press(.menu)
        check("library.MOV:901")
        press(.playPause)
        XCTAssertTrue(app.staticTexts["infuse://movie/901"].waitForExistence(timeout: 4), app.debugDescription)
    }

    func testRemoteCardTiltsAndSettles() {
        dial("0,0", divisions: 7)
        openLongShelves()
        let item = app.buttons["poster.picks.TV:902"]
        func brightness() throws -> Double {
            let raw = try XCTUnwrap(item.screenshot().image.cgImage)
            let input = CIImage(cgImage: raw)
            let mean = input.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: input.extent)])
            var pixel = [UInt8](repeating: 0, count: 4)
            CIContext().render(mean, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                               format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            return Double(pixel.prefix(3).map(Int.init).reduce(0, +)) / 3
        }
        do {
            let flat = try brightness()
            press(.playPause)
            check("poster.picks.TV:902")
            let raised = try brightness()
            capture("remote-tilt")
            press(.playPause)
            check("poster.picks.TV:902")
            let settled = try brightness()
            XCTAssertGreaterThan(raised, flat + 1)
            XCTAssertEqual(flat, settled, accuracy: 1.5)
        } catch { XCTFail(String(describing: error)) }
    }

    func testCalendarDialKeepsTheDateInFocus() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_DIAL"] = "1"
        start()
        press(.right, .right, .select)
        let today = "day.2026-12-26"
        let tomorrow = "day.2026-12-27"
        XCTAssertTrue(app.buttons[today].waitForExistence(timeout: 5))
        press(.down)
        check(today)
        press(.playPause)
        check(tomorrow)
        XCTAssertTrue(app.buttons[tomorrow].isSelected)
        XCTAssertTrue(app.buttons["event.MOV:903"].waitForExistence(timeout: 4))
        press(.playPause)
        check(today)
        press(.playPause)
        check("day.2027-01-02")
        XCTAssertTrue(app.buttons["day.2027-01-02"].isSelected)
        capture("calendar-dial-new-year")
        press(.playPause)
        check(today)
        press(.down)
        check("event.TV:902")
        // A turn while browsing the list must have no effect on the selected day.
        press(.playPause)
        XCTAssertFalse(app.buttons["day.2027-01-02"].waitForExistence(timeout: 2))
        check("event.TV:902")
        XCTAssertTrue(app.buttons[today].isSelected)
        press(.up)
        check(today)
        press(.playPause)
        check(tomorrow)
        press(.left)
        check(today)
        press(.menu)
        check("tab.日历")
    }

    func testCalendarUpcomingAndReturn() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .right, .select)
        XCTAssertTrue(app.buttons["event.TV:902"].waitForExistence(timeout: 4))
        press(.down, .down)
        check("event.TV:902")
        capture("calendar-next")
        press(.down)
        let later = "upcoming.903:0:US:数字发行:2026-12-27"
        check(later)
        XCTAssertEqual(app.staticTexts["calendar.preview.title"].label, "长夜尽头")
        press(.select)
        let heading = app.descendants(matching: .any)["detail.title.text"]
        XCTAssertTrue(heading.waitForExistence(timeout: 4))
        XCTAssertEqual(heading.label, "长夜尽头")
        press(.menu)
        check(later)
        XCTAssertTrue(app.buttons["day.2026-12-26"].isSelected)
        press(.up)
        check("event.TV:902")
        press(.up)
        check("day.2026-12-26")
    }

    func testCalendarLongDayAndWeekBoundary() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_CALENDAR"] = "busy"
        start()
        press(.right, .right, .select)
        XCTAssertTrue(app.buttons["event.MOV:801"].waitForExistence(timeout: 5))
        let today = "day.2026-12-26"
        let next = "day.2026-12-27"
        let title = app.staticTexts["calendar.preview.title"]
        XCTAssertTrue(app.buttons[today].label.contains("8 项日程"))
        XCTAssertTrue(app.buttons[next].label.contains("1 项日程"))
        press(.down, .down)
        check("event.MOV:801")
        XCTAssertEqual(title.label, "Film 1")
        for _ in 0..<7 { press(.down) }
        check("event.MOV:903")
        XCTAssertEqual(title.label, "长夜尽头")
        XCTAssertTrue(app.buttons[today].isSelected)
        XCTAssertLessThan(app.buttons[today].frame.maxY, app.buttons["event.MOV:903"].frame.minY)
        capture("calendar-long-day")
        press(.select)
        let heading = app.descendants(matching: .any)["detail.title.text"]
        XCTAssertTrue(heading.waitForExistence(timeout: 4))
        XCTAssertEqual(heading.label, "长夜尽头")
        press(.menu)
        check("event.MOV:903")
        XCTAssertEqual(title.label, "长夜尽头")
        press(.menu)
        check("tab.日历")
        press(.down)
        check(today)
        XCTAssertEqual(title.label, "长夜尽头")
        press(.down)
        check("event.MOV:903")
        XCTAssertTrue(app.buttons["event.MOV:903"].isSelected)
        capture("calendar-restored")
        press(.select)
        XCTAssertTrue(heading.waitForExistence(timeout: 4))
        XCTAssertEqual(heading.label, "长夜尽头")
        press(.menu)
        check("event.MOV:903")
        press(.up)
        check("event.MOV:807")
        press(.menu, .down)
        check(today)
        press(.up, .right, .select, .down, .down)
        check("event.MOV:801")
        XCTAssertEqual(title.label, "Film 1")
        press(.up, .up, .left, .select, .down)
        check(today)
        press(.right)
        check(next)
        XCTAssertEqual(title.label, "末班来信")
        press(.right)
        check("calendar.next")
        press(.select, .left)
        check("day.2027-01-03")
        XCTAssertFalse(title.exists)
        press(.up, .left)
        check("calendar.today")
        press(.select)
        check(today)
        XCTAssertEqual(title.label, "Film 1")
    }

    func testCalendarReleaseFilterAndNextDate() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .right, .select)
        XCTAssertTrue(app.buttons["event.TV:902"].waitForExistence(timeout: 4))
        press(.down, .up)
        check("calendar.kind.all")
        press(.right, .select)
        XCTAssertTrue(app.buttons["calendar.reset"].waitForExistence(timeout: 4))
        press(.right)
        check("calendar.kind.TV")
        XCTAssertTrue(app.buttons["calendar.kind.MOV"].isSelected)
        XCTAssertFalse(app.buttons["calendar.kind.TV"].isSelected)
        capture("calendar-filter-focus")
        press(.right)
        let format = app.descendants(matching: .any)["calendar.format"]
        press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["数字发行"].waitForExistence(timeout: 4))
        press(.down, .down, .select)
        XCTAssertTrue(app.descendants(matching: .any)["影院上映"].waitForNonExistence(timeout: 3))
        XCTAssertEqual(format.value as? String, "数字发行")
        XCTAssertTrue(app.buttons["day.2026-12-26"].label.contains("0 项日程"))
        XCTAssertTrue(app.buttons["day.2026-12-27"].label.contains("1 项日程"))
        press(.down)
        check("day.2026-12-26")
        press(.down)
        if app.buttons["calendar.reset"].hasFocus { press(.left) }
        check("下一项日程")
        press(.select)
        check("day.2026-12-27")
        press(.down)
        check("event.MOV:903")
        app.terminate()
        start()
        press(.right, .right, .select)
        XCTAssertTrue(format.waitForExistence(timeout: 4))
        XCTAssertEqual(format.value as? String, "数字发行")
        XCTAssertTrue(app.buttons["day.2026-12-26"].isSelected)
        press(.down, .down)
        if app.buttons["下一项日程"].hasFocus { press(.right) }
        check("calendar.reset")
        press(.select)
        check("day.2026-12-26")
        XCTAssertTrue(app.buttons["calendar.kind.all"].isSelected)
        XCTAssertFalse(format.exists)
        XCTAssertTrue(app.buttons["event.TV:902"].exists)
    }

    func testCalendarPendingKeepsRefreshWithoutRetry() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_CALENDAR"] = "pending"
        start()
        press(.right, .right, .select)
        XCTAssertTrue(app.staticTexts["服务器正在更新日程"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["calendar.refresh"].exists)
        XCTAssertFalse(app.buttons["calendar.retry"].exists)
        XCTAssertFalse(app.staticTexts["当天没有符合条件的日程"].exists)
        capture("calendar-pending")
    }

    func testCalendarRetryKeepsFocusAndNextEvent() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_SLOW_CALENDAR"] = "1"
        app.launchEnvironment["ROW9_TV_CALENDAR"] = "partial"
        start()
        press(.right, .right, .select)
        let retry = app.buttons["calendar.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 6))
        press(.down, .down)
        check("calendar.retry")
        let frame = retry.frame
        capture("calendar-before-retry")
        press(.select)
        check("calendar.retry")
        XCTAssertEqual(retry.label, "正在重试")
        XCTAssertEqual(retry.frame.midX, frame.midX, accuracy: 1)
        XCTAssertEqual(retry.frame.midY, frame.midY, accuracy: 1)
        XCTAssertFalse(app.staticTexts["部分日期暂时不可用"].exists)
        XCTAssertFalse(app.staticTexts["当天没有符合条件的日程"].exists)
        XCTAssertFalse(app.buttons["calendar.refresh"].exists)
        capture("calendar-retrying")
        XCTAssertTrue(retry.wait(for: \.label, toEqual: "重试", timeout: 5))
        check("calendar.retry")
        press(.right)
        check("下一项日程")
        press(.select)
        check("day.2026-12-26")
    }

    func testCalendarRecoveryStates() {
        for mode in ["partial", "stale", "failed"] {
            app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
            app.launchEnvironment["ROW9_TV_CALENDAR"] = mode
            start()
            press(.right, .right, .select)
            XCTAssertTrue(app.buttons["calendar.retry"].waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(app.staticTexts["当天没有符合条件的日程"].exists)
            if mode == "partial" {
                XCTAssertTrue(app.buttons["下一项日程"].exists)
                XCTAssertTrue(app.buttons["day.2026-12-25"].label.contains("日程数未知"))
                XCTAssertTrue(app.buttons["day.2026-12-26"].label.contains("1 项日程"))
            } else if mode == "stale" {
                XCTAssertTrue(app.buttons["event.TV:902"].exists)
            } else {
                let days = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'day.'"))
                XCTAssertEqual(days.count, 7)
                XCTAssertTrue(days.allElementsBoundByIndex.allSatisfy { $0.label.contains("日程数未知") })
            }
            capture("calendar-" + mode)
            app.terminate()
        }
    }

    func testCalendarInitialRetryEntersRecoveredEvent() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_SLOW_CALENDAR"] = "1"
        app.launchEnvironment["ROW9_TV_CALENDAR"] = "recover"
        start()
        press(.right, .right, .select)
        let retry = app.buttons["calendar.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 6))
        press(.down, .down)
        check("calendar.retry")
        press(.select)
        check("calendar.retry")
        XCTAssertEqual(retry.label, "正在重试")
        XCTAssertFalse(app.buttons["calendar.refresh"].exists)
        XCTAssertTrue(app.buttons["event.TV:902"].waitForExistence(timeout: 5))
        check("event.TV:902")
        XCTAssertFalse(retry.exists)
    }

    func testCalendarEpisodeAndBack() {
        start()
        press(.right, .right, .select)
        XCTAssertTrue(app.buttons["event.TV:902"].waitForExistence(timeout: 4))
        press(.down)
        check("day.2026-12-26")
        press(.right)
        check("day.2026-12-27")
        XCTAssertTrue(app.buttons["event.MOV:903"].waitForExistence(timeout: 4))
        press(.left, .down)
        check("event.TV:902")
        press(.select)
        XCTAssertTrue(app.staticTexts["S02E03"].waitForExistence(timeout: 4), app.debugDescription)
        check("detail.player")
        XCTAssertEqual(app.buttons["detail.player"].label, "Infuse 选项")
        capture("13-episode")
        press(.select)
        check("player.detail")
        XCTAssertTrue(app.buttons["player.play"].exists)
        capture("14-player-episode")
        press(.menu)
        check("detail.player")
        XCTAssertTrue(app.staticTexts["S02E03"].exists)
        press(.menu)
        check("event.TV:902")
        press(.menu)
        check("tab.日历")
    }

    private func clearSearch(_ word: String) {
        press(.up)
        check("search.scope.all")
        press(.left)
        check("search.clear")
        capture("search-clear-focus")
        press(.select)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertTrue(app.textFields["query"].wait(for: \.hasFocus, toEqual: true, timeout: 3))
        XCTAssertFalse(app.buttons["search.submit"].exists)
        XCTAssertTrue(app.buttons[word].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["result.片库.MOV:901"].exists)
    }

    func testDeleteOneSearchEntry() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .select, .down)
        XCTAssertFalse(app.staticTexts["输入中文译名或原名"].exists)
        for word in ["Line", "Spring"] {
            submitSearch(word)
            clearSearch(word)
            if word == "Line" { capture("search-cleared") }
        }
        press(.down)
        check("Spring")
        XCTAssertFalse(app.staticTexts["长按删除这条记录"].exists)
        XCUIRemote.shared.press(.select, forDuration: 1)
        let delete = app.descendants(matching: .any)["删除这条记录"]
        XCTAssertTrue(delete.waitForExistence(timeout: 4), app.debugDescription)
        capture("search-delete")
        press(.select)
        XCTAssertTrue(app.buttons["Spring"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Line"].exists)
    }

    func testClearSearchAndConfirmHistory() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .select, .down)
        capture("search-input")
        submitSearch("Spring")
        clearSearch("Spring")
        capture("search-cleared")
        press(.down)
        check("Spring")
        capture("search-history")
        press(.down)
        check("清除记录")
        press(.select)
        XCTAssertTrue(app.buttons["清除最近搜索"].waitForExistence(timeout: 4))
        press(.menu)
        XCTAssertTrue(app.buttons["Spring"].exists)
        check("清除记录")
        press(.select)
        check("取消")
        capture("search-confirm")
        press(.right)
        check("清除最近搜索")
        press(.select)
        XCTAssertTrue(app.buttons["Spring"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.textFields["query"].wait(for: \.hasFocus, toEqual: true, timeout: 3))
    }

    func testKeyboardSearch() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .select, .down)
        submitSearch("Spring")
        checkPreview("春日环线")
        press(.up)
        check("search.scope.all")
        press(.down)
        check("result.片库.MOV:901")
        let film = app.buttons["result.片库.MOV:901"]
        let task = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "result.动态.")).firstMatch
        XCTAssertTrue(task.waitForExistence(timeout: 3))
        XCTAssertEqual(film.frame.maxY, task.frame.maxY, accuracy: 3)
        let strip = app.scrollViews.matching(identifier: "films.scroll")
            .containing(.button, identifier: "result.片库.MOV:901").firstMatch
        XCTAssertLessThanOrEqual(task.frame.maxY, strip.frame.maxY + 1)
        capture("12-search")
        press(.select)
        check("detail.player")
    }

    func testSearchAndCalendarRetention() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_LONG_LIST"] = "1"
        start()
        press(.right, .select, .down)
        submitSearch("Line")
        press(.up)
        check("search.scope.all")
        for source in ["片库", "在线", "动态"] {
            press(.right)
            check("search.scope." + source)
        }
        press(.right)
        checkMenu("search.type")
        press(.select)
        let shows = app.cells.containing(.any, identifier: "剧集").firstMatch
        XCTAssertTrue(shows.waitForExistence(timeout: 4), app.debugDescription)
        for _ in 0..<3 where !shows.hasFocus { press(.down) }
        XCTAssertTrue(shows.hasFocus)
        press(.select)
        XCTAssertTrue(app.buttons["result.片库.MOV:901"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["result.片库.TV:902"].waitForExistence(timeout: 4))
        if !app.buttons["result.片库.TV:902"].hasFocus { press(.down) }
        check("result.片库.TV:902")
        checkPreview("末班来信")
        capture("41-filter")
        press(.menu)
        check("tab.搜索")
        press(.down)
        if !app.buttons["search.scope.all"].hasFocus {
            press(.down)
            check("result.片库.TV:902")
            press(.up)
        }
        check("search.scope.all")
        press(.right, .select, .down)
        check("result.片库.TV:902")
        press(.menu)
        check("tab.搜索")
        XCTAssertTrue(app.buttons["search.scope.片库"].isSelected)
        press(.right)
        check("tab.日历")
        press(.select)
        XCTAssertTrue(app.buttons["day.2026-12-26"].waitForExistence(timeout: 4))
        press(.down, .right)
        check("day.2026-12-27")
        press(.up)
        press(.left, .left, .left, .left, .left, .right, .right)
        check("calendar.kind.MOV")
        press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["calendar.format"].waitForExistence(timeout: 4))
        capture("42-calendar")
        press(.up)
        check("tab.日历")
        press(.left, .select)
        XCTAssertTrue(app.buttons["tab.搜索"].isSelected)
        XCTAssertEqual(app.textFields["query"].value as? String, "Line")
        let type = app.buttons["search.type"]
        XCTAssertTrue(type.label.contains("剧集") || type.value as? String == "剧集" || type.staticTexts["剧集"].exists)
        XCTAssertTrue(app.buttons["search.scope.片库"].isSelected)
        XCTAssertTrue(app.buttons["result.片库.TV:902"].exists)
        XCTAssertFalse(app.buttons["result.片库.MOV:901"].exists)
        press(.right, .select)
        XCTAssertTrue(app.buttons["calendar.kind.MOV"].isSelected)
        XCTAssertTrue(app.buttons["day.2026-12-27"].isSelected)
        app.terminate()
        start()
        press(.right, .right, .select)
        XCTAssertTrue(app.buttons["calendar.kind.MOV"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["calendar.kind.MOV"].isSelected)
        XCTAssertTrue(app.buttons["day.2026-12-26"].isSelected)
        XCTAssertFalse(app.buttons["event.TV:902"].exists)
    }

    func testSearchPartialFailureAndRecovery() {
        app.launchEnvironment["ROW9_TV_SEARCH"] = "retry"
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .select, .down, .select)
        app.typeText("Mixed\n")
        XCTAssertTrue(app.buttons["result.在线.MOV:901"].waitForExistence(timeout: 6))
        check("result.在线.MOV:901")
        // The online hits can arrive before the independent library failure.
        XCTAssertTrue(app.buttons["search.retry.片库"].waitForExistence(timeout: 6))
        check("result.在线.MOV:901")
        press(.down)
        check("search.retry.片库")
        press(.select)
        check("result.片库.MOV:901")
        XCTAssertFalse(app.buttons["search.retry.片库"].exists)
        XCTAssertFalse(app.buttons["result.在线.MOV:901"].exists)
        XCTAssertTrue(app.buttons["result.在线.MOV:903"].exists)
    }

    func testSearchSharedFailureKeepsSeparateRetries() {
        app.launchEnvironment["ROW9_TV_SEARCH"] = "unavailable"
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .select, .down, .select)
        app.typeText("Mixed\n")
        XCTAssertTrue(app.buttons["search.retry.在线"].waitForExistence(timeout: 6))
        check("search.retry.片库")
        capture("search-shared-error")
        let message = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "找不到服务")).firstMatch
        XCTAssertTrue(message.label.hasPrefix("片库、在线 · "))
        XCTAssertEqual(message.label.components(separatedBy: "找不到服务").count, 2)
        XCTAssertFalse(app.staticTexts["没有找到相关内容"].exists)
        press(.right)
        check("search.retry.在线")
    }

    func testSearchSlowReplyKeepsTabFocus() {
        app.launchEnvironment["ROW9_TV_SEARCH"] = "slow"
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .select, .down, .select)
        app.typeText("Mixed\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        press(.menu)
        check("tab.搜索")
        XCTAssertTrue(app.buttons["result.片库.MOV:901"].waitForExistence(timeout: 6))
        check("tab.搜索")
    }

    func testSearchRetryKeepsEarlierPages() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .select, .down)
        submitSearch("Pages")
        press(.down)
        check("search.all.片库")
        press(.select)
        check("search.scope.片库")
        press(.down)
        check("result.片库.MOV:901")
        press(.down)
        check("search.more.片库")
        press(.select)
        let more = app.buttons["search.more.片库"]
        XCTAssertTrue(more.wait(for: \.label, toEqual: "重试本页", timeout: 4), app.debugDescription)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "找不到服务")).firstMatch.exists)
        check("search.more.片库")
        XCTAssertTrue(app.buttons["result.片库.MOV:901"].exists)
        capture("search-page-error")
        press(.select)
        XCTAssertTrue(app.buttons["result.片库.MOV:903"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["result.片库.MOV:901"].exists)
        XCTAssertFalse(more.exists)
    }

    func testReadOnlyLibrary() {
        start(readOnly: true)
        check("tab.片库")
        for label in ["搜索", "动态", "日历", "发现"] { XCTAssertFalse(app.buttons["tab." + label].exists) }
        press(.down, .down)
        for _ in 0..<5 where !app.buttons["library.MOV:901"].hasFocus { press(.left) }
        check("library.MOV:901")
        press(.select)
        check("detail.player")
        XCTAssertFalse(app.buttons["detail.find"].exists)
        XCTAssertFalse(app.buttons["detail.tab.tasks"].exists)
        XCTAssertFalse(app.buttons["detail.favorite"].exists)
        capture("53-library-only")
        XCTAssertFalse(app.buttons["credit.7001"].exists)
        let credits = app.descendants(matching: .any)["credits.0"]
        XCTAssertTrue(credits.label.contains("林知夏"))
        XCTAssertTrue(credits.label.contains("小满"))
        XCTAssertTrue(app.staticTexts["林知夏"].firstMatch.exists || app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "林知夏")).firstMatch.exists)
        selectFiles(readOnly: true)
        press(.right)
        check("detail.subtitles")
        press(.select)
        XCTAssertTrue(app.staticTexts["管理字幕"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["subtitle.search"].exists)
        press(.menu)
        check("detail.subtitles")
        checkViewedVersion(1)
    }

    func testLegacyProgressIsReadOnly() {
        app.launchEnvironment["ROW9_UI_TESTING"] = "1"
        app.launchEnvironment["ROW9_TV_FIXTURE"] = "1"
        app.launchEnvironment["ROW9_TV_LEGACY"] = "1"
        app.launch()
        XCTAssertTrue(app.staticTexts["当前下载队列只读"].waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.staticTexts["旧版下载任务"].firstMatch.exists)
        XCTAssertFalse(app.buttons["transfer.toggle"].exists)
    }

    func testSubscriptionOnlyAccountCanBrowseActivityWithoutDownloads() {
        app.launchEnvironment["ROW9_UI_TESTING"] = "1"
        app.launchEnvironment["ROW9_TV_FIXTURE"] = "1"
        app.launchEnvironment["ROW9_TV_SUBSCRIPTIONS_ONLY"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["activity.a:12"].waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.buttons["activity.section.issues"].exists)
        XCTAssertFalse(app.buttons["activity.section.downloads"].exists)
        XCTAssertFalse(app.buttons["queue.shortcut"].exists)
        XCTAssertFalse(app.buttons["activity.film"].exists)
        XCTAssertFalse(app.buttons["activity.transfer"].exists)
        XCTAssertFalse(app.buttons["transfer.toggle"].exists)
    }

    private func launchSignedOut() {
        continueAfterFailure = false
        app.launchEnvironment["ROW9_UI_TESTING"] = "1"
        app.launchEnvironment["ROW9_TV_FIXTURE"] = "1"
        app.launchEnvironment["ROW9_TV_MANUAL_LOGIN"] = "1"
        app.launch()
        check("login.manual")
    }

    private func readTVCode() throws -> TVPairCode {
        XCTAssertTrue(app.descendants(matching: .any)["login.qr"].waitForExistence(timeout: 8), app.debugDescription)
        let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                                options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let feature = detector.features(in: CIImage(cgImage: image)).first as? CIQRCodeFeature
        let text = try XCTUnwrap(feature?.messageString)
        return try XCTUnwrap(TVPairCode(scanned: text))
    }

    func testScanLogin() async throws {
        launchSignedOut()
        let first = try readTVCode()
        let digits = app.staticTexts["login.code"]
        XCTAssertEqual(digits.label, first.confirmation.map(String.init).joined(separator: " "))
        capture("25-login-qr")
        let offer = TVLoginOffer(server: try XCTUnwrap(ServerAddress.parse("https://row9.invalid")),
                                 username: "星河", ticket: String(repeating: "a", count: 64), remember: false)
        try await TVPairLink.send(offer, to: first)
        check("login.approve")
        XCTAssertTrue(app.staticTexts["请核对手机上的六位数字。"].exists)
        XCTAssertEqual(digits.label, first.confirmation.map(String.init).joined(separator: " "))
        XCTAssertTrue(app.staticTexts["仅本次登录"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["login.qr"].exists)
        XCTAssertFalse(app.buttons["home.featured"].exists)
        // Capture the final focus ring once the remote has finished moving to Confirm.
        try await Task.sleep(for: .milliseconds(250))
        capture("26-login-confirm")
        press(.menu)
        check("login.manual")
        let second = try readTVCode()
        XCTAssertNotEqual(first, second)
        try await TVPairLink.send(offer, to: second)
        check("login.approve")
        press(.select)
        XCTAssertTrue(app.buttons["home.featured"].waitForExistence(timeout: 8), app.debugDescription)
    }

    func testManualLoginReturnsToNewScanCode() throws {
        launchSignedOut()
        let original = try readTVCode()
        press(.select)
        let address = app.textFields["address"]
        XCTAssertTrue(address.wait(for: \.hasFocus, toEqual: true, timeout: 4))
        XCTAssertEqual(address.label, "服务器地址")
        press(.up)
        check("login.switch")
        press(.select)
        check("login.manual")
        let refreshed = try readTVCode()
        XCTAssertNotEqual(original, refreshed)
        press(.select)
        XCTAssertTrue(address.wait(for: \.hasFocus, toEqual: true, timeout: 4))
        press(.menu)
        check("login.manual")
        XCTAssertNotEqual(try readTVCode(), refreshed)
    }

    func testExpiredCodeCanBeReplaced() throws {
        app.launchEnvironment["ROW9_TV_SHORT_CODE"] = "1"
        launchSignedOut()
        let original = try readTVCode()
        XCTAssertTrue(app.buttons["login.refresh"].wait(for: \.hasFocus, toEqual: true, timeout: 12))
        XCTAssertTrue(original.isExpired)
        XCTAssertTrue(app.buttons["login.manual"].exists)
        XCTAssertEqual(app.staticTexts["login.error"].label, "二维码已过期")
        XCTAssertFalse(app.staticTexts["刷新后，用手机重新扫码。"].exists)
        XCTAssertFalse(app.staticTexts["login.code"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["login.qr"].exists)
        capture("login-expired")
        press(.select)
        check("login.manual")
        XCTAssertNotEqual(try readTVCode(), original)
    }

    func testForgetOneSavedServer() {
        app.launchEnvironment["ROW9_TV_SAVED"] = "1"
        launchSignedOut()
        press(.select)
        check("login.saved.0")
        XCTAssertFalse(app.staticTexts["长按管理"].exists)
        XCUIRemote.shared.press(.select, forDuration: 1)
        XCTAssertTrue(app.descendants(matching: .any)["忘记此服务器"].waitForExistence(timeout: 4))
        press(.select)
        XCTAssertTrue(app.buttons["确认忘记"].waitForExistence(timeout: 4))
        capture("login-forget")
        press(.menu)
        check("login.saved.0")
        XCTAssertTrue(app.buttons["login.saved.3"].exists)
        XCUIRemote.shared.press(.select, forDuration: 1)
        XCTAssertTrue(app.descendants(matching: .any)["忘记此服务器"].waitForExistence(timeout: 4))
        press(.select)
        check("取消")
        press(.right)
        check("确认忘记")
        press(.select)
        check("login.saved.0")
        XCTAssertTrue(app.buttons["login.saved.0"].label.contains("观众1"))
        XCTAssertTrue(app.buttons["login.saved.2"].label.contains("观众3"))
        XCTAssertFalse(app.buttons["login.saved.3"].exists)
        XCTAssertNotEqual(app.textFields["address"].value as? String, "https://server-0.invalid")
        capture("login-forgotten")
    }

    func testChooseSavedServerClearsPassword() {
        app.launchEnvironment["ROW9_TV_SAVED"] = "1"
        app.launchEnvironment["ROW9_TEST_NEARBY"] = "1"
        launchSignedOut()
        press(.select)
        check("login.saved.0")
        press(.down, .down, .down)
        check("login.saved.3")
        capture("44-saved-servers")
        press(.select)
        let password = app.secureTextFields["password"]
        XCTAssertTrue(password.wait(for: \.hasFocus, toEqual: true, timeout: 3))
        XCTAssertEqual(app.textFields["username"].value as? String, "观众3")
        XCTAssertEqual(app.textFields["address"].value as? String, "https://server-3.invalid")
        capture("login-password")
        press(.select)
        app.typeText("synthetic")
        press(.menu)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["login"].isEnabled)
        press(.left)
        for _ in 0..<5 where !app.buttons["login.saved.0"].hasFocus { press(.up) }
        check("login.saved.0")
        press(.select)
        XCTAssertEqual(app.textFields["username"].value as? String, "观众0")
        XCTAssertFalse(app.buttons["login"].isEnabled)
        press(.left)
        let server = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'login.nearby.'")).firstMatch
        for _ in 0..<6 {
            if server.exists && server.hasFocus { break }
            press(.down)
        }
        XCTAssertTrue(server.exists && server.hasFocus, app.debugDescription)
        press(.select)
        XCTAssertTrue(app.staticTexts["当前连接未加密，仅在可信局域网中使用。"].exists)
        XCTAssertFalse(app.buttons["login"].isEnabled)
    }

    func testManualConnectionAndLogout() {
        launchSignedOut()
        press(.select)
        let address = app.textFields["address"]
        XCTAssertTrue(address.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(address.hasFocus, app.debugDescription)
        capture("00-login")
        for (field, text) in [(address, "row9.invalid"), (app.textFields["username"], "viewer"),
                              (app.secureTextFields["password"], "test")] {
            XCTAssertTrue(field.waitForExistence(timeout: 3) && field.hasFocus, app.debugDescription)
            press(.select)
            app.typeText(text)
            press(.menu)
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
            press(.down)
        }
        check("login.remember")
        press(.select)
        XCTAssertTrue(app.buttons["login.remember"].label.contains("仅本次登录"))
        press(.select, .right)
        check("login")
        press(.select)
        XCTAssertTrue(app.buttons["home.featured"].waitForExistence(timeout: 6), app.debugDescription)
        press(.right, .right, .right, .right, .right, .right)
        check("account")
        press(.select)
        check("layout.home.all")
        XCTAssertTrue(app.staticTexts["保持登录"].exists)
        capture("login-account")
        press(.down, .down, .down, .down)
        check("account.back")
        press(.select)
        check("account")
        press(.select)
        check("layout.home.all")
        press(.down, .down, .down, .down)
        check("account.back")
        press(.right)
        check("logout")
        press(.select)
        XCTAssertTrue(app.buttons["确认退出"].waitForExistence(timeout: 3))
        press(.menu)
        check("logout")
        press(.select)
        check("取消")
        press(.right)
        check("确认退出")
        press(.select)
        check("login.manual")
        XCTAssertFalse(app.buttons["home.featured"].exists)
    }

    private func openFeatured() {
        start()
        press(.down)
        check("home.featured")
        press(.select)
        check("detail.player")
    }

    private func selectFiles(readOnly: Bool = false) {
        press(.down)
        if !readOnly { press(.down) }
        if app.buttons["detail.tab.about"].hasFocus { press(.right) }
        check("detail.tab.files")
        press(.select, .down)
        check("detail.file.0")
    }

    private func checkViewedVersion(_ number: Int) {
        XCTAssertEqual(app.staticTexts["detail.cover.version"].label, "版本 \(number)")
        for index in 0...1 {
            let row = app.buttons["detail.file.\(index)"]
            XCTAssertTrue(row.label.contains("文件详情"))
            XCTAssertEqual(row.isSelected, index + 1 == number)
            XCTAssertEqual(row.label.contains("当前查看"), index + 1 == number)
        }
    }

    func testInfuseKeepsInspectedMovieVersionOnReturn() {
        app.launchEnvironment["ROW9_TV_WATCH"] = "1"
        openFeatured()
        XCTAssertEqual(app.buttons["detail.player"].label, "在 Infuse 选版")
        capture("player-movie")
        selectFiles()
        press(.down, .select)
        check("inspector.subtitles")
        press(.menu)
        check("detail.file.1")
        press(.up, .up, .up, .up)
        check("detail.player")
        checkViewedVersion(2)
        press(.select)
        check("player.detail")
        XCTAssertEqual(app.buttons["player.detail"].label, "在 Infuse 选版")
        XCTAssertFalse(app.buttons["没有找到影片？"].exists)
        capture("player-choice")
        XCTAssertFalse(app.buttons["player.play"].exists)
        press(.select)
        XCTAssertTrue(app.staticTexts["无法打开 Infuse，请检查是否已安装支持媒体库跳转的版本。"].waitForExistence(timeout: 3))
        press(.menu)
        check("detail.player")
        checkViewedVersion(2)
        capture("player-return")
    }

    func testInfuseRecheckAddsVersion() {
        app.launchEnvironment["ROW9_TV_PLAYER_CHANGE"] = "added"
        openFeatured()
        press(.select)
        check("player.detail")
        press(.down)
        check("player.play")
        press(.select)
        XCTAssertTrue(app.staticTexts["片库版本已变化，请返回作品重新选择。"].waitForExistence(timeout: 4))
        press(.menu)
        check("detail.player")
        XCTAssertEqual(app.buttons["detail.player"].label, "在 Infuse 选版")
        press(.select)
        check("player.detail")
        XCTAssertFalse(app.buttons["player.play"].exists)
        XCTAssertTrue(app.staticTexts["Spring.Line.1080p.mkv"].exists)
    }

    func testInfuseRecheckRetainsReorderedSelection() {
        app.launchEnvironment["ROW9_TV_PLAYER_CHANGE"] = "reorder"
        openFeatured()
        selectFiles()
        press(.down, .select)
        check("inspector.subtitles")
        press(.menu)
        check("detail.file.1")
        checkViewedVersion(2)
        press(.up, .up, .up, .up)
        check("detail.player")
        press(.select)
        check("player.detail")
        press(.select)
        XCTAssertTrue(app.staticTexts["片库版本已变化，请返回作品重新选择。"].waitForExistence(timeout: 4))
        press(.menu)
        check("detail.player")
        checkViewedVersion(1)
        XCTAssertTrue(app.buttons["detail.file.0"].label.contains("Spring.Line.1080p.mkv"))
    }

    func testInfuseScrollsToLastVersionAndBack() {
        app.launchEnvironment["ROW9_TV_MANY_VERSIONS"] = "1"
        openFeatured()
        press(.select)
        check("player.detail")
        XCTAssertFalse(app.buttons["player.play"].exists)
        let viewport = app.scrollViews["player.versions"].frame
        let last = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", "Group08.mkv")).firstMatch
        XCTAssertGreaterThan(last.frame.maxY, viewport.maxY)
        capture("player-list")
        press(.down)
        check("返回作品详情")
        for _ in 0..<6 {
            if last.frame.maxY <= viewport.maxY + 1 { break }
            press(.down)
        }
        XCTAssertLessThanOrEqual(last.frame.maxY, viewport.maxY + 1)
        XCTAssertGreaterThanOrEqual(last.frame.minY, viewport.minY - 1)
        capture("player-last")
        for _ in 0..<8 {
            if app.buttons["player.detail"].hasFocus { break }
            press(.up)
        }
        check("player.detail")
        press(.menu)
        check("detail.player")
    }

    func testInspectorSkipsStaticTracks() {
        app.launchEnvironment["ROW9_TV_MIXED_STREAMS"] = "1"
        openFeatured()
        selectFiles()
        press(.select)
        check("inspector.subtitles")
        press(.down, .down)
        check("inspector.audio.1")
        XCTAssertTrue(app.descendants(matching: .any)["inspector.audio.0"].exists)
        XCTAssertFalse(app.buttons["inspector.audio.0"].exists)
        XCTAssertFalse(app.buttons["inspector.caption.1"].exists)
        capture("stream-before")
        press(.down)
        check("inspector.caption.0")
        capture("stream-after")
        press(.up)
        check("inspector.audio.1")
    }

    func testInspectorScrollsReadOnlyTracks() {
        app.launchEnvironment["ROW9_TV_LEGACY_TRACKS"] = "1"
        openFeatured()
        selectFiles()
        press(.select)
        check("inspector.subtitles")
        let last = app.descendants(matching: .any)["inspector.legacy.18"]
        let footer = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "暂无信息")).firstMatch
        let viewport = app.scrollViews["inspector.streams"].frame
        XCTAssertGreaterThan(last.frame.maxY, viewport.maxY)
        capture("stream-long-top")
        for _ in 0..<6 {
            if footer.exists, footer.frame.maxY <= viewport.maxY { break }
            press(.down)
        }
        XCTAssertTrue(footer.waitForExistence(timeout: 2), app.debugDescription)
        XCTAssertLessThanOrEqual(footer.frame.maxY, viewport.maxY + 1)
        capture("stream-long-end")
        XCTAssertLessThanOrEqual(last.frame.maxY, viewport.maxY + 1)
        XCTAssertGreaterThanOrEqual(last.frame.minY, viewport.minY - 1)
        for _ in 0..<6 {
            if app.buttons["inspector.subtitles"].hasFocus { break }
            press(.up)
        }
        check("inspector.subtitles")
        XCTAssertGreaterThanOrEqual(app.descendants(matching: .any)["inspector.video"].frame.minY, viewport.minY - 1)
    }

    func testInspectFiles() {
        openFeatured()
        selectFiles()
        capture("33-files")
        press(.select)
        check("inspector.subtitles")
        XCTAssertEqual(app.staticTexts["inspector.filename"].label, "Spring.Line.2160p.mkv")
        capture("inspector-overview")
        press(.down)
        check("inspector.video")
        press(.select, .down)
        check("inspector.audio.1")
        XCTAssertTrue(app.buttons["inspector.audio.1"].frame.minY < app.buttons["inspector.audio.0"].frame.minY)
        press(.select)
        XCTAssertTrue(app.staticTexts["Cinema mix"].waitForExistence(timeout: 3))
        capture("34-streams")
        press(.down)
        check("inspector.audio.0")
        press(.select)
        XCTAssertTrue(app.staticTexts["Original Mono"].waitForExistence(timeout: 3))
        capture("35-audio")
        press(.select, .up, .select, .up, .select, .up)
        check("inspector.subtitles")
        press(.select)
        check("subtitle.search")
        press(.menu)
        check("inspector.subtitles")
        press(.menu)
        check("detail.file.0")
        checkViewedVersion(1)
        capture("viewed-4K")
        press(.down)
        check("detail.file.1")
        press(.select)
        check("inspector.subtitles")
        XCTAssertEqual(app.staticTexts["inspector.filename"].label, "Spring.Line.1080p.mkv")
        XCTAssertFalse(app.buttons["inspector.audio.1"].exists)
        press(.menu)
        check("detail.file.1")
        press(.right)
        check("detail.subtitles.1")
        press(.select)
        XCTAssertTrue(app.staticTexts["Spring.Line.1080p.mkv"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Spring.Line.1080p.en.srt"].exists)
        press(.menu)
        check("detail.subtitles.1")
        checkViewedVersion(2)
    }

    private func checkMovieTitle(_ heading: XCUIElement) {
        let title = heading.frame
        let screen = app.frame
        let player = app.buttons["detail.player"].frame
        XCTAssertFalse(title.isEmpty)
        XCTAssertTrue(screen.contains(title))
        XCTAssertLessThan(title.maxX, screen.midX)
        XCTAssertLessThan(title.maxY, player.minY)
        XCTAssertLessThan(player.maxY, app.buttons["detail.tab.about"].frame.minY)
    }

    private func checkMovieRatings(_ sources: [String], rows: Int = 1) {
        let views = app.descendants(matching: .any)
        let ratings = sources.map { views["detail.rating." + $0] }
        for rating in ratings {
            XCTAssertTrue(rating.waitForExistence(timeout: 4), rating.description)
        }
        let tabs = app.buttons["detail.tab.tasks"].frame
        let screen = app.frame
        var centers: [CGFloat] = []
        var frames: [CGRect] = []
        for rating in ratings {
            let frame = rating.frame
            XCTAssertFalse(frame.isEmpty)
            XCTAssertGreaterThanOrEqual(frame.minX, tabs.maxX, rating.identifier)
            XCTAssertLessThanOrEqual(frame.maxX, screen.maxX, rating.identifier)
            XCTAssertLessThan(frame.maxY, screen.maxY - 50, rating.identifier)
            XCTAssertLessThan(abs(frame.midY - tabs.midY), tabs.height, rating.identifier)
            XCTAssertFalse(frames.contains { $0.intersects(frame.insetBy(dx: 1, dy: 1)) }, rating.identifier)
            frames.append(frame)
            if !centers.contains(where: { abs($0 - frame.midY) < 8 }) { centers.append(frame.midY) }
        }
        XCTAssertEqual(centers.count, rows)
        if centers.count == 2 {
            let upper = frames.filter { abs($0.midY - centers[0]) < 8 }
            let lower = frames.filter { abs($0.midY - centers[1]) < 8 }
            XCTAssertLessThanOrEqual(lower.count, upper.count)
            for (top, bottom) in zip(upper, lower) {
                XCTAssertEqual(top.midX, bottom.midX, accuracy: 1)
                XCTAssertEqual(top.width, bottom.width, accuracy: 1)
            }
        }
    }

    func testDetailLogoAndActionFocus() {
        app.launchEnvironment["ROW9_TV_TITLE"] = "local"
        app.launchEnvironment["ROW9_TV_WATCH"] = "1"
        openFeatured()
        let heading = app.descendants(matching: .any)["detail.title.logo"]
        XCTAssertTrue(heading.waitForExistence(timeout: 4))
        XCTAssertEqual(heading.label, "春日环线")
        checkMovieTitle(heading)
        capture("45-clearlogo")
        press(.right)
        check("detail.find")
        press(.right)
        check("detail.watchLater")
        press(.down)
        check("detail.currentTask")
        press(.up)
        check("detail.watchLater")
        press(.right)
        check("detail.favorite")
        capture("46-actions")
        press(.down, .up)
        check("detail.favorite")
        press(.left, .left, .left, .down, .down)
        check("detail.tab.about")
        press(.right)
        check("detail.tab.files")
        XCTAssertTrue(app.buttons["detail.tab.about"].isSelected)
        capture("47-section-focus")
        press(.select)
        check("detail.tab.files")
        XCTAssertTrue(app.buttons["detail.tab.files"].isSelected)
        XCTAssertTrue(heading.exists)
        capture("48-versions")
        press(.down)
        check("detail.file.0")
        press(.up)
        check("detail.tab.files")
    }

    func testDetailReturnToActiveTab() {
        openFeatured()
        selectFiles()
        XCTAssertFalse(app.staticTexts["detail.cover.version"].exists)
        press(.down, .select)
        check("inspector.subtitles")
        press(.menu)
        check("detail.file.1")
        checkViewedVersion(2)
        capture("viewed-return")
        press(.up)
        check("detail.file.0")
        checkViewedVersion(2)
        capture("viewed-up")
        press(.up)
        check("detail.tab.files")
        XCTAssertTrue(app.buttons["detail.tab.files"].isSelected)
        checkViewedVersion(2)
        press(.down)
        check("detail.file.1")
        press(.right)
        check("detail.subtitles.1")
        checkViewedVersion(2)
        capture("viewed-subs")
        press(.select)
        check("subtitle.search")
        XCTAssertTrue(app.staticTexts["Spring.Line.1080p.mkv"].waitForExistence(timeout: 4))
        capture("viewed-file")
        press(.menu)
        check("detail.subtitles.1")
        press(.left)
        check("detail.file.1")
        press(.up, .right, .select)
        check("subtitle.search")
        press(.menu)
        check("detail.subtitles")
        checkViewedVersion(1)
    }

    func testFocusMatchesFilteredVersionBeforeFirstInspection() {
        app.launchEnvironment["ROW9_TV_HD_FIRST"] = "1"
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .right, .right, .select, .down)
        check("library.kind.all")
        press(.right, .right, .right, .right)
        chooseLibraryFilter("4K")
        press(.down)
        check("library.MOV:901")
        press(.select)
        check("detail.player")
        press(.down, .down)
        check("detail.tab.files")
        press(.down)
        check("detail.file.1")
        XCTAssertTrue(app.buttons["detail.file.1"].label.contains("Spring.Line.2160p.mkv"))
        XCTAssertFalse(app.staticTexts["detail.cover.version"].exists)
        capture("filtered-version")
    }

    func testBackFromSubtitleReviewPopsOneLevelAtATime() {
        openFeatured()
        selectFiles()
        press(.right, .select)
        check("subtitle.search")
        press(.select)
        check("source.opensubtitles")
        press(.select)
        check("subtitle.save")
        for destination in ["source.opensubtitles", "subtitle.search", "detail.subtitles", "home.featured", "tab.发现"] {
            press(.menu)
            check(destination)
        }
    }

    func testFeaturedTitleAndInlineRatings() {
        app.launchEnvironment["ROW9_TV_TITLE"] = "preload"
        start()
        press(.down)
        check("home.featured")
        capture("50-feature")
        press(.select)
        check("detail.player")
        let views = app.descendants(matching: .any)
        XCTAssertTrue(views["detail.title.logo"].waitForExistence(timeout: 4))
        checkMovieRatings(["douban", "imdb", "rotten_tomatoes", "tmdb", "rotten_popcorn",
                           "metacritic", "letterboxd", "trakt"], rows: 2)
        capture("51-ratings")
        press(.select)
        check("player.detail")
        capture("52-player")
        press(.menu)
        check("detail.player")
    }

    func testMovieRatingsKeepColumnsWhenLastRowIsShort() {
        app.launchEnvironment["ROW9_TV_TITLE"] = "partial-ratings"
        openFeatured()
        checkMovieRatings(["douban", "imdb", "rotten_tomatoes", "tmdb", "rotten_popcorn",
                           "metacritic", "letterboxd"], rows: 2)
        capture("partial-ratings")
    }

    func testOnlineTitleAfterMissingLibraryImage() {
        app.launchEnvironment["ROW9_TV_TITLE"] = "online"
        openFeatured()
        XCTAssertTrue(app.descendants(matching: .any)["detail.title.logo"].waitForExistence(timeout: 4))
    }

    func testLongTitleAfterMissingArtwork() {
        app.launchEnvironment["ROW9_TV_TITLE"] = "long"
        openFeatured()
        let heading = app.descendants(matching: .any)["detail.title.text"]
        XCTAssertTrue(heading.waitForExistence(timeout: 4))
        XCTAssertTrue(heading.label.hasSuffix("最后一班慢车"))
        check("detail.player")
        checkMovieTitle(heading)
        capture("49-long-title")
    }

    private func openSeriesEpisodes(stills: Bool) {
        app.launchEnvironment["ROW9_TV_EPISODE_DETAILS"] = stills ? "stills" : "titles"
        start()
        press(.right, .right, .select)
        XCTAssertTrue(app.buttons["event.TV:902"].waitForExistence(timeout: 4))
        press(.down, .down, .select)
        check("detail.player")
        let heading = app.descendants(matching: .any)["detail.title.text"]
        XCTAssertTrue(heading.waitForExistence(timeout: 4))
        XCTAssertEqual(heading.label, "末班来信")
        XCTAssertLessThan(heading.frame.maxY, app.buttons["detail.player"].frame.minY)
        let tab = app.buttons["detail.tab.episodes"]
        XCTAssertEqual(tab.label, "季集")
        XCTAssertTrue(tab.isSelected)
        let third = app.buttons["episode.3"]
        XCTAssertTrue(third.waitForExistence(timeout: 4))
        XCTAssertTrue(third.label.replacingOccurrences(of: " ", with: "").contains("第3集"))
        XCTAssertTrue(third.label.contains("失物招领"))
        XCTAssertTrue(third.isSelected)
        XCTAssertTrue(app.staticTexts["S02E03"].exists)
        capture(stills ? "series-stills" : "series-grid")
        press(.down)
        check("detail.tab.episodes")
        press(.down, .down)
        // tvOS may enter the first card or the selected episode from the calendar.
        for _ in 0..<2 where !app.buttons["episode.1"].hasFocus { press(.left) }
        check("episode.1")
        XCTAssertTrue(third.isSelected)
        XCTAssertFalse(app.buttons["episode.1"].isSelected)
    }

    func testEpisodeNamesPreview() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        openSeriesEpisodes(stills: true)
        press(.right, .right)
        check("episode.3")
        XCTAssertTrue(app.buttons["episode.3"].label.contains("查看文件"))
        capture("episode-actions")
    }

    func testSeriesEpisodeStillsAndSelection() {
        openSeriesEpisodes(stills: true)
        let screen = app.frame
        let first = app.buttons["episode.1"].frame
        let fifth = app.buttons["episode.5"]
        XCTAssertTrue(fifth.waitForExistence(timeout: 4))
        let initial = fifth.frame
        // A focused card scales slightly while the vertical scroll view settles.
        XCTAssertEqual(first.midY, initial.midY, accuracy: 8)
        XCTAssertLessThanOrEqual(initial.maxX, screen.maxX)
        let step = (initial.midX - first.midX) / 4
        XCTAssertGreaterThan(initial.maxX + step, screen.maxX)
        press(.right)
        check("episode.2")
        let second = app.buttons["episode.2"]
        XCTAssertTrue(second.label.contains("雨夜站台"))
        XCTAssertTrue(app.buttons["episode.3"].isSelected)
        XCTAssertFalse(second.isSelected)
        XCTAssertTrue(app.staticTexts["S02E03"].exists)
        press(.select)
        check("episode.2")
        XCTAssertTrue(second.isSelected)
        XCTAssertFalse(app.buttons["episode.3"].isSelected)
        XCTAssertTrue(app.staticTexts["S02E02"].exists)
        capture("series-selected")
        press(.right)
        check("episode.3")
        XCTAssertTrue(second.isSelected)
        XCTAssertFalse(app.buttons["episode.3"].isSelected)
        capture("series-next")
        press(.right, .right, .right)
        check("episode.6")
        XCTAssertTrue(app.buttons["episode.6"].label.contains("未寄出的回信"))
        XCTAssertLessThan(fifth.frame.midX, initial.midX)
        press(.right, .right)
        check("episode.8")
        XCTAssertLessThanOrEqual(app.buttons["episode.8"].frame.maxX, screen.maxX)
        XCTAssertTrue(app.staticTexts["S02E02"].exists)
        capture("series-scrolled")
        press(.select)
        check("episode.8")
        XCTAssertTrue(app.buttons["episode.8"].isSelected)
        press(.select)
        let file = app.staticTexts["inspector.filename"]
        XCTAssertTrue(file.waitForExistence(timeout: 4))
        XCTAssertEqual(file.label, "Last.Letter.S02E08.mkv")
        press(.menu)
        check("episode.8")
    }

    func testSeriesTitlesWithoutStillsUseGrid() {
        openSeriesEpisodes(stills: false)
        let first = app.buttons["episode.1"].frame
        let seventh = app.buttons["episode.7"].frame
        let eighth = app.buttons["episode.8"]
        XCTAssertEqual(seventh.midY, first.midY, accuracy: 4)
        XCTAssertGreaterThan(seventh.minX, first.maxX)
        XCTAssertLessThanOrEqual(seventh.maxX, app.frame.maxX)
        XCTAssertGreaterThan(eighth.frame.minY, first.maxY)
        XCTAssertEqual(eighth.frame.midX, first.midX, accuracy: 4)
        press(.down)
        check("episode.8")
        XCTAssertTrue(eighth.label.contains("始发站"))
        XCTAssertTrue(app.buttons["episode.3"].isSelected)
        press(.up, .right, .right, .right)
        check("episode.4")
        press(.down)
        check("episode.8")
        press(.up)
        check("episode.4")
        XCTAssertTrue(app.buttons["episode.3"].isSelected)
    }

    func testSeveralSeasonsKeepPicker() {
        app.launchEnvironment["ROW9_TV_MULTI_SEASON"] = "1"
        start()
        press(.right, .right, .select)
        XCTAssertTrue(app.buttons["event.TV:902"].waitForExistence(timeout: 4))
        press(.down, .down, .select)
        check("detail.player")
        let picker = app.buttons["episode.picker"]
        XCTAssertTrue(picker.wait(for: \.label, toEqual: "第 2 季", timeout: 4))
        press(.down, .down, .select)
        XCTAssertTrue(app.descendants(matching: .any)["第 1 季"].waitForExistence(timeout: 3))
        capture("season-picker")
        press(.select)
        XCTAssertTrue(picker.wait(for: \.label, toEqual: "第 1 季", timeout: 4))
        XCTAssertTrue(app.buttons["episode.6"].waitForExistence(timeout: 4))
    }

    func testLongSeasonKeepsSelectionAcrossGapsAndShortcuts() {
        app.launchEnvironment["ROW9_TV_LONG_SEASON"] = "1"
        start()
        press(.right, .right, .select)
        XCTAssertTrue(app.buttons["event.TV:902"].waitForExistence(timeout: 4))
        press(.down, .down, .select)
        check("detail.player")
        XCTAssertTrue(app.buttons["episode.missing"].waitForExistence(timeout: 4))
        capture("detail-season")
        press(.down, .down)
        check("episode.season")
        XCTAssertFalse(app.buttons["episode.picker"].exists)
        XCTAssertEqual(app.staticTexts["episode.seasonLabel"].label, "第 2 季")
        capture("season-start")
        press(.right)
        check("episode.missing")
        capture("season-filter")
        press(.select, .down)
        if app.buttons["episode.20"].hasFocus { press(.left) }
        check("episode.17")
        XCTAssertFalse(app.buttons["episode.18"].exists)
        XCTAssertTrue(app.buttons["episode.20"].exists)
        XCTAssertTrue(app.staticTexts["S02E03"].exists)
        press(.select)
        check("episode.17")
        XCTAssertTrue(app.staticTexts["S02E17"].exists)
        XCTAssertTrue(app.buttons["episode.17"].label.contains("查找本集"))
        capture("detail-gaps")
        press(.select)
        check("resource.4")
        press(.menu)
        check("episode.17")
        press(.up)
        for _ in 0..<2 where !app.buttons["episode.missing"].hasFocus { press(.right) }
        check("episode.missing")
        press(.select)
        check("episode.17")
        XCTAssertTrue(app.buttons["episode.17"].isSelected)
        press(.right)
        check("episode.18")
        XCTAssertTrue(app.buttons["episode.17"].isSelected)
        press(.select)
        XCTAssertTrue(app.buttons["episode.18"].label.contains("查看文件"))
        capture("detail-late")
        press(.select)
        XCTAssertTrue(app.staticTexts["inspector.filename"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts["inspector.filename"].label, "Last.Letter.S02E18.mkv")
        press(.menu)
        check("episode.18")
        // Seven columns put the last available cell directly under episode 17.
        press(.left)
        check("episode.17")
        press(.down)
        check("episode.24")
        XCTAssertTrue(app.buttons["episode.24"].label.contains("未播出"))
        XCTAssertTrue(app.buttons["episode.18"].isSelected)
        capture("detail-upcoming")
        press(.up, .right, .right)
        check("episode.19")
        press(.select, .select)
        XCTAssertTrue(app.buttons["版本 2 · 1080p"].waitForExistence(timeout: 4))
        press(.down, .select)
        XCTAssertTrue(app.staticTexts["inspector.filename"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts["inspector.filename"].label, "Last.Letter.S02E19.1080p.mkv")
        press(.menu)
        check("episode.19")
    }

    private func focusFirstCredit() {
        openFeatured()
        press(.down, .down, .down)
        if app.buttons["detail.cast"].hasFocus { press(.down, .left, .left, .left) }
        check("credit.7001")
    }

    private func checkPersonHeader(_ name: String, role: String) {
        check("person.MOV")
        let hero = app.descendants(matching: .any)["person.hero"]
        let movies = app.buttons["person.MOV"]
        let first = app.buttons["person.film.MOV:903"]
        XCTAssertTrue(hero.waitForExistence(timeout: 4))
        XCTAssertEqual(hero.label, name)
        XCTAssertTrue(first.waitForExistence(timeout: 4))
        XCTAssertTrue(movies.isSelected)
        XCTAssertLessThan(hero.frame.maxY, movies.frame.minY)
        XCTAssertLessThan(movies.frame.maxY, first.frame.minY)
        for field in ["长夜尽头", "2026", role] {
            XCTAssertTrue(first.label.contains(field), first.label)
        }
    }

    private func checkSynopsisReader(_ title: String, prefix: String, paged: Bool,
                                     dismiss: XCUIRemote.Button, screenshot: String) {
        check("detail.synopsis")
        press(.select)
        check("detail.synopsis.close")
        XCTAssertEqual(app.staticTexts["detail.synopsis.title"].label, title)
        XCTAssertTrue(app.staticTexts["detail.synopsis.text"].label.hasPrefix(prefix))
        let position = app.staticTexts["detail.synopsis.position"]
        if paged {
            XCTAssertTrue(position.waitForExistence(timeout: 4))
            let count = Int(position.label.split(separator: " ").last ?? "") ?? 0
            XCTAssertGreaterThanOrEqual(count, 3)
            XCTAssertEqual(position.label, "1 / \(count)")
            let turns: [(XCUIRemote.Button, Int)] = [(.down, 2), (.down, 3), (.up, 2), (.up, 1)]
            for (key, page) in turns {
                press(key)
                XCTAssertTrue(position.wait(for: \.label, toEqual: "\(page) / \(count)", timeout: 3))
                check("detail.synopsis.close")
                if page == 3 { capture(screenshot) }
            }
        } else {
            XCTAssertFalse(position.exists)
            capture(screenshot)
        }
        press(dismiss)
        check("detail.synopsis")
        XCTAssertFalse(app.buttons["detail.synopsis.close"].exists)
        XCTAssertEqual(app.buttons["detail.synopsis"].value as? String, "已收起")
    }

    func testPersonWithoutProfileLoadsAndReturnsToAddedWork() {
        app.launchEnvironment["ROW9_TV_NO_PROFILE"] = "1"
        focusFirstCredit()
        press(.select)
        checkPersonHeader("林知夏", role: "导演")
        XCTAssertFalse(app.buttons["detail.synopsis"].exists)
        XCTAssertTrue(app.buttons["person.more"].waitForExistence(timeout: 4))
        press(.down)
        check("person.film.MOV:903")
        press(.down)
        check("person.more")
        press(.select)
        check("person.film.MOV:901")
        XCTAssertEqual(app.buttons["person.MOV"].value as? String, "已加载 2 部")
        capture("detail-more-films")
        press(.select)
        check("detail.player")
        press(.menu)
        check("person.film.MOV:901")
        XCTAssertTrue(app.buttons["person.film.MOV:903"].exists)
        XCTAssertEqual(app.buttons["person.MOV"].value as? String, "已加载 2 部")
    }

    func testPersonSwitchesKindWhileLoading() {
        app.launchEnvironment["ROW9_TV_SLOW_FILMOGRAPHY"] = "1"
        focusFirstCredit()
        press(.select)
        checkPersonHeader("林知夏", role: "导演")
        press(.right, .select, .left, .select, .right, .select)
        check("person.TV")
        XCTAssertTrue(app.buttons["person.film.TV:902"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["person.film.MOV:903"].exists)
        press(.left, .select)
        check("person.MOV")
        XCTAssertTrue(app.buttons["person.film.MOV:903"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons["person.TV"].value as? String, "已加载 1 部")
    }

    func testPersonBiographyAndPaginationRetry() {
        app.launchEnvironment["ROW9_TV_PERSON_PAGE_RETRY"] = "1"
        focusFirstCredit()
        press(.right)
        check("credit.7002")
        press(.select)
        checkPersonHeader("沈禾", role: "领航员")
        XCTAssertTrue(app.buttons["detail.synopsis"].waitForExistence(timeout: 4))
        press(.up)
        checkSynopsisReader("沈禾", prefix: "从一座小站开始", paged: true, dismiss: .select, screenshot: "person-biography")
        press(.down)
        check("person.MOV")
        press(.down)
        check("person.film.MOV:903")
        capture("person-first-work")
        press(.down)
        check("person.more")
        press(.select)
        check("person.retry")
        XCTAssertTrue(app.buttons["person.film.MOV:903"].exists)
        XCTAssertFalse(app.buttons["person.film.MOV:901"].exists)
        XCTAssertEqual(app.buttons["person.MOV"].value as? String, "已加载 1 部")
        press(.select)
        check("person.film.MOV:901")
        let added = app.buttons["person.film.MOV:901"]
        XCTAssertTrue(added.label.contains("小满"))
        XCTAssertTrue(added.label.contains("2025"))
        XCTAssertFalse(app.buttons["person.retry"].exists)
        XCTAssertFalse(app.buttons["person.more"].exists)
        capture("person-added-work")
        press(.left)
        check("person.film.MOV:903")
        capture("person-return-first-work")
        press(.up)
        check("person.MOV")
        press(.right, .select)
        XCTAssertTrue(app.buttons["person.film.TV:902"].waitForExistence(timeout: 4))
        press(.left, .select)
        check("person.MOV")
        XCTAssertTrue(added.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["person.film.MOV:903"].exists)
        XCTAssertEqual(app.buttons["person.MOV"].value as? String, "已加载 2 部")
        press(.menu)
        check("credit.7002")
    }

    func testMovieSynopsisAndRelatedFocus() {
        app.launchEnvironment["ROW9_TV_LONG_OVERVIEW"] = "1"
        openFeatured()
        let synopsis = app.buttons["detail.synopsis"]
        let cast = app.buttons["detail.cast"]
        let director = app.buttons["credit.7001"]
        XCTAssertTrue(synopsis.waitForExistence(timeout: 4))
        XCTAssertTrue(director.waitForExistence(timeout: 4))
        press(.down, .down)
        check("detail.tab.about")
        press(.down)
        check("detail.synopsis")
        XCTAssertEqual(synopsis.value as? String, "已收起")
        XCTAssertLessThan(synopsis.frame.maxX, director.frame.minX)
        XCTAssertEqual(synopsis.frame.midY, cast.frame.midY, accuracy: 8)
        XCTAssertLessThan(cast.frame.maxY, director.frame.minY)
        let first = director.frame
        let offset = first.minY - synopsis.frame.midY
        capture("movie-columns")
        checkSynopsisReader("春日环线", prefix: "最后一班山间慢车", paged: true, dismiss: .menu, screenshot: "movie-expanded")
        XCTAssertEqual(director.frame.minX, first.minX, accuracy: 2)
        XCTAssertEqual(director.frame.minY - synopsis.frame.midY, offset, accuracy: 2)
        press(.right)
        check("detail.cast")
        press(.left)
        check("detail.synopsis")
        press(.down)
        check("poster.related.MOV:903")
        capture("movie-related")
        press(.select)
        let heading = app.descendants(matching: .any)["detail.title.text"]
        XCTAssertTrue(heading.wait(for: \.label, toEqual: "长夜尽头", timeout: 4))
        press(.menu)
        check("poster.related.MOV:903")
    }

    func testFilmOverview() {
        openFeatured()
        let views = app.descendants(matching: .any)
        XCTAssertTrue(views["detail.release.数字发行"].waitForExistence(timeout: 3))
        checkMovieRatings(["douban", "imdb", "tmdb"])
        XCTAssertTrue(app.buttons["detail.tab.files"].label.contains("2 个版本 · 4K / FHD"))
        capture("detail-versions")
        XCTAssertFalse(app.buttons["credit.7005"].exists)
        press(.down, .down, .left)
        check("detail.tab.about")
        press(.down)
        if !app.buttons["detail.cast"].hasFocus {
            check("credit.7001")
            press(.right, .right, .right, .up)
        }
        check("detail.cast")
        press(.select)
        XCTAssertTrue(app.buttons["credit.7006"].waitForExistence(timeout: 3))
        press(.down, .down)
        if app.buttons["credit.7005"].hasFocus { press(.right) }
        check("credit.7006")
        capture("36-cast")
        press(.up, .left, .left, .left)
        check("credit.7001")
        press(.select)
        checkPersonHeader("林知夏", role: "导演 / 编剧")
        XCTAssertTrue(app.buttons["detail.synopsis"].waitForExistence(timeout: 4))
        capture("37-person")
        press(.up)
        checkSynopsisReader("林知夏", prefix: "从一座小站开始", paged: false, dismiss: .select, screenshot: "person-short-bio")
        press(.down)
        if app.buttons["person.TV"].hasFocus { press(.left) }
        check("person.MOV")
        press(.right, .select)
        XCTAssertTrue(app.buttons["person.film.TV:902"].waitForExistence(timeout: 4))
        press(.down)
        check("person.film.TV:902")
        XCTAssertTrue(app.buttons["person.film.TV:902"].label.contains("创剧人"))
        press(.select)
        XCTAssertTrue(app.staticTexts["S02E03"].waitForExistence(timeout: 4))
        press(.menu)
        check("person.film.TV:902")
        press(.menu)
        check("credit.7001")
        XCTAssertTrue(app.buttons["credit.7006"].exists)
    }

    private func openEpisodeTasks() {
        start()
        press(.right, .right, .select)
        XCTAssertTrue(app.buttons["event.TV:902"].waitForExistence(timeout: 4))
        press(.down, .down, .select)
        check("detail.player")
        press(.down)
        if app.buttons["detail.currentTask"].exists && app.buttons["detail.currentTask"].hasFocus { press(.down) }
        check("detail.tab.episodes")
        press(.right, .right)
        check("detail.tab.tasks")
        press(.select)
    }

    func testEpisodeTaskScope() {
        openEpisodeTasks()
        XCTAssertTrue(app.buttons["task.15"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts["task.preview.episode"].label, "本集 · S02E03")
        XCTAssertTrue(app.buttons["task.15"].label.contains("本集 · S02E03"))
        XCTAssertTrue(app.buttons["task.14"].label.contains("S01E03"))
        XCTAssertFalse(app.buttons["task.14"].label.contains("本集"))
        XCTAssertFalse(app.buttons["task.13"].label.contains("本集"))
        press(.down)
        check("task.15")
        capture("activity-episode")
    }

    func testSeasonTaskPreview() {
        app.launchEnvironment["ROW9_TV_SEASON_FEED"] = "1"
        openEpisodeTasks()
        XCTAssertTrue(app.buttons["task.203"].waitForExistence(timeout: 4))
        press(.down)
        check("task.203")
        XCTAssertTrue(app.buttons["task.203"].label.contains("3 集"))
        XCTAssertFalse(app.buttons["task.209"].exists)
        let preview = app.staticTexts["task.preview.episode"]
        XCTAssertEqual(preview.label, "本集 · S02E03")
        press(.right)
        check("task.episode.a:203")
        press(.right)
        check("task.episode.a:209")
        XCTAssertEqual(preview.label, "预览 · S02E09")
        capture("season-task-preview")
        press(.menu)
        check("task.203")
        press(.select)
        check("task.episode.a:209")
        press(.select)
        check("task.back")
        press(.menu)
        check("task.episode.a:209")
        XCTAssertEqual(preview.label, "预览 · S02E09")
        press(.menu)
        check("task.203")
        press(.down)
        check("task.202")
        XCTAssertTrue(app.buttons["task.202"].label.contains("42.5%"))
        XCTAssertEqual(preview.label, "S02E02")
        press(.down)
        check("task.103")
        XCTAssertEqual(preview.label, "S01E03")
    }

    func testEarlierTasksWhenQueueUnavailable() {
        app.launchEnvironment["ROW9_TV_SEASON_FEED"] = "1"
        app.launchEnvironment["ROW9_TV_TASK_PAGES"] = "1"
        app.launchEnvironment["ROW9_TV_QUEUE_UNAVAILABLE"] = "1"
        openEpisodeTasks()
        let refresh = app.buttons["task.refresh"]
        XCTAssertTrue(refresh.wait(for: \.label, toEqual: "部分记录加载失败，重试", timeout: 5))
        press(.down, .down, .down, .down)
        if refresh.hasFocus { press(.left) }
        check("task.more")
        XCTAssertEqual(app.buttons["task.more"].label, "更早的记录")
        press(.select)
        check("task.203")
        XCTAssertTrue(app.buttons["task.203"].label.contains("3 集"))
        XCTAssertEqual(refresh.label, "部分记录加载失败，重试")
    }

    func testEarlierTasksExtendSeason() {
        app.launchEnvironment["ROW9_TV_SEASON_FEED"] = "1"
        app.launchEnvironment["ROW9_TV_TASK_PAGES"] = "1"
        openEpisodeTasks()
        let group = app.buttons["task.203"]
        XCTAssertTrue(group.waitForExistence(timeout: 4))
        XCTAssertTrue(group.label.contains("2 集"))
        press(.down, .down, .down, .down)
        if app.buttons["task.refresh"].hasFocus { press(.left) }
        check("task.more")
        press(.select)
        check("task.203")
        XCTAssertTrue(group.label.contains("3 集"))
        XCTAssertEqual(app.staticTexts["task.preview.episode"].label, "预览 · S02E09")
        press(.select)
        check("task.episode.a:209")
        press(.menu)
        check("task.203")
    }

    private func openTaskPreview(eventCount: Int) {
        app.launchEnvironment["ROW9_TV_TASK_EVENTS"] = String(eventCount)
        openFeatured()
        press(.down, .down, .right, .right)
        check("detail.tab.tasks")
        press(.select)
        XCTAssertTrue(app.buttons["task.12"].waitForExistence(timeout: 4))
        press(.down)
        check("task.12")
        XCTAssertTrue(app.staticTexts["task.preview.event.0"].exists)
        XCTAssertTrue(app.staticTexts["task.preview.event.1"].exists)
    }

    func testTaskPreviewKeepsFullHistory() {
        openTaskPreview(eventCount: 5)
        XCTAssertFalse(app.staticTexts["task.preview.event.2"].exists)
        // Once acknowledged, the timeline omits the redundant submission event.
        XCTAssertTrue(app.buttons["task.preview.open"].label.contains("全部 4 条"))
        capture("task-preview")
        press(.down, .down)
        let history = app.descendants(matching: .any)["task.history.0"]
        XCTAssertTrue(history.wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
        capture("task-history-focus")
        press(.up, .up)
        check("task.12")
        press(.right)
        check("task.preview.open")
        press(.select)
        check("task.back")
        XCTAssertTrue(app.staticTexts["已硬链接到电影目录"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["下载完成"].exists)
        XCTAssertTrue(app.staticTexts["下载中"].exists)
        XCTAssertFalse(app.staticTexts["已添加到下载器"].exists)
        capture("task-full")
        press(.menu)
        check("task.preview.open")
    }

    func testShortTaskPreviewShowsAllEvents() {
        openTaskPreview(eventCount: 3)
        XCTAssertTrue(app.staticTexts["task.preview.event.2"].exists)
        XCTAssertFalse(app.buttons["task.preview.open"].label.contains("全部"))
        capture("task-short")
    }

    func testFilmTasks() {
        openFeatured()
        press(.down, .down, .right, .right)
        check("detail.tab.tasks")
        XCTAssertTrue(app.buttons["detail.tab.about"].isSelected)
        press(.select)
        XCTAssertTrue(app.buttons["task.12"].waitForExistence(timeout: 4))
        check("detail.tab.tasks")
        XCTAssertTrue(app.buttons["detail.tab.tasks"].isSelected)
        press(.down)
        check("task.12")
        XCTAssertFalse(app.buttons["detail.currentTask"].exists)
        XCTAssertTrue(app.buttons["task.12"].label.contains("Spring.Line.2160p.mkv"))
        capture("38-tasks")
        press(.right)
        check("task.preview.open")
        press(.menu)
        check("task.12")
        press(.down)
        if app.buttons["task.refresh"].hasFocus { press(.left) }
        check("task.more")
        press(.select)
        check("task.11")
        press(.select)
        check("task.back")
        let event = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Spring.Line.1080p.mkv")).firstMatch
        XCTAssertTrue(event.waitForExistence(timeout: 4), app.debugDescription)
        press(.menu)
        check("task.11")
    }

    func testWatchOnce() {
        app.launchEnvironment["ROW9_TV_WATCH"] = "1"
        openFeatured()
        press(.right, .right)
        check("detail.watchLater")
        let watch = app.buttons["detail.watchLater"]
        XCUIRemote.shared.press(.select, forDuration: 1)
        XCTAssertTrue(app.descendants(matching: .any)["watchLater.once.plugin"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["watchLater.once.local"].exists)
        capture("39-watch")
        press(.select)
        XCTAssertTrue(watch.wait(for: \.label, toEqual: "已待播", timeout: 4))
        check("detail.watchLater")
        press(.select)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "默认方式 · 仅在 Row 9")).firstMatch.waitForExistence(timeout: 3), app.debugDescription)
        capture("40-watched")
        press(.menu)
        check("detail.watchLater")
    }

    func testWatchEpisodeAndFavorite() {
        app.launchEnvironment["ROW9_TV_WATCH"] = "1"
        app.launchEnvironment["ROW9_TV_WATCH_MODE"] = "plugin"
        openFeatured()
        press(.right, .right, .right)
        check("detail.favorite")
        press(.select)
        let heart = app.buttons["detail.favorite"]
        XCTAssertTrue(heart.wait(for: \.label, toEqual: "取消收藏", timeout: 4))
        press(.select)
        XCTAssertTrue(heart.wait(for: \.label, toEqual: "收藏", timeout: 4))
        press(.menu)
        check("home.featured")
        press(.up, .left, .left, .left, .left, .left, .left, .right, .right)
        check("tab.日历")
        press(.select)
        XCTAssertTrue(app.buttons["event.TV:902"].waitForExistence(timeout: 4), app.debugDescription)
        press(.down, .down, .select)
        check("detail.player")
        press(.right, .right)
        check("detail.watchLater")
        press(.select)
        let watch = app.buttons["detail.watchLater"]
        XCTAssertTrue(watch.wait(for: \.label, toEqual: "已待播", timeout: 4), app.debugDescription)
        capture("43-episode-added")
        press(.left, .left, .down, .down)
        if !app.buttons["episode.season"].hasFocus { press(.right) }
        check("episode.season")
        press(.select)
        XCTAssertTrue(watch.wait(for: \.label, toEqual: "加入待播", timeout: 4))
        XCTAssertFalse(app.staticTexts["S02E03"].exists)
    }

    func testWatchRemovalKeepsSeriesAndEpisodeSeparate() {
        app.launchEnvironment["ROW9_TV_WATCH"] = "1"
        app.launchEnvironment["ROW9_TV_WATCH_DELAY"] = "1"
        app.launchEnvironment["ROW9_TV_WATCH_MODE"] = "plugin"
        start()
        press(.right, .right, .select)
        XCTAssertTrue(app.buttons["event.TV:902"].waitForExistence(timeout: 4))
        press(.down, .down, .select)
        check("detail.player")
        press(.right, .right)
        check("detail.watchLater")
        let watch = app.buttons["detail.watchLater"]
        let actions = app.descendants(matching: .any)
        press(.select)
        XCTAssertTrue(watch.wait(for: \.label, toEqual: "已待播", timeout: 4))
        press(.select)
        check("本次 · 仅在 Row 9（整剧）")
        press(.select)
        XCTAssertTrue(watch.wait(for: \.label, toEqual: "加入中…", timeout: 2))
        check("detail.watchLater")
        press(.select)
        XCTAssertTrue(watch.wait(for: \.label, toEqual: "已待播", timeout: 4))
        check("detail.watchLater")

        func focusEpisodeRemoval() {
            press(.select)
            check("刷新待播")
            XCTAssertTrue(actions["watchLater.remove.local"].exists)
            XCTAssertTrue(actions["watchLater.remove.plugin"].exists)
            XCTAssertTrue(actions.matching(NSPredicate(format: "label CONTAINS %@", "S02 E03")).firstMatch.exists)
            press(.down)
            if app.buttons.matching(identifier: "从 Row 9 移出整剧").firstMatch.hasFocus { press(.down) }
            check("移出本集的跨端待播")
        }
        focusEpisodeRemoval()
        capture("watch-option")
        press(.menu)
        check("detail.watchLater")
        XCTAssertEqual(watch.label, "已待播")
        focusEpisodeRemoval()
        press(.select)
        XCTAssertTrue(watch.wait(for: \.label, toEqual: "移出中…", timeout: 2))
        check("detail.watchLater")
        press(.select)
        XCTAssertTrue(watch.wait(for: \.label, toEqual: "整剧已待播", timeout: 4))
        check("detail.watchLater")
        capture("watch-series")
        press(.select)
        check("本次 · 跨端待播（本集）")
        XCTAssertFalse(actions["watchLater.remove.plugin"].exists)
        press(.down, .down)
        check("从 Row 9 移出整剧")
        capture("watch-whole")
        press(.select)
        XCTAssertTrue(watch.wait(for: \.label, toEqual: "加入待播", timeout: 4))
        check("detail.watchLater")
        capture("watch-removed")
    }

    func testRejectedMovieRemovalCanRefreshWithoutLosingEntry() {
        app.launchEnvironment["ROW9_TV_WATCH"] = "1"
        app.launchEnvironment["ROW9_TV_WATCH_REJECT_REMOVE"] = "1"
        openFeatured()
        press(.right, .right)
        check("detail.watchLater")
        let watch = app.buttons["detail.watchLater"]
        press(.select)
        XCTAssertTrue(watch.wait(for: \.label, toEqual: "已待播", timeout: 4))
        press(.select)
        check("本次 · 跨端待播")
        press(.down, .down)
        check("从 Row 9 移出电影")
        press(.select)
        XCTAssertTrue(watch.wait(for: \.label, toEqual: "重试待播", timeout: 4))
        check("detail.watchLater")
        press(.select)
        XCTAssertTrue(watch.wait(for: \.label, toEqual: "已待播", timeout: 4))
    }

    func testWatchContextMenuRemovesOnlyOnExplicitChoice() {
        app.launchEnvironment["ROW9_TV_WATCH"] = "1"
        openFeatured()
        press(.right, .right)
        check("detail.watchLater")
        let watch = app.buttons["detail.watchLater"]
        press(.select)
        XCTAssertTrue(watch.wait(for: \.label, toEqual: "已待播", timeout: 4))
        XCUIRemote.shared.press(.select, forDuration: 1)
        let remove = app.descendants(matching: .any)["watchLater.remove.local"]
        XCTAssertTrue(remove.waitForExistence(timeout: 3))
        capture("watch-context")
        press(.down, .down, .select)
        XCTAssertTrue(watch.wait(for: \.label, toEqual: "加入待播", timeout: 4))
        check("detail.watchLater")
    }

    func testMissingSubtitlesRefreshOnReturn() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .right, .right, .select, .down)
        check("library.kind.all")
        press(.right, .right, .right, .right)
        chooseLibraryFilter("缺中文字幕")
        checkLibraryMenu("filters", "缺中文字幕")
        XCTAssertTrue(app.buttons["library.MOV:903"].waitForNonExistence(timeout: 3))
        press(.down)
        check("library.MOV:901")
        press(.select)
        check("detail.player")
        XCTAssertTrue(app.buttons["detail.tab.files"].isSelected)
        selectFiles()
        press(.right, .select)
        check("subtitle.search")
        press(.select)
        check("source.opensubtitles")
        press(.select)
        check("subtitle.save")
        press(.select)
        XCTAssertTrue(app.staticTexts["时间轴已匹配"].waitForExistence(timeout: 4))
        press(.menu)
        check("detail.subtitles")
        press(.menu)
        XCTAssertTrue(app.staticTexts["暂无符合条件的作品"].waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertFalse(app.buttons["library.MOV:901"].exists)
        checkLibraryMenu("filters", "缺中文字幕")
        XCTAssertTrue(app.buttons["library.reset"].exists)
        capture("library-missing-reset")
    }

    func testUnownedIsNotIncomplete() {
        app.launchEnvironment["ROW9_TV_UNOWNED"] = "1"
        start()
        press(.down, .select)
        check("detail.find")
        XCTAssertFalse(app.buttons["detail.player"].exists)
        press(.down, .down)
        if !app.buttons["detail.tab.files"].hasFocus { press(.right) }
        check("detail.tab.files")
        press(.select)
        XCTAssertTrue(app.staticTexts["尚未入库"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["片库信息不完整"].exists)
        XCTAssertFalse(app.buttons["detail.subtitles"].exists)
    }

    private func startResourceSearch() {
        start()
        press(.down)
        check("home.featured")
        press(.select)
        check("detail.player")
        press(.right)
        check("detail.find")
        press(.select)
    }

    private func openResources() {
        startResourceSearch()
        check("resource.4")
    }

    func testResourceEmptyAndFailureAreDistinct() {
        for failed in [false, true] {
            app.launchEnvironment["ROW9_TV_DOWNLOAD"] = failed ? "failed" : "empty"
            startResourceSearch()
            let message = failed ? "搜索未完成" : "未找到资源"
            XCTAssertTrue(app.staticTexts[message].waitForExistence(timeout: 4))
            XCTAssertEqual(app.buttons["重新核对"].exists, failed)
            XCTAssertFalse(app.staticTexts["选择资源"].exists)
            XCTAssertFalse(app.staticTexts["片库对照"].exists)
            XCTAssertFalse(app.staticTexts["0 个结果"].exists)
            capture(failed ? "resource-failure" : "resource-empty")
            app.terminate()
        }
    }

    func testExistingDownloadShowsStatusWithoutSubmit() {
        app.launchEnvironment["ROW9_TV_DOWNLOAD"] = "existing"
        openResources()
        press(.select)
        XCTAssertTrue(app.staticTexts["已有任务 · 下载中"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["download.submit"].exists)
        XCTAssertTrue(app.buttons["download.activity"].exists)
        capture("download-existing")
    }

    private func pinResource() {
        XCUIRemote.shared.press(.select, forDuration: 1)
        XCTAssertTrue(app.descendants(matching: .any)["resource.pin"].waitForExistence(timeout: 3), app.debugDescription)
        capture("compare-menu")
        press(.select)
        check("resource.4")
        XCTAssertTrue(app.buttons["resource.unpin"].waitForExistence(timeout: 3))
    }

    func testResourceComparison() {
        openResources()
        press(.left, .select)
        let second = app.cells.containing(NSPredicate(format: "label BEGINSWITH %@", "版本 2")).firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 3), app.debugDescription)
        press(.down)
        XCTAssertTrue(second.wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
        press(.select)
        XCTAssertTrue(app.staticTexts["Spring.Line.1080p.mkv"].waitForExistence(timeout: 3), app.debugDescription)
        press(.right)
        check("resource.4")
        pinResource()
        capture("compare-pinned")
        press(.down)
        check("resource.5")
        let diff = app.descendants(matching: .any)["resource.diff.大小"]
        XCTAssertTrue(diff.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(diff.label.contains("62.4 GB") && diff.label.contains("5.9 GB"))
        capture("compare-current")
        press(.select)
        XCTAssertTrue(app.buttons["download.submit"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Spring.Line.2025.1080p.WEB-DL"].exists)
        XCTAssertTrue(app.staticTexts["Spring.Line.1080p.mkv"].exists)
        press(.menu)
        check("resource.5")
        XCTAssertTrue(diff.exists)
        press(.left)
        check("resource.unpin")
        press(.select)
        check("resource.5")
        XCTAssertFalse(diff.exists)
        XCTAssertTrue(app.staticTexts["Spring.Line.1080p.mkv"].waitForExistence(timeout: 3))
        capture("compare-return")
    }

    func testResourceLargestSortRetainsFilterAccess() {
        openResources()
        press(.up)
        check("推荐优先")
        capture("resource-sorts")
        press(.right, .right, .right, .select)
        check("体积最大")
        let large = app.buttons["体积最大"]
        XCTAssertTrue(large.isSelected)
        XCTAssertLessThan(app.buttons["resource.4"].frame.minY, app.buttons["resource.5"].frame.minY)
        press(.right)
        check("原始顺序")
        press(.right)
        let filter = app.buttons["resource.filter"]
        checkMenu("resource.filter")
        XCTAssertLessThan(filter.frame.maxX, app.frame.maxX)
        XCTAssertEqual(filter.frame.midY, large.frame.midY, accuracy: 3)
        capture("resource-largest")
        press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["分辨率"].waitForExistence(timeout: 3))
    }

    func testResourceFilters() {
        openResources()
        pinResource()
        press(.up)
        check("推荐优先")
        press(.right, .right, .right, .right, .right)
        XCTAssertTrue(app.buttons["resource.filter"].exists)
        press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["分辨率"].waitForExistence(timeout: 3))
        capture("filter-options")
        press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["全部"].waitForExistence(timeout: 3))
        capture("filter-resolution")
        press(.down, .select)
        XCTAssertTrue(app.staticTexts["1 / 2 个结果 · 1080p"].waitForExistence(timeout: 3), app.debugDescription)
        press(.down)
        check("resource.5")
        capture("filter-active")
        XCTAssertFalse(app.buttons["resource.4"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["resource.diff.分辨率"].exists)
        press(.up, .right, .right, .select)
        check("体积最小")
        press(.right, .right, .right)
        press(.select, .down, .down, .select, .down, .down, .select)
        XCTAssertTrue(app.buttons["清空筛选"].waitForExistence(timeout: 3), app.debugDescription)
        press(.down)
        check("清空筛选")
        capture("filter-empty")
        press(.select)
        check("resource.5")
        XCTAssertTrue(app.buttons["resource.4"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["resource.diff.分辨率"].exists)
        press(.up, .right, .right, .right, .select, .down, .select, .down, .select)
        XCTAssertTrue(app.staticTexts["1 / 2 个结果 · UHD Blu-ray"].waitForExistence(timeout: 3), app.debugDescription)
        press(.down)
        check("resource.4")
        XCTAssertFalse(app.buttons["resource.5"].exists)
    }

    func testCompareDistantResourcesWithoutDownloadPermission() {
        app.launchEnvironment["ROW9_TV_MANY_RELEASES"] = "30"
        app.launchEnvironment["ROW9_TV_BROWSE_RELEASES"] = "1"
        openResources()
        XCTAssertTrue(app.staticTexts["当前账号只能浏览资源"].exists)
        pinResource()
        for _ in 0..<29 { press(.down) }
        check("resource.33")
        let seeds = app.descendants(matching: .any)["resource.diff.做种"]
        XCTAssertTrue(seeds.waitForExistence(timeout: 3))
        XCTAssertTrue(seeds.label.contains("46") && seeds.label.contains("17"))
        capture("compare-last")
        press(.select)
        check("resource.33")
        XCTAssertFalse(app.buttons["download.submit"].exists)
    }

    private func checkDownloadStatus(_ label: String, capture name: String) {
        let status = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label))
        XCTAssertTrue(status.firstMatch.waitForExistence(timeout: 2), app.debugDescription)
        XCTAssertEqual(status.count, 1)
        XCTAssertFalse(app.buttons["download.submit"].exists)
        XCTAssertFalse(app.buttons["download.verify"].exists)
        capture(name)
    }

    func testFixedDownloadSettingsStartOnBack() {
        app.launchEnvironment["ROW9_TV_DOWNLOAD"] = "fixed"
        openResources()
        press(.select)
        check("返回选版")
        XCTAssertTrue(app.staticTexts["qBittorrent · 磁盘 A"].exists)
        XCTAssertTrue(app.staticTexts["仅下载，不自动入库"].exists)
        XCTAssertFalse(app.buttons["仅下载"].exists)
        XCTAssertFalse(app.buttons["硬链接到片库"].exists)
        XCTAssertFalse(app.buttons["download.downloader"].exists)
        XCTAssertFalse(app.buttons["download.disk"].exists)
        capture("download-fixed")
        press(.up)
        check("download.submit")
        press(.menu)
        check("resource.4")
    }

    func testDownloadOnlyDiskIsSelectable() {
        app.launchEnvironment["ROW9_TV_DOWNLOAD"] = "disks"
        openResources()
        press(.select)
        XCTAssertTrue(app.buttons["download.disk"].waitForExistence(timeout: 4))
        checkMenu("download.disk")
        XCTAssertTrue(app.staticTexts["qBittorrent"].exists)
        XCTAssertFalse(app.buttons["download.downloader"].exists)
        press(.select)
        let second = app.cells.containing(NSPredicate(format: "label BEGINSWITH %@", "磁盘 B")).firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 3))
        if !second.hasFocus { press(.down) }
        XCTAssertTrue(second.wait(for: \.hasFocus, toEqual: true, timeout: 3))
        press(.select)
        XCTAssertTrue(second.waitForNonExistence(timeout: 3))
        let disk = app.buttons["download.disk"]
        XCTAssertEqual(disk.value as? String, "磁盘 B", app.debugDescription)
        XCTAssertTrue(app.staticTexts["可用 223.5 GB，下载后剩余 161.1 GB"].exists)
        checkMenu("download.disk")
        capture("download-disk")
        press(.menu)
        check("resource.4")
    }

    func testDownloadFeedbackAndRecovery() {
        app.launchEnvironment["ROW9_TV_DOWNLOAD"] = "delayed"
        openResources()
        press(.select)
        checkDownloadStatus("正在核对磁盘空间", capture: "download-initial")
        XCTAssertTrue(app.buttons["download.submit"].waitForExistence(timeout: 4))
        check("硬链接到片库")
        press(.right)
        check("仅下载")
        press(.select)
        checkDownloadStatus("正在核对磁盘空间", capture: "download-space")
        XCTAssertTrue(app.staticTexts["下载完成后不自动整理入库。"].waitForExistence(timeout: 4))
        press(.down)
        check("download.submit")
        press(.select, .select)
        checkDownloadStatus("正在添加下载", capture: "download-submit")
        check("download.verify")
        XCTAssertTrue(app.staticTexts["可能已提交，请勿重复添加"].exists)
        capture("download-pending")
        press(.select, .select)
        checkDownloadStatus("正在核对任务", capture: "download-verify")
        check("download.verify")
        let missing = app.staticTexts["暂未找到提交记录，请稍后再次核对。"]
        XCTAssertTrue(missing.exists)
        XCTAssertFalse(app.buttons["download.submit"].exists)
        capture("download-retry")
        press(.select)
        checkDownloadStatus("正在核对任务", capture: "download-rechecking")
        XCTAssertFalse(missing.exists)
        check("download.activity")
        XCTAssertTrue(app.staticTexts["磁盘 A · 仅下载"].exists)
        XCTAssertTrue(app.staticTexts["等待下载器更新"].exists)
        XCTAssertFalse(app.buttons["download.submit"].exists)
        capture("download-receipt")
        press(.down)
        check("download.verify")
        press(.select)
        checkDownloadStatus("正在核对任务", capture: "download-refresh")
        XCTAssertTrue(app.buttons["download.verify"].waitForExistence(timeout: 4))
    }

    func testEpisodeDownloadConfirmation() {
        app.launchEnvironment["ROW9_TV_DOWNLOAD"] = "episode"
        start()
        press(.right, .right, .select)
        XCTAssertTrue(app.buttons["event.TV:902"].waitForExistence(timeout: 4))
        press(.down, .down)
        check("event.TV:902")
        press(.select)
        check("detail.player")
        press(.right)
        check("detail.find")
        press(.select)
        check("resource.4")
        press(.select)
        XCTAssertTrue(app.buttons["download.submit"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["末班来信"].exists)
        XCTAssertTrue(app.staticTexts["2026 · S02E03"].exists)
        XCTAssertTrue(app.staticTexts["Last.Letter.S02E03.mkv"].exists)
        XCTAssertTrue(app.staticTexts["5.0 GB"].exists)
        XCTAssertFalse(app.staticTexts["4.8 GB"].exists)
        capture("download-episode")
        press(.menu)
        check("resource.4")
    }

    func testLongDownloadConfirmation() {
        app.launchEnvironment["ROW9_TV_DOWNLOAD"] = "long"
        openResources()
        press(.select)
        XCTAssertTrue(app.buttons["download.submit"].waitForExistence(timeout: 4))
        let file = app.staticTexts["Spring.Line.2160p.mkv"]
        let title = app.staticTexts["春日环线"]
        let viewport = app.scrollViews.containing(.staticText, identifier: "Spring.Line.2160p.mkv").firstMatch
        let frame = title.frame
        XCTAssertGreaterThan(file.frame.maxY, viewport.frame.maxY)
        capture("download-long")
        check("硬链接到片库")
        press(.left, .down)
        XCTAssertFalse(app.buttons["download.submit"].hasFocus)
        XCTAssertLessThanOrEqual(file.frame.maxY, viewport.frame.maxY + 1)
        XCTAssertEqual(title.frame, frame)
        capture("download-last")
        press(.menu)
        check("resource.4")
    }

    private func previewRenamedVersion(_ mode: String) {
        app.launchEnvironment["ROW9_TV_DOWNLOAD"] = mode
        openResources()
        press(.select)
        let rename = app.buttons["download.rename"]
        XCTAssertTrue(rename.waitForExistence(timeout: 4))
        XCTAssertTrue(rename.label.contains("2160p"))
        XCTAssertTrue(app.staticTexts["Spring Line.mkv"].exists)
        XCTAssertFalse(app.buttons["download.submit"].isEnabled)
        check("硬链接到片库")
        press(.down)
        check("download.rename")
        press(.select)
        XCTAssertTrue(rename.waitForNonExistence(timeout: 4))
        XCTAssertFalse(app.buttons["download.activity"].exists)
    }

    func testDownloadConflictRequiresRenamedPreview() {
        previewRenamedVersion("conflict")
        XCTAssertTrue(app.staticTexts["/Movies/Spring Line - 2160p"].waitForExistence(timeout: 4))
        let submit = app.buttons["download.submit"]
        XCTAssertTrue(submit.isEnabled)
        XCTAssertFalse(submit.hasFocus)
        for _ in 0..<3 where !submit.hasFocus { press(.down) }
        check("download.submit")
        press(.select)
        check("download.activity")
    }

    func testDownloadRenamedVersionAlsoOccupied() {
        previewRenamedVersion("occupied")
        XCTAssertTrue(app.staticTexts["Spring Line - 2160p.mkv"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["download.submit"].isEnabled)
        XCTAssertTrue(app.buttons["仅下载"].isEnabled)
        press(.menu)
        check("resource.4")
    }

    func testDownloadWithoutLibraryCopyAndInsufficientSpace() {
        app.launchEnvironment["ROW9_TV_UNOWNED"] = "1"
        app.launchEnvironment["ROW9_TV_DOWNLOAD"] = "full"
        start()
        press(.down, .select)
        check("detail.find")
        press(.select)
        check("resource.4")
        press(.select)
        XCTAssertTrue(app.staticTexts["磁盘空间不足"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["片库对照"].exists)
        XCTAssertFalse(app.buttons["download.submit"].isEnabled)
        capture("download-full")
        press(.menu)
        check("resource.4")
    }

    func testPendingConfirmation() {
        app.launchEnvironment["ROW9_TV_PENDING"] = "1"
        openResources()
        press(.select)
        XCTAssertTrue(app.buttons["download.submit"].waitForExistence(timeout: 4))
        check("硬链接到片库")
        press(.down, .select)
        check("download.verify")
        XCTAssertFalse(app.buttons["download.submit"].exists)
        capture("16-pending")
        press(.select)
        check("download.activity")
    }

    func testResourceScrolling() {
        app.launchEnvironment["ROW9_TV_MANY_RELEASES"] = "1"
        openResources()
        for id in 5...13 {
            press(.down)
            check("resource.\(id)")
            let row = app.buttons["resource.\(id)"]
            XCTAssertTrue(row.label.contains("Group\(id)"))
            XCTAssertTrue(row.label.contains("播放待确认 · 杜比视界、TrueHD"))
            if id == 8 || id == 13 {
                let viewport = app.scrollViews.containing(.button, identifier: "resource.\(id)").firstMatch.frame
                XCTAssertGreaterThanOrEqual(row.frame.minY, viewport.minY - 1)
                XCTAssertLessThanOrEqual(row.frame.maxY, viewport.maxY + 1)
                capture("long-release-\(id)")
            }
        }
        for id in (4...12).reversed() {
            press(.up)
            check("resource.\(id)")
        }
        XCTAssertTrue(app.staticTexts["Spring.Line.2160p.mkv"].exists)
    }

    func testResourceSelection() {
        app.launchEnvironment["ROW9_TV_DOWNLOAD"] = "live"
        openResources()
        let uhd = app.buttons["resource.4"]
        let hd = app.buttons["resource.5"]
        let uhdName = "Spring.Line.2025.2160p.UHD.BluRay.DV"
        let hdName = "Spring.Line.2025.1080p.WEB-DL"
        XCTAssertTrue(uhd.label.contains(uhdName))
        XCTAssertFalse(hd.label.contains(hdName))
        let uhdHeight = uhd.frame.height
        let hdHeight = hd.frame.height
        capture("09-release")
        press(.up)
        check("推荐优先")
        XCTAssertTrue(uhd.label.contains(uhdName))
        press(.right, .down, .up)
        check("推荐优先")
        press(.down)
        check("resource.4")
        press(.down)
        check("resource.5")
        XCTAssertTrue(hd.label.contains(hdName))
        XCTAssertFalse(uhd.label.contains(uhdName))
        // The highlight must not shift the size and score columns.
        XCTAssertEqual(hd.frame.height, hdHeight, accuracy: 1)
        XCTAssertEqual(uhd.frame.height, uhdHeight, accuracy: 1)
        XCTAssertEqual(hd.frame.maxX, uhd.frame.maxX, accuracy: 1)
        XCTAssertTrue(app.staticTexts["Spring.Line.2160p.mkv"].exists)
        capture("release-hd")
        press(.up)
        check("resource.4")
        XCTAssertTrue(uhd.label.contains(uhdName))
        press(.select)
        XCTAssertTrue(app.buttons["download.submit"].waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(app.staticTexts["春日环线"].exists)
        XCTAssertTrue(app.staticTexts["2025"].exists)
        XCTAssertEqual(app.staticTexts.matching(identifier: "62.4 GB").count, 1)
        XCTAssertTrue(app.staticTexts["34.8 GB"].exists)
        XCTAssertTrue(app.staticTexts["发布标注"].exists)
        // The shorter visual heading retains the full spoken description.
        XCTAssertTrue(app.staticTexts["4K 蓝光"].exists)
        XCTAssertTrue(app.staticTexts[uhdName].exists)
        XCTAssertTrue(app.staticTexts["Spring.Line.2160p.mkv"].exists, app.debugDescription)
        check("硬链接到片库")
        XCTAssertTrue(app.staticTexts["qBittorrent · 磁盘 A"].exists)
        capture("10-confirmation")
        press(.right)
        check("仅下载")
        XCTAssertTrue(app.buttons["硬链接到片库"].isSelected)
        XCTAssertFalse(app.buttons["仅下载"].isSelected)
        capture("download-mode-focus")
        press(.left)
        check("硬链接到片库")
        press(.down)
        check("download.submit")
        press(.select)
        check("download.activity")
        let amount = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "39.1 GB / 62.4 GB")).firstMatch
        XCTAssertTrue(amount.exists)
        XCTAssertTrue(app.staticTexts["62.7%"].exists)
        XCTAssertFalse(app.staticTexts["62.4 GB"].exists)
        XCTAssertTrue(app.staticTexts[uhdName].exists)
        capture("download-live")
        press(.select)
        check("task.back")
        press(.select)
        check("download.activity")
        press(.select)
        check("task.back")
        XCTAssertTrue(app.buttons["transfer.toggle"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["activity.q:transfer-1"].exists)
        XCTAssertTrue(amount.exists)
        capture("download-task")
        press(.down)
        check("task.queue")
        press(.right)
        check("transfer.toggle")
        press(.select)
        XCTAssertTrue(app.buttons["继续下载"].waitForExistence(timeout: 4), app.debugDescription)
        press(.select)
        XCTAssertTrue(app.buttons["暂停下载"].waitForExistence(timeout: 4), app.debugDescription)
        press(.menu)
        check("download.activity")
    }
}
