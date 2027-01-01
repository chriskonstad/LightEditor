import UIKit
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

    /// Switching Dark ↔ Gray from a clean state updates Settings › Editor's unset
    /// Background row live (Dark → Mid gray 18%) without losing scroll position, keeps
    /// the open photo alive when toggled inside the editor, and preserves an explicit
    /// canvas background override across further interface switches.
    func testLiveSwitchAndBackgroundPreference() throws {
        app = launch(extraArgs: [])
        let firstPhoto = element("library.photo.0")
        XCTAssertTrue(firstPhoto.waitForExistence(timeout: 30), "the fixture library didn't load")

        // 1. From a clean state (no stored canvasBackground), open Settings › Editor and verify
        // toggling Dark -> Gray updates Background live to Mid gray (18%) without losing scroll.
        if tapIfPresent("library.settings") {
            let picker = element("interfaceTheme")
            // On a small screen the Editor section starts below the fold, where the list
            // hasn't made its rows yet: scroll until the picker sits in the upper part.
            XCTAssertTrue(element("settings.report").waitForExistence(timeout: 5), "Settings didn't open")
            for _ in 0..<4 where !picker.exists || !picker.isHittable || picker.frame.maxY > app.frame.height * 0.65 {
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.38))
                start.press(forDuration: 0.05, thenDragTo: end)
                pause(0.5)
            }
            XCTAssertTrue(picker.waitForExistence(timeout: 5), "no Interface picker in Settings")
            let darkSeg = picker.buttons["Dark"].firstMatch
            let graySeg = picker.buttons["Gray"].firstMatch
            XCTAssertTrue(darkSeg.exists && graySeg.exists, "expected Dark and Gray segments in Settings")
            XCTAssertTrue(darkSeg.isSelected, "default Interface should be Dark")
            let bgRow = element("canvasBackground")
            XCTAssertTrue(bgRow.waitForExistence(timeout: 5), "no Background picker in Settings")
            let bgBefore = "\(bgRow.label) \(bgRow.value as? String ?? "")"
            XCTAssertTrue(
                bgBefore.contains("Dark") || bgRow.staticTexts["Dark"].exists,
                "unset Background should resolve to Dark in Dark mode (got: \(bgBefore))"
            )
            saveScreenshot("settings-editor-dark")

            graySeg.tap()
            pause(0.6)
            XCTAssertTrue(graySeg.isSelected, "tapping Gray in Settings didn't update live")
            XCTAssertTrue(picker.isHittable, "toggling Gray in Settings reset the scroll position")
            let bgAfter = "\(bgRow.label) \(bgRow.value as? String ?? "")"
            XCTAssertTrue(
                bgAfter.contains("Mid gray (18%)") || bgRow.staticTexts["Mid gray (18%)"].waitForExistence(timeout: 3),
                "unset Background in Settings didn't follow Gray to Mid gray (18%) (got: \(bgAfter))"
            )
            saveScreenshot("settings-editor-gray")

            // Return to Dark before opening the photo so we also test switching live in the editor.
            darkSeg.tap()
            pause(0.5)
            XCTAssertTrue(darkSeg.isSelected, "tapping Dark in Settings didn't update live")
            XCTAssertTrue(picker.isHittable, "toggling Dark in Settings reset the scroll position")
            let done = app.buttons["Done"].firstMatch
            if done.waitForExistence(timeout: 2), done.isHittable {
                done.tap()
                pause(0.5)
            }
        }

        // 2. Open the photo and switch Dark -> Gray from the More menu while editing.
        firstPhoto.tap()
        XCTAssertTrue(waitUntilEnabled(["editor.export", "toolbar.export"], timeout: 120), "the editor never finished decoding")
        let titleBefore = element("editor.title").label

        chooseInMoreMenu(submenu: "Interface", option: "Gray")
        XCTAssertTrue(element("editor.export").exists || element("toolbar.export").exists, "switching to Gray popped the editor")
        XCTAssertEqual(element("editor.title").label, titleBefore, "switching to Gray changed the open photo")

        // Unset canvas background follows Gray -> Mid gray (18%) in the More menu too.
        openMoreSubmenu("Background")
        let midGray = app.buttons["Mid gray (18%)"].firstMatch
        XCTAssertTrue(midGray.waitForExistence(timeout: 5), "no Mid gray (18%) option in Background submenu")
        XCTAssertTrue(midGray.isSelected, "unset canvas background didn't follow Gray to Mid gray (18%)")

        // 3. Explicitly choose Dark canvas background, then toggle interface Gray -> Dark -> Gray:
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
        leaveEditor()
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

    /// On iPad landscape, verifies that from a clean Gray launch (no stored
    /// canvasBackground) the view bar's Background menu resolves to Mid gray (18%)
    /// and captures an upright (orientation-baked, EXIF-free) landscape editor proof.
    func testIPadViewBarBackgroundFollowsGray() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad landscape only") }
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }

        app = launch(extraArgs: ["-interfaceTheme", "gray", "-OpenAssetIndex", "0"])
        XCTAssertTrue(waitUntilEnabled(["toolbar.export", "editor.export"], timeout: 120), "the editor never finished decoding on iPad")
        pause(0.8)
        saveUprightScreenshot("ipad-landscape-editor-gray")

        let bgButton = element("view.background")
        XCTAssertTrue(bgButton.waitForExistence(timeout: 5), "no view.background menu in iPad view bar")
        bgButton.tap()
        pause(0.6)
        let midGray = app.buttons["Mid gray (18%)"].firstMatch
        XCTAssertTrue(midGray.waitForExistence(timeout: 5), "no Mid gray (18%) option in iPad view bar menu")
        XCTAssertTrue(midGray.isSelected, "unset Background in iPad view bar didn't follow Gray to Mid gray (18%)")
        let grayOption = app.buttons["Gray"].firstMatch
        XCTAssertTrue(grayOption.waitForExistence(timeout: 5), "no Gray option in iPad view bar menu")
        XCTAssertTrue(grayOption.isSelected, "iPad view bar Interface section didn't reflect Gray")
        dismissMenu()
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

    /// Saves a screenshot baked upright with no EXIF orientation tag so every PNG viewer
    /// (whether it honors or ignores PNG eXIf orientation) displays landscape upright.
    private func saveUprightScreenshot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let image = shot.image
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = true
        let baked = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
        let png = baked.pngData() ?? shot.pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let folder = UITestConfig.outputFolder.appending(path: "job-tray")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? png.write(to: folder.appending(path: "\(name).png"))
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
