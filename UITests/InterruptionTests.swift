import XCTest

/// What happens to an edit when the app is interrupted: sent to the background,
/// killed, warned about memory, or turned. Nothing the user did should be lost,
/// and the editor should carry on. Run by scripts/test-ui.sh and the checker run.
@MainActor
final class InterruptionTests: XCTestCase {
    private var app: XCUIApplication!
    private var library: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        library = FileManager.default.temporaryDirectory.appending(path: "interrupt-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
    }

    private func launch(reset: Bool, extra: [String] = []) {
        app = UITestConfig.makeApp()
        app.launchArguments = ["-FixtureLibrary", library.path, "-ApplePersistenceIgnoreState", "YES",
                               "-OpenAsset", "DSC04921.ARW", "-EditorTab", "light"]
            + (reset ? ["-ResetState", "YES"] : []) + extra
        app.launch()
        XCTAssertTrue(waitUntilEnabled(timeout: 120), "the editor never finished decoding")
    }

    /// The prompt offering a report after a crash, if it appears within `timeout`.
    private func crashPrompt(timeout: TimeInterval) -> XCUIElement? {
        let alert = app.alerts.firstMatch
        return alert.waitForExistence(timeout: timeout) && alert.buttons["Send Report…"].exists ? alert : nil
    }

