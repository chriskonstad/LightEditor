import CoreImage
import EditorCore
import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

/// State for editing one photo.
///
/// The recipe is the single source of truth. Every change rebuilds the Core Image
/// graph on the cached decode (cheap) and hands it to the preview renderer, which
/// draws at most once per frame. RAW-stage changes re-decode in the background
/// while the old decode stays on screen.
@MainActor
@Observable
final class EditorModel: Identifiable {
    enum Phase: Equatable {
        case opening(String)
        case decoding
        case ready
        case failed(String)
    }

    /// In picker order. Presets come first: they set the sliders the other tabs
    /// then fine-tune. The editor still opens on Light.
    enum Tab: String, CaseIterable, Identifiable {
        case presets, light, color, effects, detail, masks, finish
        var id: String { rawValue }
        var title: String { rawValue.capitalized }

        var systemImage: String {
            switch self {
            case .light: "sun.max"
            case .color: "drop.halffull"
            case .effects: "camera.filters"
            case .detail: "camera.aperture"
            case .masks: "circle.dashed.inset.filled"
            case .presets: "square.grid.2x2"
            case .finish: "photo.artframe"
            }
        }
    }

    struct Step: Identifiable, Equatable {
        let id = UUID()
        var label: String
        var recipe: Recipe
        var date = Date()
    }

    let app: AppModel
    let asset: PhotoAsset
    nonisolated let id: String

    struct SafeOpenRecovery: Equatable {
        var stored: Recipe?
        var draft: Recipe?
        /// The draft's recent undo steps, oldest first, when it was saved with them.
        var history: DraftHistory?

        /// What can be left out when restoring: the draft's steps when it has them, so
        /// the last few can be dropped; otherwise the tools the edit uses.
        var steps: [DraftHistory.Step] { draft != nil ? history?.steps ?? [] : [] }
        var tools: [EditTool] { steps.isEmpty ? (draft ?? stored)?.editedTools ?? [] : [] }
    }

    private(set) var session: EditingSession?
    private(set) var info: SourceInfo? { didSet { refreshCanvasAspect() } }
    private(set) var filename: String = ""
    private(set) var phase: Phase = .opening("Opening…")
    private(set) var isRedecoding = false
    private(set) var foreignEdit: String?
    /// Non-nil when the photo opened in safe mode after a previous foreground crash.
    private(set) var safeOpenRecovery: SafeOpenRecovery? {
        didSet { if safeOpenRecovery == nil { recoveryExcludedSteps = []; recoveryExcludedTools = [] } }
    }
    /// Recovered steps (indexes into `SafeOpenRecovery.steps`) to leave out when restoring.
    var recoveryExcludedSteps: Set<Int> = []
    /// Tools to leave out when restoring an edit recovered without steps.
    var recoveryExcludedTools: Set<EditTool> = []
    private var storedBaseline: DraftBaseline = .none

    private(set) var recipe = Recipe() {
        willSet {
            if !newValue.isIdentity {
                if safeOpenRecovery != nil {
                    safeOpenRecovery = nil
                    CrashGuard.shared.resolveSafeOpen(for: asset.id)
                }
                CrashGuard.shared.beginEditing(assetID: asset.id)
            }
        }
        didSet {
            dropStaleTonePick(since: oldValue)
            if Self.analysisInputs(recipe) != Self.analysisInputs(oldValue) {
                // Paste, undo, a preset or a Detail reset can bring AI masks or Remove
                // spots this photo hasn't computed, or move pixels (lens corrections),
                // which needs new ones. The preview shows a missing one as nothing while
                // the saved image has it, so compute what's missing, whatever the change.
                computeMissingAIMasks()
                computeMissingInpaints()
            }
            refreshCanvasAspect()
            render()
        }
    }

    /// What AI masks and Remove fills depend on.
    private struct AnalysisInputs: Equatable {
        var lensCorrection: Double?
        var shapes: Set<MaskShape>
        var removals: [RetouchSpot]
    }

    private static func analysisInputs(_ recipe: Recipe) -> AnalysisInputs {
        AnalysisInputs(
            lensCorrection: recipe.analysisStage.lensCorrection,
            shapes: Set(recipe.masks.flatMap(\.components).map(\.shape).filter(\.isAI)),
            removals: recipe.retouches.filter { $0.kind == .remove }
        )
    }
    private var savedParams: [ParamKey: ParamValue] = [:]
    private(set) var history: [Step] = []
    private(set) var historyIndex = 0
    var snapshots: [Step] = []

    let renderer = PreviewRenderer()
    var compare = false { didSet { render() } }
    /// Hides all editor HUD, bars, inspector, filmstrip and overlays for full-screen viewing.
    /// Toggled by one tap on the photo.
    var fullScreen = false
    var showClipping = false { didSet { render() } }
    /// Starts with the divider in the middle of what's on screen.
    var splitView = false { didSet { if splitView { splitPosition = 0.5 }; render() } }
    /// Where the before/after divider sits, as a fraction of the view's width,
    /// so it stays put while the photo zooms and pans under it.
    var splitPosition = 0.5 { didSet { if renderer.split != nil { renderer.split = splitPosition } } }
    /// Split is off while cropping, masking or retouching, whose handles its divider would cover.
    var showsSplit: Bool { splitView && !compare && !isCropping && !paintsOnPhoto }
    /// Parameters temporarily hidden while their control is pressed and held.
    private(set) var hiddenKeys: Set<ParamKey> = [] { didSet { render() } }
    /// "Without Exposure", shown on the photo while a control is held.
    private(set) var hiddenLabel: String?
    /// A section of the control panel to scroll to, by view id (e.g. "section.grading");
    /// the panel clears it once it has scrolled.
    var panelScrollTarget: String?
    /// A color wheel to open the next time the wheels appear (debug automation).
    var wheelToOpen: ToneRange?
    /// The held HSL slider's control, for the band view's chroma gate; nil for a swatch.
    var hslSelectionComponent: HSLComponent?
    /// While an HSL swatch or slider is held: show which colors that band affects.
    var hslSelection: HueBand? {
        didSet {
            hiddenLabel = hslSelection.map { "Showing \($0.displayName.lowercased())s" }
            render()
        }
    }

    // Tone curve (EditorModel+ToneCurve)
    /// The curve the graph shows and the tone picker adjusts.
    var curveChannel = ToneCurveChannel.rgb
    var isPickingTone = false {
        didSet {
            guard !isPickingTone else { return }
            tonePick = nil
            toneLoupe = nil
            showsToneLoupe = false
        }
    }
    var tonePick: TonePick?
    /// The photo around the finger while picking.
    var toneLoupe: SendableImage?
    /// While a finger is picking. The histogram makes way for the loupe.
    var showsToneLoupe = false
    /// The curve and the point the photo's handle is moving.
    @ObservationIgnored var toneDrag: (points: [CurvePoint], index: Int)?
    @ObservationIgnored var tonePickTask: Task<Void, Never>?
    @ObservationIgnored var tonePickWaiting: (point: NormalizedPoint, pointsWide: CGFloat, loupeSpan: CGFloat?)?
    /// What the last frame was graded from, to measure the same pixels.
    @ObservationIgnored private(set) var tonePickSource: (image: CIImage, inputs: GradeInputs)?

    // Level by line (EditorModel+LevelLine)
    /// Placing two points on something level or upright, in Crop. The crop box steps
    /// aside meanwhile.
    var isDrawingLevelLine = false {
        didSet {
            guard !isDrawingLevelLine else { return }
            levelLoupe = nil
            levelLoupeWaiting = nil
        }
    }
    /// The photo under the point being placed.
    var levelLoupe: SendableImage?
    @ObservationIgnored var levelLoupeTask: Task<Void, Never>?
    @ObservationIgnored var levelLoupeWaiting: (point: NormalizedPoint, pointsWide: CGFloat, span: CGFloat)?

    // Masks
    var selectedMaskID: UUID? { didSet { render() } }
    var selectedComponentID: UUID? { didSet { if selectedComponentID != oldValue { isMovingMask = false } } }
    /// Whether the photo shows the selected part's move box instead of its own tool
    /// (painting, tapping). Picking another part turns it off.
    var isMovingMask = false { didSet { if isMovingMask { maskOverlay.refineSelection() } } }
    /// When the red overlay tints the selected mask: it hides on the first
    /// adjustment and comes back while the selection is refined.
    var maskOverlay = MaskOverlayVisibility() {
        didSet { if maskOverlay.overlayMask(selected: selectedMaskID) != oldValue.overlayMask(selected: selectedMaskID) { render() } }
    }
    /// The "Show overlay" toggle: reflects auto-hiding, and setting it is explicit.
    var showMaskOverlay: Bool {
        get { maskOverlay.isVisible }
        set { maskOverlay.setVisible(newValue) }
    }
    /// AI shapes being computed right now, for status rows.
    var computingAI: Set<MaskShape> = []
    /// AI shapes Vision found nothing for, with the reason.
    var aiFailures: [MaskShape: String] = [:]
    /// Brush settings, shared by every brush component.
    var brushSize = 0.04 { didSet { maskOverlay.refineSelection() } }
    var brushFeather = 0.5 { didSet { maskOverlay.refineSelection() } }
    var brushFlow = 1.0 { didSet { maskOverlay.refineSelection() } }
    var brushErase = false { didSet { maskOverlay.refineSelection() } }
    /// The stroke being painted, kept outside the recipe until the finger lifts.
    var paintingStroke: BrushStroke?
    /// AI masks and fills for this photo, per lens-correction setting (which moves pixels).
    var aiStore: AIMaskStore? { session.map { AIMaskStore.store(for: recipe.analysisKey(for: $0.original.key)) } }

    // Retouch
    /// Retouch starts at Fit; pinch with two fingers to zoom in while painting.
    var isRetouching = false {
        didSet {
            if isRetouching { fullScreen = false; isPickingTone = false }
            if isRetouching != oldValue {
                ActivityTrail.shared.record(.note, isRetouching ? "Opened Retouch" : "Closed Retouch")
                fitIfBordered()
            }
            render()
        }
    }
    var retouchKind: RetouchSpot.Kind = Inpainter.shared.isAvailable ? .remove : .heal
    var retouchBrushSize = 0.03
    /// The engine new Remove spots use: the last one picked, else LaMa + diffusion when this
    /// build has it and its license was accepted (see `DiffusionTerms`).
    var removeEngine: RemoveEngine = {
        let diffusionReady = DiffusionInpainter.shared.isAvailable && DiffusionTerms.accepted
        if let saved = RemoveEngine(rawValue: UserDefaults.standard.string(forKey: "removeEngine") ?? ""),
           saved != .diffusion || diffusionReady {
            return saved
        }
        return diffusionReady ? .diffusion : .standard
    }() {
        didSet { UserDefaults.standard.set(removeEngine.rawValue, forKey: "removeEngine") }
    }
    var selectedSpotID: UUID?
    var showSpots = true
    /// Remove spots whose fill is being computed.
    var inpainting: Set<UUID> = []
    var inpaintFailures: [UUID: String] = [:]
    var inpaintStore: InpaintStore? { session.map { InpaintStore.store(for: recipe.analysisKey(for: $0.original.key)) } }
    var isEditingMasks: Bool { tab == .masks && !isCropping && !isRetouching }
    /// Masks and retouch show the photo as cropped, but without its border. They're
    /// stored on the uncropped original; `frameMap` goes between the two.
    var paintsOnPhoto: Bool { isEditingMasks || isRetouching }
    /// Where the original's points are in the frame shown, border aside.
    private(set) var frameMap = FrameMap.identity(size: CGSize(width: 1, height: 1))
    var isCropping = false {
        didSet {
            if isCropping { fullScreen = false; isPickingTone = false }
            if isCropping != oldValue {
                ActivityTrail.shared.record(.note, isCropping ? "Opened Crop" : "Closed Crop")
                keepZoomIfSameFrame()
            }
            if !isCropping { editingCorners = false; choseFreeCrop = false; isDrawingLevelLine = false }
            refreshCanvasAspect()
            render()
        }
    }
    /// Placing the four perspective corners, inside the crop tool. The canvas then
    /// shows the photo before any perspective, straighten or crop, which is what the
    /// corners are placed on.
    var editingCorners = false { didSet { if editingCorners != oldValue { keepZoomIfSameFrame(); render() } } }
    /// `.actual(scale:)` is relative to the original's full resolution: 1 is 100%,
    /// one original pixel per screen pixel.
    var zoom: PreviewZoom = .fit {
        didSet {
            if case .fit = zoom { pan = .zero }
            switch (oldValue, zoom) {
            case (.fit, .actual(let scale)): ActivityTrail.shared.record(.note, "Zoomed in to \(Int((scale * 100).rounded()))%")
            case (.actual, .fit): ActivityTrail.shared.record(.note, "Zoomed to fit")
            default: break
            }
            // Draw at the new zoom right away; sharper tiles swap in as they decode.
            render()
        }
    }
    var tab: Tab = .light {
        didSet {
            if tab != oldValue { ActivityTrail.shared.record(.note, "Opened the \(tab.title) tab") }
            if tab != .light { isPickingTone = false }
            guard (oldValue == .masks) != (tab == .masks) else { return }
            fitIfBordered()
            render()
        }
    }

