import EditorCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Opens "Report a Problem" from anywhere: shaking the iPhone or iPad, Settings, or
/// Help › Report a Problem….
///
/// It takes the screenshot before anything new appears, then shows the report over
/// whatever is on screen: a modal over the top view controller on iPhone and iPad
/// (so it works over sheets too), its own window on the Mac.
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

    /// Opens a new report, with a screenshot of the app unless `screenshot` is false.
    func present(screenshot: Bool = true) {
        #if os(macOS)
        show(screenshot: screenshot ? Self.captureMainWindow() : nil)
        #else
        show(screenshot: screenshot ? Self.captureKeyWindow() : nil)
        #endif
    }

    private func show(screenshot: CGImage?) {
        #if os(macOS)
        if draft == nil { draft = makeDraft(screenshot: screenshot) }
        openWindow?(id: Self.windowID)
        #else
        guard draft == nil, let presenter = Self.topViewController() else { return }
        let draft = makeDraft(screenshot: screenshot)
        self.draft = draft
        let host = UIHostingController(rootView: FeedbackSheet(draft: draft) { [weak self] in self?.close() }
            .preferredColorScheme(.dark)
            .tint(Theme.accent))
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

    private func makeDraft(screenshot: CGImage?) -> FeedbackDraft {
        let metadata = FeedbackMetadata.current(appVersion: AppInfo.version, extra: context?() ?? [])
        Log.app.notice("Report a Problem opened")
        return FeedbackDraft(screenshot: screenshot, metadata: metadata)
    }

    #if os(iOS)
    /// A shake asks first, since one can be an accident (a bumpy bus ride).
    fileprivate func shakeDetected() {
        guard Self.shakeEnabled, draft == nil, !askingAfterShake, let presenter = Self.topViewController() else { return }
        // Before the alert covers the screen.
        let screenshot = Self.captureKeyWindow()
        askingAfterShake = true
        let alert = UIAlertController(
            title: "Report a Problem?",
            message: "Send the developer a bug report or an idea, with a screenshot of what's on screen. You choose what to include.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Report a Problem", style: .default) { [weak self] _ in
            self?.askingAfterShake = false
            self?.show(screenshot: screenshot)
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

    /// The key window as it looks now, in sRGB.
    static func captureKeyWindow() -> CGImage? {
        guard let window = keyWindow, window.bounds.width > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat(for: window.traitCollection)
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        return image.cgImage
    }
    #else
    /// The window closed (its close button, or after sending).
    func windowClosed() {
        draft?.discard()
        draft = nil
    }

    /// The main editing window, with its title bar and toolbar.
    ///
    /// Drawn from its views, which needs no Screen Recording permission. The Metal
    /// photo canvas doesn't draw that way, so the photo itself stays out.
    static func captureMainWindow() -> CGImage? {
        let window = NSApp.orderedWindows.first { window in
            let id = window.identifier?.rawValue ?? ""
            return window.isVisible && !(window is NSPanel) && !id.contains("Settings") && !id.contains(windowID)
        }
        guard let view = window?.contentView?.superview ?? window?.contentView, view.bounds.width > 0,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.cgImage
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
    let screenshot: CGImage?
    var includeScreenshot: Bool
    var includeInfo = true
    var includeLogs = true
    let metadata: [FeedbackField]
    private(set) var logs: Logs = .loading

    /// The report's temporary folder: the screenshot, the logs and the shared text file.
    @ObservationIgnored let folder = URL.temporaryDirectory.appending(path: "Feedback/\(UUID().uuidString)", directoryHint: .isDirectory)
    private(set) var screenshotFile: URL?
    private(set) var logsFile: URL?
    private(set) var reportFile: URL?
    @ObservationIgnored private var loading: Task<Void, Never>?

    init(screenshot: CGImage?, metadata: [FeedbackField]) {
        self.screenshot = screenshot
        includeScreenshot = screenshot != nil
        self.metadata = metadata
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Start at once: reading the log takes a second or two, about as long as
        // typing the first words.
        loading = Task { [weak self, folder] in
            async let shot = Self.writePNG(screenshot.map(SendableImage.init), to: folder.appending(path: "Screenshot.png"))
            let logs = await Self.collectLogs()
            guard let self, !Task.isCancelled else { return }
            self.logs = logs
            if case .loaded(let text, _) = logs {
                let file = folder.appending(path: "LightEditor log.txt")
                if (try? text.write(to: file, atomically: true, encoding: .utf8)) != nil { logsFile = file }
            }
            screenshotFile = await shot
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
            hasScreenshot: includeScreenshot && screenshot != nil
        )
    }

    /// The email's attachments.
    var attachments: [URL] {
        var files: [URL] = []
        if includeScreenshot, let screenshotFile { files.append(screenshotFile) }
        if includeLogs, let logsFile { files.append(logsFile) }
        return files
    }

    /// What Share sends: the whole report as text, and the screenshot.
    var shareFiles: [URL] {
        var files: [URL] = []
        if let reportFile { files.append(reportFile) }
        if includeScreenshot, let screenshotFile { files.append(screenshotFile) }
        return files
    }

    /// Rewrites the shared text file after a change; it's a few kilobytes.
    func updateReportFile() {
        let file = folder.appending(path: "LightEditor report.txt")
        reportFile = (try? report.plainText.write(to: file, atomically: true, encoding: .utf8)) != nil ? file : nil
    }

    /// Puts the screenshot on the clipboard, to paste into a GitHub issue.
    func copyScreenshot() {
        guard includeScreenshot, let screenshot else { return }
        #if os(iOS)
        UIPasteboard.general.image = UIImage(cgImage: screenshot)
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([NSImage(cgImage: screenshot, size: .zero)])
        #endif
    }

    func discard() {
        loading?.cancel()
        try? FileManager.default.removeItem(at: folder)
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

    nonisolated private static func writePNG(_ image: SendableImage?, to url: URL) async -> URL? {
        guard let image else { return nil }
        return await Task.detached(priority: .userInitiated) {
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image.image, nil)
            return CGImageDestinationFinalize(destination) ? url : nil
        }.value
    }
}
