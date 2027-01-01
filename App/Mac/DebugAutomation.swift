#if DEBUG
#if os(macOS)
import AppKit
#endif
import EditorCore
import MetalKit
import SwiftUI

/// Development-only hooks for driving the app (the photo, tab and demo hooks also
/// work in the iOS simulator) without screen-recording access,
/// e.g. for App Store screenshots:
/// - `-OpenFirstAsset YES` opens the first photo, `-OpenAsset <file name>` that one, or
///   `-OpenAssetIndex <n>` the n-th;
/// - then `-SetParams "effects.vignette.amount=100,light.exposure=0.5"` sets scalar
///   parameters, as if each slider had been moved;
/// - then `-AutoTone YES`, `-MatchCameraJPEG YES`, `-ApplyPreset <name>` and `-EditorTab <presets|light|color|effects|detail|masks|finish>`;
/// - `-EditorMode <crop|retouch>` enters Crop or Retouch mode, and `-DebugViewportWidth <pt>`
///   constrains the iOS root view width for testing narrow layouts (e.g. 320 pt);
/// - `-OpenWheel <shadows|midtones|highlights|global>` opens that color wheel, and
///   `-ScrollTo <view id>` scrolls the panel to a section (`section.grading`);
/// - `-HideSidebar YES` collapses the sidebar, and `-WindowSize 1024x700` sizes the Mac
///   window (in points) to check layouts at smaller sizes than the default;
/// - `-SnapshotTo <dir>` writes a PNG of the window every two seconds, with the photo
///   painted in (window snapshots leave Metal content blank);
/// - `-WatermarkLogo <file>` imports a logo (an SVG goes through `SVGToPDF`, as
///   in the Finish tab) and makes it the photo's watermark;
/// - `-DebugCheckerViolation YES` makes one UI call off the main thread, to test the checkers;
/// - `-DebugMemoryAlarm YES` raises one memory alarm, to test that scripts/test-ui.sh collects them;
/// - `-OpenURL <link or file>` opens a share link or a photo file as if handed to the app;
/// - on iOS, the Darwin notification `memoryWarningNotification` simulates a memory warning;
/// - `-ReopenEditor YES` then leaves the editor (saving), waits for the save and opens
///   the photo again, logging `REOPEN` lines with the editor's phase (issue #3);
/// - `-PasteAIMask <subject|people|sky|background>` pastes an edit holding that AI mask,
///   as the paste sheet does (`-ClearAIMaskCache YES` first forgets computed masks); `-SaveThenRevert YES` saves the edit and reverts at once,
///   while the save is still rendering (with `-ReopenEditor YES` to see what stuck);
/// - `-SetParamsSteps "detail.noiseReduction=10,20,30"` sets a parameter to each value
///   in turn, `-SetParamsStepDelay <s>` (0.4) apart, like a slider dragged with pauses;
/// - `-BulkApplyPreset <name>` applies a preset to the album's photos as a bulk edit
///   (`-BulkAsset <file name>` to only that one, from All Photos); `-FailSaves <n>` makes the next n saves
///   to the folder library fail; `-FailRedecodes YES` fails every re-decode;
/// - `-DemoMaskOverlay YES` walks through the mask overlay's auto-hide (add a radial
///   mask, raise its exposure, then move it), four seconds per step, for snapshots.
/// - `-LogDisplayRange YES` logs a `DISPLAY` line every two seconds while a photo is
///   open: the screen's current EDR headroom, whether the canvas asks for EDR, and how
///   much of the frame it draws is brighter than SDR white, which no saved or exported
///   file can hold (the overexposed-exports report).
enum DebugAutomation {
    /// The Finish tab's logo import, without the file picker.
    @MainActor
    static func setWatermarkLogo(_ path: String, editor: EditorModel) async {
        guard let store = editor.app.lutStore.logos else { return }
        let url = URL(fileURLWithPath: path)
        do {
            let logo = url.pathExtension.lowercased() == "svg"
                ? try store.importLogo(pdf: try await SVGToPDF.convert(try Data(contentsOf: url)), name: url.deletingPathExtension().lastPathComponent)
                : try store.importLogo(from: url)
            editor.set(.watermarkSize, .scalar(12))
            editor.set(.watermarkOpacity, .scalar(90))
            editor.set(.watermark, .watermark(Watermark(logo: logo, position: .bottomRight)))
        } catch {
            print("WatermarkLogo: \(error)")
        }
    }

