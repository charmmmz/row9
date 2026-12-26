import XCTest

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
        XCTAssertTrue(button.waitForExistence(timeout: 4), "Missing \(id) \(app.debugDescription)", file: file, line: line)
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
        let viewport = app.scrollViews["films.scroll"].frame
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
        XCTAssertEqual(app.buttons["layout.home.saved"].label, "我的收藏切换到列表")
        capture("23-discover")
        press(.up, .up)
        check("layout.home.recent")
        press(.select)
        XCTAssertTrue(app.buttons["layout.home.recent"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons["layout.home.recent"].label, "最近入库切换到列表")
        XCUIRemote.shared.press(.select, forDuration: 1)
        let menuItem = app.descendants(matching: .any)["首页全部使用列表"]
        XCTAssertTrue(menuItem.waitForExistence(timeout: 3), app.debugDescription)
        press(.select)
        XCTAssertEqual(app.buttons["layout.home.recent"].label, "最近入库切换到海报墙")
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
        press(.down, .down)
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
        XCTAssertTrue(app.buttons["transfer.toggle"].waitForExistence(timeout: 4), app.debugDescription)
        capture("08-activity")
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
        press(.down)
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

    func testReadOnlyLibrary() {
        start(readOnly: true)
        check("tab.片库")
        for label in ["搜索", "动态", "日历", "发现"] { XCTAssertFalse(app.buttons["tab." + label].exists) }
        press(.down, .down, .left, .left, .left)
        check("library.MOV:901")
        press(.select)
        check("detail.player")
        XCTAssertFalse(app.buttons["detail.find"].exists)
        press(.down)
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

    func testManualConnectionAndLogout() {
        continueAfterFailure = false
        app.launchEnvironment["ROW9_UI_TESTING"] = "1"
        app.launchEnvironment["ROW9_TV_FIXTURE"] = "1"
        app.launchEnvironment["ROW9_TV_MANUAL_LOGIN"] = "1"
        app.launch()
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
        XCTAssertTrue(address.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertFalse(app.buttons["home.featured"].exists)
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
    }
}
