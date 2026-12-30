import Foundation

/// A name and value in a problem report's "App and device" list.
public struct FeedbackField: Sendable, Equatable {
    public var name: String
    public var value: String

    public init(_ name: String, _ value: String) {
        self.name = name
        self.value = value
    }
}

/// What a problem report says about the app and the device it runs on.
public enum FeedbackMetadata {
    /// The app version, OS and hardware, then the app's own context (`extra`), e.g.
    /// which screen is open. Nothing that identifies the person or their photos.
    public static func current(appVersion: String, extra: [FeedbackField] = []) -> [FeedbackField] {
        let process = ProcessInfo.processInfo
        let os = process.operatingSystemVersion
        var fields = [
            FeedbackField("App", appVersion),
            FeedbackField("OS", "\(platformName) \(os.majorVersion).\(os.minorVersion).\(os.patchVersion) (\(osBuild ?? "?"))"),
            FeedbackField("Device", deviceModel),
        ]
        if let chip = sysctlString("machdep.cpu.brand_string") {
            fields.append(FeedbackField("Chip", chip))
        }
        fields.append(FeedbackField("Memory", "\(Int((Double(process.physicalMemory) / 1_073_741_824).rounded())) GB, \(process.activeProcessorCount) cores"))
        fields.append(FeedbackField("Thermal state", thermalName(process.thermalState)))
        if process.isLowPowerModeEnabled { fields.append(FeedbackField("Low Power Mode", "On")) }
        fields.append(FeedbackField("Language", Locale.preferredLanguages.first ?? Locale.current.identifier))
        return fields + extra
    }

    /// "iPhone17,1", "iPad16,3", "Mac16,10", or the simulated model in the Simulator.
    static var deviceModel: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return "\(simulated) (Simulator)"
        }
        #if os(macOS)
        return sysctlString("hw.model") ?? "Mac"
        #else
        return sysctlString("hw.machine") ?? "?"
        #endif
    }

    static var platformName: String {
        #if os(macOS)
        "macOS"
        #else
        deviceModel.hasPrefix("iPad") ? "iPadOS" : "iOS"
        #endif
    }

    static var osBuild: String? { sysctlString("kern.osversion") }

    static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "Nominal"
        case .fair: "Fair"
        case .serious: "Serious"
        case .critical: "Critical"
        @unknown default: "Unknown"
        }
    }

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let value = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return value.isEmpty ? nil : value
    }
}

/// A bug report or idea, ready to go out as a GitHub issue, an email or a shared file.
///
/// The person sees and chooses everything it contains before it's sent, and it's
/// only ever sent by them: by the GitHub page they submit, the email they send or
/// the share they pick. The app itself sends nothing.
public struct FeedbackReport: Sendable, Equatable {
    public enum Kind: String, CaseIterable, Sendable {
        case problem, idea

        public var title: String {
            switch self {
            case .problem: "Problem"
            case .idea: "Idea"
            }
        }

        /// The repository's label for it, which GitHub applies for people who can triage.
        var label: String {
            switch self {
            case .problem: "bug"
            case .idea: "enhancement"
            }
        }
    }

    /// GitHub turns away longer new-issue links, so the logs there are cut to fit.
    public static let maxIssueURLLength = 8000

    public var kind: Kind
    public var description: String
    /// The "App and device" list, or empty to leave it out.
    public var metadata: [FeedbackField]
    /// Formatted log lines (`LogCollector.format`), or nil to leave them out.
    public var logs: String?
    /// After a crash, the "How it quit" list (`CrashReport.fields`); empty otherwise.
    public var crash: [FeedbackField]
    /// What the logs are: the last 15 minutes of this launch, or after a crash the
    /// activity trail of the launch that crashed.
    public var logsTitle: String

    public static let recentLogsTitle = "Logs from the last 15 minutes"
    public static let crashLogsTitle = "What LightEditor did before it quit"

    public init(kind: Kind = .problem, description: String = "", metadata: [FeedbackField] = [], logs: String? = nil,
                crash: [FeedbackField] = [], logsTitle: String = FeedbackReport.recentLogsTitle) {
        self.kind = kind
        self.description = description
        self.metadata = metadata
        self.logs = logs
        self.crash = crash
        self.logsTitle = logsTitle
    }

