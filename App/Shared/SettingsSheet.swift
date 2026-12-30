import EditorCore
import SwiftUI

/// Where the project lives, for the About links.
enum AppInfo {
    static let repository = URL(string: "https://github.com/chriskonstad/LightEditor")!
    static let privacyPolicy = URL(string: "https://github.com/chriskonstad/LightEditor/blob/main/docs/app-store/privacy-policy.md")!

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}

/// A license bundled in `App/Resources/Licenses`, shown under Settings › Licenses.
struct Acknowledgement: Identifiable {
    let title: String
    let detail: String
    let resource: String

    var id: String { resource }

    var text: String {
        guard let url = Bundle.main.url(forResource: resource, withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { return "The license text is missing from this build." }
        return text
    }

    static let lightEditor = Acknowledgement(title: "LightEditor", detail: "MIT License", resource: "LightEditor-MIT")
    static let lama = Acknowledgement(
        title: "LaMa",
        detail: "Apache License 2.0 · Samsung Research. Used for AI removal, converted to Core ML.",
        resource: "LaMa-Apache-2.0"
    )
    static let depthAnything = Acknowledgement(
        title: "Depth Anything V2 Small",
        detail: "Apache License 2.0 · Depth Anything authors; Core ML conversion by Apple. Used for depth range masks.",
        resource: "DepthAnything-Apache-2.0"
    )
    static let stableDiffusion = Acknowledgement(
        title: "Stable Diffusion 1.5 inpainting",
        detail: "CreativeML Open RAIL-M · Runway and Stability AI. Used for “LaMa + diffusion”, converted to Core ML.",
        resource: "StableDiffusion-OpenRAIL-M"
    )

    /// The app's own license, plus each model this build bundles.
    static var all: [Acknowledgement] {
        var list = [lightEditor]
        if Inpainter.shared.isAvailable { list.append(lama) }
        if DepthEstimator.shared.isAvailable { list.append(depthAnything) }
        if DiffusionInpainter.shared.isAvailable { list.append(stableDiffusion) }
        return list
    }
}

/// About, privacy and licenses: a sheet on iPhone and iPad, the Settings window on the Mac.
struct SettingsSheet: View {
    /// In the Mac's Settings window, which closes on its own, so there's no Done button.
    var inWindow = false
    @Environment(\.dismiss) private var dismiss
    @AppStorage(FeedbackCenter.shakeDefaultsKey) private var shakeToReport = true
    @AppStorage(CrashReportPrompt.defaultsKey) private var offerCrashReports = true

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("LightEditor").font(.title2.bold())
                            Text("Version \(AppInfo.version)").font(.subheadline).foregroundStyle(Theme.textSecondary)
                        }
                        .padding(.vertical, 4)
                        Text("Free and open source, and it will always be subscription-free. Everything runs on this device: no account, no ads, no analytics, no tracking.")
                            .font(.subheadline)
                        Link(destination: AppInfo.repository) {
                            Label("Source Code on GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                        }
                        .accessibilityIdentifier("settings.github")
                    }
                    Section {
                        Button("Report a Problem…", systemImage: "exclamationmark.bubble") { FeedbackCenter.shared.present() }
                        .accessibilityIdentifier("settings.report")
                        #if os(iOS)
                        Toggle("Shake to Report a Problem", isOn: $shakeToReport)
                            .accessibilityIdentifier("settings.shake")
                        #endif
                        Toggle("Offer a Report After a Crash", isOn: $offerCrashReports)
                            .accessibilityIdentifier("settings.crashReports")
                    } header: {
                        Text("Feedback")
                    } footer: {
                        #if os(iOS)
                        Text("Send a bug report or an idea as a GitHub issue or an email, with app and device info and recent logs. Shake your device on any screen to start one. You see everything before it's sent.")
                        #else
                        Text("Send a bug report or an idea as a GitHub issue or an email, with app and device info and recent logs. It's also in the Help menu. You see everything before it's sent.")
                        #endif
                    }
                    Section {
                        #if os(iOS)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Interface")
                            InterfaceThemePicker()
                                .pickerStyle(.segmented)
                                .labelsHidden()
                        }
                        .padding(.vertical, 2)
                        // A row that opens a list: a menu-style picker's button is only 35 pt.
                        CanvasBackgroundPicker()
                            .pickerStyle(.navigationLink)
                        #else
                        HStack {
                            Text("Interface")
                            Spacer()
                            InterfaceThemePicker()
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .frame(width: 160)
                        }
                        CanvasBackgroundPicker()
                        #endif
                    } header: {
                        Text("Editor")
                    } footer: {
                        Text("Gray surrounds the photo with neutral grays around middle gray, and defaults the canvas background to Mid gray (18%) unless you choose another. Viewing preferences only: edits, presets and exports don't change.")
                    }
                    PhotosCopyDefaultSection()
                    Section {
                        Link(destination: AppInfo.privacyPolicy) {
                            Label("Privacy Policy", systemImage: "hand.raised")
                        }
                    } header: {
                        Text("Privacy")
                    } footer: {
                        Text("LightEditor collects no data. Your photos never leave your devices, except over the direct, encrypted link when you edit them from another device of yours.")
                    }
                    Section {
                        ForEach(Acknowledgement.all) { acknowledgement in
                            NavigationLink {
                                LicenseTextView(acknowledgement: acknowledgement)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(acknowledgement.title)
                                    Text(acknowledgement.detail).font(.caption).foregroundStyle(Theme.textSecondary)
                                }
                            }
                            .accessibilityIdentifier("settings.license.\(acknowledgement.resource)")
                        }
                    } header: {
                        Text("Licenses")
                    } footer: {
                        Text("Fujifilm film simulation names are trademarks of FUJIFILM Corporation, and Sony and Creative Look of Sony Group Corporation. Film names such as Portra, Ektar, Tri-X, HP5 and CineStill are trademarks of their owners. All are used only to say which look a preset aims for. LightEditor isn't affiliated with Fujifilm, Sony, Kodak, Ilford, CineStill, Adobe or Apple.")
                    }
                }
                .themedListRows()
            }
            .themedSheetList()
            .navigationTitle("Settings")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                if !inWindow {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
            }
        }
        .themedSheetSurface()
    }
}

