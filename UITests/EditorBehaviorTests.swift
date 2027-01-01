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

    /// The same in landscape, where iPhone uses the trailing controls column and iPad
    /// uses the side inspector.
    func testTypingAWatermarkInLandscape() throws {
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

    /// Zooming out to Fit from 100% draws the preview at screen size. It once drew the
    /// full-resolution frame scaled to fit, grading the whole 61 MP photo for a frame:
    /// 6 GB on an iPhone 16 Pro, and iOS ended the app. Debug builds count, as the
    /// canvas's value, the frames that read far more of their image than they show.
    func testZoomingOutDrawsAtScreenSize() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAsset", "DSC04921.ARW",
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120) || waitUntilEnabled("toolbar.export", timeout: 5), "the editor never finished decoding")
        let canvas = element("photoCanvas")
        XCTAssertTrue(canvas.waitForExistence(timeout: 3))
        XCTAssertEqual(canvas.value as? String, "fit, overdrawn frames: 0")
        for _ in 0..<2 {
            canvas.doubleTap()
            XCTAssertTrue(waitForValue(canvas, prefix: "zoomed", timeout: 3), "double-tapping didn't zoom in")
            // The full-resolution level opens and its first tiles decode.
            pause(5)
            canvas.doubleTap()
            XCTAssertTrue(waitForValue(canvas, prefix: "fit", timeout: 3), "double-tapping didn't zoom back to Fit")
            pause(3)
        }
        XCTAssertEqual(canvas.value as? String, "fit, overdrawn frames: 0", "a frame read far more of the photo than it showed")
    }

    private func waitForValue(_ element: XCUIElement, prefix: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if (element.value as? String)?.hasPrefix(prefix) == true { return true }
            pause(0.2)
        }
        return false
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

    /// Issue #8: the graph fills most of the panel on an iPhone, so a swipe over it scrolls
    /// the panel, both ways, and leaves the curve alone. Points are added by a tap or a
    /// hold, moved by dragging, and removed by a double-tap.
    func testSwipingOverTheToneCurveScrollsThePanel() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAssetIndex", "0", "-EditorTab", "light",
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120) || waitUntilEnabled("toolbar.export", timeout: 5), "the editor never finished decoding")
        let reset = element("toneCurve.reset")
        XCTAssertTrue(reset.waitForExistence(timeout: 3))
        // XCUITest scrolls to what it taps. The button sits below the graph, and is still
        // disabled, so tapping it only brings the whole graph on screen.
        reset.tap()
        pause(0.6)
        let curve = element("toneCurve")
        XCTAssertTrue(curve.isHittable, "the tone curve isn't on screen")
        XCTAssertEqual(curve.value as? String, "2 points")

        // Swipe down over the graph, away from its points: the panel scrolls back up.
        // An iPad's panel shows the whole tab, so there's nothing to scroll there.
        let before = curve.frame.minY
        point(on: curve, 0.3, 0.35).press(forDuration: 0.02, thenDragTo: point(on: curve, 0.3, 0.85))
        pause(1)
        XCTAssertEqual(curve.value as? String, "2 points", "a swipe added a point")
        XCTAssertFalse(reset.isEnabled, "a swipe changed the curve")
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertGreaterThan(curve.frame.minY, before + 30, "a swipe over the graph didn't scroll the panel")
        }
        reset.tap()
        pause(0.6)

        // A tap adds a point, and dragging that point moves it without scrolling.
        point(on: curve, 0.5, 0.3).tap()
        pause(0.6)
        XCTAssertEqual(curve.value as? String, "3 points", "a tap didn't add a point")
        let settled = curve.frame.minY
        point(on: curve, 0.5, 0.3).press(forDuration: 0.05, thenDragTo: point(on: curve, 0.5, 0.7), withVelocity: .slow, thenHoldForDuration: 0.1)
        pause(0.6)
        XCTAssertEqual(curve.frame.minY, settled, accuracy: 1, "dragging a point scrolled the panel")
        XCTAssertEqual(curve.value as? String, "3 points")

        // It's now where it was dragged: a double-tap there removes it.
        point(on: curve, 0.5, 0.7).doubleTap()
        pause(0.6)
        XCTAssertEqual(curve.value as? String, "2 points", "a double-tap didn't remove the moved point")

        // Touch and hold on empty space adds a point and keeps hold of it.
        point(on: curve, 0.3, 0.3).press(forDuration: 0.7, thenDragTo: point(on: curve, 0.3, 0.55), withVelocity: .slow, thenHoldForDuration: 0.1)
        pause(0.6)
        XCTAssertEqual(curve.value as? String, "3 points", "touch and hold didn't add a point")
        XCTAssertEqual(curve.frame.minY, settled, accuracy: 1, "dragging after a hold scrolled the panel")
        reset.tap()
        pause(0.6)
        XCTAssertEqual(curve.value as? String, "2 points")
    }

    /// The curve's ends sit in the graph's corners; they still have to be easy to grab.
    func testDraggingTheToneCurvesEnds() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAssetIndex", "0", "-EditorTab", "light",
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120) || waitUntilEnabled("toolbar.export", timeout: 5), "the editor never finished decoding")
        let reset = element("toneCurve.reset"), curve = element("toneCurve")
        reset.tap()  // Still disabled: this only scrolls it on screen.
        pause(0.6)
        // Grabbed 8 pt in from the corner and dragged along the edge, away from the point:
        // where the drag is recognized is already out of its reach.
        for (name, x, y, inset) in [("black", 0.0, 1.0, CGVector(dx: 8, dy: -8)), ("white", 1, 0, CGVector(dx: -8, dy: 8))] {
            let start = point(on: curve, x, y).withOffset(inset)
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: inset.dy * 6)), withVelocity: .slow, thenHoldForDuration: 0.2)
            pause(0.6)
            XCTAssertTrue(reset.isEnabled, "the \(name) end didn't move")
            XCTAssertEqual(curve.value as? String, "2 points", "dragging the \(name) end added a point")
            reset.tap()
            pause(0.6)
        }
    }

    /// Picking a tone on the photo marks it on the curve without changing anything;
    /// dragging the handle left there adds the point, on the chosen curve only.
    func testPickingAToneOnThePhoto() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAssetIndex", "0", "-EditorTab", "light",
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120) || waitUntilEnabled("toolbar.export", timeout: 5), "the editor never finished decoding")
        let reset = element("toneCurve.reset"), curve = element("toneCurve"), handle = element("tonePicker.handle")
        reset.tap()  // Still disabled: this only scrolls it on screen.
        pause(0.6)
        let undo = element("editor.undo").exists ? element("editor.undo") : element("toolbar.undo")

        element("toneCurve.pick").tap()
        let canvas = element("tonePicker.canvas")
        XCTAssertTrue(canvas.waitForExistence(timeout: 3), "the tone picker didn't open")
        point(on: canvas, 0.35, 0.45).press(forDuration: 0.3, thenDragTo: point(on: canvas, 0.5, 0.5), withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(handle.waitForExistence(timeout: 3), "no handle where a tone was picked")
        // The tone under the loupe is picked, above where the finger lifted.
        XCTAssertEqual(handle.frame.midX, point(on: canvas, 0.5, 0.5).screenPoint.x, accuracy: 6)
        XCTAssertLessThan(handle.frame.midY, point(on: canvas, 0.5, 0.5).screenPoint.y - 40)
        XCTAssertEqual(curve.value as? String, "2 points", "picking alone changed the curve")
        XCTAssertFalse(undo.isEnabled, "picking alone made an undo step")

        // The handle is taller than it looks and its middle is the ring.
        let picked = handle.value as? String
        point(on: handle, 0.5, 0.5).press(forDuration: 0.1, thenDragTo: point(on: handle, 0.5, 0.5).withOffset(CGVector(dx: 0, dy: -50)), withVelocity: .slow, thenHoldForDuration: 0.2)
        pause(0.6)
        XCTAssertEqual(curve.value as? String, "3 points", "dragging the handle didn't add a point")
        XCTAssertNotEqual(handle.value as? String, picked)
        undo.tap()
        pause(0.8)
        XCTAssertEqual(curve.value as? String, "2 points", "adding and moving the point wasn't one undo step")
        element("editor.redo").exists ? element("editor.redo").tap() : element("toolbar.redo").tap()
        pause(0.8)

        // Another curve has points of its own; the pick carries over.
        if element("toneCurve.channel.red").exists {
            element("toneCurve.channel.red").tap()
        } else {
            element("toneCurve.channelMenu").tap()
            app.buttons["Red"].firstMatch.tap()
        }
        pause(0.6)
        XCTAssertEqual(curve.value as? String, "2 points", "the red curve took the RGB curve's points")
        XCTAssertTrue(handle.exists, "switching curves lost the pick")

        element("tonePicker.done").tap()
        pause(0.4)
        XCTAssertFalse(canvas.exists, "Done didn't close the tone picker")
    }

    // MARK: Helpers

    /// Masks show the photo as cropped, and their handles follow: a mask made before the
    /// crop sits where it covers the photo, a new one starts in the middle of the crop,
    /// and a dragged handle stays under the finger.
    func testMasksFollowTheCrop() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAsset", "DSC04921.ARW", "-EditorTab", "masks",
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120) || waitUntilEnabled("toolbar.export", timeout: 5), "the editor never finished decoding")
        let create = element("mask.create.Radial gradient")
        XCTAssertTrue(reveal(create, label: "Radial gradient"), "no radial mask button")
        create.tap()
        let center = element("mask.handle.center"), canvas = element("photoCanvas")
        XCTAssertTrue(center.waitForExistence(timeout: 5), "no handles for the new mask")
        XCTAssertEqual(center.frame.midX, canvas.frame.midX, accuracy: 2)

        // Crop off the left third or so. The mask's center is then left of the frame's.
        let crop = element("editor.crop").exists ? element("editor.crop") : element("view.crop")
        crop.tap()
        let corner = element("cropHandle.topLeft")
        XCTAssertTrue(corner.waitForExistence(timeout: 5), "no crop handles")
        let width = element("cropHandle.topRight").frame.midX - corner.frame.midX
        let left = corner.frame.midX
        let grip = point(on: corner, 0.5, 0.5)
        grip.press(forDuration: 0.1, thenDragTo: grip.withOffset(CGVector(dx: width * 0.35, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.2)
        pause(0.5)
        XCTAssertEqual(corner.frame.midX - left, width * 0.35, accuracy: 4, "the crop didn't change")
        element("crop.done").tap()
        XCTAssertTrue(center.waitForExistence(timeout: 5), "leaving Crop didn't go back to Masks")
        pause(0.5)
        XCTAssertLessThan(center.frame.midX, canvas.frame.midX - 20, "the mask shows on the uncropped photo")

        // Masks belong to the photo, not the crop: uncropping puts it back where it was,
        // and cropping again (by undoing the reset) brings back the same place in the crop.
        let inCrop = center.frame.midX
        crop.tap()
        XCTAssertTrue(element("crop.reset").waitForExistence(timeout: 5), "no Reset in Crop")
        element("crop.reset").tap()
        pause(0.5)
        element("crop.done").tap()
        XCTAssertTrue(center.waitForExistence(timeout: 5))
        pause(0.5)
        XCTAssertEqual(center.frame.midX, canvas.frame.midX, accuracy: 2, "uncropping moved the mask")
        (element("editor.undo").exists ? element("editor.undo") : element("toolbar.undo")).tap()
        pause(1)
        XCTAssertEqual(center.frame.midX, inCrop, accuracy: 2, "cropping again moved the mask")

        let before = center.frame
        let handle = point(on: center, 0.5, 0.5)
        handle.press(forDuration: 0.1, thenDragTo: handle.withOffset(CGVector(dx: 60, dy: 20)), withVelocity: .slow, thenHoldForDuration: 0.2)
        pause(0.5)
        XCTAssertEqual(center.frame.midX - before.midX, 60, accuracy: 3, "the handle didn't stay under the finger")
        XCTAssertEqual(center.frame.midY - before.midY, 20, accuracy: 3, "the handle didn't stay under the finger")

        // A new mask starts in the middle of the crop, not of the original.
        let new = element("mask.new")
        XCTAssertTrue(reveal(new, label: "New"), "no New button")
        new.tap()
        app.buttons["Radial gradient"].firstMatch.tap()
        pause(1)
        XCTAssertEqual(center.frame.midX, canvas.frame.midX, accuracy: 3)
        XCTAssertEqual(center.frame.midY, canvas.frame.midY, accuracy: 3)
    }

    /// Rotate in Crop turns the photo a quarter turn on each tap, with "Original"
    /// selected too, and the turn stays with the edit after leaving and reopening the
    /// photo. (Reported in 1.0.14: the only rotate-looking button swapped the crop's
    /// shape, and nothing turned the photo.)
    func testRotateTurnsThePhotoAndIsKept() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAssetIndex", "0",
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120) || waitUntilEnabled("toolbar.export", timeout: 5), "the editor never finished decoding")
        func openCrop() {
            let crop = element("editor.crop").exists ? element("editor.crop") : element("view.crop")
            crop.tap()
            XCTAssertTrue(element("cropHandle.topLeft").waitForExistence(timeout: 5), "no crop box")
            pause(0.5)
        }
        /// The crop box, between its corner handles. (`cropRect` spans the whole canvas.)
        func box() -> CGSize {
            let topLeft = element("cropHandle.topLeft").frame, bottomRight = element("cropHandle.bottomRight").frame
            return CGSize(width: bottomRight.midX - topLeft.midX, height: bottomRight.midY - topLeft.midY)
        }
        /// Whether the crop box is wider than tall, once it settles that way.
        func waitForLandscape(_ landscape: Bool) -> Bool {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                let size = box()
                if (size.width > size.height) == landscape { return true }
                pause(0.25)
            }
            return false
        }
        openCrop()
        let start = box()
        XCTAssertGreaterThan(start.width, 50, "no crop box")
        let landscape = start.width > start.height
        let original = element("aspect.Original")
        XCTAssertTrue(original.waitForExistence(timeout: 3) && original.isHittable, "no Original aspect")
        original.tap()
        pause(0.5)
        let rotate = element("crop.rotate")
        XCTAssertTrue(rotate.waitForExistence(timeout: 3), "no Rotate button")
        for turn in 1...3 {
            XCTAssertTrue(rotate.isEnabled, "Rotate is disabled")
            rotate.tap()
            XCTAssertTrue(waitForLandscape(turn % 2 == 0 ? landscape : !landscape), "tap \(turn) didn't turn the photo")
        }
        element("crop.done").tap()

        // Leave and reopen: the photo is still turned.
        if element("editor.back").waitForExistence(timeout: 2) {
            element("editor.back").tap()
        } else {
            app.navigationBars.buttons.firstMatch.tap()
        }
        let tile = element("library.photo.0")
        XCTAssertTrue(tile.waitForExistence(timeout: 10), "didn't get back to the library")
        tile.tap()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120) || waitUntilEnabled("toolbar.export", timeout: 5), "the photo didn't reopen")
        openCrop()
        XCTAssertTrue(waitForLandscape(!landscape), "the turn wasn't kept")
    }

    /// Masks and Retouch on a turned photo: a new mask starts upright in the middle of
    /// the turned photo, its handles stay under the finger, and a clone spot's source
    /// follows a drag.
    func testMasksAndRetouchOnATurnedPhoto() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAssetIndex", "0", "-EditorTab", "masks",
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120) || waitUntilEnabled("toolbar.export", timeout: 5), "the editor never finished decoding")
        let crop = element("editor.crop").exists ? element("editor.crop") : element("view.crop")
        crop.tap()
        XCTAssertTrue(element("crop.rotate").waitForExistence(timeout: 5), "no Rotate button")
        element("crop.rotate").tap()
        pause(1)
        element("crop.done").tap()

        let create = element("mask.create.Radial gradient")
        XCTAssertTrue(reveal(create, label: "Radial gradient"), "no radial mask button")
        create.tap()
        let center = element("mask.handle.center"), canvas = element("photoCanvas")
        XCTAssertTrue(center.waitForExistence(timeout: 5), "no handles for the new mask")
        pause(0.5)
        XCTAssertEqual(center.frame.midX, canvas.frame.midX, accuracy: 3, "the new mask isn't in the middle of the turned photo")
        XCTAssertEqual(center.frame.midY, canvas.frame.midY, accuracy: 3, "the new mask isn't in the middle of the turned photo")
        // Upright on screen: the width handle is level with the center, beside it.
        let width = element("mask.handle.rx")
        XCTAssertTrue(width.exists, "no width handle")
        XCTAssertEqual(width.frame.midY, center.frame.midY, accuracy: 3, "the new mask is turned on screen")
        XCTAssertGreaterThan(abs(width.frame.midX - center.frame.midX), 10, "the new mask is turned on screen")

        let before = center.frame
        let handle = point(on: center, 0.5, 0.5)
        handle.press(forDuration: 0.1, thenDragTo: handle.withOffset(CGVector(dx: 40, dy: 20)), withVelocity: .slow, thenHoldForDuration: 0.2)
        pause(0.5)
        XCTAssertEqual(center.frame.midX - before.midX, 40, accuracy: 3, "the handle didn't stay under the finger")
        XCTAssertEqual(center.frame.midY - before.midY, 20, accuracy: 3, "the handle didn't stay under the finger")

        let retouch = element("editor.retouch").exists ? element("editor.retouch") : element("view.retouch")
        XCTAssertTrue(retouch.waitForExistence(timeout: 3), "no Retouch button")
        retouch.tap()
        let clone = app.buttons["Clone"].firstMatch
        XCTAssertTrue(clone.waitForExistence(timeout: 5), "no Clone tool")
        clone.tap()
        let paint = element("retouch.canvas")
        XCTAssertTrue(paint.waitForExistence(timeout: 5), "no retouch canvas")
        paint.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.55))
            .press(forDuration: 0.3, thenDragTo: paint.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.57)), withVelocity: .slow, thenHoldForDuration: 0.2)
        pause(1)
        let source = element("retouch.source")
        XCTAssertTrue(source.waitForExistence(timeout: 3), "no source for the clone spot")
        let start = source.frame
        let grip = point(on: source, 0.5, 0.5)
        grip.press(forDuration: 0.1, thenDragTo: grip.withOffset(CGVector(dx: -30, dy: 25)), withVelocity: .slow, thenHoldForDuration: 0.2)
        pause(0.5)
        XCTAssertEqual(source.frame.midX - start.midX, -30, accuracy: 4, "the clone source didn't follow the drag")
        XCTAssertEqual(source.frame.midY - start.midY, 25, accuracy: 4, "the clone source didn't follow the drag")
        XCTAssertTrue(element("retouch.done").exists)
        element("retouch.done").tap()
    }

    private func point(on element: XCUIElement, _ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        element.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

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