    var trimmedDescription: String { description.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// "Problem: The export button does nothing", from the description's first line.
    public var title: String {
        let firstLine = trimmedDescription.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        guard !firstLine.isEmpty else { return "\(kind.title): " }
        let limit = 72
        let short = firstLine.count > limit ? firstLine.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…" : firstLine
        return "\(kind.title): \(short)"
    }

    /// The email subject, which says where it came from.
    public var emailSubject: String { "LightEditor \(title)" }

    /// The "App and device" list as plain text lines.
    public var metadataText: String {
        metadata.map { "\($0.name): \($0.value)" }.joined(separator: "\n")
    }

    /// The "How it quit" list as plain text lines.
    public var crashText: String {
        crash.map { "\($0.name): \($0.value)" }.joined(separator: "\n")
    }

    /// The email's text. The logs go with it as an attachment.
    public var emailBody: String {
        var parts = [trimmedDescription.isEmpty ? "(Describe what happened, or your idea.)" : trimmedDescription]
        if !crash.isEmpty { parts.append("— How it quit —\n\(crashText)") }
        if !metadata.isEmpty { parts.append("— App and device —\n\(metadataText)") }
        if logs != nil { parts.append("Attached: \(logsTitle == Self.recentLogsTitle ? "the logs from the last 15 minutes" : logsTitle.prefix(1).lowercased() + logsTitle.dropFirst()).") }
        return parts.joined(separator: "\n\n") + "\n"
    }

    /// Everything as one text file, for sharing to Messages, AirDrop or Files.
    public var plainText: String {
        var parts = ["LightEditor \(title)", trimmedDescription]
        if !crash.isEmpty { parts.append("— How it quit —\n\(crashText)") }
        if !metadata.isEmpty { parts.append("— App and device —\n\(metadataText)") }
        if let logs { parts.append("— \(logsTitle) —\n\(logs.isEmpty ? "(none)" : logs)") }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n") + "\n"
    }

    /// The issue's Markdown, with only the last `logLines` lines of the logs.
    func issueBody(logLines: Int?) -> String {
        var parts = [trimmedDescription.isEmpty ? "<!-- Describe what happened, or your idea. -->" : trimmedDescription]
        if !crash.isEmpty {
            parts.append("### How it quit\n\n" + crash.map { "- **\($0.name):** \($0.value)" }.joined(separator: "\n"))
        }
        if !metadata.isEmpty {
            parts.append("### App and device\n\n" + metadata.map { "- **\($0.name):** \($0.value)" }.joined(separator: "\n"))
        }
        if let logs {
            let lines = logs.isEmpty ? [] : logs.split(separator: "\n", omittingEmptySubsequences: false)
            let kept = lines.suffix(logLines ?? lines.count)
            let note = kept.count < lines.count ? " (the last \(kept.count) of \(lines.count) lines; the email has them all)" : ""
            let text = kept.isEmpty ? "(none)" : kept.joined(separator: "\n")
            parts.append("<details>\n<summary>\(logsTitle)\(note)</summary>\n\n```\n\(text)\n```\n\n</details>")
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    /// A link to a new issue in `repository`, filled in with this report.
    ///
    /// Links can't carry files, so the logs are cut to the newest lines that fit in
    /// `maxLength`.
    public func issueURL(repository: URL, maxLength: Int = maxIssueURLLength) -> URL {
        func url(logLines: Int?, body: String? = nil) -> URL {
            var components = URLComponents(url: repository.appending(path: "issues/new"), resolvingAgainstBaseURL: false)!
            components.queryItems = [
                URLQueryItem(name: "title", value: title),
                URLQueryItem(name: "body", value: body ?? issueBody(logLines: logLines)),
                URLQueryItem(name: "labels", value: kind.label),
            ]
            // `+` means a space in a query, so it has to be escaped too.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacing("+", with: "%2B")
            return components.url!
        }
        let full = url(logLines: nil)
        guard full.absoluteString.count > maxLength else { return full }
        // Keep as many of the newest log lines as fit.
        let lineCount = logs.map { $0.split(separator: "\n", omittingEmptySubsequences: false).count } ?? 0
        var low = 0, high = lineCount
        while low < high {
            let mid = (low + high + 1) / 2
            if url(logLines: mid).absoluteString.count <= maxLength { low = mid } else { high = mid - 1 }
        }
        let fitted = url(logLines: low)
        if fitted.absoluteString.count <= maxLength { return fitted }
        // Even without logs it's too long: cut the description itself.
        var short = self
        short.logs = logs == nil ? nil : ""
        var keep = trimmedDescription.count
        while keep > 0 {
            keep = keep * 3 / 4
            short.description = String(trimmedDescription.prefix(keep)) + "…"
            let candidate = url(logLines: 0, body: short.issueBody(logLines: 0))
            if candidate.absoluteString.count <= maxLength { return candidate }
        }
        return url(logLines: 0, body: "")
    }
}