    /// Calls a UI method off the main thread once and makes the main thread wait on
    /// lower-priority work, on purpose, so the checker run (`scripts/test-checkers.sh`)
    /// can prove both checkers report what they should.
    static func checkerViolation() {
        #if os(macOS)
        let box = UncheckedSendableBox(NSView())
        DispatchQueue.global().async { box.value.needsLayout = true }
        #else
        let box = UncheckedSendableBox(UIView())
        DispatchQueue.global().async { box.value.setNeedsLayout() }
        #endif
        // And a priority inversion for the Thread Performance Checker: the main
        // thread waits on work running at a lower quality of service.
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async { done.signal() }
        done.wait()
    }

    #if os(iOS)
    /// UI tests (InterruptionTests) post this Darwin notification to simulate a
    /// memory warning; the app passes it on as the real notification, so every
    /// handler that frees memory runs.
    static let memoryWarningNotification = "com.chriskonstad.lighteditor.debug.memoryWarning"

    static func listenForSimulatedMemoryWarnings() {
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            Task { @MainActor in
                NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: UIApplication.shared)
            }
        }, memoryWarningNotification as CFString, nil, .deliverImmediately)
    }
    #endif

    private final class UncheckedSendableBox<T>: @unchecked Sendable {
        let value: T
        init(_ value: T) { self.value = value }
    }

    @MainActor
    static func start(app: AppModel) {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "DebugCheckerViolation") { checkerViolation() }
        if defaults.bool(forKey: "DebugMemoryAlarm") { MemoryAlarm.raise(.overdraw, "A test alarm (-DebugMemoryAlarm)") }
        if defaults.bool(forKey: "DemoJob") {
            app.jobs.run("Exporting 2 photos", detail: "1 of 2 · DSC04921.ARW", photos: 2) { reporter in
                reporter.progress(0.45, detail: "1 of 2 · DSC04921.ARW", remaining: 1)
                try? await Task.sleep(for: .seconds(60))
            }
        }
        // `-OpenURL <url or file path>`: what the share extension's link or Photos' Edit With
        // hands the app, delivered in the same launch. Handing a URL to a running app from a
        // UI test could start a second copy without the test's arguments, on the real library.
        if let target = defaults.string(forKey: "OpenURL") {
            let url = target.hasPrefix("/") ? URL(fileURLWithPath: target) : URL(string: target)
            if let url { app.open(url) }
        }
        #if os(iOS)
        listenForSimulatedMemoryWarnings()
        #endif
        if defaults.bool(forKey: "LogDisplayRange") { logDisplayRange(app: app) }
        if let name = defaults.string(forKey: "BulkApplyPreset") {
            Task {
                for _ in 0..<100 where app.assets.count == 0 { try? await Task.sleep(for: .milliseconds(200)) }
                guard let preset = app.presets.first(where: { $0.name == name }) else { return }
                let file = defaults.string(forKey: "BulkAsset")
                func matches(_ asset: PhotoAsset) -> Bool { file.map { asset.id == $0 || asset.id.hasSuffix("/" + $0) } ?? true }
                if file != nil {
                    // All Photos, so the photo is in the grid whatever kind it is.
                    app.album = .recents
                    for _ in 0..<100 where !(0..<app.assets.count).contains(where: { matches(app.assets[$0]) }) {
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                }
                let targets = (0..<app.assets.count).map { app.assets[$0] }.filter(matches)
                app.bulkApply(.preset(preset, amount: 1), to: targets, label: "Applying “\(name)”")
            }
        }
        let name = defaults.string(forKey: "OpenAsset")
        let index = defaults.object(forKey: "OpenAssetIndex") != nil ? defaults.integer(forKey: "OpenAssetIndex") : nil
        if defaults.bool(forKey: "OpenFirstAsset") || name != nil || index != nil {
            Task {
                for _ in 0..<100 where app.assets.count <= (index ?? 0) { try? await Task.sleep(for: .milliseconds(200)) }
                let assets = (0..<app.assets.count).map { app.assets[$0] }
                let picked = index.flatMap { $0 < assets.count ? assets[$0] : nil }
                guard let asset = picked ?? name.map({ name in assets.first { $0.id == name || $0.id.hasSuffix("/" + name) } }) ?? assets.first else { return }
                app.editing = asset
                for _ in 0..<150 where app.activeEditor?.phase != .ready { try? await Task.sleep(for: .milliseconds(200)) }
                guard let editor = app.activeEditor else { return }
                if let preset = defaults.string(forKey: "ApplyPreset"), let match = app.presets.first(where: { $0.name == preset }) {
                    editor.apply(match)
                }
                if defaults.bool(forKey: "AutoTone") { editor.autoTone() }
                if defaults.bool(forKey: "MatchCameraJPEG") { editor.matchCameraJPEG() }
                if defaults.bool(forKey: "SaveNow") {
                    editor.saveIfNeeded(priority: .now)
                    try? await Task.sleep(for: .milliseconds(200))
                    for _ in 0..<300 where app.jobs.jobs.contains(where: \.isActive) { try? await Task.sleep(for: .milliseconds(200)) }
                }
                for pair in (defaults.string(forKey: "SetParams") ?? "").split(separator: ",") {
                    let parts = pair.split(separator: "=", maxSplits: 1)
                    guard parts.count == 2, let value = Double(parts[1]) else { continue }
                    let key = ParamKey(String(parts[0]))
                    editor.setLive(key, value)
                    editor.commit(key)
                }
                if let steps = defaults.string(forKey: "SetParamsSteps") {
                    let parts = steps.split(separator: "=", maxSplits: 1)
                    let delay = defaults.object(forKey: "SetParamsStepDelay") != nil ? defaults.double(forKey: "SetParamsStepDelay") : 0.4
                    if parts.count == 2 {
                        let key = ParamKey(String(parts[0]))
                        for value in parts[1].split(separator: ",").compactMap({ Double($0) }) {
                            editor.setLive(key, value)
                            editor.commit(key)
                            try? await Task.sleep(for: .seconds(delay))
                        }
                    }
                }
                if let kind = defaults.string(forKey: "PasteAIMask").flatMap(AIMaskKind.init(rawValue:)) {
                    var source = Recipe()
                    let mask = MaskLayer(name: kind.displayName, order: 1, components: [MaskComponent(shape: .ai(kind: kind))], adjustments: [.exposure: 1])
                    source.setMask(mask, at: app.clock.now())
                    editor.paste(RecipeClip(recipe: source, sourceName: "Test", sourceDefaults: editor.defaults), groups: [.masks], mode: .set)
                    editor.selectMask(mask.id)
                }
                if defaults.bool(forKey: "SaveThenRevert") {
                    editor.saveIfNeeded(priority: .now)
                    editor.revertToOriginal()
                }
                if let safeAction = defaults.string(forKey: "SafeOpenAction") {
                    let delay = defaults.double(forKey: "SafeOpenActionDelay")
                    if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                    switch safeAction {
                    case "restore": editor.restoreSafeOpenEdits()
                    case "discard":
                        editor.discardSafeOpenEdits()
                        try? await Task.sleep(for: .milliseconds(200))
                        for _ in 0..<150 where app.jobs.jobs.contains(where: \.isActive) { try? await Task.sleep(for: .milliseconds(200)) }
                    default: break
                    }
                }
                if let range = defaults.string(forKey: "OpenWheel").flatMap(ToneRange.init(rawValue:)) { editor.wheelToOpen = range }
                if let tab = defaults.string(forKey: "EditorTab").flatMap(EditorModel.Tab.init(rawValue:)) { editor.tab = tab }
                if let mode = defaults.string(forKey: "EditorMode") {
                    if mode == "crop" { editor.isCropping = true }
                    else if mode == "retouch" { editor.isRetouching = true }
                }
                if let target = defaults.string(forKey: "ScrollTo") { editor.panelScrollTarget = target }
                if let path = defaults.string(forKey: "WatermarkLogo") { await setWatermarkLogo(path, editor: editor) }
                if defaults.bool(forKey: "DemoMaskOverlay") { await demoMaskOverlay(editor) }
                if defaults.bool(forKey: "ReopenEditor") { await reopen(asset, app: app) }
            }
        }
        #if os(macOS)
        if let size = defaults.string(forKey: "WindowSize")?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
            Task {
                // The window appears a moment after launch, and SwiftUI restores its saved
                // frame then, so set the size once it's there and again shortly after.
                for _ in 0..<8 {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard let window = NSApp.windows.first(where: \.isVisible) else { continue }
                    var frame = window.frame
                    frame.origin.y += frame.height - size[1]
                    frame.size = CGSize(width: size[0], height: size[1])
                    window.setFrame(frame, display: true)
                }
            }
        }
        if defaults.bool(forKey: "HideSidebar") {
            Task {
                // The split view shows up a moment after launch, and again whenever the
                // detail changes, so keep it collapsed for a while.
                for _ in 0..<40 {
                    try? await Task.sleep(for: .milliseconds(250))
                    func splits(in view: NSView) -> [NSSplitView] {
                        ((view as? NSSplitView).map { [$0] } ?? []) + view.subviews.flatMap(splits)
                    }
                    guard let root = NSApp.windows.first(where: \.isVisible)?.contentView else { continue }
                    for split in splits(in: root) {
                        if let item = (split.delegate as? NSSplitViewController)?.splitViewItems.first, item.behavior == .sidebar, !item.isCollapsed {
                            item.isCollapsed = true
                        }
                    }
                }
            }
        }
        if let directory = defaults.string(forKey: "SnapshotTo") {
            Task {
                var index = 0
                while true {
                    try? await Task.sleep(for: .seconds(2))
                    // The window's frame view, so the title bar and toolbar are in it too.
                    guard let view = NSApp.windows.first(where: \.isVisible)?.contentView?.superview,
                          let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                    view.cacheDisplay(in: view.bounds, to: rep)
                    if let editor = app.activeEditor { drawCanvases(of: view, into: rep, renderer: editor.renderer) }
                    let url = URL(fileURLWithPath: directory).appending(path: String(format: "snapshot-%03d.png", index))
                    try? rep.representation(using: .png, properties: [:])?.write(to: url)
                    if let editor = app.activeEditor {
                        // The Metal canvas doesn't appear in cached snapshots; save what it shows.
                        let renderer = editor.renderer
                        let status = "frames=\(renderer.framesDrawn) drawable=\(renderer.lastDrawableSize) phase=\(editor.phase)"
                        try? Data(status.utf8).write(to: URL(fileURLWithPath: directory).appending(path: "renderer.txt"))
                        if let image = renderer.image,
                           let cg = RenderContext.shared.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: RenderContext.displayP3) {
                            let canvas = NSBitmapImageRep(cgImage: cg)
                            try? canvas.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appending(path: "canvas.png"))
                        }
                    }
                    index += 1
                }
            }
        }
        #endif
    }

    /// Leaves the editor (which saves any edit), waits for the save, then opens the
    /// same photo again and logs how that went: issue #3's steps, without taps.
    /// `NSLog`, not `print`, so the lines reach `log show` from a simulator.
    @MainActor
    private static func reopen(_ asset: PhotoAsset, app: AppModel) async {
        NSLog("REOPEN phase before closing: \(String(describing: app.activeEditor?.phase))")
        app.editing = nil
        try? await Task.sleep(for: .seconds(1))
        for _ in 0..<600 where app.jobs.jobs.contains(where: \.isActive) { try? await Task.sleep(for: .milliseconds(200)) }
        NSLog("REOPEN jobs done, opening again")
        app.editing = asset
        for _ in 0..<150 {
            try? await Task.sleep(for: .milliseconds(200))
            guard let phase = app.activeEditor?.phase else { continue }
            if phase == .ready { break }
            if case .failed = phase { break }
        }
        NSLog("REOPEN phase after reopening: \(String(describing: app.activeEditor?.phase))")
    }

    /// Every two seconds while a photo is open, logs what the canvas puts on screen:
    /// the screen's EDR headroom now (how far past SDR white it can show), whether the
    /// canvas's layer asks for EDR, and the share of the last frame's pixels brighter
    /// than SDR white, with the brightest. `NSLog`, so the lines reach `log show`.
    @MainActor
    private static func logDisplayRange(app: AppModel) {
        Task {
            while true {
                try? await Task.sleep(for: .seconds(2))
                guard let renderer = app.activeEditor?.renderer, let frame = renderer.lastFrame,
                      let view = metalView(of: renderer) else { continue }
                let wantsEDR = (view.layer as? CAMetalLayer)?.wantsExtendedDynamicRangeContent ?? false
                #if os(macOS)
                let headroom = view.window?.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1
                #else
                let headroom = view.window?.screen.currentEDRHeadroom ?? 1
                #endif
                let (overWhite, brightest) = brightness(of: frame)
                NSLog("DISPLAY headroom=%.2f wantsEDR=%@ overWhite=%.2f%% brightest=%.3f",
                      Double(headroom), wantsEDR ? "yes" : "no", overWhite * 100, brightest)
            }
        }
    }

    /// The share of `frame`'s pixels with a channel above 1 in extended linear
    /// Display P3, the drawable's space, and the largest channel value, from a copy
    /// at most 512 pixels across.
    private static func brightness(of frame: CIImage) -> (overWhite: Double, brightest: Float) {
        let scale = min(1, 512 / max(frame.extent.width, frame.extent.height))
        let small = frame.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let bounds = small.extent.integral
        let width = Int(bounds.width), height = Int(bounds.height)
        guard width > 0, height > 0 else { return (0, 0) }
        var pixels = [Float](repeating: 0, count: width * height * 4)
        RenderContext.shared.render(small, toBitmap: &pixels, rowBytes: width * 16, bounds: bounds,
                                    format: .RGBAf, colorSpace: RenderContext.linearP3)
        var over = 0
        var brightest: Float = 0
        for index in 0..<(width * height) {
            let value = max(pixels[index * 4], pixels[index * 4 + 1], pixels[index * 4 + 2])
            if value > 1.001 { over += 1 }
            brightest = max(brightest, value)
        }
        return (Double(over) / Double(width * height), brightest)
    }

    /// The Metal view the renderer draws into.
    @MainActor
    private static func metalView(of renderer: PreviewRenderer) -> MTKView? {
        #if os(macOS)
        let roots = NSApp.windows.compactMap(\.contentView)
        func find(_ view: NSView) -> MTKView? {
            if let metal = view as? MTKView, metal.delegate === renderer { return metal }
            return view.subviews.lazy.compactMap(find).first
        }
        #else
        let roots: [UIView] = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        func find(_ view: UIView) -> MTKView? {
            if let metal = view as? MTKView, metal.delegate === renderer { return metal }
            return view.subviews.lazy.compactMap(find).first
        }
        #endif
        return roots.lazy.compactMap(find).first
    }

    /// The same model calls the Masks panel and canvas make.
    @MainActor
    private static func demoMaskOverlay(_ editor: EditorModel) async {
        let step = Duration.seconds(4)
        editor.addMask(.radial(center: NormalizedPoint(x: 0.5, y: 0.6), radiusX: 0.3, radiusY: 0.25, angle: 0, feather: 0.5))
        print("DEMO step 1: added mask, overlay \(editor.showMaskOverlay)")
        try? await Task.sleep(for: step)
        editor.setMaskValueLive(.exposure, 1.5)
        editor.commitMaskValue(.exposure)
        print("DEMO step 2: exposure +1.5, overlay \(editor.showMaskOverlay)")
        try? await Task.sleep(for: step)
        editor.editSelectedShape("Move") { $0 = .radial(center: NormalizedPoint(x: 0.4, y: 0.6), radiusX: 0.3, radiusY: 0.25, angle: 0, feather: 0.5) }
        print("DEMO step 3: moved the mask, overlay \(editor.showMaskOverlay)")
        try? await Task.sleep(for: step)
        editor.setMaskValueLive(.exposure, 1.0)
        editor.commitMaskValue(.exposure)
        print("DEMO step 4: exposure +1.0, overlay \(editor.showMaskOverlay)")
    }

    #if os(macOS)
    /// Paints the renderer's last frame where its Metal view sits, since
    /// `cacheDisplay` leaves Metal content blank: so the snapshot shows the
    /// window as it looks, e.g. for App Store screenshots.
    @MainActor
    private static func drawCanvases(of root: NSView, into rep: NSBitmapImageRep, renderer: PreviewRenderer) {
        guard let frame = renderer.lastFrame,
              let cg = RenderContext.shared.createCGImage(frame, from: frame.extent, format: .RGBA8, colorSpace: RenderContext.displayP3) else { return }
        func metalViews(in view: NSView) -> [MTKView] {
            (view as? MTKView).map { [$0] } ?? view.subviews.flatMap(metalViews)
        }
        guard let canvas = metalViews(in: root).first(where: { $0.delegate === renderer }),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        let rect = canvas.convert(canvas.bounds, to: root)
        // The context works in points (the rep's size) from the bottom left; a flipped
        // root view's coordinates start at the top.
        let y = root.isFlipped ? root.bounds.height - rect.maxY : rect.minY
        let target = CGRect(x: rect.minX, y: y, width: rect.width, height: rect.height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.draw(cg, in: target)
        NSGraphicsContext.restoreGraphicsState()
    }
    #endif
}
#endif
