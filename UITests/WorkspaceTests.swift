import XCTest

final class WorkspaceTests: XCTestCase {
    @MainActor
    private func chineseApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-test-reset-session-lists"]
        return app
    }

    @MainActor
    func testAvatarStagePreviewAndCancel() {
        let app = chineseApp()
        app.launchEnvironment["DOCKLET_TEST_STATION"] = "avatar-preview-" + UUID().uuidString
        app.launchArguments.append("-test-remote-chat")
        app.launch()
        let row = app.descendants(matching: .any)["open-live/fixture"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        let edit = app.buttons["editConversationAvatar"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        edit.tap()

        let panda = app.buttons["avatarPortrait-0"].firstMatch
        XCTAssertTrue(panda.waitForExistence(timeout: 6))
        panda.tap()
        XCTAssertTrue(panda.wait(for: \.isSelected, toEqual: true, timeout: 3))
        let preview = app.descendants(matching: .any)["avatarPreview"].firstMatch
        XCTAssertTrue(preview.wait(for: \.label, toEqual: "大熊猫", timeout: 3))
        capture("AvatarGallery")

        app.segmentedControls["avatarTabs"].buttons["养成"].tap()
        let finalStage = app.buttons["avatarStage-4"].firstMatch
        XCTAssertTrue(finalStage.waitForExistence(timeout: 3))
        finalStage.tap()
        XCTAssertEqual(preview.value as? String, "神话期")
        capture("AvatarGrowthPreview")
        app.buttons["avatarCurrentStage"].tap()
        XCTAssertEqual(preview.value as? String, "幼生期")
        app.buttons["cancelAvatar"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(preview.wait(for: \.label, toEqual: "机器人", timeout: 5))
        app.buttons["cancelAvatar"].tap()
    }

    @MainActor
    func testTerminalTabs() {
        let app = chineseApp()
        app.launchArguments += ["-test-remote-chat", "-test-terminal"]
        app.launch()
        let row = app.descendants(matching: .any)["open-live/term"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(app.buttons["terminalKeyboard"].waitForExistence(timeout: 5))
        app.buttons["terminalLarger"].tap()
        app.buttons["newTerminal"].tap()
        let created = app.buttons["terminalTab-newterm"]
        XCTAssertTrue(created.waitForExistence(timeout: 5))
        XCTAssertTrue(created.isSelected)
        let original = app.buttons["terminalTab-term"]
        original.tap()
        XCTAssertTrue(original.wait(for: \.isSelected, toEqual: true, timeout: 5))
    }

    @MainActor
    func testDesktopRequiresExplicitMode() {
        let app = chineseApp()
        app.launchArguments.append("-test-remote-chat")
        app.launch()
        let row = app.descendants(matching: .any)["open-live/fixture"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        XCTAssertTrue(app.buttons["pendingRequest"].firstMatch.waitForExistence(timeout: 12))
        app.buttons["chatMenu"].firstMatch.tap()
        app.buttons["openDesktop"].firstMatch.tap()
        XCTAssertTrue(app.buttons["desktopViewOnly"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["desktopInteract"].exists)
        app.buttons["desktopClose"].tap()
        XCTAssertTrue(app.buttons["pendingRequest"].firstMatch.waitForExistence(timeout: 6))
    }

    @MainActor
    func testWorkspaceInspector() throws {
        let app = chineseApp()
        app.launchArguments.append("-test-remote-chat")
        app.launch()
        let row = app.descendants(matching: .any)["open-live/fixture"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        XCTAssertTrue(app.buttons["pendingRequest"].firstMatch.waitForExistence(timeout: 12))
        try XCTSkipIf(app.frame.width < 768, "检查器快捷入口只在宽屏显示")
        let inspect = app.buttons["workspaceInspector"].firstMatch
        XCTAssertTrue(inspect.waitForExistence(timeout: 8))
        inspect.tap()
        let file = app.buttons["changedFile-Conversation.swift"].firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 10))
        capture("WorkspaceInspector")
        file.tap()
        let draft = app.descendants(matching: .any)["remoteDraft"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        let removeFile = app.buttons["removeFile-Conversation.swift"].firstMatch
        XCTAssertTrue(removeFile.waitForExistence(timeout: 5))
        let preview = app.buttons["previewFile-Conversation.swift"].firstMatch
        for _ in 0..<2 {
            XCTAssertTrue(preview.waitForExistence(timeout: 5))
            preview.tap()
            XCTAssertTrue(app.buttons["savePreviewFile"].firstMatch.waitForExistence(timeout: 8))
            let close = app.buttons["closePreview"].firstMatch
            close.tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 5))
            XCTAssertTrue(removeFile.exists)
        }
    }

    @MainActor
    func testConversationAttachments() {
        let app = chineseApp()
        app.launchArguments.append("-test-remote-chat")
        app.launch()
        let row = app.descendants(matching: .any)["open-live/fixture"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        XCTAssertTrue(app.buttons["inlinePreview"].firstMatch.waitForExistence(timeout: 15))
        app.buttons["chatMenu"].firstMatch.tap()
        app.buttons["openTransfers"].firstMatch.tap()
        let file = app.buttons["attachment-layout"].firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 6))
        let batch = app.buttons["batchDownload"].firstMatch
        XCTAssertTrue(batch.waitForExistence(timeout: 5))
        let search = app.textFields["transferSearch"].firstMatch
        search.tap()
        search.typeText("missing")
        XCTAssertTrue(file.waitForNonExistence(timeout: 5))
        XCTAssertTrue(batch.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testPreviewReturnsToFilteredTransfers() {
        let app = chineseApp()
        app.launchArguments.append("-test-remote-chat")
        app.launch()
        let row = app.descendants(matching: .any)["open-live/fixture"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        let thumbnail = app.buttons["inlinePreview"].firstMatch
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 15))
        let close = app.buttons["closePreview"]
        func checkFile() {
            XCTAssertTrue(app.buttons["savePreviewFile"].firstMatch.waitForExistence(timeout: 8))
            XCTAssertTrue(app.buttons["openPreviewFile"].firstMatch.exists)
            XCTAssertEqual(close.count, 1)
            close.firstMatch.tap()
            XCTAssertTrue(close.firstMatch.waitForNonExistence(timeout: 5))
        }
        thumbnail.tap()
        checkFile()
        app.buttons["chatMenu"].firstMatch.tap()
        app.buttons["openTransfers"].firstMatch.tap()
        let search = app.textFields["transferSearch"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 6))
        search.tap()
        search.typeText("png")
        let file = app.buttons["attachment-layout"].firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 5))
        file.tap()
        checkFile()
        XCTAssertTrue(file.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "png")
        XCTAssertTrue(app.buttons["closeTools"].firstMatch.exists)
    }

    @MainActor
    func testArchiveAndRestore() {
        let app = chineseApp()
        openDemo(app)
        let row = app.descendants(matching: .any)["recovery"].firstMatch
        let scope = app.buttons["archiveScope"].firstMatch
        let action = app.descendants(matching: .any)["archive-recovery"].firstMatch
        for step in 0..<2 {
            XCTAssertTrue(row.waitForExistence(timeout: 12))
            row.press(forDuration: 1)
            XCTAssertTrue(action.waitForExistence(timeout: 5))
            action.tap()
            XCTAssertTrue(row.waitForNonExistence(timeout: 5))
            if step == 0 {
                app.terminate()
                openDemo(app)
                XCTAssertTrue(scope.waitForExistence(timeout: 12))
                XCTAssertFalse(row.exists)
            }
            scope.tap()
        }
        XCTAssertTrue(row.waitForExistence(timeout: 6))
    }

    @MainActor
    func testDraftSurvivesRelaunch() {
        let app = chineseApp()
        openDemo(app)
        let row = app.descendants(matching: .any)["layout"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 12))
        capture("Workspace")
        row.tap()
        let draft = app.descendants(matching: .any)["draft"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 6))
        capture("Conversation")
        let copy = app.buttons["copyCode"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        copy.tap()
        XCTAssertEqual(copy.label, "已复制")
        draft.tap()
        draft.typeText("hello")
        app.terminate()
        openDemo(app)
        if !draft.waitForExistence(timeout: 3) {
            row.tap()
        }
        XCTAssertTrue(draft.waitForExistence(timeout: 6))
        XCTAssertEqual(draft.value as? String, "hello")
        let quote = app.buttons["quote-layout.prompt"]
        XCTAssertTrue(quote.waitForExistence(timeout: 8))
        quote.tap()
        let remove = app.buttons["removeQuote"]
        XCTAssertTrue(remove.waitForExistence(timeout: 8))
        remove.tap()
        XCTAssertEqual(draft.value as? String, "hello")
    }

    @MainActor
    func testHistoryGroupsAndSharedTitle() {
        let app = chineseApp()
        app.launchArguments.append("-test-remote-chat")
        app.launch()
        let history = app.segmentedControls["sessionScope"].buttons["历史"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 15))
        history.tap()
        let main = app.buttons["open-history/Codex/thread"].firstMatch
        let branch = app.buttons["open-history/Codex/branch"].firstMatch
        let child = app.buttons["open-history/Codex/sub"].firstMatch
        let related = app.buttons["related-history/Codex/thread"].firstMatch
        XCTAssertTrue(main.waitForExistence(timeout: 12))
        XCTAssertTrue(related.waitForExistence(timeout: 8))
        XCTAssertFalse(branch.exists)
        XCTAssertFalse(child.exists)
        XCTAssertFalse(main.frame.intersects(related.frame))
        capture("History")
        related.tap()
        XCTAssertTrue(branch.waitForExistence(timeout: 8))
        XCTAssertTrue(child.waitForExistence(timeout: 8))
        capture("RelatedSessions")
        child.tap()
        XCTAssertTrue(app.buttons["searchMessages"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["remoteSend"].exists)
    }

    @MainActor
    func testRemoteChatApproval() {
        let app = chineseApp()
        app.launchArguments.append("-test-remote-chat")
        app.launch()
        let row = app.descendants(matching: .any)["open-live/fixture"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        let request = app.buttons["pendingRequest"].firstMatch
        XCTAssertTrue(request.waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["remoteSend"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["inlinePreview"].firstMatch.waitForExistence(timeout: 15))
        let jump = app.buttons["jumpToLatest"].firstMatch
        if jump.exists {
            XCTAssertFalse(jump.frame.intersects(request.frame))
            XCTAssertFalse(jump.frame.intersects(app.buttons["remoteSend"].firstMatch.frame))
        }
        XCTAssertTrue(app.buttons["pendingRequest"].firstMatch.waitForExistence(timeout: 12))
        app.buttons["pendingRequest"].firstMatch.tap()
        let deny = app.buttons["approval-decline"].firstMatch
        let input = app.descendants(matching: .any)["remoteDraft"].firstMatch
        XCTAssertTrue(deny.waitForExistence(timeout: 10))
        if input.isHittable { XCTAssertFalse(input.frame.intersects(deny.frame)) }
        XCTAssertTrue(deny.isHittable)
        capture("Approval")
        let expand = app.buttons["expandApprovalCommand"].firstMatch
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        expand.tap()
        let closePreview = app.buttons["closePreview"].firstMatch
        XCTAssertTrue(closePreview.waitForExistence(timeout: 5))
        closePreview.tap()
        XCTAssertTrue(closePreview.waitForNonExistence(timeout: 5))
        XCTAssertTrue(deny.exists)
        app.buttons["closeTools"].firstMatch.tap()
        XCTAssertTrue(deny.waitForNonExistence(timeout: 8))
        capture("RemoteChat")
        request.tap()
        XCTAssertTrue(deny.waitForExistence(timeout: 10))
        deny.tap()
        XCTAssertTrue(request.waitForNonExistence(timeout: 15))
        XCTAssertFalse(app.buttons["conversationSummary"].exists)
    }

    @MainActor
    func testApprovalDoesNotSendOrEraseTheDraft() {
        let app = chineseApp()
        app.launchArguments += ["-test-remote-chat", "-test-terminal"]
        app.launch()
        let row = app.descendants(matching: .any)["open-live/fixture"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        XCTAssertTrue(app.buttons["pendingRequest"].firstMatch.waitForExistence(timeout: 12))
        let deny = app.buttons["approval-decline"].firstMatch
        let input = app.descendants(matching: .any)["remoteDraft"].firstMatch
        let send = app.buttons["remoteSend"].firstMatch
        input.tap()
        input.typeText("314")
        XCTAssertFalse(send.isEnabled)
        app.buttons["pendingRequest"].firstMatch.tap()
        XCTAssertTrue(deny.waitForExistence(timeout: 12))
        XCTAssertTrue(deny.isHittable)
        deny.tap()
        XCTAssertTrue(deny.waitForNonExistence(timeout: 5))
        XCTAssertTrue(send.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(input.value as? String, "314")
    }

    @MainActor
    func testQueueGesturePreservesDraftWhenCancelled() {
        let app = chineseApp()
        app.launchArguments += ["-test-remote-chat", "-test-queue"]
        app.launch()
        let row = app.descendants(matching: .any)["open-live/fixture"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        let stop = app.buttons["remoteStop"].firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 12))
        let input = app.descendants(matching: .any)["remoteDraft"].firstMatch
        let send = app.buttons["remoteSend"].firstMatch
        let queued = app.descendants(matching: .any)["queuedInput"].firstMatch
        input.tap()
        input.typeText("101")
        XCTAssertTrue(send.waitForExistence(timeout: 6))
        XCTAssertFalse(stop.frame.intersects(send.frame))
        send.tap()
        XCTAssertTrue(send.waitForNonExistence(timeout: 5))
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        XCTAssertFalse(queued.exists)
        input.tap()
        input.typeText("202")
        XCTAssertTrue(send.waitForExistence(timeout: 6))
        send.press(forDuration: 0.35)
        XCTAssertEqual(input.value as? String, "202")
        XCTAssertFalse(queued.exists)
        send.press(forDuration: 1)
        XCTAssertTrue(queued.waitForExistence(timeout: 6))
        XCTAssertFalse(send.exists)
        XCTAssertTrue(stop.exists)
        capture("QueuedInput")
    }

    @MainActor
    func testModelAndReasoning() {
        let app = chineseApp()
        app.launchArguments.append("-test-remote-chat")
        app.launch()
        let row = app.descendants(matching: .any)["open-live/fixture"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        XCTAssertTrue(app.buttons["pendingRequest"].firstMatch.waitForExistence(timeout: 12))
        app.buttons["pendingRequest"].firstMatch.tap()
        let deny = app.buttons["approval-decline"].firstMatch
        XCTAssertTrue(deny.waitForExistence(timeout: 12))
        deny.tap()
        XCTAssertTrue(deny.waitForNonExistence(timeout: 15))
        let input = app.descendants(matching: .any)["remoteDraft"].firstMatch
        let model = app.buttons["modelSettings"].firstMatch
        let send = app.buttons["remoteSend"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        XCTAssertFalse(model.exists)
        XCTAssertEqual(input.frame.midY, send.frame.midY, accuracy: 3)
        input.tap()
        XCTAssertTrue(model.waitForExistence(timeout: 12))
        input.typeText("保留草稿")
        XCTAssertLessThanOrEqual(input.frame.maxY, send.frame.minY + 1)
        XCTAssertEqual(model.frame.midY, send.frame.midY, accuracy: 3)
        XCTAssertEqual(model.frame.width, 48, accuracy: 1)
        XCTAssertLessThanOrEqual(model.frame.maxX, send.frame.minX)
        XCTAssertTrue((model.value as? String)?.contains("18%") == true)
        capture("ModelBar")
        model.tap()
        let picker = app.buttons["modelPicker"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 15))
        let slider = app.descendants(matching: .any)["reasoningSlider"].firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 12))
        capture("ModelSettings")
        let low = app.buttons["reasoning-low"].firstMatch
        XCTAssertTrue(low.waitForExistence(timeout: 10))
        low.tap()
        let light = NSPredicate(format: "value == %@", "轻量")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "reasoningSlider")
            .matching(light).firstMatch.waitForExistence(timeout: 10))
        picker.tap()
        let filter = app.textFields["modelSearch"].firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 8))
        filter.tap()
        filter.typeText("fast")
        XCTAssertTrue(app.buttons["model-standard"].firstMatch.waitForNonExistence(timeout: 8))
        let fast = app.buttons["model-fast"].firstMatch
        XCTAssertTrue(fast.waitForExistence(timeout: 12))
        fast.tap()
        XCTAssertTrue(slider.waitForExistence(timeout: 12))
        let origin = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.50))
        let end = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.50))
        origin.press(forDuration: 0.2, thenDragTo: end)
        let deep = NSPredicate(format: "value == %@", "深入")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "reasoningSlider")
            .matching(deep).firstMatch.waitForExistence(timeout: 10))
        capture("HighReasoning")
        let close = app.buttons["closeTools"].firstMatch
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 15))
        XCTAssertTrue(model.waitForExistence(timeout: 12))
        let label = model.label
        XCTAssertTrue(label.contains("快速模型") && label.contains("深入"), label)
        XCTAssertTrue((model.value as? String)?.contains("62%") == true)
    }

    @MainActor
    private func openDemo(_ app: XCUIApplication) {
        app.launch()
        app.launchArguments.removeAll { $0 == "-test-reset-session-lists" }
        let demo = app.buttons["openDemo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 12))
        demo.tap()
    }

    @MainActor
    func testRejectsInsecureRelay() {
        let app = chineseApp()
        app.launchArguments.append("-test-invalid-origin")
        app.launch()
        let address = app.textFields["relayAddress"]
        XCTAssertTrue(address.waitForExistence(timeout: 12))
        capture("Login")
        XCTAssertEqual(address.value as? String, "http://relay.invalid")
        app.buttons["githubLogin"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["loginError"].firstMatch
            .waitForExistence(timeout: 6))
    }

    @MainActor
    private func capture(_ name: String) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
