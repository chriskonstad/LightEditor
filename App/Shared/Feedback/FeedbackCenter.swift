import EditorCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Opens "Report a Problem" from anywhere: shaking the iPhone or iPad, Settings, or
/// Help › Report a Problem….
///
/// The report shows over whatever is on screen: a modal over the top view controller
/// on iPhone and iPad (so it works over sheets too), its own window on the Mac.
@MainActor
@Observable
final class FeedbackCenter {
    static let shared = FeedbackCenter()

    /// Settings › Feedback › Shake to Report a Problem, on by default.
    static let shakeDefaultsKey = "feedback.shakeToReport"
    static let windowID = "feedback"
    static let email = "chriskon149@gmail.com"

    static var shakeEnabled: Bool {
        UserDefaults.standard.object(forKey: shakeDefaultsKey) as? Bool ?? true
    }

    /// The report being written, while its sheet or window is open.
    private(set) var draft: FeedbackDraft?
    /// The app's part of the "App and device" list, e.g. which screen is open.
    @ObservationIgnored var context: (@MainActor () -> [FeedbackField])?

    #if os(macOS)
    /// Set by the main window, which has the environment's `openWindow`.
    @ObservationIgnored var openWindow: OpenWindowAction?
    #else
    @ObservationIgnored private var host: UIViewController?
    @ObservationIgnored private var askingAfterShake = false
    #endif

    /// Opens a new report; with `crash`, one about the last launch's crash, filled in.
    func present(crash: CrashReport? = nil) {
        #if os(macOS)
        // The window makes its report when it appears (`windowAppeared`), so this
        // only has to open it, or bring it to the front with the report in progress.
        Log.app.notice("Report a Problem requested (window open: \(self.windowOpen, privacy: .public))")
        if let crash {
            if windowOpen {
                draft?.discard()
                draft = makeDraft(crash: crash)
            } else {
                crashForWindow = crash
            }
        }
        openWindow?(id: Self.windowID)
        #else
        guard draft == nil, let presenter = Self.topViewController() else { return }
        let draft = makeDraft(crash: crash)
        self.draft = draft
        let host = UIHostingController(rootView: FeedbackSheet(draft: draft) { [weak self] in self?.close() }
            .themedInterface())
        host.presentationController?.delegate = SwipeDismissObserver.shared
        self.host = host
        presenter.present(host, animated: true)
        #endif
    }

    /// Closes the report and deletes its temporary files.
    func close() {
        #if os(iOS)
        host?.presentingViewController?.dismiss(animated: true)
        host = nil
        #endif
        draft?.discard()
        draft = nil
    }

    private func makeDraft(crash: CrashReport? = nil) -> FeedbackDraft {
        let metadata = FeedbackMetadata.current(appVersion: AppInfo.version, extra: context?() ?? [])
        Log.app.notice("Report a Problem opened\(crash == nil ? "" : " for the last launch's crash", privacy: .public)")
        return FeedbackDraft(metadata: metadata, crash: crash)
    }

    #if os(iOS)
    /// A shake asks first, since one can be an accident (a bumpy bus ride).
    fileprivate func shakeDetected() {
        guard Self.shakeEnabled, draft == nil, !askingAfterShake, let presenter = Self.topViewController() else { return }
        askingAfterShake = true
        let alert = UIAlertController(
            title: "Report a Problem?",
            message: "Send the developer a bug report or an idea. You choose what to include.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Report a Problem", style: .default) { [weak self] _ in
            self?.askingAfterShake = false
            self?.present()
        })
        alert.addAction(UIAlertAction(title: "Turn Off Shake to Report", style: .default) { [weak self] _ in
            self?.askingAfterShake = false
            UserDefaults.standard.set(false, forKey: Self.shakeDefaultsKey)
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in
            self?.askingAfterShake = false
        })
        alert.view.accessibilityIdentifier = "feedback.shakeAlert"
        presenter.present(alert, animated: true)
    }

    /// A swipe down closed the sheet without Cancel.
    fileprivate func sheetSwipedAway() {
        host = nil
        draft?.discard()
        draft = nil
    }

    private static var keyWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.keyWindow ?? scene?.windows.first
    }

    static func topViewController() -> UIViewController? {
        var top = keyWindow?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }

    #else
    /// Whether the report window is on screen.
    @ObservationIgnored private var windowOpen = false
    /// The crash the window's next report is about.
    @ObservationIgnored private var crashForWindow: CrashReport?

    /// The window appeared: start a report, unless one is in progress.
    func windowAppeared() {
        windowOpen = true
        if draft == nil { draft = makeDraft(crash: crashForWindow) }
        crashForWindow = nil
    }

    /// The window closed (Cancel, its close button, or after sending): the next one
    /// starts a new report.
    func windowClosed() {
        Log.app.notice("Report a Problem window closed")
        windowOpen = false
        draft?.discard()
        draft = nil
    }
    #endif
}

