import EditorCore
import SwiftUI
#if os(iOS)
import MessageUI
#else
import AppKit
#endif

/// Report a Problem: say what happened, choose what goes with it, and send it as a
/// GitHub issue, an email, or a share to anywhere.
struct FeedbackSheet: View {
    @Bindable var draft: FeedbackDraft
    let onClose: () -> Void
    @Environment(\.openURL) private var openURL
    @State private var composingMail = false
    @State private var notice: Notice?

    struct Notice: Identifiable {
        let title: String
        let message: String
        var id: String { title + message }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Kind", selection: $draft.kind) {
                        ForEach(FeedbackReport.Kind.allCases, id: \.self) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityIdentifier("feedback.kind")
                    TextField(prompt, text: $draft.text, axis: .vertical)
                        .lineLimit(5...12)
                        .accessibilityIdentifier("feedback.text")
                }
                Section {
                    if let screenshot = draft.screenshot {
                        Toggle(isOn: $draft.includeScreenshot) {
                            HStack(spacing: 12) {
                                Image(decorative: screenshot, scale: 1)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxWidth: 72, maxHeight: 72)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                Text("Screenshot")
                            }
                        }
                        .accessibilityIdentifier("feedback.screenshot")
                    }
                    Toggle(isOn: $draft.includeInfo) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("App and Device Info")
                            Text("Version, device model, OS").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("feedback.info")
                    Toggle(isOn: $draft.includeLogs) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Logs from the Last 15 Minutes")
                            Text(logStatus).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("feedback.logs")
                    NavigationLink("Preview the Report") {
                        FeedbackPreview(text: draft.report.plainText)
                    }
                    .accessibilityIdentifier("feedback.preview")
                } header: {
                    Text("Include")
                } footer: {
                    Text("Nothing leaves this device until you send it. The logs record what LightEditor did, like errors and which camera's photo was open, never the photos themselves.")
                }
                Section {
                    Button("Open a GitHub Issue", systemImage: "chevron.left.forwardslash.chevron.right", action: openIssue)
                        .accessibilityIdentifier("feedback.github")
                    Button("Email the Developer", systemImage: "envelope", action: email)
                        .accessibilityIdentifier("feedback.email")
                    ShareLink(items: draft.shareFiles) {
                        Label("Share…", systemImage: "square.and.arrow.up")
                    }
                    .disabled(draft.shareFiles.isEmpty)
                    .accessibilityIdentifier("feedback.share")
                } header: {
                    Text("Send")
                } footer: {
                    Text("GitHub issues are public and need a GitHub account. The screenshot is copied, so you can paste it into the issue. An email carries the screenshot and every log line as attachments.")
                }
                .disabled(!draft.isReady)
            }
            .formStyle(.grouped)
            .navigationTitle(draft.kind == .problem ? "Report a Problem" : "Share an Idea")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onClose)
                        .accessibilityIdentifier("feedback.cancel")
                }
            }
            .alert(item: $notice) { notice in
                Alert(title: Text(notice.title), message: Text(notice.message))
            }
            .task(id: draft.report) { draft.updateReportFile() }
            #if os(iOS)
            .sheet(isPresented: $composingMail) {
                MailComposer(report: draft.report, attachments: draft.attachments) { sent in
                    composingMail = false
                    if sent { onClose() }
                }
                .ignoresSafeArea()
            }
            #endif
        }
    }

    private var prompt: String {
        switch draft.kind {
        case .problem: "What happened, and what did you expect?"
        case .idea: "What would make LightEditor better for you?"
        }
    }

    private var logStatus: String {
        switch draft.logs {
        case .loading: "Reading…"
        case .loaded(_, let lines): lines == 1 ? "1 line" : "\(lines) lines"
        case .failed: "Couldn't read the logs"
        }
    }

    private func openIssue() {
        let report = draft.report
        draft.copyScreenshot()
        Log.app.notice("Report sent to GitHub")
        openURL(report.issueURL(repository: AppInfo.repository))
        onClose()
    }

    private func email() {
        let report = draft.report
        Log.app.notice("Report sent by email")
        #if os(iOS)
        if MFMailComposeViewController.canSendMail() {
            composingMail = true
            return
        }
        #else
        if let service = NSSharingService(named: .composeEmail) {
            let items: [Any] = [report.emailBody] + draft.attachments
            if service.canPerform(withItems: items) {
                service.recipients = [FeedbackCenter.email]
                service.subject = report.emailSubject
                service.perform(withItems: items)
                onClose()
                return
            }
        }
        #endif
        // No Mail account: the default mail app, without attachments.
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = FeedbackCenter.email
        components.queryItems = [
            URLQueryItem(name: "subject", value: report.emailSubject),
            URLQueryItem(name: "body", value: report.emailBody),
        ]
        guard let url = components.url else { return }
        draft.copyScreenshot()
        openURL(url) { accepted in
            if accepted {
                onClose()
            } else {
                notice = Notice(title: "No Mail App", message: "Set up an email account, or use Share to send the report another way.")
            }
        }
    }
}

/// The report exactly as Share sends it, with every log line.
struct FeedbackPreview: View {
    let text: String

    var body: some View {
        ScrollView {
            Text(text)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("Preview")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

#if os(iOS)
/// The system mail sheet, addressed to the developer, with the attachments.
struct MailComposer: UIViewControllerRepresentable {
    let report: FeedbackReport
    let attachments: [URL]
    let onFinish: (_ sent: Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let mail = MFMailComposeViewController()
        mail.mailComposeDelegate = context.coordinator
        mail.setToRecipients([FeedbackCenter.email])
        mail.setSubject(report.emailSubject)
        mail.setMessageBody(report.emailBody, isHTML: false)
        for url in attachments {
            guard let data = try? Data(contentsOf: url) else { continue }
            let type = url.pathExtension == "png" ? "image/png" : "text/plain"
            mail.addAttachmentData(data, mimeType: type, fileName: url.lastPathComponent)
        }
        return mail
    }

    func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, @MainActor MFMailComposeViewControllerDelegate {
        let onFinish: (Bool) -> Void
        init(onFinish: @escaping (Bool) -> Void) { self.onFinish = onFinish }

        func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: (any Error)?) {
            onFinish(result == .sent || result == .saved)
        }
    }
}
#endif

#if os(macOS)
/// The Mac's Report a Problem window.
struct FeedbackWindow: View {
    @Environment(\.dismissWindow) private var dismissWindow
    private let center = FeedbackCenter.shared

    var body: some View {
        Group {
            if let draft = center.draft {
                FeedbackSheet(draft: draft) { dismissWindow(id: FeedbackCenter.windowID) }
            } else {
                // Reopened by state restoration, with no report behind it.
                ContentUnavailableView("No Report", systemImage: "exclamationmark.bubble")
                    .onAppear { dismissWindow(id: FeedbackCenter.windowID) }
            }
        }
        .frame(minWidth: 460, idealWidth: 520, minHeight: 560, idealHeight: 680)
        .onDisappear { center.windowClosed() }
    }
}
#endif
