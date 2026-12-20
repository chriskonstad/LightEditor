import XCTest

/// Behavior checks that need the real app: things a unit test can't see, such as
/// text entry. Run by scripts/test-ui.sh on every device it tests.
@MainActor
final class EditorBehaviorTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    /// Every typed character lands in the watermark field and survives Return, which
    /// commits it as one undo step.
    func testTypingAWatermarkKeepsEveryCharacter() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAssetIndex", "0", "-EditorTab", "finish",
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120) || waitUntilEnabled("toolbar.export", timeout: 5), "the editor never finished decoding")
        XCTAssertTrue(reveal(element("toggle.watermark"), label: "Watermark"))
        element("toggle.watermark").tap()
        let field = element("watermark.text")
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
        field.typeText("Hello watermark")
        pause(1)
        XCTAssertEqual(field.value as? String, "Hello watermark")
        // Return commits it as one undo step; the text must survive that too.
        field.typeText("\n")
        pause(1)
        XCTAssertEqual(field.value as? String, "Hello watermark", "the watermark changed when committed")
    }

    /// The same in landscape on iPad, where the editor's controls are a side inspector.
    func testTypingAWatermarkInLandscape() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPhone is portrait-only") }
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        try testTypingAWatermarkKeepsEveryCharacter()
    }

    /// The border last used is offered as "Last used border" wherever there's none,
    /// e.g. after resetting it or on the next photo, and one tap brings it back.
    func testLastUsedBorderComesBack() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAssetIndex", "0", "-EditorTab", "finish", "-SetParams", "finish.border.width=6,finish.border.bottom=10",
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120) || waitUntilEnabled("toolbar.export", timeout: 5), "the editor never finished decoding")
        let width = element("slider.finish.border.width")
        let deadline = Date().addingTimeInterval(20)
        while width.value as? String != "+6", Date() < deadline { pause(0.5) }
        XCTAssertEqual(width.value as? String, "+6", "the launch arguments didn't set the border")
        let button = element("lastUsed.border")
        XCTAssertFalse(button.exists, "offered the border this photo already has")

        let reset = element("reset.finishing")
        XCTAssertTrue(reset.waitForExistence(timeout: 3), "no Reset for the border")
        reset.tap()
        if app.buttons["Reset to defaults"].waitForExistence(timeout: 1) { app.buttons["Reset to defaults"].tap() }
        pause(1)
        XCTAssertEqual(width.value as? String, "0")
        XCTAssertTrue(button.waitForExistence(timeout: 3), "no Last used border button after resetting it")
        button.tap()
        pause(1)
        XCTAssertEqual(width.value as? String, "+6")
        XCTAssertEqual(element("slider.finish.border.bottom").value as? String, "+10")
        XCTAssertFalse(button.exists, "still offered after applying it")
    }

    /// Single-tapping the photo hides all HUD for full-screen viewing; tapping again restores it.
    /// Undo and Redo controls are directly accessible on screen.
    func testFullScreenTapAndUndoRedoControls() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAssetIndex", "0", "-SetParams", "light.exposure=0.5",
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120) || waitUntilEnabled("toolbar.export", timeout: 5), "the editor never finished decoding")

        // Undo & Redo controls are directly reachable without opening a menu.
        let undo = element("editor.undo").exists ? element("editor.undo") : element("toolbar.undo")
        let redo = element("editor.redo").exists ? element("editor.redo") : element("toolbar.redo")
        XCTAssertTrue(undo.waitForExistence(timeout: 3), "Undo button missing")
        XCTAssertTrue(redo.waitForExistence(timeout: 3), "Redo button missing")
        if UIDevice.current.userInterfaceIdiom == .phone {
            // Issue #6: on iPhone, Undo sits directly left of Redo in the top bar,
            // not in the bottom bar.
            let export = element("editor.export")
            XCTAssertTrue(export.exists)
            XCTAssertLessThan(undo.frame.midY, export.frame.minY, "Undo should be in the top bar on iPhone, not the bottom bar")
            XCTAssertEqual(undo.frame.midY, redo.frame.midY, accuracy: 4, "Undo and Redo should sit on the same row in the top bar")
            XCTAssertLessThanOrEqual(undo.frame.maxX, redo.frame.minX + 4, "Undo should appear to the left of Redo")
            XCTAssertGreaterThanOrEqual(undo.frame.width, 43.5, "Undo hit target under 44 pt")
            XCTAssertGreaterThanOrEqual(redo.frame.width, 43.5, "Redo hit target under 44 pt")
        }
        XCTAssertTrue(undo.isEnabled, "Undo should be enabled after an edit")
        undo.tap()
        pause(0.6)
        XCTAssertTrue(redo.isEnabled, "Redo should enable after Undo")
        redo.tap()
        pause(0.6)

        // One tap on the photo hides all HUD; tapping again brings it back.
        let canvas = element("photoCanvas")
        XCTAssertTrue(canvas.waitForExistence(timeout: 3))
        let compare = element("compareToggle")
        XCTAssertTrue(compare.waitForExistence(timeout: 3))
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        pause(0.8)
        XCTAssertFalse(compare.exists, "HUD overlay should hide in full-screen mode")
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        pause(0.8)
        XCTAssertTrue(compare.waitForExistence(timeout: 3), "HUD overlay should return after second tap")
    }

    /// Watermark font choices and frame placement are available when a border is active.
    func testWatermarkFontAndFramePlacement() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAssetIndex", "0", "-EditorTab", "finish", "-SetParams", "finish.border.width=6,finish.border.bottom=12",
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120) || waitUntilEnabled("toolbar.export", timeout: 5), "the editor never finished decoding")
        XCTAssertTrue(reveal(element("toggle.watermark"), label: "Watermark"))
        element("toggle.watermark").tap()
        let field = element("watermark.text")
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        _ = app.keyboards.firstMatch.waitForExistence(timeout: 5)
        field.typeText("© Studio\n")
        pause(0.8)
        let serif = element("watermark.font.serif")
        XCTAssertTrue(serif.waitForExistence(timeout: 3), "watermark font picker missing")
        serif.tap()
        pause(0.4)
        let area = element("watermark.area")
        XCTAssertTrue(area.waitForExistence(timeout: 3), "Photo/Frame watermark placement picker missing")
        area.buttons["Frame"].tap()
        pause(0.4)
        XCTAssertTrue(area.buttons["Frame"].isSelected, "Frame placement should be selected")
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

    /// Brings `target` on screen by tapping its text label, which XCUITest scrolls
    /// into view first.
    private func reveal(_ target: XCUIElement, label: String) -> Bool {
        _ = target.waitForExistence(timeout: 2)
        if target.exists, target.isHittable { return true }
        let text = app.staticTexts[label].firstMatch
        if text.exists {
            text.tap()
            pause(0.6)
        }
        return target.exists && target.isHittable
    }
}
