import XCTest

@MainActor
final class LoginSmokeUITests: XCTestCase {
    func testOfflineLaunchCanRetryAndReturnToSavedServers() {
        let app = XCUIApplication()
        app.launchEnvironment["ROW9_UI_TESTING"] = "1"
        app.launchEnvironment["ROW9_TEST_OFFLINE"] = "1"
        app.launch()
        let title = app.staticTexts["无法连接服务器"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts.matching(identifier: "无法连接服务器").count, 1)
        XCTAssertFalse(app.staticTexts["暂无影片"].exists)
        app.buttons["重新连接"].tap()
        XCTAssertTrue(app.buttons["重新连接"].waitForExistence(timeout: 5))
        app.buttons["切换服务器"].tap()
        XCTAssertTrue(app.staticTexts["已保存的服务器"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "home.example.com")).firstMatch.exists)
    }

    func testSavedServerSelectionAndRemoval() {
        let app = XCUIApplication()
        app.launchEnvironment["ROW9_UI_TESTING"] = "1"
        app.launchEnvironment["ROW9_TEST_SAVED"] = "1"
        app.launchEnvironment["ROW9_TEST_NEARBY"] = "1"
        app.launch()

        let all = app.buttons["全部 2"]
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        all.tap()
        let studio = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "studio.example.com")).firstMatch
        XCTAssertTrue(studio.waitForExistence(timeout: 3))
        studio.tap()
        let username = app.textFields["Username"]
        XCTAssertTrue(username.waitForExistence(timeout: 3))
        XCTAssertEqual(username.value as? String, "Charm")
        XCTAssertFalse(app.buttons["Sign In"].isEnabled)
        app.buttons["返回"].tap()
        let manage = app.buttons["Manage.https://studio.example.com:8443"]
        XCTAssertTrue(manage.waitForExistence(timeout: 3))
        manage.tap()
        app.buttons["忘记这台服务器"].firstMatch.tap()
        app.alerts.buttons["忘记"].tap()
        XCTAssertTrue(manage.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Manage.https://home.example.com:8443"].exists)
    }

    func testFreshLaunchShowsLoginControls() {
        let app = XCUIApplication()
        app.launchEnvironment["ROW9_UI_TESTING"] = "1"
        app.launch()

        XCTAssertTrue(app.staticTexts["附近的 Row 9"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Row9.Ticket"].exists)
        app.buttons["手动输入地址"].tap()
        let address = app.textFields["Server URL"]
        XCTAssertTrue(address.waitForExistence(timeout: 3))
        address.tap()
        address.typeText("nas.example.com:8443")
        app.buttons["继续"].tap()
        XCTAssertTrue(app.textFields["Username"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "https://nas.example.com:8443")).firstMatch.exists)
        XCTAssertTrue(app.secureTextFields["Password"].exists)
        XCTAssertTrue(app.buttons["Sign In"].exists)
        XCTAssertFalse(app.buttons["Sign In"].isEnabled)
    }

    func testProjectionistTicketReturnsToLogin() {
        let app = XCUIApplication()
        app.launchEnvironment["ROW9_UI_TESTING"] = "1"
        app.launch()

        let ticket = app.buttons["Row9.Ticket"]
        XCTAssertTrue(ticket.waitForExistence(timeout: 5))
        ticket.tap()
        XCTAssertTrue(app.staticTexts["放映员 99"].waitForExistence(timeout: 3))
        app.buttons["关闭"].tap()
        XCTAssertTrue(app.buttons["手动输入地址"].waitForExistence(timeout: 3))
    }

    func testPasswordVisibilityKeepsTheLoginForm() {
        let app = XCUIApplication()
        app.launchEnvironment["ROW9_UI_TESTING"] = "1"
        app.launchEnvironment["ROW9_TEST_NEARBY"] = "1"
        app.launch()

        let nearby = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "客厅影院")).firstMatch
        XCTAssertTrue(nearby.waitForExistence(timeout: 5))
        nearby.tap()
        XCTAssertTrue(app.switches["保持登录"].waitForExistence(timeout: 3))
        let retained = app.staticTexts["仍保留服务器地址和用户名。"]
        XCTAssertFalse(retained.exists)
        XCTAssertTrue(app.staticTexts["HTTP 连接未加密，仅在可信网络下登录。"].exists)
        app.switches["保持登录"].firstMatch.tap()
        XCTAssertTrue(retained.waitForExistence(timeout: 3))
        let user = app.textFields["Username"]
        user.tap()
        user.typeText("Charm")
        let secure = app.secureTextFields["Password"]
        XCTAssertTrue(secure.waitForExistence(timeout: 5))
        secure.tap()
        secure.typeText("example")
        XCTAssertTrue(app.buttons["Sign In"].isEnabled)
        XCTAssertTrue(app.staticTexts["HTTP 连接未加密，仅在可信网络下登录。"].isHittable)
        app.buttons["显示密码"].tap()
        let visible = app.textFields["Password"]
        XCTAssertTrue(visible.waitForExistence(timeout: 3))
        XCTAssertEqual(visible.value as? String, "example")
        app.buttons["隐藏密码"].tap()
        XCTAssertTrue(secure.waitForExistence(timeout: 3))
        XCTAssertFalse(visible.exists)
    }
}
