import XCTest

/// Verifies live Dark ↔ Gray switching (without closing the open photo), canvas
/// background default-following vs explicit override, and the job tray popover
/// in both themes.
@MainActor
final class GrayInterfaceTests: XCTestCase {
    private var app: XCUIApplication!
    private var library: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        library = FileManager.default.temporaryDirectory.appending(path: "gray-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
    }

    override func tearDown() async throws {
        app?.terminate()
        try? FileManager.default.removeItem(at: library)
    }

    /// Switching Dark ↔ Gray inside the editor keeps the open photo alive, updates
    /// an unset canvas background to Mid gray (18%), and keeps an explicit background
    /// choice across further interface switches.
    func testLiveSwitchAndBackgroundPreference() throws {
        app = launch(extraArgs: [])
        let firstPhoto = element("library.photo.0")
        XCTAssertTrue(firstPhoto.waitForExistence(timeout: 30), "the fixture library didn't load")
        firstPhoto.tap()
        XCTAssertTrue(waitUntilEnabled(["editor.export", "toolbar.export"], timeout: 120), "the editor never finished decoding")
        let titleBefore = element("editor.title").label

        // Switch Dark -> Gray from the More menu while editing.
        chooseInMoreMenu(submenu: "Interface", option: "Gray")
        XCTAssertTrue(element("editor.export").exists || element("toolbar.export").exists, "switching to Gray popped the editor")
        XCTAssertEqual(element("editor.title").label, titleBefore, "switching to Gray changed the open photo")

        // Unset canvas background follows Gray -> Mid gray (18%).
        openMoreSubmenu("Background")
        let midGray = app.buttons["Mid gray (18%)"].firstMatch
        XCTAssertTrue(midGray.waitForExistence(timeout: 5), "no Mid gray (18%) option in Background submenu")
        XCTAssertTrue(midGray.isSelected, "unset canvas background didn't follow Gray to Mid gray (18%)")

        // Explicitly choose Dark canvas background, then toggle interface Gray -> Dark -> Gray:
        // the explicit Dark background must stick.
        let darkBg = app.buttons["Dark"].firstMatch
        XCTAssertTrue(darkBg.waitForExistence(timeout: 5), "no Dark option in Background submenu")
        darkBg.tap()
        pause(0.5)

        chooseInMoreMenu(submenu: "Interface", option: "Dark")
        chooseInMoreMenu(submenu: "Interface", option: "Gray")
        openMoreSubmenu("Background")
        let darkBgAfter = app.buttons["Dark"].firstMatch
        XCTAssertTrue(darkBgAfter.waitForExistence(timeout: 5), "no Dark option in Background submenu")
        XCTAssertTrue(darkBgAfter.isSelected, "explicit Dark canvas background was overwritten by interface switch")
        dismissMenu()

        // Go back to Library and verify Settings › Editor reflects Gray and switches live
        // without losing the sheet's scroll position.
        leaveEditor()
        if tapIfPresent("library.settings") {
            let picker = element("interfaceTheme")
            XCTAssertTrue(picker.waitForExistence(timeout: 5), "no Interface picker in Settings")
            // Gently scroll so the Editor section (Interface + Background) sits cleanly in view.
            for _ in 0..<2 where !picker.isHittable || picker.frame.maxY > app.frame.height * 0.65 {
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.38))
                start.press(forDuration: 0.05, thenDragTo: end)
                pause(0.5)
            }
            let graySeg = picker.buttons["Gray"].firstMatch
            let darkSeg = picker.buttons["Dark"].firstMatch
            XCTAssertTrue(graySeg.exists && darkSeg.exists, "expected Dark and Gray segments in Settings")
            XCTAssertTrue(graySeg.isSelected, "Settings Interface picker didn't reflect Gray")
            saveScreenshot("settings-editor-gray")
            darkSeg.tap()
            pause(0.6)
            XCTAssertTrue(darkSeg.isSelected, "tapping Dark in Settings didn't update live")
            XCTAssertTrue(picker.isHittable, "toggling Dark in Settings reset the scroll position")
            saveScreenshot("settings-editor-dark")
            graySeg.tap()
            pause(0.5)
            XCTAssertTrue(graySeg.isSelected, "tapping Gray in Settings didn't update live")
        }
    }

    /// Captures the job tray popover with a running job in both Dark and Gray modes.
    func testJobTrayPopoverInBothThemes() throws {
        for theme in ["dark", "gray"] {
            app?.terminate()
            app = launch(extraArgs: ["-interfaceTheme", theme, "-DemoJob", "YES", "-OpenAssetIndex", "0"])
            XCTAssertTrue(waitUntilEnabled(["editor.export", "toolbar.export"], timeout: 120), "the editor never finished decoding (\(theme))")
            let tray = element("jobTray")
            XCTAssertTrue(tray.waitForExistence(timeout: 10), "jobTray pill didn't appear (\(theme))")
            tray.tap()
            let jobsTitle = app.staticTexts["Jobs"].firstMatch
            XCTAssertTrue(jobsTitle.waitForExistence(timeout: 5), "job tray popover didn't open (\(theme))")
            XCTAssertTrue(app.staticTexts["Exporting 2 photos"].firstMatch.waitForExistence(timeout: 5), "demo job missing in popover (\(theme))")
            pause(0.6)
            saveScreenshot("job-tray-\(theme)")
        }
    }

    // MARK: Helpers

    private func launch(extraArgs: [String]) -> XCUIApplication {
        let app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path,
            "-ResetState", "YES",
            "-ApplePersistenceIgnoreState", "YES",
        ] + extraArgs
        app.launch()
        addUIInterruptionMonitor(withDescription: "System alert") { alert in
            for title in ["Don’t Allow", "Don't Allow", "OK"] where alert.buttons[title].exists {
                alert.buttons[title].tap()
                return true
            }
            return false
        }
        return app
    }

    private func openMoreSubmenu(_ submenu: String) {
        let more = element("editor.more")
        XCTAssertTrue(more.waitForExistence(timeout: 5), "no More menu button")
        more.tap()
        pause(0.5)
        let row = app.buttons[submenu].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no \(submenu) submenu in More menu")
        row.tap()
        pause(0.5)
    }

    private func chooseInMoreMenu(submenu: String, option: String) {
        openMoreSubmenu(submenu)
        let item = app.buttons[option].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no \(option) item in \(submenu) submenu")
        item.tap()
        pause(0.6)
    }

    private func dismissMenu() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.12)).tap()
        pause(0.4)
    }

    private func leaveEditor() {
        if !tapIfPresent("editor.back", timeout: 2) {
            app.navigationBars.buttons.firstMatch.tap()
        }
        XCTAssertTrue(element("library.photo.0").waitForExistence(timeout: 10), "didn't return to library")
    }

    private func saveScreenshot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let folder = UITestConfig.outputFolder.appending(path: "job-tray")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: folder.appending(path: "\(name).png"))
    }

    @discardableResult
    private func tapIfPresent(_ id: String, timeout: TimeInterval = 3) -> Bool {
        let target = element(id)
        guard target.waitForExistence(timeout: timeout), target.isHittable else { return false }
        target.tap()
        pause(0.5)
        return true
    }

    private func waitUntilEnabled(_ identifiers: [String], timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            for id in identifiers {
                let el = element(id)
                if el.exists, el.isEnabled { return true }
            }
            pause(0.5)
        }
        return false
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }
}
