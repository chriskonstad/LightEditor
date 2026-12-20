import XCTest

/// Walks the main screens and audits each one: clipped text, touch targets under
/// 44 pt, content laid out past the window's sides, and Apple's accessibility audit.
/// Every screen is saved as a PNG under build/ui-screenshots/<device>/ for a look
/// after a UI change. Run with scripts/test-ui.sh (see docs/TESTING.md).
///
/// Both the default Dark interface and the opt-in Gray interface (`-interfaceTheme gray`)
/// are audited here.
@MainActor
final class ScreenAuditTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    func testScreensAtDefaultTextSize() throws {
        try walkScreens(contentSize: .large)
    }

    func testScreensInGrayInterface() throws {
        try walkScreens(contentSize: .large, interfaceTheme: "gray")
    }

    func testScreensAtLargestAccessibilityTextSize() throws {
        try walkScreens(contentSize: .accessibilityExtraExtraExtraLarge)
    }

    /// Both iPhone and iPad get a landscape pass.
    func testScreensInLandscape() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        try walkScreens(contentSize: .large, orientation: "landscape")
    }

    /// Runs the landscape screen walk in the Gray interface as well.
    func testScreensInLandscapeInGray() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        try walkScreens(contentSize: .large, orientation: "landscape", interfaceTheme: "gray")
    }

    /// Walks the editor with Accessibility › Button Shapes enabled (set by
    /// scripts/test-ui.sh on a 390 pt iPhone 12 Pro) to guard against issue #7's
    /// bar overflow and verify Undo/Redo placement in the top bar (issue #6).
    func testEditorWithButtonShapes() throws {
        try walkEditorWithButtonShapes(interfaceTheme: nil)
    }

    /// Runs the compact 390 pt Button Shapes editor audit in the Gray interface too.
    func testEditorWithButtonShapesInGray() throws {
        try walkEditorWithButtonShapes(interfaceTheme: "gray")
    }

    private func walkEditorWithButtonShapes(interfaceTheme: String?) throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Button Shapes editor audit targets iPhone") }
        let effectiveTheme = interfaceTheme ?? UITestConfig.interfaceTheme
        app = launch(contentSize: .large, interfaceTheme: effectiveTheme)
        let auditor = ScreenAuditor(app: app, contentSize: .large, orientation: "portrait-shapes", interfaceTheme: effectiveTheme)

        let firstPhoto = app.descendants(matching: .any)["library.photo.0"]
        XCTAssertTrue(firstPhoto.waitForExistence(timeout: 30), "the fixture library didn't load (\(UITestConfig.libraryPath))")
        firstPhoto.tap()
        XCTAssertTrue(waitUntilEnabled(["editor.export"], timeout: 120), "the editor never finished decoding")
        auditor.capture("editor")

        // Verify all editor chrome buttons stay inside the window with >= 44 pt hit targets,
        // and that Undo sits directly left of Redo in the top bar.
        let window = app.windows.firstMatch.frame
        for id in ["editor.back", "editor.undo", "editor.redo", "editor.more", "editor.copy", "editor.crop", "editor.retouch", "editor.export"] {
            let control = app.descendants(matching: .any)[id].firstMatch
            XCTAssertTrue(control.exists, "missing editor chrome control \(id)")
            XCTAssertGreaterThanOrEqual(control.frame.minX, window.minX - 1, "\(id) overflows left edge: \(control.frame)")
            XCTAssertLessThanOrEqual(control.frame.maxX, window.maxX + 1, "\(id) overflows right edge: \(control.frame) in \(window.width) pt window")
            XCTAssertGreaterThanOrEqual(control.frame.width, 43.5, "\(id) width under 44 pt: \(control.frame)")
            XCTAssertGreaterThanOrEqual(control.frame.height, 43.5, "\(id) height under 44 pt: \(control.frame)")
        }
        let undo = app.descendants(matching: .any)["editor.undo"].firstMatch
        let redo = app.descendants(matching: .any)["editor.redo"].firstMatch
        let export = app.descendants(matching: .any)["editor.export"].firstMatch
        XCTAssertLessThan(undo.frame.midY, export.frame.minY, "Undo must be in the top bar on iPhone")
        XCTAssertEqual(undo.frame.midY, redo.frame.midY, accuracy: 4, "Undo and Redo must align in the top bar")
        XCTAssertLessThanOrEqual(undo.frame.maxX, redo.frame.minX + 4, "Undo must sit left of Redo")

        let tabs = app.segmentedControls.firstMatch
        XCTAssertTrue(tabs.exists)
        XCTAssertGreaterThanOrEqual(tabs.frame.minX, window.minX - 1, "tab picker overflows left edge")
        XCTAssertLessThanOrEqual(tabs.frame.maxX, window.maxX + 1, "tab picker overflows right edge: \(tabs.frame) in \(window.width) pt window")

        for tab in ["Color", "Finish", "Masks"] {
            let segment = app.segmentedControls.buttons[tab].firstMatch
            guard segment.exists else { continue }
            segment.tap()
            auditor.capture("tab-\(tab.lowercased())")
        }
        if scrollPanel() {
            auditor.capture("tab-masks-scrolled")
        }
        if tap(["mask.create.Radial gradient", "Radial gradient"]) || tapScrollingTools("mask.create.Radial gradient") {
            auditor.capture("mask-radial")
        }
        if tap(["editor.crop", "Crop"]) {
            auditor.capture("crop")
            XCTAssertTrue(tapScrollingTools("crop.done"), "couldn't reach the crop tool's Done button")
        }
        if tap(["editor.retouch", "view.retouch"]) {
            auditor.capture("retouch")
            XCTAssertTrue(tapScrollingTools("retouch.done"), "couldn't reach the retouch tool's Done button")
        }

        // Regardless of baseline entries for pre-existing hit targets, zero off-screen
        // layout findings are ever allowed on the editor screens.
        let offscreen = auditor.findings.filter { $0.kind == .offscreen }
        XCTAssertTrue(
            offscreen.isEmpty,
            "Editor elements laid out off screen with Button Shapes on:\n" + offscreen.map(\.line).joined(separator: "\n")
        )
        auditor.finish()
    }

    // MARK: The walk

    private var app: XCUIApplication!

    private func launch(contentSize: ContentSize, interfaceTheme: String? = nil) -> XCUIApplication {
        // A fresh copy of the library for each test, so edits from one walk (the walk
        // adds a mask) don't change the next one's screens. APFS clones it instantly.
        let library = FileManager.default.temporaryDirectory.appending(path: "library-\(UUID().uuidString)")
        do {
            try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        } catch {
            XCTFail("Couldn't copy the fixture library from \(UITestConfig.libraryPath): \(error). Run scripts/test-ui.sh, which prepares it.")
        }
        let app = UITestConfig.makeApp()
        var args = [
            "-FixtureLibrary", library.path,
            "-UIPreferredContentSizeCategoryName", contentSize.rawValue,
            // No leftover state (drafts, clipboard, restored windows) from a previous run.
            "-ResetState", "YES",
            "-ApplePersistenceIgnoreState", "YES",
        ]
        if let theme = interfaceTheme ?? UITestConfig.interfaceTheme {
            args += ["-interfaceTheme", theme]
        }
        app.launchArguments = args
        app.launch()
        return app
    }

    private func walkScreens(contentSize: ContentSize, orientation: String = "portrait", interfaceTheme: String? = nil) throws {
        let effectiveTheme = interfaceTheme ?? UITestConfig.interfaceTheme
        app = launch(contentSize: contentSize, interfaceTheme: effectiveTheme)
        // Local network and other permission prompts.
        addUIInterruptionMonitor(withDescription: "System alert") { alert in
            for title in ["Don’t Allow", "Don't Allow", "OK"] where alert.buttons[title].exists {
                alert.buttons[title].tap()
                return true
            }
            return false
        }
        let auditor = ScreenAuditor(app: app, contentSize: contentSize, orientation: orientation, interfaceTheme: effectiveTheme)
        defer { auditor.finish() }

        // Library
        let firstPhoto = app.descendants(matching: .any)["library.photo.0"]
        XCTAssertTrue(firstPhoto.waitForExistence(timeout: 30), "the fixture library didn't load (\(UITestConfig.libraryPath))")
        auditor.capture("library")

        if tap(["library.settings"]) {
            auditor.capture("settings")
            if tap(["settings.report"]) {
                XCTAssertTrue(app.descendants(matching: .any)["feedback.text"].waitForExistence(timeout: 5), "Report a Problem didn't open")
                auditor.capture("feedback")
                // The send buttons enable once the logs are read.
                XCTAssertTrue(waitUntilEnabled(["feedback.email"], timeout: 20), "the send buttons never enabled")
                XCTAssertTrue(app.descendants(matching: .any)["feedback.github"].exists, "no GitHub option")
                tap(["feedback.cancel"])
                Thread.sleep(forTimeInterval: 0.5)
            }
            dismissSheet(["Done"])
        }
        if tap(["library.devices"]) {
            auditor.capture("devices")
            dismissSheet(["Done"])
        }

        // Editor
        firstPhoto.tap()
        XCTAssertTrue(waitUntilEnabled(["editor.export", "toolbar.export"], timeout: 120), "the editor never finished decoding")
        auditor.capture("editor")

        for tab in ["Presets", "Light", "Color", "Effects", "Detail", "Finish", "Masks"] {
            let segment = app.segmentedControls.buttons[tab].firstMatch
            guard segment.exists else { continue }
            segment.tap()
            auditor.capture("tab-\(tab.lowercased())")
            if tab == "Finish", tap(["toggle.watermark"]) {
                // The watermark's settings appear once it's on. Its text field takes
                // focus; type something and dismiss the keyboard before auditing.
                let field = app.descendants(matching: .any)["watermark.text"].firstMatch
                if field.waitForExistence(timeout: 2) {
                    field.tap()
                    // Typing before the keyboard has appeared drops keystrokes.
                    _ = app.keyboards.firstMatch.waitForExistence(timeout: 5)
                    field.typeText("Test watermark")
                    // In the iPad landscape inspector XCUITest sometimes loses keys while it
                    // scrolls the field into view; retype once. (Typing itself is checked
                    // in both orientations by EditorBehaviorTests.)
                    if field.value as? String != "Test watermark" {
                        field.doubleTap()
                        field.typeText(XCUIKeyboardKey.delete.rawValue + "Test watermark")
                    }
                    if field.value as? String != "Test watermark" {
                        print("UIAudit: the walk couldn't type the watermark (got \(field.value ?? "nil"))")
                    }
                    field.typeText("\n")
                    Thread.sleep(forTimeInterval: 0.8)
                }
                auditor.capture("tab-finish-watermark")
            }
            if scrollPanel() { auditor.capture("tab-\(tab.lowercased())-scrolled") }
            if tab == "Color" {
                // Color grading closes the Color tab, below the HSL mixer.
                let wheel = app.descendants(matching: .any)["wheel.open.shadows"].firstMatch
                for _ in 0..<4 where !(wheel.exists && wheel.isHittable) {
                    guard scrollPanel() else { break }
                }
                auditor.capture("tab-color-grading")
                if tap(["wheel.open.shadows"]) {
                    // One wheel open, with its Hue, Saturation and Luminance sliders.
                    Thread.sleep(forTimeInterval: 0.6)
                    auditor.capture("wheel-open")
                    _ = tap(["wheel.overview"])
                }
            }
        }

        // Still on Masks: make a radial mask, which shows its settings.
        if tap(["mask.create.Radial gradient", "Radial gradient"]) {
            auditor.capture("mask-radial")
            if scrollPanel() { auditor.capture("mask-radial-scrolled") }
            if tap(["mask.new"]) {
                auditor.capture("mask-new-menu", audit: false)
                dismissMenu()
            }
        }
        if tap(["editor.more"]) {
            auditor.capture("more-menu", audit: false)
            dismissMenu()
        }
        if tap(["editor.crop", "Crop"]) {
            auditor.capture("crop")
            XCTAssertTrue(tapScrollingTools("crop.done"), "couldn't reach the crop tool's Done button")
        }
        if tap(["editor.retouch", "view.retouch"]) {
            auditor.capture("retouch")
            XCTAssertTrue(tapScrollingTools("retouch.done"), "couldn't reach the retouch tool's Done button")
        }
        if tap(["editor.export", "toolbar.export"]) {
            auditor.capture("export")
            dismissSheet(["Close"])
        }
    }

    // MARK: Helpers

    /// Taps the first enabled, hittable element among `identifiers` (or labels).
    @discardableResult
    private func tap(_ identifiers: [String], timeout: TimeInterval = 3) -> Bool {
        for id in identifiers {
            let element = app.descendants(matching: .any)[id].firstMatch
            if element.waitForExistence(timeout: timeout), element.isEnabled, element.isHittable {
                element.tap()
                return true
            }
        }
        return false
    }

    /// Taps a button in a tool panel, scrolling the panel up to reach it if needed.
    private func tapScrollingTools(_ identifier: String) -> Bool {
        let element = app.descendants(matching: .any)[identifier].firstMatch
        for attempt in 0..<4 {
            if element.exists, element.isHittable {
                element.tap()
                return true
            }
            if attempt == 0 { _ = element.waitForExistence(timeout: 2) }
            if let scroller = app.scrollViews.allElementsBoundByIndex.last(where: { $0.frame.height > 80 && $0.isHittable }) {
                let origin = scroller.coordinate(withNormalizedOffset: .zero)
                let start = origin.withOffset(CGVector(dx: 4, dy: scroller.frame.height * 0.85))
                let end = origin.withOffset(CGVector(dx: 4, dy: scroller.frame.height * 0.2))
                start.press(forDuration: 0.05, thenDragTo: end)
            } else {
                // Drag the lower trailing part of the screen up.
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.9))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.6))
                start.press(forDuration: 0.05, thenDragTo: end)
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    private func waitUntilEnabled(_ identifiers: [String], timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            for id in identifiers {
                let element = app.descendants(matching: .any)[id].firstMatch
                if element.exists, element.isEnabled { return true }
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    private func dismissSheet(_ buttons: [String]) {
        for title in buttons {
            let button = app.buttons[title].firstMatch
            if button.waitForExistence(timeout: 2), button.isHittable {
                button.tap()
                Thread.sleep(forTimeInterval: 0.5)
                return
            }
        }
        // A sheet without a button: swipe it away.
        app.swipeDown(velocity: .fast)
    }

    private func dismissMenu() {
        // A tap outside closes a menu; the top-left corner is clear of controls.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.12)).tap()
        Thread.sleep(forTimeInterval: 0.4)
    }

    /// Scrolls the editor's control panel by about half a screen, dragging along its
    /// left padding so no slider is grabbed. Returns false when there's nothing to scroll.
    private func scrollPanel() -> Bool {
        let tabsControl = app.segmentedControls["editor.tabs"].exists ? app.segmentedControls["editor.tabs"] : app.segmentedControls.firstMatch
        let tabs = tabsControl.frame
        let panel = app.scrollViews.allElementsBoundByIndex
            .filter { $0.frame.minY >= tabs.maxY - 1 && $0.frame.height > 120 }
            .min { $0.frame.minY < $1.frame.minY }
        guard let panel else { return false }
        let before = panel.descendants(matching: .any).firstMatch.frame
        let origin = panel.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: 4, dy: panel.frame.height * 0.85))
        let end = origin.withOffset(CGVector(dx: 4, dy: panel.frame.height * 0.2))
        start.press(forDuration: 0.05, thenDragTo: end)
        Thread.sleep(forTimeInterval: 0.6)
        return panel.descendants(matching: .any).firstMatch.frame != before
    }
}
