import XCTest

final class DesktopSessionTests: XCTestCase {
    @MainActor func testAttachAndDetachWithoutSwitchingRuntime() {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                                "-test-remote-chat", "-test-desktop-sessions"]
        app.launch()
        let add = app.buttons["addSession"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let desktop = app.buttons["桌面会话"].firstMatch
        XCTAssertTrue(desktop.waitForExistence(timeout: 5))
        desktop.tap()
        let candidate = app.buttons["desktopOffer"].firstMatch
        XCTAssertTrue(candidate.waitForExistence(timeout: 5))
        candidate.tap()
        let attach = app.buttons["连接终端"].firstMatch
        XCTAssertTrue(attach.waitForExistence(timeout: 5))
        attach.tap()
        XCTAssertTrue(app.buttons["terminalKeyboard"].waitForExistence(timeout: 8))
        app.buttons["chatMenu"].firstMatch.tap()
        let detach = app.buttons["detachDesktop"].firstMatch
        XCTAssertTrue(detach.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["switchSessionMode"].exists)
        detach.tap()
        let confirm = app.buttons["confirmDetachDesktop"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["终端已结束"].firstMatch.waitForExistence(timeout: 5))
    }
}
