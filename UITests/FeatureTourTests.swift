import XCTest

/// A scripted walk through recent features, for screenshots and a screen recording
/// to look at after a change: canvas background and vignette, the color wheels,
/// the mask overlay hiding while adjusting, and the Finish tab's border and
/// watermark. It checks the features respond, not pixel output (that's
/// `RenderGoldenTests`). Run with `scripts/ui-tour.sh` (`just ui-tour`), which also
/// records a video; `scripts/test-ui.sh` skips it.
@MainActor
final class FeatureTourTests: XCTestCase {
    private var app: XCUIApplication!
    private var step = 0

    nonisolated private var output: URL {
        UITestConfig.outputFolder.appending(path: "tour")
    }

    override func setUp() {
        continueAfterFailure = true
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    }

    func testFeatureTour() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path,
            "-ResetState", "YES",
            "-ApplePersistenceIgnoreState", "YES",
            // Not -canvasBackground: a launch argument would override the menu's choice.
        ]
        app.launch()
        addUIInterruptionMonitor(withDescription: "System alert") { alert in
            for title in ["Don’t Allow", "Don't Allow", "OK"] where alert.buttons[title].exists {
                alert.buttons[title].tap()
                return true
            }
            return false
        }

        let photo = element("library.photo.0")
        XCTAssertTrue(photo.waitForExistence(timeout: 30), "the fixture library didn't load")
        photo.tap()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120), "the editor never finished decoding")
        pause(1)

        // 1. Vignette stays inside the photo, on each canvas background.
        tab("Effects")
        let vignette = element("slider.effects.vignette.amount")
        if reveal(vignette, label: "VIGNETTE") {
            drag(vignette, from: 0.5, to: 0.98)
            shot("vignette-plus-dark-background")
            for background in ["White", "Mid gray (18%)", "Black"] {
                if chooseBackground(background) { shot("vignette-plus-\(background.prefix(8).lowercased().trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "-"))-background") }
            }
            drag(vignette, from: 0.98, to: 0.02)
            shot("vignette-minus-black-background")
            _ = chooseBackground("Dark")
        } else {
            XCTFail("couldn't find the vignette slider")
        }

        // 2. Color wheels (the end of the Color tab): overview, then one wheel open.
        tab("Color")
        _ = reveal(element("wheel.open.shadows"), label: "COLOR GRADING")
        shot("wheels-overview")
        let shadows = element("wheel.open.shadows")
        if shadows.waitForExistence(timeout: 3) {
            shadows.tap()
            pause(0.8)
            shot("wheel-open-shadows")
            let wheel = element("wheel.shadows")
            if wheel.exists {
                let center = wheel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                center.press(forDuration: 0.1, thenDragTo: center.withOffset(CGVector(dx: -wheel.frame.width * 0.25, dy: wheel.frame.height * 0.15)))
                pause(0.6)
            }
            let hue = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'slider.grade.shadows'")).firstMatch
            if hue.exists { drag(hue, from: 0.5, to: 0.6) }
            shot("wheel-open-shadows-adjusted")
            _ = tapIfPresent("wheel.overview")
            pause(0.6)
            shot("wheels-overview-after")
        } else {
            XCTFail("couldn't open the shadows wheel")
        }

        // 3. Masks: the red overlay shows while making the mask, hides on adjusting.
        tab("Masks")
        if tapIfPresent("mask.create.Radial gradient") {
            pause(1)
            shot("mask-radial-overlay-shown")
            let exposure = element("mask.slider.light.exposure")
            if reveal(exposure, label: "Exposure") {
                drag(exposure, from: 0.5, to: 0.8)
                pause(0.8)
                shot("mask-adjusted-overlay-hidden")
            } else {
                XCTFail("couldn't find the mask's exposure slider")
            }
            if tapIfPresent("mask.overlay") {
                pause(0.6)
                shot("mask-overlay-toggled-back-on")
            }
        } else {
            XCTFail("couldn't create a radial mask")
        }

        // 4. Finish: border, extra bottom, canvas and watermark.
        tab("Finish")
        let width = element("slider.finish.border.width")
        if width.waitForExistence(timeout: 3) {
            drag(width, from: 0.0, to: 0.35)
            let bottom = element("slider.finish.border.bottom")
            if bottom.exists { drag(bottom, from: 0.0, to: 0.4) }
            shot("border-white-polaroid")
            // (The custom color swatch opens the system picker, which runs out of process:
            // XCUITest can't see it to close it, so the tour leaves it alone.)
            XCTAssertTrue(element("editor.export").exists, "the editor closed")
            if !reveal(element("toggle.watermark"), label: "Watermark") { XCTFail("couldn't find the watermark switch") }
            if element("toggle.watermark").exists {
                element("toggle.watermark").tap()
                pause(0.8)
                // No default text: the empty field is focused, and nothing is drawn yet.
                shot("watermark-on-empty")
                let field = element("watermark.text")
                if field.waitForExistence(timeout: 2) {
                    field.tap()
                    field.typeText("© Your Name\n")
                    pause(0.8)
                }
                shot("border-with-watermark")
                // Drag the watermark toward the middle, then turn and enlarge it by its handle.
                let box = element("watermark.box")
                if box.waitForExistence(timeout: 3) {
                    let from = box.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                    from.press(forDuration: 0.1, thenDragTo: from.withOffset(CGVector(dx: -box.frame.minX * 0.6, dy: -60)))
                    pause(0.8)
                    shot("watermark-dragged")
                    let handle = element("watermark.handle")
                    if handle.exists {
                        let grip = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                        grip.press(forDuration: 0.1, thenDragTo: grip.withOffset(CGVector(dx: 30, dy: 45)))
                        pause(0.8)
                        shot("watermark-turned-and-enlarged")
                    } else {
                        XCTFail("no resize handle on the watermark")
                    }
                } else {
                    XCTFail("no watermark frame on the photo")
                }
            }
            if reveal(element("canvas.4x5"), label: "Canvas") {
                element("canvas.4x5").tap()
                _ = reveal(element("border.black"), label: "Color") && tapIfPresent("border.black")
                pause(0.8)
                shot("canvas-4x5-black-border")
            }
        } else {
            XCTFail("couldn't find the Finish tab's border width slider")
        }
    }

    /// A logo watermark from an SVG, imported the way the Finish tab does it
    /// (`-WatermarkLogo`, since XCUITest can't easily drive the file picker).
    func testLogoWatermark() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        let logo = UITestConfig.fixturesFolder.appending(path: "watermark-logo.svg").path
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAssetIndex", "0", "-EditorTab", "finish", "-WatermarkLogo", logo,
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120), "the editor never finished decoding")
        let thumbnail = element("watermark.logoThumbnail")
        _ = reveal(element("watermark.chooseLogo"), label: "Watermark")
        XCTAssertTrue(element("watermark.chooseLogo").waitForExistence(timeout: 10), "the logo wasn't set")
        XCTAssertTrue(thumbnail.exists, "no thumbnail for the imported logo")
        XCTAssertEqual(thumbnail.label, "Logo watermark-logo")
        shot("logo-watermark-svg")
    }

    /// A depth range mask: the model measures depth, a tap on the cat picks its
    /// distance, and an exposure change brightens only what's that far away.
    func testDepthMask() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAsset", "DSC04921.ARW", "-EditorTab", "masks",
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120), "the editor never finished decoding")
        guard tapIfPresent("mask.create.Depth range", timeout: 10) else {
            XCTFail("no Depth range mask (is Models/DepthAnything.mlpackage in the build?)")
            return
        }
        // The simulator runs the model on the CPU; give it time.
        let analyzing = app.staticTexts["Analyzing…"].firstMatch
        let deadline = Date().addingTimeInterval(90)
        pause(1)
        while analyzing.exists, Date() < deadline { pause(1) }
        shot("depth-mask-created")
        // The cat's head is in the right third of the frame, a little above the middle.
        let canvas = element("mask.tapCanvas")
        XCTAssertTrue(canvas.waitForExistence(timeout: 5), "no tap target for picking a distance")
        let photo = app.otherElements["editor.canvas"].exists ? app.otherElements["editor.canvas"].frame : canvas.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: photo.minX + photo.width * 0.72, dy: photo.minY + photo.height * 0.45))
            .tap()
        pause(1.5)
        shot("depth-mask-picked-cat")
        // Drag the bar's far end out to take in more of the background.
        let bar = element("mask.rangeBar")
        if bar.waitForExistence(timeout: 3) {
            let before = bar.value as? String
            let far = (before?.split(separator: " ").last).flatMap { Double($0) } ?? 50
            let grip = bar.coordinate(withNormalizedOffset: CGVector(dx: far / 100, dy: 0.5))
            grip.press(forDuration: 0.1, thenDragTo: grip.withOffset(CGVector(dx: bar.frame.width * 0.15, dy: 0)))
            pause(1)
            XCTAssertNotEqual(bar.value as? String, before, "dragging the range bar's end didn't change the range")
            shot("depth-mask-range-dragged")
        } else {
            XCTFail("no range bar")
        }
        let exposure = element("mask.slider.light.exposure")
        if reveal(exposure, label: "Exposure") {
            drag(exposure, from: 0.5, to: 0.85)
            shot("depth-mask-cat-brightened")
        } else {
            XCTFail("couldn't find the mask's exposure slider")
        }
    }

    /// Four-corner perspective: drag the corners onto the window frame, apply, and
    /// the photo is redrawn as if shot straight on.
    func testFourCornerPerspective() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAsset", "DSC04921.ARW",
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120), "the editor never finished decoding")
        XCTAssertTrue(tapIfPresent("editor.crop") || tapIfPresent("Crop"), "no crop tool")
        pause(1)
        let edit = element("corners.edit")
        XCTAssertTrue(reveal(edit, label: "Four corners"), "no Set Corners button")
        edit.tap()
        pause(1)
        shot("corners-start")
        // Pull the top corners in and the bottom ones out: a keystone like a tilted-up shot.
        let moves: [(Int, CGVector)] = [(0, CGVector(dx: 40, dy: 0)), (1, CGVector(dx: -40, dy: 0)), (2, CGVector(dx: 15, dy: 10)), (3, CGVector(dx: -15, dy: 10))]
        for (index, offset) in moves {
            let handle = element("corner.\(index)")
            XCTAssertTrue(handle.waitForExistence(timeout: 3), "no corner \(index)")
            let grip = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            grip.press(forDuration: 0.1, thenDragTo: grip.withOffset(offset))
            pause(0.4)
        }
        shot("corners-placed")
        XCTAssertTrue(tapIfPresent("corners.apply"), "no Apply button")
        pause(1.5)
        shot("corners-applied")
        XCTAssertTrue(element("corners.edit").label.contains("Edit"), "the corners weren't kept")
    }

    /// Editing with the phone held sideways (issue #6): the photo and the panel side by
    /// side, a slider and undo and redo working, and other tabs. Record it with
    /// `scripts/ui-tour.sh --only testEditingInLandscape --landscape`.
    func testEditingInLandscape() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAsset", "DSC04921.ARW", "-EditorTab", "light",
        ]
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120), "the editor never finished decoding")
        pause(1)
        shot("landscape-editor")
        let exposure = element("slider.light.exposure")
        guard reveal(exposure, label: "Exposure") else {
            XCTFail("couldn't find the exposure slider")
            return
        }
        let before = exposure.value as? String
        drag(exposure, from: 0.5, to: 0.8)
        XCTAssertNotEqual(exposure.value as? String, before, "dragging didn't change exposure")
        shot("landscape-exposure-raised")
        if tapIfPresent("editor.undo") || tapIfPresent("Undo") {
            pause(0.8)
            XCTAssertEqual(exposure.value as? String, before, "Undo didn't put exposure back")
            shot("landscape-undone")
            _ = tapIfPresent("editor.redo") || tapIfPresent("Redo")
            pause(0.8)
        } else {
            XCTFail("no Undo button in landscape")
        }
        tab("Color")
        shot("landscape-color")
        tab("Effects")
        shot("landscape-effects")
    }

    /// The tone curve on an iPhone (issue #8): swipes over the graph scroll the panel; a
    /// tap adds a point, a drag moves it, and dragging it off the graph removes it.
    /// Dragging the line itself adds a point there and moves it in one go.
    func testToneCurve() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAsset", "DSC04921.ARW", "-EditorTab", "light",
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120), "the editor never finished decoding")
        pause(1)
        let curve = element("toneCurve"), reset = element("toneCurve.reset")
        func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { curve.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        /// XCUITest scrolls to what it taps. The button sits below the graph, and is still
        /// disabled here, so tapping it only brings the whole graph on screen.
        func showCurve() { reset.tap(); pause(0.8) }
        showCurve()
        shot("curve-untouched")
        at(0.3, 0.3).press(forDuration: 0.02, thenDragTo: at(0.3, 0.9))
        shot("swipe-over-the-graph-scrolled-up")
        XCTAssertFalse(reset.isEnabled, "the swipe changed the curve")
        showCurve()

        at(0.3, 0.6).tap()
        shot("tap-added-a-point")
        at(0.3, 0.6).press(forDuration: 0.05, thenDragTo: at(0.3, 0.82), withVelocity: .slow, thenHoldForDuration: 0.3)
        shot("point-dragged-down")
        at(0.7, 0.3).press(forDuration: 0.7, thenDragTo: at(0.72, 0.15), withVelocity: .slow, thenHoldForDuration: 0.3)
        shot("hold-and-drag-made-an-s-curve")
        XCTAssertEqual(curve.value as? String, "4 points")
        let top = curve.frame.minY
        at(0.72, 0.15).press(forDuration: 0.05, thenDragTo: at(0.72, -0.35), withVelocity: .slow, thenHoldForDuration: 0.3)
        shot("dragged-off-the-graph-removed")
        XCTAssertEqual(curve.value as? String, "3 points")
        XCTAssertEqual(curve.frame.minY, top, accuracy: 1, "the panel jumped while removing a point")
        reset.tap()
        shot("curve-reset")

        showCurve()
        // The straight line crosses the middle; a drag from there bends it at once.
        at(0.5, 0.5).press(forDuration: 0.02, thenDragTo: at(0.5, 0.3), withVelocity: .slow, thenHoldForDuration: 0.3)
        shot("dragging-the-line-added-a-point")
        XCTAssertEqual(curve.value as? String, "3 points", "dragging the line didn't add a point")
        // The bent curve is at about 0.37 a quarter of the way along.
        at(0.25, 0.63).press(forDuration: 0.02, thenDragTo: at(0.25, 0.8), withVelocity: .slow, thenHoldForDuration: 0.3)
        shot("dragged-the-line-again-for-an-s-curve")
        XCTAssertEqual(curve.value as? String, "4 points")
    }

    /// Color curves and the tone picker: a red and blue curve for a warm, faded look, a
    /// luma curve, then picking a tone on the photo with the loupe and dragging it.
    func testToneCurveChannels() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAsset", "DSC04921.ARW", "-EditorTab", "light",
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120), "the editor never finished decoding")
        pause(1)
        let curve = element("toneCurve"), reset = element("toneCurve.reset")
        func at(_ target: XCUIElement, _ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { target.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        func bend(_ x: CGFloat, _ y: CGFloat, to end: CGFloat) {
            at(curve, x, y).press(forDuration: 0.7, thenDragTo: at(curve, x, end), withVelocity: .slow, thenHoldForDuration: 0.2)
            pause(0.4)
        }
        func channel(_ name: String) {
            element("toneCurve.channel.\(name)").tap()
            pause(0.4)
        }
        reset.tap()  // Still disabled: this only scrolls it on screen.
        pause(0.8)

        channel("red")
        bend(0.65, 0.35, to: 0.22)
        shot("red-curve-raised")
        channel("blue")
        at(curve, 0.02, 0.94).press(forDuration: 0.1, thenDragTo: at(curve, 0.02, 0.8), withVelocity: .slow, thenHoldForDuration: 0.2)
        bend(0.7, 0.3, to: 0.42)
        shot("blue-curve-faded")
        channel("luma")
        bend(0.3, 0.7, to: 0.58)
        shot("luma-curve-lifted-shadows")
        XCTAssertEqual(curve.value as? String, "3 points")

        channel("rgb")
        element("toneCurve.pick").tap()
        let canvas = element("tonePicker.canvas")
        XCTAssertTrue(canvas.waitForExistence(timeout: 3), "the tone picker didn't open")
        shot("tone-picker-on")
        // The loupe is above the finger: across the photo's top edge, then down onto the fur.
        at(canvas, 0.2, 0.45).press(forDuration: 0.4, thenDragTo: at(canvas, 0.8, 0.3), withVelocity: 110, thenHoldForDuration: 0.6)
        at(canvas, 0.3, 0.6).press(forDuration: 0.4, thenDragTo: at(canvas, 0.86, 0.5).withOffset(CGVector(dx: 0, dy: 82)), withVelocity: 90, thenHoldForDuration: 1.5)
        shot("tone-picked-on-the-photo")
        let handle = element("tonePicker.handle")
        XCTAssertTrue(handle.waitForExistence(timeout: 3), "no handle where a tone was picked")
        at(handle, 0.5, 0.5).press(forDuration: 0.1, thenDragTo: at(handle, 0.5, 0.5).withOffset(CGVector(dx: 0, dy: -60)), withVelocity: 60, thenHoldForDuration: 0.6)
        shot("picked-tone-brightened")
        XCTAssertEqual(curve.value as? String, "3 points")
        element("tonePicker.done").tap()
        shot("tone-picker-closed")
    }

    /// Masks and Retouch on a cropped photo: crop and straighten first, then a gradient,
    /// a brush and a retouch spot, all on the photo as cropped.
    func testMaskingACroppedPhoto() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAsset", "DSC04921.ARW",
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120), "the editor never finished decoding")
        pause(1)
        func move(_ target: XCUIElement, by offset: CGVector) {
            let grip = target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            grip.press(forDuration: 0.1, thenDragTo: grip.withOffset(offset), withVelocity: .slow, thenHoldForDuration: 0.3)
            pause(0.5)
        }
        shot("whole-photo")
        XCTAssertTrue(tapIfPresent("editor.crop"), "no crop tool")
        pause(1)
        let box = element("cropRect").frame
        move(element("cropHandle.topLeft"), by: CGVector(dx: box.width * 0.4, dy: box.height * 0.1))
        move(element("cropHandle.bottomRight"), by: CGVector(dx: -box.width * 0.04, dy: -box.height * 0.12))
        let straighten = element("slider.straighten")
        if straighten.exists, straighten.isHittable { drag(straighten, from: 0.5, to: 0.56) }
        shot("cropped-to-the-cat")
        XCTAssertTrue(tapIfPresent("crop.done"), "no Done button")

        tab("Masks")
        shot("masks-tab-keeps-the-crop")
        XCTAssertTrue(tapIfPresent("mask.create.Radial gradient"), "couldn't create a radial mask")
        pause(0.8)
        shot("new-mask-in-the-middle-of-the-crop")
        move(element("mask.handle.center"), by: CGVector(dx: 30, dy: -20))
        move(element("mask.handle.rx"), by: CGVector(dx: 25, dy: 0))
        shot("mask-moved-and-widened")
        let exposure = element("mask.slider.light.exposure")
        if reveal(exposure, label: "Exposure") {
            drag(exposure, from: 0.5, to: 0.7)
            shot("mask-brightened")
        } else {
            XCTFail("couldn't find the mask's exposure slider")
        }

        XCTAssertTrue(tapIfPresent("editor.retouch"), "no Retouch button")
        pause(1)
        shot("retouch-keeps-the-crop")
        app.buttons["Clone"].firstMatch.tap()
        let canvas = element("retouch.canvas")
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.6))
            .press(forDuration: 0.3, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.62)), withVelocity: .slow, thenHoldForDuration: 0.2)
        pause(1)
        shot("clone-spot-and-source")
        XCTAssertTrue(element("retouch.source").exists, "no source for the clone spot")
        move(element("retouch.source"), by: CGVector(dx: 30, dy: 25))
        shot("clone-source-moved")
        XCTAssertTrue(tapIfPresent("retouch.done"), "no Done button")
        shot("back-in-the-editor")
    }

    /// Moving a mask that has no handles of its own (issue #9): paint a brush mask, then
    /// Move shows a box around it, to drag, resize and turn by the corner, and stretch
    /// by a side. Painting again lands under the finger, and Reset puts it back. AI and
    /// object masks share the same box, but Vision doesn't run in the simulator.
    func testMoveMask() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAsset", "DSC04921.ARW", "-EditorTab", "masks",
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120), "the editor never finished decoding")
        pause(1)
        func move(_ target: XCUIElement, by offset: CGVector) {
            let grip = target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            grip.press(forDuration: 0.1, thenDragTo: grip.withOffset(offset), withVelocity: .slow, thenHoldForDuration: 0.3)
            pause(0.5)
        }
        XCTAssertTrue(tapIfPresent("mask.create.Brush"), "couldn't create a brush mask")
        pause(0.8)
        let canvas = element("mask.brushCanvas")
        XCTAssertTrue(canvas.waitForExistence(timeout: 5), "no brush canvas")
        func paint(from: CGVector, to: CGVector) {
            canvas.coordinate(withNormalizedOffset: from)
                .press(forDuration: 0.1, thenDragTo: canvas.coordinate(withNormalizedOffset: to), withVelocity: .slow, thenHoldForDuration: 0.1)
            pause(0.6)
        }
        paint(from: CGVector(dx: 0.3, dy: 0.35), to: CGVector(dx: 0.45, dy: 0.42))
        paint(from: CGVector(dx: 0.32, dy: 0.45), to: CGVector(dx: 0.42, dy: 0.32))
        shot("brush-mask-painted")

        let mode = element("brush.mode")
        let moveSegment = mode.buttons["Move"].firstMatch
        XCTAssertTrue(moveSegment.waitForExistence(timeout: 3), "no Move option for the brush")
        moveSegment.tap()
        let center = element("mask.move.center")
        XCTAssertTrue(center.waitForExistence(timeout: 3), "Move didn't show the box")
        shot("move-shows-a-box-around-the-mask")

        let before = center.frame
        move(center, by: CGVector(dx: 70, dy: 40))
        XCTAssertGreaterThan(element("mask.move.center").frame.midX - before.midX, 40, "the box didn't follow the drag")
        shot("mask-moved")
        let corner = element("mask.move.corner")
        move(corner, by: CGVector(dx: 30, dy: -45))
        shot("corner-resized-and-turned")
        move(element("mask.move.width"), by: CGVector(dx: 35, dy: 10))
        shot("side-stretched")

        let exposure = element("mask.slider.light.exposure")
        if reveal(exposure, label: "Exposure") {
            drag(exposure, from: 0.5, to: 0.8)
            shot("moved-mask-brightened")
        } else {
            XCTFail("couldn't find the mask's exposure slider")
        }

        // Back to painting: a new stroke lands under the finger, not moved along.
        // XCUITest scrolls the panel back up to what it taps.
        let paintSegment = element("brush.mode").buttons["Paint"].firstMatch
        XCTAssertTrue(paintSegment.waitForExistence(timeout: 3), "no Paint option")
        paintSegment.tap()
        pause(0.6)
        XCTAssertTrue(canvas.waitForExistence(timeout: 3), "Paint didn't bring the brush back")
        paint(from: CGVector(dx: 0.6, dy: 0.7), to: CGVector(dx: 0.75, dy: 0.72))
        shot("painted-after-moving")

        let reset = element("mask.move.reset")
        XCTAssertTrue(reset.waitForExistence(timeout: 3), "no Reset for a moved mask")
        reset.tap()
        pause(0.8)
        XCTAssertFalse(element("mask.move.reset").exists, "Reset left the mask moved")
        shot("reset-puts-it-back")
    }

    /// Rotate in Crop: each tap turns the photo a quarter turn counter-clockwise, with
    /// the crop, straighten and Original aspect turning along; masks and Retouch work
    /// on the turned photo; and the turn is kept after leaving and reopening the photo.
    func testRotate() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAssetIndex", "0",
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120), "the editor never finished decoding")
        pause(1)
        shot("photo-as-shot")
        XCTAssertTrue(tapIfPresent("editor.crop") || tapIfPresent("Crop"), "no crop tool")
        pause(1)
        XCTAssertTrue(tapIfPresent("aspect.Original"), "no Original aspect")
        pause(0.8)
        shot("crop-original-aspect")
        for turn in 1...4 {
            XCTAssertTrue(tapIfPresent("crop.rotate"), "no Rotate button")
            pause(1.2)
            shot("rotated-\(turn * 90)-degrees")
        }
        // A crop and straighten turn with the photo.
        let box = element("cropRect").frame
        let corner = element("cropHandle.topLeft").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        corner.press(forDuration: 0.1, thenDragTo: corner.withOffset(CGVector(dx: box.width * 0.3, dy: box.height * 0.15)), withVelocity: .slow, thenHoldForDuration: 0.3)
        let straighten = element("slider.straighten")
        if straighten.exists, straighten.isHittable { drag(straighten, from: 0.5, to: 0.58) }
        pause(0.8)
        shot("cropped-and-straightened")
        XCTAssertTrue(tapIfPresent("crop.rotate"), "no Rotate button")
        pause(1.2)
        shot("crop-turned-with-the-photo")
        XCTAssertTrue(tapIfPresent("crop.done"), "no Done button")
        pause(1)
        shot("rotated-edit")

        // Masks and Retouch work on the turned photo.
        func move(_ target: XCUIElement, by offset: CGVector) {
            let grip = target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            grip.press(forDuration: 0.1, thenDragTo: grip.withOffset(offset), withVelocity: .slow, thenHoldForDuration: 0.3)
            pause(0.5)
        }
        tab("Masks")
        XCTAssertTrue(tapIfPresent("mask.create.Radial gradient"), "couldn't create a radial mask")
        pause(0.8)
        shot("new-mask-upright-on-the-turned-photo")
        move(element("mask.handle.center"), by: CGVector(dx: 25, dy: -30))
        let exposure = element("mask.slider.light.exposure")
        if reveal(exposure, label: "Exposure") {
            drag(exposure, from: 0.5, to: 0.72)
        } else {
            XCTFail("couldn't find the mask's exposure slider")
        }
        shot("mask-moved-and-brightened")
        XCTAssertTrue(tapIfPresent("editor.retouch") || tapIfPresent("view.retouch"), "no Retouch button")
        pause(1)
        app.buttons["Clone"].firstMatch.tap()
        let canvas = element("retouch.canvas")
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.55))
            .press(forDuration: 0.3, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.57)), withVelocity: .slow, thenHoldForDuration: 0.2)
        pause(1)
        XCTAssertTrue(element("retouch.source").exists, "no source for the clone spot")
        move(element("retouch.source"), by: CGVector(dx: -30, dy: 25))
        shot("clone-on-the-turned-photo")
        XCTAssertTrue(tapIfPresent("retouch.done"), "no Done button")
        pause(0.8)

        if !tapIfPresent("editor.back", timeout: 2) { app.navigationBars.buttons.firstMatch.tap() }
        pause(1.5)
        shot("library-shows-the-turn")
        XCTAssertTrue(tapIfPresent("library.photo.0", timeout: 10), "didn't get back to the library")
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120), "the photo didn't reopen")
        pause(1)
        shot("reopened-still-turned")
    }

    // MARK: Helpers

    /// Recovering from failures: a Detail change whose decode fails leaves the photo
    /// open with a note (it used to close it), and a save that fails can be tried
    /// again (it used to count as saved). Both failures are simulated by launch hooks.
    func testRecoveringFromFailures() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tour-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: UITestConfig.libraryPath), to: library)
        app = UITestConfig.makeApp()
        app.launchArguments = [
            "-FixtureLibrary", library.path, "-ResetState", "YES", "-ApplePersistenceIgnoreState", "YES",
            "-OpenAssetIndex", "0", "-FailRedecodes", "YES", "-FailSaves", "1",
            "-SetParams", "light.exposure=0.5,detail.noiseReduction=60",
        ]
        app.launch()
        XCTAssertTrue(waitUntilEnabled("editor.export", timeout: 120), "the editor never finished decoding")
        let note = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'show the Detail change'")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 30), "no note about the failed decode")
        shot("failed-detail-decode-note")
        pause(2)
        XCTAssertFalse(element("editor.retry").exists, "the editor gave up on the photo")
        shot("photo-still-open")

        let saveNow = app.buttons["Save edit now"]
        element("editor.more").tap()
        XCTAssertTrue(saveNow.waitForExistence(timeout: 3))
        shot("save-edit-now")
        saveNow.tap()
        pause(1)
        XCTAssertTrue(waitForJobs(timeout: 180), "the save never ended")
        if element("jobTray").exists {
            element("jobTray").tap()
            shot("save-failed-in-job-tray")
            element("jobTray").tap()
            pause(0.5)
        }
        element("editor.more").tap()
        XCTAssertTrue(saveNow.waitForExistence(timeout: 3))
        XCTAssertTrue(saveNow.isEnabled, "the failed save counted as saved")
        shot("save-edit-now-still-available")
        saveNow.tap()
        pause(1)
        XCTAssertTrue(waitForJobs(timeout: 180), "the second save never ended")
        let recipe = library.appending(path: ".raweditor/DSC04921.ARW.recipe.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: recipe.path), "trying again didn't save")
        element("editor.more").tap()
        XCTAssertTrue(saveNow.waitForExistence(timeout: 3))
        XCTAssertFalse(saveNow.isEnabled)
        shot("saved-on-the-second-try")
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

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func shot(_ name: String) {
        pause(0.8)
        step += 1
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let file = output.appending(path: String(format: "%02d-%@.png", step, name))
        try? screenshot.pngRepresentation.write(to: file)
    }

    private func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    private func tab(_ title: String) {
        let segment = app.segmentedControls.buttons[title].firstMatch
        if segment.waitForExistence(timeout: 3) {
            segment.tap()
        } else {
            XCTFail("no \(title) tab")
        }
        pause(0.8)
    }

    @discardableResult
    private func tapIfPresent(_ id: String, timeout: TimeInterval = 3) -> Bool {
        let target = element(id)
        guard target.waitForExistence(timeout: timeout), target.isHittable else { return false }
        target.tap()
        return true
    }

    private func waitUntilEnabled(_ id: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element(id).exists, element(id).isEnabled { return true }
            pause(0.5)
        }
        return false
    }

    /// Drags along a slider from one fraction of its width to another.
    private func drag(_ slider: XCUIElement, from: CGFloat, to: CGFloat) {
        let start = slider.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.5))
        let end = slider.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.5))
        start.press(forDuration: 0.15, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        pause(0.5)
    }

    /// Brings `target` on screen by tapping its text label, which XCUITest scrolls into
    /// view first. Dragging the panel to scroll it can grab a control instead (a color
    /// wheel, or a point on the tone curve).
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

    /// Picks a canvas background from the editor's More menu (iPhone) or view bar.
    private func chooseBackground(_ name: String) -> Bool {
        let opened = tapIfPresent("editor.more", timeout: 2) || tapIfPresent("canvasBackground", timeout: 2)
        guard opened else { return false }
        pause(0.6)
        let submenu = app.buttons["Background"].firstMatch
        if submenu.waitForExistence(timeout: 2) { submenu.tap(); pause(0.5) }
        let option = app.buttons[name].firstMatch
        guard option.waitForExistence(timeout: 2) else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.12)).tap()
            return false
        }
        option.tap()
        pause(0.8)
        return true
    }
}
