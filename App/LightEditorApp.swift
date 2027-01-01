import EditorCore
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

@main
struct LightEditorApp: App {
    @State private var app = AppModel(library: AppModel.makeLibrary())

    init() {
        // First, before anything writes to the activity trail: how did the last launch
        // end? A report is offered once the library is on screen (`CrashReportPrompt`).
        CrashReportPrompt.shared.pending = LastSession.beginLaunch(LaunchRecord(appVersion: AppInfo.version, automated: CrashReportPrompt.isAutomated))
        CrashSignals.install()
        ActivityTrail.shared.record(.launch, "Launched \(AppInfo.version) on \(FeedbackMetadata.current(appVersion: AppInfo.version).filter { ["OS", "Device"].contains($0.name) }.map(\.value).joined(separator: ", ")), memory limit \(MemoryMonitor.format(MemoryMonitor.shared.limit))")
        // A system model the last launch ended inside stays off on this device.
        ModelGuard.shared.examineLastLaunch()
        MemoryMonitor.shared.start()
        SystemDiagnostics.shared.start()
        #if DEBUG
        CrashReportPrompt.simulateIfRequested()
        #endif
        // AI removal is available when the build bundled LaMa (scripts/fetch-models.sh).
        Inpainter.shared.configure(modelURL: Bundle.main.url(forResource: "LaMa", withExtension: "mlmodelc"))
        // Depth range masks when the build bundled Depth Anything V2 Small.
        DepthEstimator.shared.configure(modelURL: Bundle.main.url(forResource: "DepthAnything", withExtension: "mlmodelc"))
        // "LaMa + diffusion" when the build bundled Stable Diffusion inpainting.
        DiffusionInpainter.shared.configure(.inBundle())
        #if os(iOS)
        // The diffusion models take about 1 GB, and the kept RAW filter and cached
        // decodes a few hundred MB; `MemoryMonitor` lets them go (and tells the app's
        // own caches, through `.memoryPressure`). The Mac hears from the system's
        // memory pressure events instead.
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { _ in
            MemoryMonitor.shared.pressureEvent("warning")
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in
            CrashGuard.shared.appDidEnterBackground()
            // Synchronously, before iOS suspends the app: a launch whose trail ends here ended normally.
            ActivityTrail.shared.record(.background, "Went to the background")
            MemoryMonitor.shared.pauseSampling()
            Task { await RenderAvailability.shared.setInBackground(true) }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { _ in
            CrashGuard.shared.appWillEnterForeground()
            Task { await RenderAvailability.shared.setInBackground(false) }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in
            ActivityTrail.shared.record(.foreground, "On screen")
            MemoryMonitor.shared.resumeSampling()
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            CrashGuard.shared.appWillTerminate()
            ActivityTrail.shared.record(.terminate, "Quit")
        }
        #elseif os(macOS)
        // A Mac app stays on screen until it quits, whichever app is in front.
        ActivityTrail.shared.record(.foreground, "On screen")
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            CrashGuard.shared.appWillTerminate()
            ActivityTrail.shared.record(.terminate, "Quit")
        }
        #endif
        #if DEBUG
        RemoveDiagnostic.runIfRequested()
        PhotosCopySpike.runIfRequested()
        FilesToPhotosSpike.runIfRequested()
        DiffusionDiagnostic.runIfRequested()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView(app: app)
                // "Edit in LightEditor" from the share sheet in Photos.
                .onOpenURL { app.open($0) }
                .themedInterface()
                .task {
                    await app.start()
                    #if DEBUG
                    DebugAutomation.start(app: app)
                    #endif
                    await CrashReportPrompt.shared.offerIfNeeded()
                }
        }
        .commands {
            EditorCommands(app: app)
            // Show and Hide Inspector (⌃⌘I) in the View menu, for the editor's inspector.
            InspectorCommands()
        }
        #if os(macOS)
        .defaultSize(width: 1440, height: 900)
        #endif

