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
        let ready = readOnly ? "library.MOV:901" : "home.featured"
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

    private func reachLayout(_ page: String) {
        let id = "layout." + page
        let button = app.buttons[id]
        XCTAssertTrue(button.waitForExistence(timeout: 4))
        for _ in 0..<7 {
            if button.hasFocus { break }
            press(.right)
        }
        check(id)
    }

    private func checkExpanded(_ id: String) {
        check(id)
        let row = app.buttons[id].frame
        let viewport = app.scrollViews.matching(identifier: "films.scroll").containing(.button, identifier: id).firstMatch.frame
        XCTAssertGreaterThan(row.height, 200)
        XCTAssertGreaterThanOrEqual(row.minY, viewport.minY - 1)
        XCTAssertLessThanOrEqual(row.maxY, viewport.maxY + 1)
    }

    func testLibraryList() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .right, .right, .select, .down)
        reachLayout("library")
        press(.select, .down)
        checkExpanded("library.MOV:901")
        capture("21-library")
        press(.down)
        checkExpanded("library.TV:902")
        XCTAssertLessThan(app.buttons["library.MOV:901"].frame.height, 160)
        capture("22-episode")
        press(.select)
        XCTAssertTrue(app.staticTexts["S02E03"].waitForExistence(timeout: 4))
        press(.menu)
        checkExpanded("library.TV:902")
        press(.down)
        checkExpanded("library.MOV:903")
        app.launch()
        XCTAssertTrue(app.buttons["home.featured"].waitForExistence(timeout: 6))
        press(.right, .right, .right, .select)
        XCTAssertTrue(app.buttons["layout.library"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons["layout.library"].label, "片库切换到网格")
        press(.down)
        reachLayout("library")
        press(.left, .left, .left, .select)
        XCTAssertTrue(app.buttons["4K"].isSelected)
        reachLayout("library")
        press(.select)
        XCTAssertEqual(app.buttons["layout.library"].label, "片库切换到列表")
        XCTAssertTrue(app.buttons["4K"].isSelected)
    }

    func testLibraryPicksOmitLibraryStatus() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_PICKS"] = "1"
        start()
        let featured = app.buttons["home.featured"].label
        XCTAssertTrue(featured.contains("片库精选"))
        XCTAssertFalse(featured.contains("已入库"), featured)
        let poster = app.buttons["poster.picks.TV:902"]
        XCTAssertTrue(poster.waitForExistence(timeout: 4))
        XCTAssertFalse(poster.label.contains("已入库"), poster.label)
        capture("picks-posters")
        press(.down, .down)
        check("layout.home.picks")
        press(.select, .down)
        checkExpanded("home.picks.MOV:901")
        for id in ["home.picks.MOV:901", "home.picks.TV:902"] {
            let row = app.buttons[id]
            XCTAssertTrue(row.exists)
            XCTAssertFalse(row.label.contains("已入库"), row.label)
        }
        capture("picks-list")
    }

    func testHomeList() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_EXTRA_SHELF"] = "1"
        start()
        press(.down, .down)
        check("layout.home.recent")
        press(.select, .down)
        checkExpanded("home.recent.MOV:901")
        press(.down)
        checkExpanded("home.recent.TV:902")
        capture("23-discover")
        // Shelves below a long list are created lazily. Reach them using the remote.
        press(.down, .down, .down, .down, .down)
        check("layout.home.saved")
        XCTAssertEqual(app.buttons["layout.home.saved"].label, "我的收藏切换到列表")
        press(.up, .up, .up, .up, .up, .up, .up)
        check("layout.home.recent")
        press(.select)
        XCTAssertTrue(app.buttons["layout.home.recent"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons["layout.home.recent"].label, "最近入库切换到列表")
        XCUIRemote.shared.press(.select, forDuration: 1)
        let menuItem = app.descendants(matching: .any)["首页全部使用列表"]
        XCTAssertTrue(menuItem.waitForExistence(timeout: 3), app.debugDescription)
        press(.select)
        XCTAssertEqual(app.buttons["layout.home.recent"].label, "最近入库切换到海报墙")
        let saved = app.buttons["layout.home.saved"]
        for _ in 0..<9 {
            if saved.exists && saved.hasFocus { break }
            press(.down)
        }
        check("layout.home.saved")
        XCTAssertEqual(app.buttons["layout.home.saved"].label, "我的收藏切换到海报墙")
    }

    func testLongListNavigation() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_LONG_LIST"] = "1"
        start(readOnly: true)
        press(.down)
        if app.buttons["刷新"].hasFocus { press(.left) }
        check("layout.library")
        press(.select, .down)
        checkExpanded("library.MOV:901")
        for _ in 0..<9 { press(.down) }
        checkExpanded("library.MOV:910")
        press(.up)
        checkExpanded("library.MOV:909")
        XCTAssertFalse(app.buttons["tab.搜索"].exists)
    }

    func testResumeProgressAndPosterFocus() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_RESUME"] = "1"
        start()
        press(.down, .down)
        check("layout.home.continue")
        press(.down)
        check("resume.MOV:901")
        XCTAssertTrue(app.buttons["resume.MOV:901"].label.contains("已看 48%"))
        capture("31-resume")
        press(.down)
        check("layout.home.recent")
        press(.down)
        let recent = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'poster.recent.'"))
        XCTAssertTrue(recent.firstMatch.waitForExistence(timeout: 4))
        let selected = recent.allElementsBoundByIndex.first { $0.hasFocus }
        XCTAssertNotNil(selected, app.debugDescription)
        capture("32-posters")
    }

    func testSearchList() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .select, .down, .select)
        app.typeText("Line\n")
        XCTAssertTrue(app.staticTexts["我的片库"].waitForExistence(timeout: 6))
        if app.keyboards.firstMatch.exists { press(.menu) }
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        press(.down)
        reachLayout("search")
        press(.select, .down)
        checkExpanded("result.片库.MOV:901")
        XCTAssertTrue(app.buttons["result.片库.MOV:901"].label.contains("已入库"))
        capture("24-search")
        press(.down)
        checkExpanded("result.片库.TV:902")
        press(.up, .up)
        reachLayout("search")
        press(.select)
        XCTAssertTrue(app.buttons["result.片库.MOV:901"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.textFields["query"].value as? String, "Line")
    }

    func testLibraryAndSubtitles() {
        start()
        check("tab.发现")
        capture("01-home")
        press(.right, .right, .right, .select)
        XCTAssertTrue(app.buttons["library.MOV:901"].waitForExistence(timeout: 4))
        capture("02-library")
        press(.down, .down, .left, .left, .left)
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
        capture("05-subtitles")
        press(.select)
        check("subtitle.save")
        capture("06-save")
        press(.select)
        XCTAssertTrue(app.staticTexts["时间轴已匹配"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["简体中文 · 外挂 · OpenSubtitles"].exists)
        capture("11-saved")
        press(.menu)
        check("detail.subtitles")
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
        press(.select)
        XCTAssertTrue(app.buttons["transfer.toggle"].waitForExistence(timeout: 4), app.debugDescription)
        capture("08-activity")
        press(.down)
        check("activity.section.downloads")
    }

    private func openInbox() {
        app.launchEnvironment["ROW9_TV_ACTIVITY"] = "1"
        start()
        press(.right, .right, .right, .right, .select)
        XCTAssertTrue(app.buttons["activity.r:MOV:905:0"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["activity.a:12"].exists)
        XCTAssertTrue(app.buttons["activity.a:88"].exists)
    }

    func testActivitySections() {
        openInbox()
        capture("activity-recent")
        press(.down)
        check("activity.section.recent")
        press(.down)
        check("activity.r:MOV:905:0")
        press(.down)
        check("activity.a:12")
        XCTAssertTrue(app.buttons["activity.mark"].label.contains("标为已读"))
        capture("activity-ready")
        press(.down)
        check("activity.a:88")
        XCTAssertTrue(app.buttons["activity.transfer"].waitForExistence(timeout: 3))
        press(.down, .down, .down)
        check("activity.more")
        press(.select)
        check("activity.a:11")
        XCTAssertTrue(app.buttons["activity.a:88"].exists)
    }

    func testActivityQueueAndIssues() {
        openInbox()
        press(.down)
        check("activity.section.recent")
        press(.right, .select)
        check("activity.section.downloads")
        XCTAssertTrue(app.buttons["transfer.toggle"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["activity.a:12"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["activity.archive"].exists)
        capture("activity-downloads")
        press(.right, .select)
        check("activity.section.issues")
        XCTAssertTrue(app.buttons["activity.a:18"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["activity.f:77"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["transfer.toggle"].exists)
        capture("activity-issues")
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
        press(.right, .right, .select)
        XCTAssertTrue(app.descendants(matching: .any)["做种"].waitForExistence(timeout: 3), app.debugDescription)
        press(.down, .select)
        XCTAssertTrue(app.buttons["activity.q:seed-1"].waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertFalse(app.buttons["transfer.toggle"].exists)
        press(.select, .down, .down, .select)
        XCTAssertTrue(app.buttons["activity.h:history"].waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(app.buttons["activity.h:history"].label.contains("任务记录示例"))
        XCTAssertFalse(app.buttons["transfer.toggle"].exists)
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
        capture("13-episode")
        press(.select)
        check("player.detail")
        XCTAssertTrue(app.buttons["player.play"].exists)
        capture("14-player-episode")
        press(.menu)
        check("detail.player")
        press(.menu)
        check("event.TV:902")
    }

    func testKeyboardSearch() {
        start()
        press(.right, .select, .down, .select)
        app.typeText("Spring\n")
        XCTAssertTrue(app.staticTexts["我的片库"].waitForExistence(timeout: 6), app.debugDescription)
        if app.keyboards.firstMatch.exists { press(.menu) }
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(app.buttons["result.片库.MOV:901"].waitForExistence(timeout: 4))
        press(.down, .down)
        check("result.片库.MOV:901")
        capture("12-search")
        press(.select)
        check("detail.player")
    }

    func testSearchAndCalendarRetention() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        app.launchEnvironment["ROW9_TV_LONG_LIST"] = "1"
        start()
        press(.right, .select, .down, .select)
        app.typeText("Line\n")
        XCTAssertTrue(app.staticTexts["我的片库"].waitForExistence(timeout: 6))
        if app.keyboards.firstMatch.exists { press(.menu) }
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        press(.down)
        reachLayout("search")
        press(.left)
        check("search.type.TV")
        press(.select)
        XCTAssertTrue(app.buttons["result.片库.TV:902"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["result.片库.MOV:901"].exists)
        capture("41-filter")
        press(.down, .menu)
        check("search.scope.all")
        press(.right, .select, .down)
        check("result.片库.TV:902")
        press(.menu)
        check("search.scope.片库")
        press(.up, .up)
        press(.left, .left, .left, .left, .left, .left, .right, .right)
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
        for _ in 0..<6 where !app.buttons["tab.搜索"].hasFocus { press(.left) }
        check("tab.搜索")
        press(.select)
        XCTAssertEqual(app.textFields["query"].value as? String, "Line")
        XCTAssertTrue(app.buttons["search.type.TV"].isSelected)
        XCTAssertTrue(app.buttons["search.scope.片库"].isSelected)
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

    func testSearchRetryKeepsEarlierPages() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .select, .down, .select)
        app.typeText("Pages\n")
        XCTAssertTrue(app.buttons["result.片库.MOV:901"].waitForExistence(timeout: 6), app.debugDescription)
        if app.keyboards.firstMatch.exists { press(.menu) }
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        press(.down, .down)
        check("result.片库.MOV:901")
        press(.down)
        check("search.all.片库")
        press(.select)
        check("search.scope.片库")
        press(.down, .down)
        check("search.more.片库")
        press(.select)
        let more = app.buttons["search.more.片库"]
        XCTAssertTrue(more.wait(for: \.label, toEqual: "加载失败，重试本页", timeout: 4), app.debugDescription)
        check("search.more.片库")
        XCTAssertTrue(app.buttons["result.片库.MOV:901"].exists)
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
        XCTAssertFalse(app.buttons["credit.7001"].exists)
        XCTAssertTrue(app.staticTexts["林知夏"].firstMatch.exists || app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "林知夏")).firstMatch.exists)
        selectFiles(readOnly: true)
        press(.right)
        check("detail.subtitles")
        press(.select)
        XCTAssertTrue(app.staticTexts["管理字幕"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["subtitle.search"].exists)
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
        capture("25-login-qr")
        let offer = TVLoginOffer(server: try XCTUnwrap(ServerAddress.parse("https://row9.invalid")),
                                 username: "星河", ticket: String(repeating: "a", count: 64), remember: false)
        try await TVPairLink.send(offer, to: first)
        check("login.approve")
        XCTAssertFalse(app.buttons["home.featured"].exists)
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
        press(.down)
        check("login")
        press(.select)
        XCTAssertTrue(app.buttons["home.featured"].waitForExistence(timeout: 6), app.debugDescription)
        press(.right, .right, .right, .right, .right, .right)
        check("account")
        press(.select)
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

    func testInspectFiles() {
        openFeatured()
        selectFiles()
        capture("33-files")
        press(.select)
        check("inspector.subtitles")
        XCTAssertEqual(app.staticTexts["inspector.filename"].label, "Spring.Line.2160p.mkv")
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
    }

    func testFilmOverview() {
        openFeatured()
        let views = app.descendants(matching: .any)
        for id in ["detail.release.数字发行", "detail.rating.imdb", "detail.rating.douban", "detail.rating.tmdb"] {
            XCTAssertTrue(views[id].waitForExistence(timeout: 3), id)
        }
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
        XCTAssertTrue(app.buttons["person.film.MOV:903"].waitForExistence(timeout: 4))
        capture("37-person")
        check("person.MOV")
        press(.right, .select, .down)
        check("person.film.TV:902")
        press(.select)
        XCTAssertTrue(app.staticTexts["S02E03"].waitForExistence(timeout: 4))
        press(.menu)
        check("person.film.TV:902")
        press(.menu)
        check("credit.7001")
        XCTAssertTrue(app.buttons["credit.7006"].exists)
    }

    func testFilmTasks() {
        openFeatured()
        press(.down, .down, .right)
        check("detail.tab.tasks")
        press(.select)
        XCTAssertTrue(app.buttons["task.12"].waitForExistence(timeout: 4))
        press(.down)
        check("task.12")
        capture("38-tasks")
        press(.down)
        if app.buttons["task.refresh"].hasFocus { press(.left) }
        check("task.more")
        press(.select)
        check("task.11")
        press(.select)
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

    func testMissingSubtitlesRefreshOnReturn() {
        app.launchEnvironment["ROW9_TV_TEST_ACCOUNT"] = UUID().uuidString
        start()
        press(.right, .right, .right, .select, .down)
        reachLayout("library")
        press(.left)
        check("缺中文字幕")
        press(.select)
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
        XCTAssertTrue(app.buttons["缺中文字幕"].isSelected)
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
        XCTAssertFalse(app.staticTexts["片库信息不完整，请稍后重新核对。"].exists)
        XCTAssertFalse(app.buttons["detail.subtitles"].exists)
    }

    private func openResources() {
        start()
        press(.down)
        check("home.featured")
        press(.select)
        check("detail.player")
        press(.right)
        check("detail.find")
        press(.select)
        check("resource.4")
    }

    func testPendingConfirmation() {
        app.launchEnvironment["ROW9_TV_PENDING"] = "1"
        openResources()
        press(.select)
        XCTAssertTrue(app.buttons["download.submit"].waitForExistence(timeout: 4))
        press(.down, .down, .select)
        check("download.verify")
        XCTAssertFalse(app.buttons["download.submit"].exists)
        capture("16-pending")
        press(.select)
        check("download.activity")
    }

    func testResourceSelection() {
        openResources()
        capture("09-release")
        press(.down)
        check("resource.5")
        XCTAssertTrue(app.staticTexts["Spring.Line.2160p.mkv"].exists)
        press(.up)
        check("resource.4")
        press(.select)
        XCTAssertTrue(app.buttons["download.submit"].waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Spring.Line.2160p.mkv"].exists, app.debugDescription)
        capture("10-confirmation")
        press(.down, .down)
        check("download.submit")
        press(.select)
        check("download.activity")
        press(.select)
        XCTAssertTrue(app.buttons["transfer.toggle"].waitForExistence(timeout: 4))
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
