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
    @Environment(\.interfaceTheme) private var interfaceTheme
    @State private var composingMail = false
    @State private var previewing = false
    @State private var notice: Notice?

    struct Notice: Identifiable {
        let title: String
        let message: String
        var id: String { title + message }
    }

    var body: some View {
        layout
            .alert(item: $notice) { notice in
                Alert(title: Text(notice.title), message: Text(notice.message))
            }
            .task(id: draft.report) { draft.updateReportFile() }
    }

    private var kindPicker: some View {
        Picker("Kind", selection: $draft.kind) {
            ForEach(FeedbackReport.Kind.allCases, id: \.self) { kind in
                Text(kind.title).tag(kind)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityIdentifier("feedback.kind")
    }

    private var infoToggle: some View {
        Toggle(isOn: $draft.includeInfo) {
            VStack(alignment: .leading, spacing: 2) {
                Text("App and Device Info")
                Text("Version, device model, OS").font(.caption).foregroundStyle(Theme.textSecondary)
            }
        }
        .accessibilityIdentifier("feedback.info")
    }

    private var logsToggle: some View {
        Toggle(isOn: $draft.includeLogs) {
            VStack(alignment: .leading, spacing: 2) {
                Text(draft.crash == nil ? "Logs from the Last 15 Minutes" : "What LightEditor Did Before It Quit")
                Text(logStatus).font(.caption).foregroundStyle(Theme.textSecondary)
            }
        }
        .accessibilityIdentifier("feedback.logs")
    }

    private var privacyNote: String {
        if draft.crash != nil {
            return "Nothing leaves this device until you send it. It says how LightEditor quit and what it was doing, like which job ran and how much memory it used, never the photos themselves. A GitHub issue is public and needs a GitHub account; an email carries everything, including any crash report from the system."
        }
        return "Nothing leaves this device until you send it. The logs record what LightEditor did, like errors and which camera's photo was open, never the photos themselves. A GitHub issue is public, needs a GitHub account and carries the newest log lines that fit; an email carries them all."
    }

    #if os(iOS)
    private var layout: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        kindPicker
                        TextField(text: $draft.text, prompt: Text(prompt).foregroundStyle(Theme.textSecondary), axis: .vertical) {
                            Text(prompt)
                        }
                        .lineLimit(4...12)
                        .accessibilityIdentifier("feedback.text")
                    }
                    Section {
                        infoToggle
                        logsToggle
                        NavigationLink("Preview the Report") {
                            FeedbackPreview(text: draft.report.plainText)
                        }
                        .accessibilityIdentifier("feedback.preview")
                    } header: {
                        Text("Include")
                    } footer: {
                        Text(privacyNote)
                    }
                }
                .themedListRows()
            }
            .formStyle(.grouped)
            .themedSheetList()
            .safeAreaInset(edge: .bottom) { sendBar }
            .navigationTitle(draft.crash != nil ? "Report a Crash" : draft.kind == .problem ? "Report a Problem" : "Share an Idea")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onClose)
                        .accessibilityIdentifier("feedback.cancel")
                }
            }
            .sheet(isPresented: $composingMail) {
                MailComposer(report: draft.report, attachments: draft.attachments) { sent in
                    composingMail = false
                    if sent { onClose() }
                }
                .ignoresSafeArea()
            }
        }
        .themedSheetSurface()
    }
    #else
    /// A Mac dialog: the text box, checkboxes, and the buttons along the bottom,
    /// with Return for a GitHub issue and Escape to cancel.
    private var layout: some View {
        VStack(alignment: .leading, spacing: 16) {
            kindPicker
                .fixedSize()
                .frame(maxWidth: .infinity)
            TextEditor(text: $draft.text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 4)
                .padding(.vertical, 6)
                .background(interfaceTheme == .gray ? Theme.panelRaised : Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(interfaceTheme == .gray ? Theme.divider : Color(nsColor: .separatorColor)))
                .overlay(alignment: .topLeading) {
                    if draft.text.isEmpty {
                        Text(prompt)
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .allowsHitTesting(false)
                    }
                }
                .frame(minHeight: 150)
                .accessibilityIdentifier("feedback.text")
            GroupBox("Include") {
                VStack(alignment: .leading, spacing: 10) {
                    infoToggle
                    logsToggle
                    Button("Preview Report…") { previewing = true }
                        .accessibilityIdentifier("feedback.preview")
                }
                .toggleStyle(.checkbox)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }
            Text(privacyNote)
                .font(.callout)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel", action: onClose)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("feedback.cancel")
                Spacer()
                Group {
                    ShareLink(items: draft.shareFiles) { Text("Share…") }
                        .disabled(draft.shareFiles.isEmpty)
                        .accessibilityIdentifier("feedback.share")
                    Button("Email…", action: email)
                        .accessibilityIdentifier("feedback.email")
                    Button("Open GitHub Issue", action: openIssue)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("feedback.github")
                }
                // Until the logs are read, when they're included.
                .disabled(!draft.isReady)
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(width: 540)
        .themedSheetSurface()
        .sheet(isPresented: $previewing) {
            VStack(spacing: 0) {
                FeedbackPreview(text: draft.report.plainText)
                Divider()
                HStack {
                    Spacer()
                    Button("Done") { previewing = false }
                        .keyboardShortcut(.defaultAction)
                }
                .padding(12)
            }
            .frame(width: 620, height: 520)
        }
    }
    #endif

    #if os(iOS)
    /// Always in view, so sending needs no scrolling on the smallest iPhone.
    private var sendBar: some View {
        HStack(spacing: 8) {
            // A new GitHub issue.
            Button(action: openIssue) { sendLabel("GitHub", systemImage: "chevron.left.forwardslash.chevron.right") }
                .accessibilityIdentifier("feedback.github")
            Button(action: email) { sendLabel("Email", systemImage: "envelope") }
                .accessibilityIdentifier("feedback.email")
            ShareLink(items: draft.shareFiles) { sendLabel("Share", systemImage: "square.and.arrow.up") }
                .disabled(draft.shareFiles.isEmpty)
                .accessibilityIdentifier("feedback.share")
        }
        .themedSecondaryActionButton()
        // Until the logs are read, when they're included.
        .disabled(!draft.isReady)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .themedBarBackground()
    }

    private func sendLabel(_ title: String, systemImage: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: systemImage)
            Text(title).font(.caption)
        }
        .frame(maxWidth: .infinity, minHeight: Theme.minTouch + 8)
    }
    #endif

    private var prompt: String {
        if draft.crash != nil { return "What were you doing when it quit?" }
        return switch draft.kind {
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
        .themedSheetSurface()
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
            mail.addAttachmentData(data, mimeType: "text/plain", fileName: url.lastPathComponent)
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
                // For the moment before `windowAppeared` makes the report.
                ProgressView().frame(width: 540, height: 400)
            }
        }
        .onAppear { center.windowAppeared() }
        .onDisappear { center.windowClosed() }
    }
}
#endif
