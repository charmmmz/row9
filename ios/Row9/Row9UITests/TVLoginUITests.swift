import XCTest

@MainActor
final class TVLoginUITests: XCTestCase {
    #if targetEnvironment(simulator)
    private func openSettings(simulateScan: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["ROW9_UI_TESTING"] = "1"
        app.launchEnvironment["ROW9_TEST_OFFLINE"] = "1"
        if simulateScan { app.launchEnvironment["ROW9_TEST_TV_SCAN"] = "1" }
        app.launch()

        let profile = app.buttons["home.profile"]
        XCTAssertTrue(profile.waitForExistence(timeout: 8))
        profile.tap()
        let settings = app.buttons["workspace.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.buttons["settings.tvLogin"].waitForExistence(timeout: 5))
        return app
    }

    func testScannerUnavailableCanCancelFromSettingsAndAccount() {
        let app = openSettings()
        for fromAccount in [false, true] {
            if fromAccount {
                app.buttons["settings.ticket"].tap()
                XCTAssertTrue(app.buttons["断开连接"].waitForExistence(timeout: 5))
            }
            let entry = app.buttons["settings.tvLogin"]
            XCTAssertTrue(entry.waitForExistence(timeout: 5))
            XCTAssertEqual(app.buttons.matching(identifier: "settings.tvLogin").count, 1)
            XCTAssertEqual(entry.label, "扫码登录 Apple TV")
            XCTAssertLessThanOrEqual(entry.frame.width, 60)
            let close = app.buttons["settings.close"]
            XCTAssertLessThan(entry.frame.midX, close.frame.midX)
            XCTAssertEqual(entry.frame.midY, close.frame.midY, accuracy: 2)
            entry.tap()
            let unavailable = app.staticTexts["此设备不支持扫码"]
            XCTAssertTrue(unavailable.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["确认授权"].exists)
            app.buttons["取消"].tap()
            XCTAssertTrue(unavailable.waitForNonExistence(timeout: 5))
            XCTAssertTrue(entry.waitForExistence(timeout: 5))
        }
    }

    func testCardScanReviewAndRescan() {
        let app = openSettings(simulateScan: true)
        app.buttons["settings.tvLogin"].tap()
        let scan = app.buttons["tvLogin.simulatedCode"]
        XCTAssertTrue(scan.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["扫描电视上的 Row 9 登录二维码"].exists)
        XCTAssertFalse(app.buttons["确认授权"].exists)
        scan.tap()
        let code = app.staticTexts["tvLogin.code"]
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        XCTAssertEqual(code.label.split(separator: " ").count, 6)
        XCTAssertTrue(app.staticTexts["https://home.example.com:8443"].exists)
        XCTAssertTrue(app.buttons["确认授权"].isHittable)
        XCTAssertFalse(scan.exists)
        app.buttons["重新扫码"].tap()
        XCTAssertTrue(scan.waitForExistence(timeout: 5))
        XCTAssertFalse(code.exists)
        app.buttons["取消"].tap()
        XCTAssertTrue(scan.waitForNonExistence(timeout: 5))
    }
    #endif
}