        #if os(macOS)
        // Help › Report a Problem…, Settings › Report a Problem….
        Window("Report a Problem", id: FeedbackCenter.windowID) {
            FeedbackWindow()
                .themedInterface()
        }
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)

        // LightEditor › Settings… (⌘,): about, privacy and licenses.
        Settings {
            SettingsSheet(inWindow: true)
                .themedInterface()
                .frame(width: 520, height: 620)
        }
        #endif
    }
}

/// Picks the layout: a navigation stack on iPhone and iPad, a split view on the Mac.
struct RootView: View {
    @Bindable var app: AppModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        Group {
            if app.authorization == .authorized || app.authorization == .limited {
                #if os(macOS)
                MacRootView(app: app)
                #else
                NavigationStack {
                    LibraryView(app: app) { app.editing = $0 }
                        .navigationDestination(isPresented: Binding(
                            get: { app.editing != nil },
                            set: { if !$0 { app.editing = nil } }
                        )) {
                            if let asset = app.editing {
                                editor(for: asset)
                            }
                        }
                }
                #endif
            } else {
                AccessView(app: app)
            }
        }
        .debugViewportWidth()
        .background(Theme.ground)
        #if os(macOS)
        .onAppear { FeedbackCenter.shared.openWindow = openWindow }
        .crashReportAlert()
        #endif
        .sheet(item: Binding(get: { app.remote.devicesVisible ? nil : app.remote.pending }, set: { if $0 == nil, app.remote.pending != nil { app.remote.respond(allow: false) } })) { pending in
            ConnectionApprovalView(remote: app.remote, pending: pending)
        }
        .onChange(of: scenePhase) { _, phase in
            // Save when the app goes to the background. Not on .inactive: that also
            // fires for Notification Center, and a save can show a Photos prompt.
            if phase == .background {
                CrashGuard.shared.appDidEnterBackground()
                app.activeEditor?.saveIfNeeded()
            } else if phase == .active {
                CrashGuard.shared.appWillEnterForeground()
            }
            app.remote.scenePhaseChanged(active: phase == .active)
        }
    }

    #if os(iOS)
    @ViewBuilder
    private func editor(for asset: PhotoAsset) -> some View {
        EditorContainer(app: app, asset: asset) { model in
            GeometryReader { proxy in
                // Keyed to the window, not the device, so iPhone, iPad, iPad Split View and
                // iPhone Duo's inner screen each get what fits. Compact width or compact
                // height (every iPhone in portrait or landscape, including Pro Max whose
                // landscape width is regular but height is compact) stays in
                // `CompactEditorView` so rotation never tears down the editor, canvas or
                // panel scroll view; it switches to side-by-side when height is compact.
                // Regular-height windows get the side-by-side workspace from 1100 pt with
                // a filmstrip, or from 800 pt in landscape without one (Duo's inner screen
                // sideways); narrower regular-height windows get the roomy stacked editor.
                let size = proxy.size
                if sizeClass == .compact || verticalSizeClass == .compact {
                    CompactEditorView(model: model)
                } else if size.width >= WorkspaceEditorView.minimumWidth {
                    WorkspaceEditorView(model: model, filmstrip: .vertical) { app.editing = $0 }
                } else if size.width >= WorkspaceEditorView.minimumWidthWithoutFilmstrip, size.width > size.height {
                    WorkspaceEditorView(model: model, filmstrip: nil) { app.editing = $0 }
                } else {
                    CompactEditorView(model: model, roomy: true)
                }
            }
        }
    }
    #endif
}

/// Menu commands and keyboard shortcuts, routed to the focused editor.
struct EditorCommands: Commands {
    let app: AppModel
    @FocusedValue(\.editor) private var editor
    #if os(macOS)
    @AppStorage(WorkspaceEditorView.showsFilmstripKey) private var showsFilmstrip = true
    #endif