/// The full text of one license.
struct LicenseTextView: View {
    let acknowledgement: Acknowledgement

    var body: some View {
        ScrollView {
            Text(acknowledgement.text)
                .font(.footnote.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .themedSheetSurface()
        .navigationTitle(acknowledgement.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

/// Stable Diffusion's license binds everyone who runs the model to its use
/// restrictions (Open RAIL-M, paragraph 5), so "LaMa + diffusion" asks once first.
enum DiffusionTerms {
    static let defaultsKey = "diffusionTermsAccepted"
    static var accepted: Bool { UserDefaults.standard.bool(forKey: defaultsKey) }
}

/// Asks the user to accept the Stable Diffusion use restrictions before the first
/// diffusion removal.
struct DiffusionTermsSheet: View {
    let onAgree: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        Text("“LaMa + diffusion” uses the Stable Diffusion 1.5 inpainting model, which is licensed under the CreativeML Open RAIL-M license. To use it, you agree to that license, including not to use the model:")
                            .font(.subheadline)
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Self.restrictions, id: \.self) { restriction in
                                Label(restriction, systemImage: "xmark.circle").font(.subheadline)
                            }
                        }
                        .padding(.vertical, 4)
                    } footer: {
                        Text("This is a summary. The full license, including Attachment A, is the agreement.")
                    }
                    Section {
                        NavigationLink("Read the Full License") {
                            LicenseTextView(acknowledgement: .stableDiffusion)
                        }
                    }
                }
                .themedListRows()
            }
            .themedSheetList()
            .navigationTitle("Diffusion License")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Agree") {
                        UserDefaults.standard.set(true, forKey: DiffusionTerms.defaultsKey)
                        onAgree()
                        dismiss()
                    }
                    .accessibilityIdentifier("diffusionTerms.agree")
                }
            }
        }
        .themedSheetSurface()
        .presentationDetents([.large])
    }

    private static let restrictions = [
        "to break any law",
        "to exploit or harm minors",
        "to create false information meant to harm others",
        "to create personal information that can harm someone",
        "to defame, disparage or harass others",
        "for automated decisions affecting someone’s legal rights",
        "to discriminate against people or groups",
        "to exploit people’s vulnerabilities",
        "for medical advice",
        "for justice, law enforcement, immigration or asylum decisions",
    ]
}