    /// Masks and retouch show the photo without its border. Without one that's the same
    /// frame as in the other tabs, so the zoom carries over; otherwise it goes back to Fit.
    private func fitIfBordered() {
        if Finishing.hasFrame(recipe), case .actual = zoom { zoom = .fit }
    }

    /// Crop shows the uncropped photo. Without a crop, straighten or perspective that's
    /// the same frame, so the zoom carries over; otherwise it goes back to Fit.
    private func keepZoomIfSameFrame() {
        if hasFrameGeometry, case .actual = zoom { zoom = .fit }
    }

    /// Whether crop, straighten, perspective or lens distortion make the edited frame differ from the original's.
    private var hasFrameGeometry: Bool {
        if case .crop(let geometry)? = recipe[.crop], !geometry.isIdentity { return true }
        if Finishing.hasFrame(recipe) { return true }
        if perspectiveCorners != nil { return true }
        return ([.perspectiveVertical, .perspectiveHorizontal, .perspectiveStretchHorizontal, .perspectiveStretchVertical] + LensCorrection.geometryKeys).contains { (recipe.scalar($0) ?? 0) != 0 }
    }
    var showExport = false
    var showSavedImage = false
    /// Goes up each time a save of this photo lands, so views can re-read the saved image.
    var savedRevision = 0
    var showPaste = false
    var selectedBand: HueBand = .red
    private(set) var histogram = Histogram.empty

    /// Presets tab state: the recipe before the preset, so Amount can re-apply it.
    private(set) var activePreset: Preset?
    private var presetBase: Recipe?
    var presetAmount = 1.0

    private(set) var base: DecodedImage? { didSet { refreshCanvasAspect() } }
    private var baseRawStage: RawStageParams?
    private var placeholder: CIImage?
    /// The library's rendition of the photo, fetched while the original loads.
    @ObservationIgnored private var quickPreviewTask: Task<Bool, Never>?
    private var decodeTask: Task<Void, Never>?
    private var histogramTask: Task<Void, Never>?
    private var draftWrite: Task<Void, Never>?
    private var historyNoticeTask: Task<Void, Never>?
    @ObservationIgnored var aiMaskTasks: [MaskShape: Task<Void, any Error>] = [:]
    /// "Undo: Exposure +0.50", shown on the photo briefly after undo or redo.
    private(set) var historyNotice: String?
    private var histogramPending = false
    private var dragStart: Recipe?
    @ObservationIgnored private nonisolated(unsafe) var memoryWarningObserver: (any NSObjectProtocol)?

