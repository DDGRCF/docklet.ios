import XCTest

final class GroupUITests: XCTestCase {
    @MainActor
    func testInviteAndInterject() {
        let app = XCUIApplication()
        app.launchArguments += ["-test-remote-chat", "-test-groups", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let groups = app.buttons["Agent 群聊"].firstMatch
        XCTAssertTrue(groups.waitForExistence(timeout: 10))
        groups.tap()
        let room = app.buttons["groupRow-fixture-group"].firstMatch
        XCTAssertTrue(room.waitForExistence(timeout: 5))
        room.tap()
        let invite = app.buttons["从已有会话邀请"].firstMatch
        XCTAssertTrue(invite.waitForExistence(timeout: 5))
        invite.tap()
        let choice = app.buttons["groupInvite-fixture-pi"].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        choice.tap()
        XCTAssertTrue(choice.wait(for: \.isSelected, toEqual: true, timeout: 3))
        app.buttons["完成"].firstMatch.tap()
        let draft = app.textViews["groupDraft"].firstMatch
        let send = app.buttons["groupSend"].firstMatch
        let stop = app.buttons["停止讨论"].firstMatch
        for message in ["@Piper plan", "@Pi update"] {
            XCTAssertTrue(draft.waitForExistence(timeout: 5))
            draft.tap()
            draft.typeText(message)
            XCTAssertTrue(send.waitForExistence(timeout: 5))
            send.tap()
            XCTAssertTrue(app.staticTexts[message].firstMatch.waitForExistence(timeout: 5))
            XCTAssertTrue(stop.waitForExistence(timeout: 5))
        }
        stop.tap()
        XCTAssertTrue(app.staticTexts["已停止讨论"].firstMatch.waitForExistence(timeout: 5))
    }
}
