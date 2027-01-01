import EditorCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// After a launch that ended unexpectedly (a crash, or the system closing the app
/// for its memory), offers once the library is on screen to send the developer a
/// report: Report a Problem, filled in with how it quit and what the app did
/// before (`LastSession`, `ActivityTrail`). The person still sees everything and
/// chooses GitHub, email or Share.
@MainActor
@Observable
final class CrashReportPrompt {
    static let shared = CrashReportPrompt()

    /// Settings › Feedback › Offer a Report After a Crash, on by default.
    static let defaultsKey = "feedback.offerCrashReports"

    static var enabled: Bool {
        UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
    }

    /// The report found at launch, until it's offered.
    @ObservationIgnored var pending: CrashReport?
    /// On the Mac, the report the main window's alert is asking about.
    var asking: CrashReport?

    /// Whether this launch is driven by UI tests, which kill the app on purpose. Only
    /// `-CrashPrompt YES` brings the prompt back for them (the crash report tests).
    static var isAutomated: Bool {
        #if DEBUG
        let defaults = UserDefaults.standard
        return defaults.string(forKey: "FixtureLibrary") != nil && !defaults.bool(forKey: "CrashPrompt")
        #else
        false
        #endif
    }

    /// Offers the pending report, if there is one: after a moment, so the library
    /// has settled and the system's own crash report (MetricKit) has had time to arrive.
    func offerIfNeeded() async {
        guard let report = pending, Self.enabled, !Self.isAutomated else { return }
        pending = nil
        try? await Task.sleep(for: .seconds(1.5))
        let refreshed = LastSession.refreshed(report)
        Log.app.notice("Offering a report after the last launch ended unexpectedly")
        #if os(iOS)
        present(refreshed)
        #else
        asking = refreshed
        #endif
    }

    /// Send Report…: Report a Problem, filled in.
    func send(_ report: CrashReport) {
        asking = nil
        Log.app.notice("Crash report: opening Report a Problem")
        FeedbackCenter.shared.present(crash: report)
    }

    /// Not Now: forgets it.
    func dismiss() {
        asking = nil
        Log.app.notice("Crash report: not now")
        LastSession.clearPending()
    }

    #if os(iOS)
    private func present(_ report: CrashReport, attempt: Int = 0) {
        guard let presenter = FeedbackCenter.topViewController() else { return }
        // Something is mid-presentation (a sheet opening at launch): try again shortly.
        if presenter.isBeingPresented || presenter.isBeingDismissed, attempt < 10 {
            Task { try? await Task.sleep(for: .milliseconds(500)); present(report, attempt: attempt + 1) }
            return
        }
        let alert = UIAlertController(title: report.alertTitle, message: report.alertMessage, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Not Now", style: .cancel) { [weak self] _ in self?.dismiss() })
        let send = UIAlertAction(title: "Send Report…", style: .default) { [weak self] _ in self?.send(report) }
        alert.addAction(send)
        alert.preferredAction = send
        alert.view.accessibilityIdentifier = "crashReport.alert"
        presenter.present(alert, animated: true)
    }
    #endif

    #if DEBUG
    /// `-SimulateCrashReport oom|crash`: offers a report as if the last launch had run
    /// out of memory while removing with diffusion (or crashed), for demos and UI
    /// tests of the prompt. Real detection is tested by killing the app (`InterruptionTests`).
    static func simulateIfRequested() {
        guard let kind = UserDefaults.standard.string(forKey: "SimulateCrashReport") else { return }
        let start = Date.now.addingTimeInterval(-300)
        func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
        let limit = 3_221_225_472
        func memory(_ mb: Int) -> MemorySnapshot { MemorySnapshot(footprint: mb << 20, available: limit - (mb << 20)) }
        let events = [
            TrailEvent(date: at(0), kind: .launch, message: "Launched \(AppInfo.version) on iOS 27.0, iPhone17,1, memory limit 3.00 GB", memory: memory(180)),
            TrailEvent(date: at(1), kind: .foreground, message: "On screen", memory: memory(190)),
            TrailEvent(date: at(40), kind: .note, message: "Opened a RAW photo: ILCE-7RM5, 9504×6336, RAW 9; 23 settings: Light (Exposure, Highlights), Masks, Remove; masks: Subject (Exposure), Sky (Dehaze); retouch: 1 Remove (diffusion)", memory: memory(420)),
            TrailEvent(date: at(40), kind: .jobStarted, message: "Decoding RAW 9", memory: memory(430), job: 4),
            TrailEvent(date: at(42), kind: .jobEnded, message: "Decoding RAW 9, finished after 1.6 s", memory: memory(910), job: 4),
            TrailEvent(date: at(42), kind: .jobStarted, message: "Finding sky", memory: memory(910), job: 5),
            TrailEvent(date: at(43), kind: .jobStarted, message: "Removing with diffusion", memory: memory(1350), job: 6),
            TrailEvent(date: at(44), kind: .jobEnded, message: "Finding sky, finished after 1.9 s", memory: memory(1720), job: 5),
            TrailEvent(date: at(46), kind: .memory, message: "Memory 2.41 of 3.00 GB, level elevated", memory: memory(2470)),
        ]
        let signal: Int32? = kind == "crash" ? SIGSEGV : nil
        let launch = LaunchRecord(appVersion: AppInfo.version, started: start, debugger: false)
        if let report = LastSession.examine(events: events, launch: launch, signal: signal) {
            LastSession.save(report)
            shared.pending = report
        }
    }
    #endif
}

#if os(macOS)
extension View {
    /// The Mac's prompt, on the main window.
    func crashReportAlert() -> some View {
        modifier(CrashReportAlert())
    }
}

private struct CrashReportAlert: ViewModifier {
    @State private var prompt = CrashReportPrompt.shared

    func body(content: Content) -> some View {
        content.alert(
            prompt.asking?.alertTitle ?? "",
            isPresented: Binding(get: { prompt.asking != nil }, set: { if !$0, prompt.asking != nil { prompt.dismiss() } }),
            presenting: prompt.asking
        ) { report in
            Button("Send Report…") { prompt.send(report) }
                .keyboardShortcut(.defaultAction)
            Button("Not Now", role: .cancel) { prompt.dismiss() }
        } message: { report in
            Text(report.alertMessage)
        }
    }
}
#endif