    /// One of the focused editor's on/off view settings, for a menu toggle.
    private func editorFlag(_ flag: ReferenceWritableKeyPath<EditorModel, Bool>) -> Binding<Bool> {
        Binding(get: { editor?[keyPath: flag] ?? false }, set: { editor?[keyPath: flag] = $0 })
    }

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            // Named like other Mac apps' Undo, e.g. "Undo Exposure +0.50".
            Button(editor?.undoLabel.map { "Undo \($0)" } ?? "Undo") { editor?.undo() }
                .keyboardShortcut("z")
                .disabled(!(editor?.canUndo ?? false))
            Button(editor?.redoLabel.map { "Redo \($0)" } ?? "Redo") { editor?.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!(editor?.canRedo ?? false))
        }
        CommandMenu("Photo") {
            Button("Copy Edits") { editor?.copyEdits() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(editor == nil)
            Button("Paste Edits…") { editor?.showPaste = true }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(editor == nil || app.clipboard == nil)
            Button("Match Previous") { editor?.matchPrevious() }
                .disabled(editor == nil || app.previousEdit == nil)
            Divider()
            Button("Rotate Counterclockwise") { editor?.rotate() }
                .keyboardShortcut("r")
                .disabled(editor?.phase != .ready)
            Button("Rotate Clockwise") { editor?.rotate(clockwise: true) }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(editor?.phase != .ready)
            Divider()
            Button("Crop") { editor?.isRetouching = false; editor?.isCropping = true }
                .disabled(editor?.phase != .ready)
            Button("Retouch") { editor?.isCropping = false; editor?.isRetouching = true }
                .disabled(editor?.phase != .ready)
            Divider()
            // Toggles, so the menu shows a checkmark while each is on.
            Toggle("Before / After", isOn: editorFlag(\.compare))
                .keyboardShortcut("\\", modifiers: [])
                .disabled(editor == nil)
            Toggle("Before / After Split", isOn: editorFlag(\.splitView))
                .disabled(editor == nil)
            Button("Fit / 100%") {
                guard let editor else { return }
                if case .fit = editor.zoom { editor.zoom = .actual(scale: 1) } else { editor.zoom = .fit }
            }
            .keyboardShortcut("z", modifiers: [])
            .disabled(editor == nil)
            Toggle("Show Clipping", isOn: editorFlag(\.showClipping))
                .keyboardShortcut("j", modifiers: [])
                .disabled(editor == nil)
            Toggle("Full Screen", isOn: editorFlag(\.fullScreen))
                .keyboardShortcut("f", modifiers: [])
                .disabled(editor == nil)
            InterfaceThemePicker()
                .pickerStyle(.menu)
            CanvasBackgroundPicker()
                .pickerStyle(.menu)
            Divider()
            Button("Previous Photo") { app.step(-1) }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(app.editing == nil)
            Button("Next Photo") { app.step(1) }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(app.editing == nil)
            Divider()
            Button("Export…") { editor?.showExport = true }
                .keyboardShortcut("e")
                .disabled(editor == nil)
        }
        // The editor's tabs, ⌘1 to ⌘7 in their order on screen.
        CommandGroup(after: .sidebar) {
            #if os(macOS)
            // Hiding it gives the photo the filmstrip's height; the view bar has it too.
            Toggle("Show Filmstrip", isOn: $showsFilmstrip)
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(editor == nil)
            #endif
            Divider()
            ForEach(Array(EditorModel.Tab.allCases.enumerated()), id: \.element) { index, tab in
                Button(tab.title) { editor?.tab = tab }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
                    .disabled(editor == nil)
            }
        }
        // The Mac's Help menu, and the iPad's with a keyboard.
        CommandGroup(replacing: .help) {
            Button("Report a Problem…") { FeedbackCenter.shared.present() }
        }
    }
}

private extension View {
    /// Debug-only width override (`-DebugViewportWidth 320`) for testing narrow
    /// layouts such as 320 pt Display Zoom on devices iOS 27 doesn't simulate directly.
    @ViewBuilder
    func debugViewportWidth() -> some View {
        #if DEBUG && os(iOS)
        let width = UserDefaults.standard.double(forKey: "DebugViewportWidth")
        if width > 0 {
            self
                .frame(width: CGFloat(width))
                .clipped()
                .environment(\.horizontalSizeClass, width < 600 ? .compact : .regular)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