    init(app: AppModel, asset: PhotoAsset) {
        self.app = app
        self.asset = asset
        self.id = asset.id
        renderer.onFrame = { [weak self] in self?.frameDrawn($0) }
        renderer.onStall = { [weak self] in self?.noteStalledFrame($0) }
        renderer.onOverdraw = { [weak self] in self?.noteOverdraw($0, $1) }
        renderer.onResize = { [weak self] _ in self?.canvasResized() }
        refreshCanvasAspect()
        // Posted on the main queue by `MemoryMonitor`, on iPhone, iPad and Mac.
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: .memoryPressure, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.trimPreviewMemory() }
        }
    }

    deinit {
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    var defaults: PhotoDefaults { info?.defaults ?? .generic }
    var isDirty: Bool { recipe.params != savedParams }
    var canUndo: Bool { historyIndex > 0 }
    var canRedo: Bool { historyIndex < history.count - 1 }
    /// The step Undo would take back, e.g. "Exposure +0.50", for the menu and tooltips.
    var undoLabel: String? { canUndo ? history[historyIndex].label : nil }
    /// The step Redo would bring back.
    var redoLabel: String? { canRedo ? history[historyIndex + 1].label : nil }
    var badge: String { info?.badge ?? "" }
    /// The last committed recipe (does not change mid-drag while a slider is live).
    var committedRecipe: Recipe { history.indices.contains(historyIndex) ? history[historyIndex].recipe : recipe }
    /// True while a live drag/scrub gesture is in progress before `commit`.
    var isLiveEditing: Bool { dragStart != nil }

    /// Whether a recipe value for this tab's group differs from the default.
    func hasEdits(_ group: PasteGroup) -> Bool { recipe.hasEdits(in: group) }

    // MARK: Opening

    func open() async {
        let library = app.library
        let asset = self.asset
        let needsSafeOpen = CrashGuard.shared.needsSafeOpen(for: asset.id)
        // 1. Whatever rendition is already in memory (the filmstrip's tile, or a preview
        //    fetched ahead), at once, and the library's current rendition as soon as it
        //    comes, while the original loads. Both are skipped in safe mode, so the
        //    original appears instead of an edited preview that may have crashed.
        if !needsSafeOpen {
            if let kept = app.previews.image(for: asset) { showPlaceholder(kept) }
            if !app.previews.hasPreview(for: asset) {
                let previews = app.previews
                quickPreviewTask = Task { [weak self] in
                    guard let quick = await library.quickPreview(for: asset, maxPixelSize: PreviewCache.previewPixels) else { return false }
                    previews.insertPreview(quick, for: asset)
                    guard let self, !Task.isCancelled else { return true }
                    self.showPlaceholder(quick)
                    return true
                }
            }
        }
        // 2. The original, downloading from iCloud if needed, at the same time.
        let useFallback = openAttempt >= 2
        let fallbackError = primaryOpenError
        let task = app.jobs.run("Loading original") { reporter in
            try await Self.loadSession(from: library, asset: asset, useFallback: useFallback, fallbackError: fallbackError) {
                reporter.progress($0, detail: "Downloading from iCloud")
            }
        }
        do {
            let session = try await task.value
            self.session = session
            filename = session.filename
            // No rendition from the library: the preview embedded in the file. It doesn't
            // hold up the decode.
            let url = session.original.url, quickPreview = quickPreviewTask
            Task { [weak self] in
                if await quickPreview?.value == true { return }
                guard let self, !self.hasSharpPlaceholder, let embedded = await Self.embeddedPreview(url) else { return }
                self.showPlaceholder(embedded.image)
            }
            let info = try await RawDecoder.shared.info(for: session.original)
            self.info = info
            Log.editor.notice("Opened \(info.isRAW ? "a RAW" : info.formatUnderRAWName.map { "a \($0) under a RAW's name" } ?? "a non-RAW", privacy: .public) photo: \(info.cameraModel ?? "unknown camera", privacy: .public), \(Int(info.nativeSize.width), privacy: .public)×\(Int(info.nativeSize.height), privacy: .public), decoder \(info.decoderVersion, privacy: .public)")
            let openedNote = "Opened \(info.isRAW ? "a RAW" : "a non-RAW") photo: \(info.cameraModel ?? "unknown camera"), \(Int(info.nativeSize.width))×\(Int(info.nativeSize.height)), RAW \(info.decoderVersion)"

            let baseRecipe = Recipe(decoder: DecoderPin(version: info.decoderVersion))
            storedBaseline = DraftBaseline.of(session.stored)
            var storedRecipe: Recipe?
            switch session.stored {
            case .ours(let stored):
                storedRecipe = stored
            case .foreign(let identifier):
                foreignEdit = "Edited in \(Self.appName(identifier)). Editing starts from the original, and saving replaces those edits."
            case .unreadable(let reason):
                foreignEdit = Self.unreadableEditNotice(reason)
            case .none:
                break
            }
            // Edits that never reached the library, dropped if the stored edit changed or was deleted.
            // Never auto-apply a legacy (un-baselined) draft over an unreadable stored edit.
            let storedParams = storedRecipe?.params ?? [:]
            let loadedDraft = (Self.canRestoreLegacyDraft(for: session.stored) || RecipeDrafts.shared.baseline(for: asset.id) != nil)
                ? RecipeDrafts.shared.loadDraft(for: asset.id, matching: storedBaseline)
                : nil
            let draftRecipe = (loadedDraft != nil && loadedDraft?.recipe.params != storedParams) ? loadedDraft?.recipe : nil
            // The draft's undo steps, if they lead to it.
            let draftHistory = loadedDraft?.history.flatMap { history in
                draftRecipe.map { history.recipe(stamp: app.clock.now()).params == $0.params } == true ? history : nil
            }

            if needsSafeOpen {
                let hasStoredEdits = storedRecipe.map { !$0.isIdentity } ?? false
                let hasDraftEdits = draftRecipe.map { !$0.isIdentity } ?? false
                if hasStoredEdits || hasDraftEdits {
                    safeOpenRecovery = SafeOpenRecovery(stored: storedRecipe, draft: draftRecipe, history: draftHistory)
                    savedParams = [:]
                    history = [Step(label: "Opened", recipe: baseRecipe)]
                    historyIndex = 0
                    recipe = baseRecipe
                    phase = .decoding
                    finishPendingCopy()
                    hashPhotoID(session.original)
                    await decode(rawStage: baseRecipe.rawStage, initial: true)
                    return
                } else {
                    CrashGuard.shared.resolveSafeOpen(for: asset.id)
                }
            }

            var start = storedRecipe ?? baseRecipe
            savedParams = storedParams
            if let draftRecipe {
                start = draftRecipe
                app.showToast("Restored unsaved edits")
            }
            if !start.isIdentity {
                CrashGuard.shared.beginEditing(assetID: asset.id)
            }
            ActivityTrail.shared.record(.note, "\(openedNote); \(start.trailSummary)")
            // A restored draft brings its undo steps back too.
            if draftRecipe != nil, let draftHistory {
                history = Self.steps(draftHistory.cumulative(stamp: app.clock.now()))
                history[history.count - 1].recipe = start
            } else {
                history = [Step(label: "Opened", recipe: start)]
            }
            historyIndex = history.count - 1
            recipe = start
            phase = .decoding
            finishPendingCopy()
            hashPhotoID(session.original)
            computeMissingAIMasks()
            computeMissingInpaints()
            await decode(rawStage: recipe.rawStage, initial: true)
        } catch is CancellationError {
            return
        } catch {
            if await refetchUnreadableOriginal(after: error) { return }
            Log.editor.error("Couldn't open the photo: \(String(describing: error), privacy: .public)")
            failOpen(error)
        }
    }

    /// Re-applies the stored edit / draft after opening in safe mode, arming the
    /// crash guard synchronously beforehand so a repeat crash returns to safe mode.
    /// Steps or tools unticked in the banner are left out, so whatever made the app
    /// quit can stay behind while the rest comes back, undo history included.
    func restoreSafeOpenEdits() {
        guard let recovery = safeOpenRecovery else { return }
        let stamp = app.clock.now()
        var steps = [Step(label: "Opened", recipe: recovery.draft ?? recovery.stored ?? recipe)]
        if let history = recovery.history, !recovery.steps.isEmpty {
            steps = Self.steps(history.cumulative(excluding: recoveryExcludedSteps, stamp: stamp))
            // With every step, exactly the draft (stamps and all).
            if recoveryExcludedSteps.isEmpty, let draft = recovery.draft { steps[steps.count - 1].recipe = draft }
        } else if !recoveryExcludedTools.isEmpty {
            steps = [Step(label: "Opened", recipe: steps[0].recipe.removing(recoveryExcludedTools, stamp: stamp))]
        }
        let left = recoveryExcludedSteps.count + recoveryExcludedTools.count
        let restored = steps[steps.count - 1].recipe
        safeOpenRecovery = nil
        CrashGuard.shared.resolveSafeOpen(for: asset.id)
        CrashGuard.shared.clearPreviewCrash(for: asset.id)
        if !restored.isIdentity {
            CrashGuard.shared.beginEditing(assetID: asset.id)
        }
        savedParams = recovery.stored?.params ?? [:]
        clearPresetPreview()
        history = steps
        historyIndex = steps.count - 1
        recipe = restored
        if left > 0 { app.showToast(left == 1 ? "Restored without 1 change" : "Restored without \(left) changes") }
        computeMissingAIMasks()
        computeMissingInpaints()
        scheduleRedecodeIfNeeded()
    }

    /// Discards the draft and reverts any stored edit after opening in safe mode.
    func discardSafeOpenEdits() {
        guard let recovery = safeOpenRecovery else { return }
        safeOpenRecovery = nil
        draftWrite?.cancel()
        RecipeDrafts.shared.clear(for: asset.id)
        CrashGuard.shared.resolveSafeOpen(for: asset.id)
        CrashGuard.shared.clearPreviewCrash(for: asset.id)
        storedBaseline = .none
        savedParams = [:]
        foreignEdit = nil
        if recovery.stored != nil, let session {
            let library = app.library
            let asset = session.asset
            let filename = self.filename
            app.jobs.run("Discarding edits", detail: filename) { _ in
                try await library.revert(asset)
            }
        }
        app.showToast("Discarded edits")
    }

    /// How many recovery opens have been attempted this session:
    /// 0 = initial open, 1 = refetched primary copy, 2 = library image-data fallback.
    private var openAttempt = 0
    private var primaryOpenError: (any Error)?
    private var retryTask: Task<Void, Never>?

    var isFailed: Bool {
        if case .failed = phase { return true }
        return false
    }

    var isOpening: Bool {
        if case .opening = phase { return true }
        return false
    }

    /// Issue #3: if a local copy of the original won't decode, first throw it away
    /// and fetch a fresh primary copy; if that still won't decode, try the library's
    /// secondary route (`beginEditingWithFallback`). Returns whether recovery ran.
    private func refetchUnreadableOriginal(after error: any Error) async -> Bool {
        guard Self.isUnreadableOriginal(error), session?.original.isRemote != true else { return false }
        if openAttempt == 0 {
            Log.editor.error("\(self.filename, privacy: .public) won't decode (\(error.localizedDescription, privacy: .public)); fetching a fresh copy from \(self.app.library.displayName, privacy: .public)")
            openAttempt = 1
            await app.library.discardLocalCopy(of: asset)
            await open()
            return true
        }
        if openAttempt == 1, app.library.supportsEditingFallback {
            Log.editor.error("A fresh copy of \(self.filename, privacy: .public) won't decode either (\(error.localizedDescription, privacy: .public)); trying \(self.app.library.displayName, privacy: .public)'s other copy")
            openAttempt = 2
            primaryOpenError = error
            await app.library.discardLocalCopy(of: asset)
            await open()
            return true
        }
        return false
    }

    private static func isUnreadableOriginal(_ error: any Error) -> Bool {
        switch error {
        case DecodeError.unreadable, DecodeError.renderFailed: true
        default: false
        }
    }

    private nonisolated static func loadSession(
        from library: any PhotoLibrary,
        asset: PhotoAsset,
        useFallback: Bool,
        fallbackError: (any Error)?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> EditingSession {
        if useFallback {
            if let fallback = try await library.beginEditingWithFallback(asset, progress: progress) {
                return fallback
            }
            throw fallbackError ?? LibraryError.noOriginal
        }
        return try await library.beginEditing(asset, progress: progress)
    }

    private static func canRestoreLegacyDraft(for stored: StoredEdit) -> Bool {
        if case .unreadable = stored { return false }
        return true
    }

    private static func unreadableEditNotice(_ reason: String) -> String {
        let prefix = reason.isEmpty ? "The saved edit couldn't be read." : reason
        return "\(prefix) Showing the original — leaving keeps your saved edit, and new edits replace it."
    }

    private func failOpen(_ error: any Error) {
        quickPreviewTask?.cancel()
        CrashGuard.shared.endEditing(assetID: asset.id)
        safeOpenRecovery = nil
        session = nil
        placeholder = nil
        renderer.image = nil
        phase = .failed(error.localizedDescription)
        finishPendingCopy()
    }

    /// Clears stale state and local copies, then tries opening the photo again.
    func retryOpen() {
        retryTask?.cancel()
        quickPreviewTask?.cancel()
        decodeTask?.cancel()
        decodeJob?.cancel()
        failedRawStage = nil
        openAttempt = 0
        primaryOpenError = nil
        safeOpenRecovery = nil
        storedBaseline = .none
        session = nil
        info = nil
        base = nil
        baseRawStage = nil
        placeholder = nil
        renderer.image = nil
        savedParams = [:]
        foreignEdit = nil
        isRedecoding = false
        phase = .opening("Opening…")
        retryTask = Task { [weak self] in
            guard let self else { return }
            await self.app.library.discardLocalCopy(of: self.asset)
            guard !Task.isCancelled else { return }
            await self.open()
        }
    }

    /// Shows a rendition of the photo until its decode is ready.
    private func showPlaceholder(_ image: CGImage) {
        if case .failed = phase { return }
        guard base == nil else { return }
        placeholder = CIImage(cgImage: image)
        render()
    }

    /// Whether the rendition on screen is sharp enough not to need another (a
    /// filmstrip tile isn't).
    private var hasSharpPlaceholder: Bool {
        guard let extent = placeholder?.extent else { return false }
        return max(extent.width, extent.height) >= CGFloat(PreviewCache.previewPixels) * 0.75
    }

    private static func embeddedPreview(_ url: URL) async -> SendableImage? {
        await EmbeddedPreview.loadInBackground(url, maxPixelSize: 1600).map(SendableImage.init)
    }

    private static func appName(_ identifier: String) -> String {
        identifier.hasPrefix("com.apple.") ? "Photos" : "another app"
    }

    /// Computes the content-hash photo ID in the background. It never changes the
    /// look, so it isn't a history step.
    private func hashPhotoID(_ source: PhotoSource) {
        // Remote photos get their identity from the device that has the file.
        guard recipe.photoID == .pending, !source.isRemote else { return }
        let url = source.url
        let task = app.jobs.run("Indexing", detail: filename) { _ in try PhotoID.of(fileAt: url) }
        Task {
            guard let id = try? await task.value else { return }
            var updated = recipe
            updated.photoID = id
            if !isDirty { savedParams = updated.params }
            recipe = updated
            for index in history.indices { history[index].recipe.photoID = id }
        }
    }

    // MARK: Decoding

    private var longEdge: Int { 2560 }

    private func decode(rawStage: RawStageParams, initial: Bool) async {
        guard let session else { return }
        // A newer decode replaces the one under way. Awaiting a job doesn't pass on
        // cancellation, so cancel the job itself: still queued, it never renders.
        decodeTask?.cancel()
        decodeJob?.cancel()
        let source = session.original
        let longEdge = self.longEdge
        let label = info?.isRAW == true ? (initial ? "Decoding RAW \(info?.decoderVersion ?? "")" : "Re-decoding RAW \(info?.decoderVersion ?? "")") : "Decoding"
        if !initial { isRedecoding = true }
        let job = app.jobs.run(label, detail: filename) { _ in
            #if DEBUG
            // UI tests (`-FailRedecodes YES`): a Detail change whose decode fails.
            if !initial, UserDefaults.standard.bool(forKey: "FailRedecodes") { throw DecodeError.renderFailed }
            #endif
            return try await RawDecoder.shared.decode(source, rawStage: rawStage, longEdge: longEdge)
        }
        decodeJob = job
        let task = Task { [weak self] in
            do {
                let decoded = try await job.value
                guard let self, !Task.isCancelled else { return }
                self.base = decoded
                self.baseRawStage = rawStage
                self.failedRawStage = nil
                self.resetPreviewSources(for: decoded)
                self.phase = .ready
                self.isRedecoding = false
                self.render()
                if initial { self.app.prefetchPreviews(around: self.asset) }
                self.resolveAutoStraighten()
                self.scheduleRedecodeIfNeeded()
            } catch is CancellationError {
                job.cancel()
            } catch {
                // Replaced by a newer decode, whatever the old one threw.
                guard let self, !Task.isCancelled else { return }
                if initial, await self.refetchUnreadableOriginal(after: error) { return }
                Log.editor.error("Decode failed: \(String(describing: error), privacy: .public)")
                self.isRedecoding = false
                guard !initial, self.base != nil else {
                    self.failOpen(error)
                    return
                }
                // A Detail change that couldn't be decoded. Editing carries on with the
                // decode on screen (saving and exporting decode for themselves), and these
                // settings aren't tried again until they change.
                self.failedRawStage = rawStage
                self.app.showToast("Couldn't show the Detail change: \(error.localizedDescription)")
                self.render()
            }
        }
        decodeTask = task
        await task.value
    }

    private var redecodeDebounce: Task<Void, Never>?
    /// The decode job under way, so a newer decode or closing the photo cancels it.
    @ObservationIgnored private var decodeJob: Task<DecodedImage, any Error>?
    /// RAW-stage settings whose decode failed; not tried again until they change.
    @ObservationIgnored private var failedRawStage: RawStageParams?

    private func scheduleRedecodeIfNeeded() {
        guard phase == .ready || isRedecoding, let baseRawStage, recipe.rawStage != baseRawStage,
              recipe.rawStage != failedRawStage else { return }
        redecodeDebounce?.cancel()
        let rawStage = recipe.rawStage
        isRedecoding = true
        redecodeDebounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await self?.decode(rawStage: rawStage, initial: false)
        }
    }

    // MARK: Rendering

    /// The recipe as displayed: held controls are left out, and while cropping the
    /// frame is corrected and straightened but uncropped.
    private var displayRecipe: Recipe {
        var copy = recipe
        let stamp = HLCStamp(millis: 0, node: "display")
        for key in hiddenKeys { copy.set(key, nil, at: stamp) }
        if isCropping, case .crop(var geometry)? = recipe[.crop] {
            geometry.rect = .full
            copy.set(.crop, .crop(geometry), at: stamp)
        }
        if isCropping, editingCorners {
            for key in [ParamKey.perspectiveCorners, .perspectiveVertical, .perspectiveHorizontal, .perspectiveStretchHorizontal, .perspectiveStretchVertical] { copy.set(key, nil, at: stamp) }
            // The corners are placed on the photo turned the right way up, before straighten and crop.
            copy.set(.crop, .crop(CropGeometry(quarterTurns: crop.quarterTurns)), at: stamp)
        }
        return copy
    }

    /// Shows the photo without `keys` while a control is pressed and held.
    func setHidden(_ keys: Set<ParamKey>, hidden: Bool, label: String) {
        guard keys.contains(where: { recipe[$0] != nil }) || !hidden else { return }
        hiddenKeys = hidden ? keys : []
        hiddenLabel = hidden ? "Without \(label.lowercased())" : nil
    }

    var displayedImageSize: CGSize { renderer.image?.extent.size ?? .zero }

    /// The pan offset in drawable pixels. Kept here so on-photo overlays follow it.
    var pan: CGPoint {
        get { viewport.pan }
        set {
            viewport.pan = newValue
            renderer.pan = newValue
            noteInteraction()
            requestVisibleTiles()
        }
    }
    /// Observable copy of the renderer's pan and drawable size, so overlays and zoom
    /// readouts redraw when the view resizes (keyboard, rotation, full screen) or pans.
    private(set) var viewport = Viewport()
    struct Viewport: Equatable {
        var pan: CGPoint = .zero
        var drawableSize: CGSize = .zero
    }

    /// The photo's rect in a view of `viewSize` points, at the current zoom and pan.
    func photoFrame(in viewSize: CGSize) -> CGRect {
        let viewport = self.viewport  // Observe pans and drawable resizes.
        let size = displayedImageSize
        guard viewSize.width > 0, viewSize.height > 0, size.width > 0, size.height > 0 else {
            return CGRect(origin: .zero, size: viewSize)
        }
        // At Fit, the photo is centered and aspect-fitted inside `viewSize`; computing
        // directly from `viewSize` keeps overlays aligned immediately on keyboard
        // dismissal, rotation or window resize without waiting for a Metal frame.
        if case .fit = zoom {
            let scale = min(viewSize.width / size.width, viewSize.height / size.height)
            let w = size.width * scale, h = size.height * scale
            return CGRect(x: (viewSize.width - w) / 2, y: (viewSize.height - h) / 2, width: w, height: h)
        }
        let drawable = viewport.drawableSize.width > 0 ? viewport.drawableSize : renderer.lastDrawableSize
        guard drawable.width > 0 else {
            let scale = min(viewSize.width / size.width, viewSize.height / size.height)
            let w = size.width * scale, h = size.height * scale
            return CGRect(x: (viewSize.width - w) / 2, y: (viewSize.height - h) / 2, width: w, height: h)
        }
        let ratio = viewSize.width / drawable.width
        let rect = renderer.imageRect(in: drawable)
        return CGRect(x: rect.minX * ratio, y: rect.minY * ratio, width: rect.width * ratio, height: rect.height * ratio)
    }

    /// The photo's long edge at Fit, in view points; brush sizes are relative to it,
    /// so they stay the same size on screen at any zoom.
    func fitLongEdge(in viewSize: CGSize) -> CGFloat {
        let size = displayedImageSize
        guard size.width > 0, size.height > 0 else { return max(viewSize.width, viewSize.height) }
        let scale = min(viewSize.width / size.width, viewSize.height / size.height)
        return max(size.width, size.height) * scale
    }

    /// The photo in a view of `viewSize`, for tools that draw on it (masks, retouch).
    func photoProjection(in viewSize: CGSize) -> PhotoProjection {
        PhotoProjection(map: frameMap, frame: photoFrame(in: viewSize))
    }

    /// Keeps a tool's handle in reach: at Fit, one that's outside the view (its mask or
    /// spot was partly cropped away) waits at the view's edge. Zoomed in, zooming out
    /// brings it back instead.
    func reachable(_ point: CGPoint, in viewSize: CGSize) -> CGPoint {
        guard case .fit = zoom else { return point }
        let margin = Theme.minTouch / 2
        guard viewSize.width > margin * 2, viewSize.height > margin * 2 else { return point }
        guard !CGRect(origin: .zero, size: viewSize).contains(point) else { return point }
        return CGPoint(x: min(max(point.x, margin), viewSize.width - margin), y: min(max(point.y, margin), viewSize.height - margin))
    }

    // MARK: Zoom

    /// The original's long edge in pixels.
    private var nativeLongEdge: Double {
        guard let size = info?.nativeSize, size.width > 0 else { return Double(longEdge) }
        return max(size.width, size.height)
    }

    /// The zoom as a fraction of the original's resolution, including at Fit.
    func zoomScale(drawableSize: CGSize) -> Double {
        switch zoom {
        case .actual(let scale): return scale
        case .fit:
            guard let source = renderer.image?.extent.size, source.width > 0, drawableSize.width > 0 else { return 0 }
            let display = PreviewRenderer.fitScale(for: source, drawableSize: drawableSize)
            return display * max(sourceLongEdge, 1) / nativeLongEdge
        }
    }

    /// Zooms to `scale` (of the original) keeping the image point under `anchor`
    /// still. All geometry is in drawable pixels with a top-left origin.
    func zoom(to scale: Double, anchor: CGPoint, from startRect: CGRect, startScale: Double, drawableSize: CGSize) {
        let fitScale = zoomScale(forFitIn: drawableSize)
        let clamped = min(max(scale, fitScale), 8)
        if clamped <= fitScale * 1.01 {
            zoom = .fit
            return
        }
        let ratio = clamped / max(startScale, 1e-6)
        let size = CGSize(width: startRect.width * ratio, height: startRect.height * ratio)
        let fraction = CGPoint(x: (anchor.x - startRect.minX) / max(startRect.width, 1), y: (anchor.y - startRect.minY) / max(startRect.height, 1))
        let origin = CGPoint(x: anchor.x - fraction.x * size.width, y: anchor.y - fraction.y * size.height)
        pan = CGPoint(x: origin.x - (drawableSize.width - size.width) / 2, y: origin.y - (drawableSize.height - size.height) / 2)
        noteInteraction()
        zoom = .actual(scale: clamped)
    }

    /// Where a two-finger zoom on a painting canvas started.
    @ObservationIgnored private var canvasZoomStart: (rect: CGRect, scale: Double, center: CGPoint)?

    /// Two fingers came down on a painting canvas (`CanvasInput`), at `center` in view points.
    func beginCanvasZoom(at center: CGPoint, displayScale: CGFloat) {
        let drawable = renderer.lastDrawableSize
        canvasZoomStart = (renderer.imageRect(in: drawable), zoomScale(drawableSize: drawable),
                           CGPoint(x: center.x * displayScale, y: center.y * displayScale))
    }

    /// Moves the photo with the fingers, then scales it around them: a pinch zooms,
    /// a two-finger drag (scale 1) pans.
    func changeCanvasZoom(scale: CGFloat, center: CGPoint, displayScale: CGFloat) {
        guard let start = canvasZoomStart else { return }
        let drawable = renderer.lastDrawableSize
        let now = CGPoint(x: center.x * displayScale, y: center.y * displayScale)
        let moved = CGRect(x: start.rect.minX + now.x - start.center.x, y: start.rect.minY + now.y - start.center.y,
                           width: start.rect.width, height: start.rect.height)
        zoom(to: start.scale * scale, anchor: now, from: moved, startScale: start.scale, drawableSize: drawable)
    }

    func endCanvasZoom() { canvasZoomStart = nil }

    func zoomScale(forFitIn drawableSize: CGSize) -> Double {
        guard let source = renderer.image?.extent.size, source.width > 0, drawableSize.width > 0 else { return 0.05 }
        return PreviewRenderer.fitScale(for: source, drawableSize: drawableSize) * max(sourceLongEdge, 1) / nativeLongEdge
    }

    func render() {
        defer { renderer.imageLabel = frameDescription }
        scheduleRedecodeIfNeeded()
        guard let decoded = base else {
            renderer.image = placeholder
            sourceLongEdge = placeholder.map { Double(max($0.extent.width, $0.extent.height)) } ?? Double(longEdge)
            return
        }
        let (source, tileCache, reduced) = previewSource(decoded)
        sourceLongEdge = Double(max(source.extent.width, source.extent.height))
        // The renderer scales the image it draws; convert from original-relative zoom.
        if case .actual(let scale) = zoom {
            renderer.zoom = .actual(scale: scale * nativeLongEdge / max(sourceLongEdge, 1))
        } else {
            renderer.zoom = .fit
        }
        renderedReduced = reduced
        if compare {
            renderer.before = nil
            renderer.split = nil
            renderer.image = source
            visibleTiles = tileCache.map { ($0, source, source) }
            requestVisibleTiles()
            updatePreviewStatus(reduced: reduced)
            return
        }
        var inputs = GradeInputs(
            defaults: defaults, luts: app.lutStore, showClipping: showClipping,
            aiMasks: aiStore, maskOverlay: isEditingMasks ? maskOverlay.overlayMask(selected: selectedMaskID) : nil
        )
        inputs.applyFinishing = !paintsOnPhoto
        inputs.hslSelection = hslSelection
        inputs.hslSelectionComponent = hslSelectionComponent
        inputs.inpaints = inpaintStore
        inputs.presenceGuide = presenceGuide(forSourceLongEdge: sourceLongEdge, decoded)
        tonePickSource = (source, inputs)
        let displayRecipe = self.displayRecipe
        // Bloom and halation from the 2560 px decode, as an export takes them, once a
        // slider settles; a bigger copy costs too much for every frame of a drag.
        let smallGlow = Glow.isActive(displayRecipe) && tileCache == nil
            && sourceLongEdge < Double(max(decoded.size.width, decoded.size.height)) * 0.97
        if smallGlow && !interacting { inputs.glowGuide = decoded.image }
        renderedSmallGlow = smallGlow && interacting
        let image = GradeGraph.apply(displayRecipe, to: source, inputs: inputs)
        let map = FrameMap(displayRecipe, size: source.extent.size)
        if frameMap != map { frameMap = map }
        var geometry: CIImage?
        if showsSplit || tileCache != nil {
            // Crop, perspective and border only: the before side of split view, and
            // how on-screen pixels map back to tiles.
            var geometryOnly = Recipe()
            let stamp = HLCStamp(millis: 0, node: "display")
            for key in [ParamKey.crop, .perspectiveCorners, .perspectiveVertical, .perspectiveHorizontal, .perspectiveStretchHorizontal, .perspectiveStretchVertical] + LensCorrection.geometryKeys + Finishing.frameKeys {
                if let value = displayRecipe[key] { geometryOnly.set(key, value, at: stamp) }
            }
            var geometryInputs = GradeInputs(defaults: defaults)
            geometryInputs.applyFinishing = !paintsOnPhoto
            geometry = GradeGraph.apply(geometryOnly, to: source, inputs: geometryInputs)
        }
        if showsSplit {
            // Before on the left of the divider, after on the right, same geometry.
            renderer.before = geometry
            renderer.split = splitPosition
        } else {
            renderer.before = nil
            renderer.split = nil
        }
        renderer.image = image
        if let tileCache, let geometry {
            visibleTiles = (tileCache, geometry, source)
            requestVisibleTiles()
        } else {
            visibleTiles = nil
        }
        updatePreviewStatus(reduced: reduced)
        scheduleHistogram()
    }

    // MARK: Preview sources

    /// What the canvas is still working on, shown next to the title. Saving and
    /// exporting the full image are jobs in the job tray instead.
    enum PreviewStatus: Equatable {
        /// A quick, lower-resolution preview is showing while you drag; the sharp one follows.
        case refining
        /// Zoomed in: detail from the original is still decoding.
        case loadingDetail
    }
    private(set) var previewStatus: PreviewStatus?

    /// Smaller copies of `base`, smallest first: grading a screen-sized image is
    /// several times cheaper than grading 2560 px and scaling it down.
    @ObservationIgnored private var proxies: [DecodedImage] = []
    @ObservationIgnored private var proxyTask: Task<Void, Never>?
    private static let proxySizes = [256, 640, 1280]
    /// Tiles of the original for zoomed-in previews, by level: 1 is full
    /// resolution, 0.5 half. Decoded only where the photo is on screen.
    @ObservationIgnored private var tiles: [Double: TileCache] = [:]
    /// Tiles from before a RAW-stage edit, shown under the new ones while they
    /// decode so the zoomed-in photo doesn't go soft in between.
    @ObservationIgnored private var staleTiles: TileCache?
    @ObservationIgnored private var loadingTiles: Set<Double> = []
    @ObservationIgnored private var tileRenderPending = false
    /// The last tiled render, so panning can ask for the tiles coming on screen.
    @ObservationIgnored private var visibleTiles: (cache: TileCache, geometry: CIImage, source: CIImage)?
    /// The long edge of the image the canvas is drawing, before crop.
    @ObservationIgnored private var sourceLongEdge: Double = 2560
    /// Set while a slider drags or the photo zooms or pans; ends after a short pause.
    @ObservationIgnored private var interacting = false
    @ObservationIgnored private var interactionEnd: Task<Void, Never>?
    /// How long full-quality frames take; above a frame's time, drags use a smaller preview.
    @ObservationIgnored private(set) var fullQualityFrameTime: Duration = .zero
    @ObservationIgnored private var renderedReduced = false
    /// The last frame took bloom and halation from the preview itself (see `render`).
    @ObservationIgnored private var renderedSmallGlow = false
    @ObservationIgnored private var lastSlowFrameNote: ContinuousClock.Instant?
    @ObservationIgnored private var lastStalledFrameNote: ContinuousClock.Instant?
    private static let frameBudget = Duration.milliseconds(16)

    /// The preview decode changed (opening, or a RAW-stage edit): drop what was
    /// made from the old one and start the smaller copies.
    private func resetPreviewSources(for decoded: DecodedImage) {
        for cache in tiles.values { cache.cancelAll() }
        staleTiles = visibleTiles?.cache
        tiles = [:]
        loadingTiles = []
        visibleTiles = nil
        proxies = []
        proxyTask?.cancel()
        let sizes = Self.proxySizes
        proxyTask = Task { [weak self] in
            let built = await Task.detached(priority: .userInitiated) { () -> [DecodedImage] in
                var made: [DecodedImage] = []
                var from = decoded
                // Largest first, each from the one before.
                for size in sizes.reversed() {
                    guard let next = try? from.downscaled(toLongEdge: size) else { break }
                    made.insert(next, at: 0)
                    from = next
                }
                return made
            }.value
            guard let self, !Task.isCancelled, self.base?.pixelBuffer === decoded.pixelBuffer else { return }
            self.proxies = built
            self.render()
        }
    }

    /// The long edge, in pixels, the uncropped photo needs to look sharp at the current zoom.
    private var neededLongEdge: Double {
        zoom.neededLongEdge(original: nativeLongEdge, shown: renderer.image?.extent.size, sourceLongEdge: sourceLongEdge,
                            drawableSize: renderer.drawableSize) ?? Double(longEdge)
    }

    /// The image to grade: the smallest one that's sharp at the current zoom.
    /// While dragging, if full-quality frames are slow, one a step smaller.
    /// Releases zoom tiles under memory pressure (keeps the 2560 px base so editing continues).
    private func trimPreviewMemory() {
        dropTiles()
        if base != nil { render() }
    }

    private func dropTiles() {
        for cache in tiles.values { cache.cancelAll(); cache.trim() }
        staleTiles?.cancelAll()
        staleTiles?.trim()
        staleTiles = nil
        tiles = [:]
        loadingTiles = []
        visibleTiles = nil
    }

    /// Zoomed in past the 2560 px decode, tiles of the original over it.
    private func previewSource(_ decoded: DecodedImage) -> (CIImage, TileCache?, reduced: Bool) {
        let needed = neededLongEdge
        let baseLong = Double(max(decoded.size.width, decoded.size.height))
        let tiled = session.map { !$0.original.isRemote && info?.isRAW == true } ?? false
        if tiled, needed > baseLong * 1.05 {
            let half = nativeLongEdge * 0.5
            let level = (half > baseLong * 1.2 && needed <= half * 1.05) ? 0.5 : 1
            // Never decode two tile levels concurrently: cancel inactive levels right away.
            for (other, cache) in tiles where other != level { cache.cancelAll() }
            if let cache = tiles[level] {
                if cache.cachedCount > 0 {
                    // Drop coarser levels once the active level has tiles ready, keeping
                    // peak tile memory bounded and avoiding deep nested composite graphs.
                    for other in Array(tiles.keys) where other != level {
                        tiles[other]?.trim()
                        tiles.removeValue(forKey: other)
                    }
                    let baseImage = (staleTiles?.level == level ? staleTiles?.image(over: decoded.image) : nil) ?? decoded.image
                    return (cache.image(over: baseImage), cache, false)
                }
                var image = decoded.image
                if let coarser = tiles[0.5], level > 0.5 { image = coarser.image(over: image) }
                if let staleTiles, staleTiles.level == level { image = staleTiles.image(over: image) }
                return (cache.image(over: image), cache, false)
            }
            var image = decoded.image
            if let coarser = tiles[0.5], level > 0.5 { image = coarser.image(over: image) }
            if let staleTiles, staleTiles.level == level { image = staleTiles.image(over: image) }
            loadTiles(level: level)
            return (image, nil, true)
        }
        // Zoomed back to Fit / <= 2560 px: release zoom tiles so they don't hold RAM idle.
        if !tiles.isEmpty || staleTiles != nil { dropTiles() }
        let slow = interacting && fullQualityFrameTime > Self.frameBudget
        let target = needed * (slow ? 0.5 : 1)
        let candidates = proxies + [decoded]
        let pick = candidates.first { Double(max($0.size.width, $0.size.height)) >= target * 0.97 } ?? decoded
        let pickLong = Double(max(pick.size.width, pick.size.height))
        // The smaller copies come a moment after each decode. Until then, scale the
        // decode down in the graph rather than grade all of it: on an iPhone SE's
        // canvas, that first frame read 12× the pixels it showed.
        if proxies.isEmpty, let size = Self.proxySizes.first(where: { Double($0) >= target * 0.97 }), Double(size) * 1.5 <= pickLong {
            return (decoded.scaledImage(toLongEdge: size), nil, Double(size) < min(needed, baseLong) * 0.97)
        }
        return (pick.image, nil, pickLong < min(needed, baseLong) * 0.97)
    }

    /// For big sources (the 2560 px decode, or tiles), clarity's and dehaze's
    /// wide blurs come from a smaller copy; zoomed-in frames with them on drop
    /// from 17 to 3 ms on an M4 Pro.
    private func presenceGuide(forSourceLongEdge sourceLong: Double, _ decoded: DecodedImage) -> CIImage? {
        guard sourceLong >= 2000 else { return nil }
        return (proxies + [decoded]).last { Double(max($0.size.width, $0.size.height)) * 1.5 <= sourceLong }?.image
    }

    private func loadTiles(level: Double) {
        guard tiles[level] == nil, !loadingTiles.contains(level), let session, let rawStage = baseRawStage else { return }
        loadingTiles.insert(level)
        ActivityTrail.shared.record(.note, "Zoomed in past the preview: decoding detail at \(level < 1 ? "half" : "full") resolution")
        let source = session.original
        let longEdge = level < 1 ? Int(nativeLongEdge * level) : nil
        #if os(iOS)
        // An iPhone/iPad viewport shows 4–6 tiles at 1024 px; capping at 8 (~64 MB)
        // keeps zoomed-in RAW editing comfortably inside iOS memory limits.
        let tileLimit = 8
        #else
        let tileLimit = level < 1 ? 12 : 16
        #endif
        Task { [weak self] in
            let loaded = try? await RawDecoder.shared.lazyImage(source, rawStage: rawStage, longEdge: longEdge)
            guard let self else { return }
            self.loadingTiles.remove(level)
            // A re-decode since started this has its own tiles.
            guard let (image, _) = loaded, self.baseRawStage == rawStage else { return }
            self.tiles[level] = TileCache(source: image, level: level, limit: tileLimit, gate: .fullSize) { [weak self] in
                Task { @MainActor in self?.tileArrived() }
            }
            self.render()
        }
    }

    private func tileArrived() {
        guard !tileRenderPending else { return }
        tileRenderPending = true
        Task { @MainActor in
            tileRenderPending = false
            render()
        }
    }

    /// Asks for the tiles under the visible part of the photo.
    private func requestVisibleTiles() {
        guard let (cache, geometry, source) = visibleTiles, let shown = renderer.image else { return }
        let drawable = renderer.lastDrawableSize
        guard drawable.width > 0, shown.extent.width > 0 else { return }
        let rect = renderer.imageRect(in: drawable)
        let visible = rect.intersection(CGRect(origin: .zero, size: drawable))
        guard !visible.isNull, !visible.isEmpty else { return }
        // Drawable pixels (top-left origin) to the shown image's coordinates.
        let extent = shown.extent
        let scale = rect.width / extent.width
        let onScreen = CGRect(
            x: extent.minX + (visible.minX - rect.minX) / scale, y: extent.minY + (rect.maxY - visible.maxY) / scale,
            width: visible.width / scale, height: visible.height / scale
        )
        var needed = geometry.regionOfInterest(for: source, in: onScreen)
        if needed.isNull || needed.isInfinite || needed.isEmpty { needed = onScreen }
        cache.request(needed.insetBy(dx: -96, dy: -96))
        updatePreviewStatus(reduced: renderedReduced)
    }

    private func updatePreviewStatus(reduced: Bool) {
        if let cache = visibleTiles?.cache, cache.level == staleTiles?.level, cache.pendingCount == 0 { staleTiles = nil }
        let status: PreviewStatus?
        if case .actual = zoom, reduced || (visibleTiles?.cache.pendingCount ?? 0) > 0 {
            status = .loadingDetail
        } else {
            status = reduced ? .refining : nil
        }
        if previewStatus != status { previewStatus = status }
    }

    /// Marks a drag, pinch or pan; a sharp frame follows once it pauses.
    private func noteInteraction() {
        interacting = true
        interactionEnd?.cancel()
        interactionEnd = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled else { return }
            self.interacting = false
            if self.renderedReduced || self.renderedSmallGlow { self.render() }
        }
    }

    private func frameDrawn(_ time: Duration) {
        if !renderedReduced { fullQualityFrameTime = time }
        noteIfSlow(time)
        if viewport.drawableSize != renderer.lastDrawableSize {
            viewport.drawableSize = renderer.lastDrawableSize
        }
    }

    /// The canvas is about to draw at a new size (laid out, rotated, squeezed by the
    /// keyboard): re-grade from the cached decode if the source no longer suits it.
    /// Growing can outgrow the smaller copy that fit before; a photo opened before the
    /// canvas had a size was graded from the whole 2560 px decode (12× the pixels shown
    /// on an iPhone SE).
    private func canvasResized() {
        guard base != nil else { return }
        let needed = min(neededLongEdge, Double(longEdge))
        if sourceLongEdge < needed * 0.97 || (zoom == .fit && sourceLongEdge > needed * 2.5) { render() }
    }

    /// A frame that took half a second or more goes in the activity trail, at most
    /// one every 10 s, with what the canvas was drawing: the heaviest frames are where
    /// memory climbs fastest.
    private func noteIfSlow(_ time: Duration) {
        guard time >= .milliseconds(500), lastSlowFrameNote.map({ ContinuousClock.now - $0 >= .seconds(10) }) ?? true else { return }
        lastSlowFrameNote = .now
        let ms = Int(time.components.seconds * 1000 + time.components.attoseconds / 1_000_000_000_000_000)
        ActivityTrail.shared.record(.note, "Slow frame: \(ms) ms, \(renderer.lastFrameLabel)")
    }

    /// A frame still drawing after a second, noted before it ends: iOS can end the
    /// app for its memory mid-frame, and then no slow-frame line follows. `label` is
    /// what that frame draws, which the canvas may have moved on from.
    private func noteStalledFrame(_ label: String) {
        guard lastStalledFrameNote.map({ ContinuousClock.now - $0 >= .seconds(10) }) ?? true else { return }
        lastStalledFrameNote = .now
        ActivityTrail.shared.record(.note, "A frame is still drawing after 1 s: \(label)")
    }

    /// A frame that read far more of its image than it showed (`PreviewRenderer.overdrawLimit`):
    /// the preview's source is much bigger than the zoom needs, which costs memory and
    /// time on every frame.
    private func noteOverdraw(_ overdraw: Double, _ label: String) {
        #if DEBUG
        overdrawnFrames += 1
        #endif
        MemoryAlarm.raise(.overdraw, "A frame read \(Int(overdraw.rounded()))× the pixels it showed: \(label)")
    }

    #if DEBUG
    /// Frames that read far more of their image than they showed, for the UI tests.
    private(set) var overdrawnFrames = 0
    /// The canvas's accessibility value in Debug builds, for
    /// `EditorBehaviorTests.testZoomingOutDrawsAtScreenSize`.
    var canvasDebugValue: String { "\(zoom == .fit ? "fit" : "zoomed"), overdrawn frames: \(overdrawnFrames)" }
    #endif

    /// What the canvas draws, for the trail: the zoom, and tiles or the preview.
    /// Set as the renderer's `imageLabel` with each render.
    private var frameDescription: String {
        let zoomText: String
        switch zoom {
        case .fit: zoomText = "at fit"
        case .actual(let scale): zoomText = "zoomed to \(Int((scale * 100).rounded()))%"
        }
        let source = visibleTiles.map { tiles in
            "tiles at \(tiles.cache.level < 1 ? "half" : "full") resolution (\(tiles.cache.cachedCount) ready, \(tiles.cache.pendingCount) decoding)"
        } ?? "\(Int(sourceLongEdge)) px preview"
        return "\(zoomText), \(source)\(isEditingMasks ? ", editing masks" : "")"
    }

    private func scheduleHistogram() {
        guard histogramTask == nil else {
            histogramPending = true
            return
        }
        guard let image = histogramImage() else { return }
        let box = UncheckedImage(image)
        histogramTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) { Histogram.compute(box.image) }.value
            try? await Task.sleep(for: .milliseconds(80))
            guard let self else { return }
            self.histogram = result
            self.histogramTask = nil
            if self.histogramPending {
                self.histogramPending = false
                self.scheduleHistogram()
            }
        }
    }

    /// The edited photo from the smallest proxy, without on-screen overlays: the
    /// histogram is 256 px wide, so grading more pixels only costs time.
    private func histogramImage() -> CIImage? {
        guard let small = proxies.first?.image ?? base?.scaledImage(toLongEdge: Self.proxySizes[0]) else { return nil }
        var inputs = GradeInputs(defaults: defaults, luts: app.lutStore, aiMasks: aiStore)
        inputs.inpaints = inpaintStore
        inputs.applyFinishing = false  // The photo's tones, not its border's.
        return GradeGraph.apply(displayRecipe, to: small, inputs: inputs)
    }

    // MARK: Editing

    func value(_ key: ParamKey) -> Double { recipe.scalar(key, defaults: defaults) }

    /// Updates a parameter live, e.g. while a slider drags. Call `commit` at the end.
    func setLive(_ key: ParamKey, _ value: Double) {
        if dragStart == nil { dragStart = recipe }
        noteInteraction()
        clearPresetPreview()
        recipe.setScalar(key, value, at: app.clock.now())
    }

    func setLive(_ key: ParamKey, _ value: ParamValue?) {
        if dragStart == nil { dragStart = recipe }
        noteInteraction()
        clearPresetPreview()
        recipe.set(key, value, at: app.clock.now())
    }

    /// Ends a live change and records one history step.
    func commit(_ key: ParamKey) {
        dragStart = nil
        pushHistory(label: Self.label(for: key, in: recipe, defaults: defaults))
    }

    func set(_ key: ParamKey, _ value: ParamValue?) {
        clearPresetPreview()
        recipe.set(key, value, at: app.clock.now())
        pushHistory(label: Self.label(for: key, in: recipe, defaults: defaults))
    }

    /// Sets several parameters as one history step (nil clears one).
    func set(_ values: [ParamKey: ParamValue?], label: String) {
        clearPresetPreview()
        let stamp = app.clock.now()
        for (key, value) in values { recipe.set(key, value, at: stamp) }
        pushHistory(label: label)
    }

    /// Lens correction moves pixels, so AI masks and fills are recomputed for the new geometry.
    func setLensCorrection(_ on: Bool) {
        set(.lensCorrection, on ? nil : .scalar(0))
        computeMissingAIMasks()
        computeMissingInpaints()
    }

    func reset(_ key: ParamKey) {
        set(key, nil)
    }

    func reset(group: PasteGroup) {
        clearPresetPreview()
        for key in group.keys { recipe.set(key, nil, at: app.clock.now()) }
        pushHistory(label: "Reset \(group.displayName)")
    }

    func resetAll() {
        clearPresetPreview()
        recipe.resetAll(at: app.clock.now())
        pushHistory(label: "Reset all")
    }

    /// Changes the recipe directly. Live changes (no label) skip history; call
    /// `pushHistory` when the gesture ends.
    func updateRecipe(_ label: String? = nil, _ mutate: (inout Recipe, HLCStamp) -> Void) {
        clearPresetPreview()
        if label == nil { noteInteraction() }
        var copy = recipe
        mutate(&copy, app.clock.now())
        recipe = copy
        if let label { pushHistory(label: label) }
    }

    func requestRender() { render() }

    func pushHistory(label: String) {
        guard history.indices.contains(historyIndex), history[historyIndex].recipe != recipe else { return }
        history.removeSubrange((historyIndex + 1)...)
        history.append(Step(label: label, recipe: recipe))
        historyIndex = history.count - 1
        ActivityTrail.shared.record(.note, "Edited: \(label)")
        saveDraft()
    }

    /// Keeps unsaved edits on disk, so a crash or a killed app doesn't lose them,
    /// with the undo steps up to now, so recovering from a crash can leave the last
    /// ones out (redo steps aren't kept).
    private func saveDraft() {
        let recipe = self.recipe, saved = self.savedParams, baseline = self.storedBaseline, id = asset.id, previous = draftWrite
        var steps = history.prefix(historyIndex + 1).suffix(DraftHistory.limit + 1).map { (label: $0.label, date: $0.date, recipe: $0.recipe) }
        if let last = steps.last, last.recipe.params != recipe.params { steps.append((label: "Change", date: Date(), recipe: recipe)) }
        draftWrite = Task.detached(priority: .utility) {
            await previous?.value  // In order, so an older write never lands last.
            if recipe.params == saved {
                RecipeDrafts.shared.clear(for: id)
            } else {
                RecipeDrafts.shared.save(recipe, for: id, baseline: baseline, history: DraftHistory(steps))
            }
        }
    }

    /// An undo history from recovered steps.
    private static func steps(_ recipes: [(label: String, date: Date, recipe: Recipe)]) -> [Step] {
        recipes.map { Step(label: $0.label, recipe: $0.recipe, date: $0.date) }
    }

    func undo() {
        guard canUndo else { return }
        let undone = history[historyIndex].label
        clearPresetPreview()
        historyIndex -= 1
        recipe = history[historyIndex].recipe
        saveDraft()
        showHistoryNotice("Undo: \(undone)")
    }

    func redo() {
        guard canRedo else { return }
        clearPresetPreview()
        historyIndex += 1
        recipe = history[historyIndex].recipe
        saveDraft()
        showHistoryNotice("Redo: \(history[historyIndex].label)")
    }

    /// Names the step undo or redo changed, on the photo where it's seen.
    private func showHistoryNotice(_ text: String) {
        historyNotice = text
        historyNoticeTask?.cancel()
        historyNoticeTask = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { historyNotice = nil }
        }
    }

    // MARK: Back to when opened

    /// The recipe when this photo was opened.
    var openedRecipe: Recipe? { history.first?.recipe }

    /// Whether the photo had edits in `group` when it was opened, and they've changed since.
    func canReturnToOpened(_ group: PasteGroup) -> Bool {
        guard let opened = openedRecipe, opened.hasEdits(in: group) else { return false }
        return group.keys.contains { recipe[$0] != opened[$0] }
    }

    var canReturnToOpened: Bool { openedRecipe.map { $0.params != recipe.params } ?? false }

    /// Puts `group` (or everything) back the way it was when the photo was opened,
    /// as one undoable step.
    func returnToOpened(_ group: PasteGroup? = nil) {
        guard let opened = openedRecipe else { return }
        clearPresetPreview()
        let now = app.clock.now()
        let keys = group.map { Set($0.keys) } ?? Set(recipe.params.keys).union(opened.params.keys)
        for key in keys where recipe[key] != opened[key] { recipe.set(key, opened[key], at: now) }
        pushHistory(label: group.map { "\($0.displayName) back to when opened" } ?? "Back to when opened")
    }

    func jump(to step: Step) {
        if let index = history.firstIndex(of: step) {
            historyIndex = index
            recipe = step.recipe
            saveDraft()
        } else {
            recipe = step.recipe
            pushHistory(label: "Snapshot “\(step.label)”")
        }
    }

    func takeSnapshot() {
        snapshots.insert(Step(label: "Snapshot \(snapshots.count + 1)", recipe: recipe), at: 0)
    }

    static func label(for key: ParamKey, in recipe: Recipe, defaults: PhotoDefaults) -> String {
        guard let spec = ParamCatalog.spec(for: key) else { return key.rawValue }
        guard let value = recipe[key] else { return "\(spec.label) reset" }
        switch value {
        case .scalar(let number): return "\(spec.label) \(ValueFormat.format(key, number, defaults: defaults))"
        default: return spec.label
        }
    }

    /// Lightroom-style Auto: sets the six Light sliders from the photo's histogram,
    /// measured after white balance.
    func autoTone() {
        guard let decoded = base else { return }
        clearPresetPreview()
        var wbOnly = Recipe()
        let stamp = HLCStamp(millis: 0, node: "auto")
        for key in [ParamKey.temperature, .tint] { if let value = recipe[key] { wbOnly.set(key, value, at: stamp) } }
        let measured = GradeGraph.apply(wbOnly, to: decoded.image, inputs: GradeInputs(defaults: defaults))
        let values = AutoTone.values(for: measured)
        for key in [ParamKey.exposure, .contrast, .highlights, .shadows, .whites, .blacks] {
            recipe.set(key, values[key].map { .scalar($0) }, at: app.clock.now())
        }
        pushHistory(label: "Auto tone")
    }

    /// The preset matching how the photo was shot (see `SourceInfo.cameraLook`).
    var cameraLook: Preset? { info?.cameraLook }

    /// The built-in look the camera used, to badge its tile.
    var cameraLookTile: Preset.ID? { info?.cameraLookTile }

    // MARK: Match camera JPEG

    private(set) var isMatchingCamera = false

    /// Whether there's a camera JPEG to match: a RAW whose file is on this device.
    var canMatchCamera: Bool {
        guard let session, info?.isRAW == true else { return false }
        return !session.original.isRemote
    }

    /// Fits the tone and color sliders to the camera's own JPEG (`CameraMatch`) and
    /// applies the result like a preset, so Amount and undo work as usual.
    func matchCameraJPEG() {
        guard let session, let decoded = base, !isMatchingCamera else { return }
        isMatchingCamera = true
        let url = session.original.url
        let recipe = presetBase ?? self.recipe
        let start = cameraLook
        var gradeInputs = GradeInputs(defaults: defaults, luts: app.lutStore, aiMasks: aiStore)
        gradeInputs.inpaints = inpaintStore
        let inputs = gradeInputs
        let image = UncheckedImage(decoded.image)
        let task = app.jobs.run("Matching the camera JPEG", detail: filename) { reporter in
            guard let camera = CameraMatch.cameraJPEG(url) else { throw CameraMatch.MatchError.noCameraJPEG }
            return try CameraMatch.fit(recipe: recipe, base: image.image, reference: camera, start: start, inputs: inputs) {
                reporter.progress($0)
            }
        }
        Task {
            defer { isMatchingCamera = false }
            do {
                apply(try await task.value.preset)
            } catch is CancellationError {
            } catch {
                app.showToast(error.localizedDescription)
            }
        }
    }

    // MARK: Copy, paste, presets

    // MARK: Copy

    /// Whether Copy can copy this photo's edits now. The button is never disabled:
    /// tapping it when it can't says why, and pressing and holding says what it copies.
    enum CopyState: Equatable {
        case ready
        /// The photo is still loading; a copy asked for now happens once its edit is read.
        case waitingToOpen
        case blocked(String)

        var isBlocked: Bool {
            if case .blocked = self { return true }
            return false
        }
    }

    var copyState: CopyState {
        if safeOpenRecovery != nil {
            return .blocked("LightEditor set this photo's edits aside after it quit unexpectedly. Restore or discard them first.")
        }
        if case .failed = phase { return .blocked("The photo didn't open, so its edits couldn't be read.") }
        if isOpening || info == nil { return .waitingToOpen }
        return .ready
    }

    /// What Copy copies, or why it can't: shown when the button is pressed and held.
    var copyExplanation: String {
        switch copyState {
        case .ready:
            recipe.isIdentity
                ? "This photo has no edits yet. Copying it and pasting resets the photos you paste to."
                : "Copies \(recipe.editSummary)."
        case .waitingToOpen:
            "The photo is still loading. Copy now, and its edits are copied as soon as they're read."
        case .blocked(let reason):
            reason
        }
    }

    /// Set when Copy was tapped while the photo was loading.
    @ObservationIgnored private var pendingCopy = false

    func copyEdits() {
        switch copyState {
        case .ready:
            pendingCopy = false
            app.copy(recipe, from: filename, defaults: defaults)
        case .waitingToOpen:
            pendingCopy = true
            app.showToast("Copying once the photo has loaded")
        case .blocked(let reason):
            app.showToast("Can't copy: \(reason)")
        }
    }

    /// Finishes a copy asked for while the photo was loading, once its edit is known.
    private func finishPendingCopy() {
        guard pendingCopy else { return }
        pendingCopy = false
        if copyState == .ready {
            app.copy(recipe, from: filename, defaults: defaults)
        } else if case .blocked(let reason) = copyState {
            app.showToast("Couldn't copy: \(reason)")
        }
    }

    func paste(_ clip: RecipeClip, groups: Set<PasteGroup>, mode: PasteMode) {
        paste(clip, tools: EditTool.tools(in: groups), mode: mode)
    }

    func paste(_ clip: RecipeClip, tools: Set<EditTool>, mode: PasteMode) {
        clearPresetPreview()
        recipe = recipe.pasting(clip, tools: tools, mode: mode, targetDefaults: defaults, stamp: app.clock.now())
        pushHistory(label: "Paste from \(clip.sourceName)")
        resolveAutoStraighten()
    }

    func matchPrevious() {
        guard let clip = app.previousEdit else { return }
        paste(clip, groups: PasteGroup.defaultSelection, mode: .set)
    }

    func apply(_ preset: Preset?) {
        let base = presetBase ?? recipe
        guard let preset = preset.map(fitted) else {
            recipe = base
            clearPresetPreview()
            pushHistory(label: "Original")
            return
        }
        presetBase = base
        activePreset = preset
        presetAmount = 1
        recipe = base.applying(preset, amount: 1, defaults: defaults, stamp: app.clock.now())
        pushHistory(label: "Preset “\(preset.name)”")
        computeMissingAIMasks()
    }

    /// The preset with the values meant for this photo's camera.
    private func fitted(_ preset: Preset) -> Preset { info.map(preset.fitted(to:)) ?? preset }

    func setPresetAmount(_ amount: Double, commit: Bool) {
        guard let preset = activePreset, let presetBase else { return }
        presetAmount = amount
        recipe = presetBase.applying(preset, amount: amount, defaults: defaults, stamp: app.clock.now())
        if commit { pushHistory(label: "\(preset.name) \(Int(amount * 100))%") }
    }

    private func clearPresetPreview() {
        activePreset = nil
        presetBase = nil
    }

    /// A small render of this photo with a preset applied, for preset tiles.
    func presetThumbnail(_ preset: Preset?) async -> SendableImage? {
        guard let decoded = base else { return nil }
        let start = presetBase ?? recipe
        let recipe = preset.map { start.applying(fitted($0), amount: 1, defaults: defaults, stamp: HLCStamp(millis: 0, node: "tile")) } ?? start
        let inputs = GradeInputs(defaults: defaults, luts: app.lutStore, aiMasks: aiStore)
        let box = UncheckedImage(decoded.image)
        return await Task.detached(priority: .userInitiated) {
            ThumbnailRenderer.render(recipe, base: box.image, inputs: inputs, longEdge: 240).map(SendableImage.init)
        }.value
    }

    // MARK: Crop

    var crop: CropGeometry {
        if case .crop(let geometry)? = recipe[.crop] { return geometry }
        return CropGeometry()
    }

    func setCropLive(_ geometry: CropGeometry) { setLive(.crop, .crop(geometry)) }

    /// Set when Free is picked in the crop tool, until it closes.
    var choseFreeCrop = false

    /// The aspect ratio the crop keeps. A photo not cropped yet keeps its original
    /// shape until Free (or another ratio) is picked, on every platform; a crop made
    /// before keeps the ratio it was made with, Free included.
    var effectiveCropAspect: AspectRatio? {
        if let aspect = crop.aspect { return aspect }
        if !choseFreeCrop && crop.rect.isFull { return originalCropAspect }
        return nil
    }

    /// The original's shape in lowest terms, turned with the photo.
    var originalCropAspect: AspectRatio {
        let size = info?.nativeSize ?? CGSize(width: 3, height: 2)
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        let width = max(Int(size.width), 1), height = max(Int(size.height), 1)
        let divisor = max(gcd(width, height), 1)
        let aspect = AspectRatio(width / divisor, height / divisor)
        return crop.quarterTurns % 2 == 0 ? aspect : AspectRatio(aspect.height, aspect.width)
    }

    /// Turns the photo a quarter turn, counter-clockwise unless `clockwise`: the crop,
    /// perspective and corners turn with it, as one history step.
    func rotate(clockwise: Bool = false) {
        guard phase == .ready else { return }
        set(QuarterTurn.turning(recipe, clockwise: clockwise), label: clockwise ? "Rotate right" : "Rotate left")
        // The frame changes shape, so a zoomed-in view would land somewhere else.
        if case .actual = zoom { zoom = .fit }
    }

    /// Whether four corners, stretch or a sideways turn give the uncropped frame a
    /// different shape from the original's.
    private var changesFrameShape: Bool {
        perspectiveCorners != nil
            || crop.quarterTurns % 2 != 0
            || (recipe.scalar(.perspectiveStretchHorizontal) ?? 0) != 0
            || (recipe.scalar(.perspectiveStretchVertical) ?? 0) != 0
    }

    /// The four perspective corners, or nil when they aren't set.
    var perspectiveCorners: PerspectiveQuad? {
        if case .quad(let quad)? = recipe[.perspectiveCorners] { return quad }
        return nil
    }
    func commitCrop() { commit(.crop) }

    /// Aspect ratio of the perspective-corrected, stretched, uncropped frame.
    var frameAspect: Double {
        if isCropping, !editingCorners, displayedImageSize.height > 0 {
            return displayedImageSize.width / displayedImageSize.height
        }
        return uncroppedFrameAspect ?? 3 / 2
    }

    /// Aspect ratio of the perspective-corrected, stretched, uncropped frame, measured
    /// from the decoded photo; nil before it's decoded.
    private var uncroppedFrameAspect: Double? {
        guard let size = base?.size, size.height > 0 else { return nil }
        if changesFrameShape {
            var uncropped = recipe
            if case .crop(var g)? = uncropped[.crop] {
                g.rect = .full
                uncropped.set(.crop, .crop(g), at: HLCStamp(millis: 0, node: "aspect"))
            }
            let frame = GradeGraph.geometry(CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size)), uncropped).extent.size
            if frame.width.isFinite, frame.height.isFinite, frame.height > 0 { return frame.width / frame.height }
        }
        return size.width / size.height
    }

    // MARK: Canvas shape

    /// The shape of what the photo area shows at Fit (width over height), so the
    /// stacked editor (the iPhone, the iPad in portrait) can give the photo the height
    /// it can use: the uncropped frame while cropping, otherwise the cropped photo.
    /// Borders are left out, so dragging the border slider doesn't move the layout.
    /// Before the photo opens, the library's size for it; nil when nothing says.
    private(set) var canvasAspect: Double?

    /// What `canvasAspect` depends on. It's worked out again only when these change,
    /// not on every slider step.
    private struct CanvasShapeInputs: Equatable {
        var cropping: Bool
        /// The whole crop when not cropping; only the quarter turns while cropping.
        var crop: CropGeometry
        var corners: PerspectiveQuad?
        var stretch: [Double]
        var native: CGSize?
        var decoded: CGSize?
    }
    @ObservationIgnored private var canvasShapeInputs: CanvasShapeInputs?

    private func refreshCanvasAspect() {
        var crop = self.crop
        if isCropping { crop = CropGeometry(quarterTurns: crop.quarterTurns) }
        let inputs = CanvasShapeInputs(
            cropping: isCropping,
            crop: crop,
            corners: perspectiveCorners,
            stretch: [recipe.scalar(.perspectiveStretchHorizontal) ?? 0, recipe.scalar(.perspectiveStretchVertical) ?? 0],
            native: info?.nativeSize,
            decoded: base?.size
        )
        guard inputs != canvasShapeInputs else { return }
        canvasShapeInputs = inputs
        let aspect: Double?
        if isCropping {
            aspect = uncroppedFrameAspect
        } else if let size = savedImageFullSize, size.height > 0 {
            aspect = size.width / size.height
        } else if asset.pixelWidth > 0, asset.pixelHeight > 0 {
            aspect = Double(asset.pixelWidth) / Double(asset.pixelHeight)
        } else {
            aspect = nil
        }
        if aspect != canvasAspect { canvasAspect = aspect }
    }

    // MARK: Auto straighten

    private(set) var isLeveling = false

    /// Levels the photo: the camera's level reading when the file has one, else
    /// Apple's horizon detection. The slider then fine-tunes from there.
    func autoStraighten() {
        guard let session, let decoded = base, !isLeveling else { return }
        isLeveling = true
        let source = session.original
        let image = UncheckedImage(decoded.image)
        let turns = crop.quarterTurns
        let task = app.jobs.run("Finding the level", detail: filename) { _ in
            await AutoStraightener.detect(source: source, image: image.image, quarterTurns: turns).map { LevelResult(method: $0.0, angle: $0.1) }
        }
        Task {
            defer { isLeveling = false }
            guard let found = try? await task.value else {
                app.showToast("No tilted horizon found")
                return
            }
            var geometry = crop
            geometry.auto = AutoStraighten(method: found.method, detected: found.angle)
            geometry.angle = found.angle
            updateRecipe(String(format: "Auto straighten %+.1f° (%@)", found.angle, found.method.displayName.lowercased())) { recipe, stamp in
                recipe.set(.crop, .crop(geometry), at: stamp)
            }
        }
    }

    private struct LevelResult: Sendable {
        var method: AutoStraighten.Method
        var angle: Double
    }

    /// After a paste, auto straighten is found again for this photo.
    func resolveAutoStraighten() {
        guard let session, let decoded = base, crop.auto?.isResolved == false else { return }
        let source = session.original
        let image = UncheckedImage(decoded.image)
        let recipe = self.recipe
        let stamp = app.clock.now()
        let task = app.jobs.run("Finding the level", detail: filename) { _ in
            await AutoStraightener.resolve(recipe, source: source, image: image.image, stamp: stamp)
        }
        Task {
            guard let resolved = try? await task.value, case .crop(let geometry)? = resolved[.crop] else { return }
            updateRecipe(geometry.auto?.method.map { "Auto straighten (\($0.displayName.lowercased()))" } ?? "Straighten") { recipe, stamp in
                recipe.set(.crop, .crop(geometry), at: stamp)
            }
        }
    }

    // MARK: Saving and export

    /// Saves still under way, so reverting can wait for them.
    @ObservationIgnored private var pendingSaves: [UUID: Task<Void, any Error>] = [:]

    /// Saves to the library if anything changed. Runs as a job; safe to call when leaving.
    /// "Save edit now" passes `.now`, to go ahead of bulk edits at full GPU priority.
    func saveIfNeeded(priority: RenderPriority = .soon) {
        guard let session, isDirty else { return }
        let recipe = self.recipe
        let library = app.library
        let luts = app.lutStore
        let previouslySaved = savedParams
        savedParams = recipe.params
        app.previews.remove(session.asset.id)
        if let info { app.previousEdit = RecipeClip(recipe: recipe, sourceName: filename, sourceDefaults: info.defaults) }
        let app = self.app
        // A save paused in the background (RenderAvailability) resumes in the
        // foreground; it's never cancelled when background time runs out.
        let background = BackgroundActivity.begin("Saving edit")
        let filename = self.filename
        let remote = app.remoteLibrary, lutFiles = recipe.lutFiles(from: luts)
        // Guard the async full-size render & save synchronously before launching the job
        // (and before close() calls endEditing), so a crash mid-save triggers safe open.
        CrashGuard.shared.beginSaving(assetID: session.asset.id)
        let job = app.jobs.run("Saving edit to \(library.displayName)", detail: filename, photos: 1) { [weak self] reporter in
            defer {
                CrashGuard.shared.endSaving(assetID: session.asset.id)
                background.end()
            }
            do {
                if let remote {
                    try Task.checkCancellation()
                    // The device with the original renders the full-size image and saves it.
                    try await remote.saveEdit(session, recipe: recipe, luts: lutFiles) { fraction, detail in
                        reporter.progress(fraction.map { $0 * 0.95 }, detail: detail.map { "\(filename) · \($0)" } ?? filename)
                    }
                    RecipeDrafts.shared.clear(for: session.asset.id, ifMatching: recipe)
                    await MainActor.run {
                        guard let self else { return }
                        self.storedBaseline = DraftBaseline.of(.ours(recipe))
                        if self.isDirty { self.saveDraft() }
                    }
                    return
                }
                let data = try await Exporter.render(
                    // The image saved to Photos shows the look, without border or watermark.
                    source: session.original, recipe: recipe.look, luts: luts, options: library.savedImageOptions(for: recipe, format: .heic), priority: priority,
                    queued: { reporter.progress(nil, detail: "\(filename) · waiting for earlier saves") }
                ) {
                    reporter.progress($0 * 0.9, detail: filename)
                }
                // Reverting stops a save that hasn't written yet, so it can't land after.
                try Task.checkCancellation()
                try await library.save(session, recipe: recipe, rendered: data, format: .heic)
                RecipeDrafts.shared.clear(for: session.asset.id, ifMatching: recipe)
                await MainActor.run {
                    app.pendingThumbnails[session.asset.id] = nil
                    guard let self else { return }
                    self.storedBaseline = DraftBaseline.of(.ours(recipe))
                    if self.isDirty { self.saveDraft() }
                    self.savedRevision += 1
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    // Not saved. Unless a later save has started since, the edit is unsaved
                    // again: leaving or "Save edit now" tries again, and its draft is kept
                    // (an undo back to it would otherwise delete the only copy).
                    if self.savedParams == recipe.params { self.savedParams = previouslySaved }
                    self.saveDraft()
                }
                throw error
            }
        }
        let id = UUID()
        pendingSaves[id] = job
        Task {
            _ = await job.result
            pendingSaves[id] = nil
        }
    }

    func revertToOriginal() {
        guard let session else { return }
        let library = app.library
        // A save still under way would land after the revert and bring the edit back.
        // Local saves are stopped (one already writing finishes first); the other
        // device finishes its own. Either way the revert waits for them.
        let pending = Array(pendingSaves.values)
        if app.remoteLibrary == nil { pending.forEach { $0.cancel() } }
        app.jobs.run("Reverting", detail: filename) { _ in
            for save in pending { _ = await save.result }
            try await library.revert(session.asset)
        }
        safeOpenRecovery = nil
        storedBaseline = .none
        CrashGuard.shared.resolveSafeOpen(for: asset.id)
        CrashGuard.shared.clearPreviewCrash(for: asset.id)
        recipe.resetAll(at: app.clock.now())
        savedParams = recipe.params
        RecipeDrafts.shared.clear(for: asset.id)
        foreignEdit = nil
        pushHistory(label: "Revert to original")
    }

    func export(_ options: ExportOptions) -> Task<URL, any Error>? {
        guard let session else { return nil }
        let recipe = self.recipe
        let luts = app.lutStore
        let baseName = (filename as NSString).deletingPathExtension
        let remote = app.remoteLibrary, lutFiles = recipe.lutFiles(from: luts)
        return app.jobs.run("Exporting \(options.format.displayName) to share", detail: filename) { reporter in
            if let remote {
                return try await remote.export(session, recipe: recipe, options: options, luts: lutFiles) { fraction, _ in reporter.progress(fraction) }
            }
            return try await Exporter.renderToFile(source: session.original, recipe: recipe, luts: luts, options: options, baseName: baseName, priority: .now) {
                reporter.progress($0)
            }
        }
    }

    /// Renders an export and adds it to Photos as a new photo, as one job. For a photo
    /// in a folder in Files, Photos is still where it goes: nothing is added to the folder.
    func saveExportToLibrary(_ options: ExportOptions) {
        guard let session else { return }
        let recipe = self.recipe
        let luts = app.lutStore
        let library = app.photosLibrary
        let baseName = (filename as NSString).deletingPathExtension
        let background = BackgroundActivity.begin("Exporting")
        let remote = app.remoteLibrary, lutFiles = recipe.lutFiles(from: luts)
        app.jobs.run("Exporting \(options.format.displayName) to \(library.displayName)", detail: filename, photos: 1) { reporter in
            defer { background.end() }
            if let remote {
                try await remote.exportToLibrary(session, recipe: recipe, options: options, luts: lutFiles) { fraction, _ in reporter.progress(fraction) }
                return
            }
            let url = try await Exporter.renderToFile(source: session.original, recipe: recipe, luts: luts, options: options, baseName: baseName, priority: .soon) {
                reporter.progress($0 * 0.9)
            }
            defer { Exporter.removeTemporaryExport(url) }
            try await library.addPhoto(fileAt: url)
        }
    }

    /// Adds the photo open from a folder in Files to Photos with this edit, so it
    /// stays editable there. The file and its sidecar stay where they are.
    func addToPhotosEditable() {
        guard let session, let folder = app.filesLibrary, let photos = app.photosLibrary as? any EditablePhotoImport else { return }
        let recipe = self.recipe
        let luts = app.lutStore
        let companion = folder.companionURL(for: session.asset)
        let background = BackgroundActivity.begin("Exporting")
        app.jobs.run("Adding to \(photos.displayName)", detail: filename, photos: 1) { reporter in
            defer { background.end() }
            // The image Photos shows is the look, without border or watermark.
            let data = try await Exporter.render(
                source: session.original, recipe: recipe.look, luts: luts,
                options: photos.savedImageOptions(for: recipe, format: .heic), priority: .soon,
                progress: { reporter.progress($0 * 0.9) }
            )
            try await photos.addEditablePhoto(original: session.original.url, companion: companion, recipe: recipe, rendered: data, format: .heic)
        }
    }

    /// The size a full-size export comes out at: the original, cropped, plus any border.
    var exportFullSize: CGSize? {
        savedImageFullSize.map { Finishing.outputSize(photo: $0, recipe: recipe) }
    }

    /// The full size of the image saved to Photos: the original, cropped. It never
    /// has the border, which is an output setting for exports.
    var savedImageFullSize: CGSize? {
        guard let native = info?.nativeSize, native.width > 0, native.height > 0 else { return nil }
        if changesFrameShape {
            // Corners, stretch and turns change the frame's shape; measure it through the
            // real geometry (extents only, nothing is rendered).
            let frame = GradeGraph.geometry(CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: native)), recipe).extent.size
            if frame.width.isFinite, frame.width >= 1 { return CGSize(width: frame.width.rounded(), height: frame.height.rounded()) }
        }
        let rect = crop.rect
        return CGSize(width: (native.width * rect.width).rounded(), height: (native.height * rect.height).rounded())
    }

    /// Encodes a small render of the current edit, to estimate export file sizes.
    func exportSample(format: ExportFormat, quality: Double) async -> (bytes: Int, pixels: Double)? {
        guard let decoded = base else { return nil }
        let recipe = self.recipe
        var inputs = GradeInputs(defaults: defaults, luts: app.lutStore, aiMasks: aiStore)
        inputs.inpaints = inpaintStore
        let box = UncheckedImage(decoded.image)
        return await Task.detached(priority: .utility) {
            let image = box.image
            let scale = min(1, 1024 / max(image.extent.width, image.extent.height))
            let graded = GradeGraph.apply(recipe, to: image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)), inputs: inputs)
            guard let bytes = ExportSizing.sampleBytes(graded, format: format, quality: quality) else { return nil }
            return (bytes, Double(graded.extent.width * graded.extent.height))
        }.value
    }

    /// "23 settings, 2 AI masks, 1 Remove spot (diffusion)", for the activity trail:
    /// what an edit asks of memory, without what it looks like.
    func close() {
        ActivityTrail.shared.record(.note, "Closed the photo")
        // The diffusion models are about 1 GB: the next photo may never need them.
        DiffusionInpainter.shared.releaseIfIdle()
        retryTask?.cancel()
        quickPreviewTask?.cancel()
        decodeTask?.cancel()
        decodeJob?.cancel()
        redecodeDebounce?.cancel()
        proxyTask?.cancel()
        histogramTask?.cancel()
        for task in aiMaskTasks.values { task.cancel() }
        aiMaskTasks.removeAll()
        dropTiles()
        saveIfNeeded()
        CrashGuard.shared.endEditing(assetID: asset.id)
    }
}

/// CIImage is immutable and thread-safe.
struct UncheckedImage: @unchecked Sendable {
    let image: CIImage
    init(_ image: CIImage) { self.image = image }
}