    /// Killed in the foreground (how a crash, or iOS ending the app for its memory,
    /// looks): the next launch offers to report it, once. Killed in the background
    /// (the system does that all the time) it doesn't. UI tests suppress the prompt
    /// unless `-CrashPrompt YES`.
    func testAForegroundKillOffersAReportOnce() throws {
        let prompt = ["-CrashPrompt", "YES"]
        launch(reset: true, extra: prompt)
        pause(2)
        app.terminate()

        launch(reset: false, extra: prompt)
        let alert = try XCTUnwrap(crashPrompt(timeout: 15), "no report offered after a foreground kill")
        XCTAssertTrue(alert.buttons["Not Now"].exists)
        let title = alert.staticTexts.firstMatch.label
        XCTAssertTrue(["LightEditor Quit Unexpectedly", "LightEditor Ran Out of Memory"].contains(title), "unexpected title \(title)")
        alert.buttons["Send Report…"].tap()
        let text = element("feedback.text")
        XCTAssertTrue(text.waitForExistence(timeout: 10), "Send Report didn't open Report a Problem")
        let value = text.value as? String ?? ""
        XCTAssertTrue(value.hasPrefix("LightEditor quit unexpectedly") || value.hasPrefix("LightEditor ran out of memory"), "the report should start with how it quit, not \(value)")
        element("feedback.preview").tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'How it quit'")).firstMatch.waitForExistence(timeout: 5),
                      "the report should say how it quit")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'job started: Decoding'")).firstMatch.exists,
                      "the report should carry what the app did before it quit")
        app.navigationBars.buttons.firstMatch.tap()
        element("feedback.cancel").tap()

        // Offered once: after Cancel, a normal relaunch doesn't ask again.
        XCUIDevice.shared.press(.home)
        pause(2)
        app.terminate()
        launch(reset: false, extra: prompt)
        XCTAssertNil(crashPrompt(timeout: 5), "a report already offered, or a kill in the background, mustn't be offered")
    }

    private var exposure: XCUIElement { element("slider.light.exposure") }
    private var contrast: XCUIElement { element("slider.light.contrast") }

    /// Drags exposure up and returns the value it shows.
    private func raiseExposure() -> String? { raise(exposure) }

    /// Drags a slider up and returns the value it shows.
    private func raise(_ slider: XCUIElement) -> String? {
        XCTAssertTrue(slider.waitForExistence(timeout: 5), "no \(slider.identifier) slider")
        let before = slider.value as? String
        let start = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)),
                    withVelocity: .slow, thenHoldForDuration: 0.1)
        pause(1)
        let value = slider.value as? String
        XCTAssertNotEqual(value, before, "the drag didn't change \(slider.identifier)")
        return value
    }

    /// Background and back: the edit and the open photo are still there, and the
    /// editor still responds.
    func testBackgroundingKeepsTheEdit() throws {
        launch(reset: true)
        let value = raiseExposure()
        XCUIDevice.shared.press(.home)
        pause(2)
        app.activate()
        XCTAssertTrue(exposure.waitForExistence(timeout: 10), "the editor didn't come back")
        XCTAssertEqual(exposure.value as? String, value)
        XCTAssertTrue(waitUntilEnabled(timeout: 20), "the editor didn't recover after coming back")
        _ = raiseExposure()
    }

    /// Killed while in the background (the system does this to background apps):
    /// does not trigger safe mode, and the edit is back when the photo opens again.
    func testAnEditSurvivesTheAppBeingKilled() throws {
        launch(reset: true)
        let value = raiseExposure()
        // Drafts are written in the background within a moment of each change.
        pause(2)
        XCUIDevice.shared.press(.home)
        pause(2)
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(exposure.waitForExistence(timeout: 10))
        XCTAssertFalse(element("safeOpen.banner").exists, "killing a backgrounded app must not trigger safe mode")
        XCTAssertEqual(exposure.value as? String, value, "the edit was lost when the app was killed")
    }

    /// Killed hard while editing in the foreground (a crash): the photo reopens in safe
    /// mode showing the original with Restore and Discard actions; restoring re-arms the
    /// guard so a repeat crash returns to safe mode, and discarding clears it cleanly.
    func testForegroundCrashOpensInSafeModeWithRestoreAndDiscard() throws {
        launch(reset: true)
        let value = raiseExposure()
        // Let the draft flush before hard termination.
        pause(2)
        app.terminate()

        launch(reset: false)
        XCTAssertTrue(element("safeOpen.banner").waitForExistence(timeout: 10), "expected safe-open banner after foreground crash")
        XCTAssertTrue(exposure.waitForExistence(timeout: 10))
        XCTAssertEqual(exposure.value as? String, "0.00", "safe open must show original without edits applied")

        let restore = element("safeOpen.restore")
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        restore.tap()
        pause(1)
        XCTAssertFalse(element("safeOpen.banner").exists, "banner should dismiss after restoring edits")
        XCTAssertEqual(exposure.value as? String, value, "restoring should re-apply the edit")

        // Crash again after restoring: must re-enter safe mode (no crash loop).
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(element("safeOpen.banner").waitForExistence(timeout: 10), "repeat crash after restore must trigger safe mode again")

        let discard = element("safeOpen.discard")
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        discard.tap()
        pause(1)
        XCTAssertFalse(element("safeOpen.banner").exists, "banner should dismiss after discarding edits")
        XCTAssertEqual(exposure.value as? String, "0.00")

        // Next open has no edits and no banner.
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(exposure.waitForExistence(timeout: 10))
        XCTAssertFalse(element("safeOpen.banner").exists, "discarded photo should open normally")
        XCTAssertEqual(exposure.value as? String, "0.00")
    }

    /// Recovering from a crash can leave out the last thing done (the likeliest cause)
    /// and bring back everything before it, with its undo step.
    func testRestoringAfterACrashCanLeaveOutTheLastStep() throws {
        launch(reset: true)
        let exposureValue = raiseExposure()
        XCTAssertTrue(contrast.waitForExistence(timeout: 5), "no contrast slider")
        let contrastBefore = contrast.value as? String
        _ = raise(contrast)
        pause(2)
        app.terminate()

        launch(reset: false)
        XCTAssertTrue(element("safeOpen.banner").waitForExistence(timeout: 10), "expected safe-open banner after foreground crash")
        let newest = element("safeOpen.step.0")
        XCTAssertTrue(newest.waitForExistence(timeout: 5), "the banner should list the recovered steps, newest first")
        XCTAssertTrue(element("safeOpen.step.1").exists, "both changes should be listed")
        newest.tap()
        let restore = element("safeOpen.restore")
        XCTAssertEqual(restore.label, "Restore the rest")
        restore.tap()
        pause(1)
        XCTAssertFalse(element("safeOpen.banner").exists)
        XCTAssertEqual(exposure.value as? String, exposureValue, "the earlier change should come back")
        XCTAssertEqual(contrast.value as? String, contrastBefore, "the unticked change should stay out")
        let undo = element("editor.undo").exists ? element("editor.undo") : element("toolbar.undo")
        XCTAssertTrue(undo.exists && undo.isEnabled, "the restored change should be undoable")
    }

    /// A memory warning frees caches, not edits: the photo still shows, the edit
    /// stays, and the next change still renders.
    func testAMemoryWarningKeepsTheEdit() throws {
        launch(reset: true)
        let value = raiseExposure()
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName("com.chriskonstad.lighteditor.debug.memoryWarning" as CFString), nil, nil, true)
        pause(2)
        XCTAssertEqual(exposure.value as? String, value)
        XCTAssertTrue(waitUntilEnabled(timeout: 30), "the editor didn't recover from the memory warning")
        XCTAssertNotEqual(raiseExposure(), value, "the editor stopped responding after the memory warning")
    }

    /// Turning the iPhone or iPad mid-edit keeps the open photo, edit, undo history
    /// and active tab intact across both landscape sides and back to portrait.
    func testRotatingKeepsTheEdit() throws {
        launch(reset: true)
        let value = raiseExposure()
        let undoBefore = element("editor.undo").exists ? element("editor.undo") : element("toolbar.undo")
        XCTAssertTrue(undoBefore.waitForExistence(timeout: 5) && undoBefore.isEnabled, "Undo should be enabled before rotating")

        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        pause(2)
        XCTAssertTrue(exposure.waitForExistence(timeout: 10), "exposure slider disappeared in landscapeLeft")
        XCTAssertEqual(exposure.value as? String, value, "exposure changed in landscapeLeft")
        let undoLandscape = element("editor.undo").exists ? element("editor.undo") : element("toolbar.undo")
        XCTAssertTrue(undoLandscape.exists && undoLandscape.isEnabled, "Undo history was lost in landscapeLeft")

        XCUIDevice.shared.orientation = .landscapeRight
        pause(2)
        XCTAssertTrue(exposure.waitForExistence(timeout: 10), "exposure slider disappeared in landscapeRight")
        XCTAssertEqual(exposure.value as? String, value, "exposure changed in landscapeRight")

        XCUIDevice.shared.orientation = .portrait
        pause(2)
        XCTAssertTrue(exposure.waitForExistence(timeout: 10), "exposure slider disappeared back in portrait")
        XCTAssertEqual(exposure.value as? String, value, "exposure changed back in portrait")
    }

    // MARK: Helpers

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    private func waitUntilEnabled(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            for id in ["editor.export", "toolbar.export"] where element(id).exists && element(id).isEnabled { return true }
            pause(0.5)
        }
        return false
    }
}