#if os(iOS)
/// Tells the center when a report sheet is swiped away.
private final class SwipeDismissObserver: NSObject, UIAdaptivePresentationControllerDelegate {
    @MainActor static let shared = SwipeDismissObserver()

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        MainActor.assumeIsolated { FeedbackCenter.shared.sheetSwipedAway() }
    }
}

/// Shake to report: motion events end at the key window when nothing before it in
/// the responder chain handles them.
extension UIWindow {
    override open func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake { FeedbackCenter.shared.shakeDetected() }
        super.motionEnded(motion, with: event)
    }
}
#endif

/// A report being written: what it says, what it includes, and its files.
@MainActor
@Observable
final class FeedbackDraft {
    enum Logs: Equatable {
        case loading
        case loaded(String, lines: Int)
        case failed(String)
    }

    var kind: FeedbackReport.Kind = .problem
    var text = ""
    var includeInfo = true
    var includeLogs = true
    let metadata: [FeedbackField]
    private(set) var logs: Logs = .loading
    /// The last launch's crash this report is about, if it is about one: its logs are
    /// that launch's activity trail instead of this launch's last 15 minutes.
    let crash: CrashReport?
    /// The system's reports about the crash (with call stacks), for the email.
    private(set) var diagnosticFiles: [URL] = []

    /// The report's temporary folder: the logs and the shared text file.
    @ObservationIgnored let folder = URL.temporaryDirectory.appending(path: "Feedback/\(UUID().uuidString)", directoryHint: .isDirectory)
    private(set) var logsFile: URL?
    private(set) var reportFile: URL?
    @ObservationIgnored private var loading: Task<Void, Never>?

    init(metadata: [FeedbackField], crash: CrashReport? = nil) {
        self.metadata = metadata
        self.crash = crash
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let crash {
            // The headline is the issue's title; the person can add what they were doing.
            text = crash.headline + "\n\n"
            let trail = ActivityTrail.format(crash.events)
            logs = .loaded(trail, lines: crash.events.count)
            let file = folder.appending(path: "LightEditor activity before it quit.txt")
            if (try? trail.write(to: file, atomically: true, encoding: .utf8)) != nil { logsFile = file }
            for diagnostic in crash.diagnostics {
                guard let name = diagnostic.file else { continue }
                let source = SystemDiagnostics.shared.directory.appending(path: name)
                let copy = folder.appending(path: "System report \(name)")
                if (try? FileManager.default.copyItem(at: source, to: copy)) != nil { diagnosticFiles.append(copy) }
            }
            return
        }
        // Start at once: reading the log takes a second or two, about as long as
        // typing the first words.
        loading = Task { [weak self, folder] in
            let logs = await Self.collectLogs()
            guard let self, !Task.isCancelled else { return }
            self.logs = logs
            if case .loaded(let text, _) = logs {
                let file = folder.appending(path: "LightEditor log.txt")
                if (try? text.write(to: file, atomically: true, encoding: .utf8)) != nil { logsFile = file }
            }
        }
    }

    var hasLogs: Bool { if case .loaded = logs { true } else { false } }

    /// Whether it can go out: the logs are read, when it includes them.
    var isReady: Bool { !includeLogs || logs != .loading }

    var report: FeedbackReport {
        var logText: String?
        if includeLogs, case .loaded(let text, _) = logs { logText = text }
        return FeedbackReport(
            kind: kind,
            description: text,
            metadata: includeInfo ? metadata : [],
            logs: logText,
            crash: crash?.fields ?? [],
            logsTitle: crash == nil ? FeedbackReport.recentLogsTitle : FeedbackReport.crashLogsTitle
        )
    }

    /// The email's attachments.
    var attachments: [URL] {
        var files: [URL] = []
        if includeLogs, let logsFile { files.append(logsFile) }
        if includeLogs { files += diagnosticFiles }
        return files
    }

    /// What Share sends: the whole report as text.
    var shareFiles: [URL] { reportFile.map { [$0] } ?? [] }

    /// Rewrites the shared text file after a change; it's a few kilobytes.
    func updateReportFile() {
        let file = folder.appending(path: "LightEditor report.txt")
        reportFile = (try? report.plainText.write(to: file, atomically: true, encoding: .utf8)) != nil ? file : nil
    }

    func discard() {
        loading?.cancel()
        try? FileManager.default.removeItem(at: folder)
        // Sent or cancelled, the crash has been offered: don't ask about it again.
        if crash != nil { LastSession.clearPending() }
    }

    nonisolated private static func collectLogs() async -> Logs {
        await Task.detached(priority: .userInitiated) {
            do {
                let lines = try LogCollector.collect()
                return .loaded(LogCollector.format(lines), lines: lines.count)
            } catch {
                return .failed(error.localizedDescription)
            }
        }.value
    }
}
