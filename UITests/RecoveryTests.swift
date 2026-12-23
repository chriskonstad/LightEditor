import XCTest

/// Recovering from failures: a save or a decode that fails, a bulk edit that fails,
/// reverting while a save runs, edits pasted with AI masks, and decodes a slider has
/// moved past. The failures are simulated by DEBUG launch hooks (`DebugAutomation`).
/// A shard of their own in scripts/test-ui.sh, beside the behavior tests.
@MainActor
final class RecoveryTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    /// A save that fails leaves the edit unsaved: "Save edit now" stays available and
    /// tries again. It used to count the edit as saved, so nothing tried again, and an
    /// undo back to it deleted its draft, the only copy.
    func testAFailedSaveCanBeTriedAgain() throws {
        let library = try launch(["-OpenAssetIndex", "0", "-SetParams", "light.exposure=0.5", "-FailSaves", "1"])
        waitForEditor()
        XCTAssertTrue(waitForValue(element("slider.light.exposure"), "+0.50"), "the launch arguments didn't set the exposure")
        let recipe = library.appending(path: ".raweditor/DSC04921.ARW.recipe.json")
        let saveNow = app.buttons["Save edit now"]

        element("editor.more").tap()
        XCTAssertTrue(saveNow.waitForExistence(timeout: 3), "no Save edit now")
        saveNow.tap()
        pause(1)
        XCTAssertTrue(waitForJobs(timeout: 180), "the save never ended")
        XCTAssertFalse(FileManager.default.fileExists(atPath: recipe.path), "the save that was meant to fail wrote anyway")

        element("editor.more").tap()
        XCTAssertTrue(saveNow.waitForExistence(timeout: 3))
        XCTAssertTrue(saveNow.isEnabled, "after the failed save, the edit counted as saved")
        saveNow.tap()
        pause(1)
        XCTAssertTrue(waitForJobs(timeout: 180), "the second save never ended")
        XCTAssertTrue(waitForFile(recipe, timeout: 30), "trying again didn't save the edit")
    }

    /// An AI mask that arrives by paste is computed for this photo. It used to wait,
    /// "Not analyzed yet", showing nothing in the preview while the saved image had it.
    func testAPastedAIMaskIsComputed() throws {
        _ = try launch(["-OpenAssetIndex", "0", "-ClearAIMaskCache", "YES", "-PasteAIMask", "sky", "-EditorTab", "masks"])
        waitForEditor()
        XCTAssertTrue(element("mask.part.Sky").waitForExistence(timeout: 20), "the pasted mask's part isn't shown")
        // Its status: "Analyzing…" while it runs, then nothing (found) or why not;
        // never stuck on "Not analyzed yet".
        let stuck = app.staticTexts["Not analyzed yet"]
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, stuck.exists { pause(0.5) }
        XCTAssertFalse(stuck.exists, "the pasted mask was never computed")
    }

    /// A Detail change whose decode fails keeps the photo open, with a note. It used to
    /// close the session ("Couldn't open photo"), and leaving then skipped the save.
    func testAFailedDetailDecodeKeepsEditing() throws {
        _ = try launch(["-OpenAssetIndex", "0", "-FailRedecodes", "YES", "-SetParams", "detail.noiseReduction=60"])
        waitForEditor()
        let note = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'show the Detail change'")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 30), "no note about the failed decode")
        pause(2)
        XCTAssertFalse(element("editor.retry").exists, "the editor gave up on the photo")
        XCTAssertTrue(exportButton().isEnabled, "the editor can't export any more")
    }

    /// Moving a Detail slider in steps, each step's decode replaces the last: at most
    /// the one rendering and the newest wait. They used to all render, side by side.
    func testSupersededDetailDecodesAreDropped() throws {
        // Fresh values, so no decode comes from an earlier run's cache.
        var values: [Int] = []
        while values.count < 6 { let value = Int.random(in: 1...99); if !values.contains(value) { values.append(value) } }
        _ = try launch([
            "-OpenAssetIndex", "0", "-SetParamsSteps", "detail.noiseReduction=" + values.map(String.init).joined(separator: ","),
            "-SetParamsStepDelay", "0.3",
        ])
        waitForEditor()
        let tray = element("jobTray")
        XCTAssertTrue(tray.waitForExistence(timeout: 15), "no jobs appeared")
        tray.tap()
        let running = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Cancel Re-decoding'"))
        var most = 0
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            most = max(most, running.count)
            pause(0.3)
        }
        XCTAssertGreaterThan(most, 0, "no re-decodes ran")
        XCTAssertLessThanOrEqual(most, 2, "\(most) re-decodes ran at once")
    }

    /// Reverting while the edit is still being saved wins: the save can't land after
    /// the revert and bring the edit back.
    func testRevertingWhileSavingSticks() throws {
        let library = try launch(["-OpenAssetIndex", "0", "-SetParams", "light.exposure=0.5", "-SaveThenRevert", "YES", "-ReopenEditor", "YES"])
        waitForEditor()
        // The full-size save takes several seconds; once it and the revert are done,
        // what's on disk is what stuck. (`-ReopenEditor` then opens the photo again.)
        pause(2)
        XCTAssertTrue(waitForJobs(timeout: 240), "the save and the revert never ended")
        let recipe = library.appending(path: ".raweditor/DSC04921.ARW.recipe.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: recipe.path), "the save landed after the revert")
        pause(3)
        waitForEditor()
        XCTAssertEqual(element("slider.light.exposure").value as? String, "0.00", "the reverted edit came back")
    }

    /// A bulk edit that fails leaves no stand-in thumbnails: they used to stay,
    /// showing a look that was never saved, until the next launch.
    func testAFailedBulkEditLeavesNoStandIns() throws {
        // The JPEG: its renders are quick, even with every simulator busy.
        _ = try launch(["-BulkApplyPreset", "Vivid", "-BulkAsset", "DSCF2763.jpg", "-FailSaves", "1"])
        XCTAssertTrue(element("library.photo.0").waitForExistence(timeout: 30), "the library didn't load")
        XCTAssertTrue(element("jobTray").waitForExistence(timeout: 60), "the bulk edit never started")
        XCTAssertTrue(waitForJobs(timeout: 180), "the bulk edit never ended")
        pause(1)
        // It failed at the save, so its stand-in (shown before the full render) was up.
        XCTAssertFalse(element("thumbnail.pending").exists, "the failed bulk edit's stand-in stayed")
        element("jobTray").tap()
        let failure = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'a test asked for this'")).firstMatch
        XCTAssertTrue(failure.waitForExistence(timeout: 5), "the bulk edit didn't fail at the save")
    }

    private func launch(_ arguments: [String]) throws -> URL {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = ["-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES"] + arguments
        app.launch()
        return library
    }

    private func waitForEditor() {
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120) || waitUntilEnabled("toolbar.export", timeout: 5), "the editor never finished decoding")
    }

    private func exportButton() -> XCUIElement {
        element("editor.export").exists ? element("editor.export") : element("toolbar.export")
    }

    /// Until no job runs: the tray's pill is gone, or no longer counts any.
    private func waitForJobs(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let tray = element("jobTray")
            if !tray.exists || !(tray.label.contains("running") || tray.label.contains("left")) { return true }
            pause(0.5)
        }
        return false
    }

    private func waitForValue(_ element: XCUIElement, _ value: String, timeout: TimeInterval = 20) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while element.value as? String != value, Date() < deadline { pause(0.5) }
        return element.value as? String == value
    }

    private func waitForFile(_ url: URL, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !FileManager.default.fileExists(atPath: url.path), Date() < deadline { pause(0.5) }
        return FileManager.default.fileExists(atPath: url.path)
    }

    // MARK: Helpers

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    private func waitUntilEnabled(_ id: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element(id).exists, element(id).isEnabled { return true }
            pause(0.5)
        }
        return false
    }
}
