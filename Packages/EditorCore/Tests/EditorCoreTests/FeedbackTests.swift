import Foundation
import os
import Testing
@testable import EditorCore

/// Problem reports: the GitHub issue link, the email, the device info and the logs.
@Suite struct FeedbackTests {
    private let repository = URL(string: "https://github.com/chriskonstad/LightEditor")!

    private func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    private func logs(_ count: Int) -> String {
        (1...count).map { String(format: "12:00:00.000 editor notice: line %04d", $0) }.joined(separator: "\n")
    }

    @Test func titleComesFromTheFirstLine() {
        var report = FeedbackReport(kind: .problem, description: "  Export does nothing\nI tapped Export twice.")
        #expect(report.title == "Problem: Export does nothing")
        report.description = String(repeating: "a", count: 200)
        #expect(report.title.count == "Problem: ".count + 72)
        #expect(report.title.hasSuffix("…"))
        report.kind = .idea
        report.description = ""
        #expect(report.title == "Idea: ")
    }

    @Test func issueLinkCarriesTheWholeReport() throws {
        let report = FeedbackReport(
            kind: .problem,
            description: "Crop + rotate & save fails",
            metadata: [FeedbackField("App", "1.0.6 (1)"), FeedbackField("Device", "iPhone17,1")],
            logs: logs(3),
            hasScreenshot: true
        )
        let url = report.issueURL(repository: repository)
        #expect(url.absoluteString.hasPrefix("https://github.com/chriskonstad/LightEditor/issues/new?"))
        #expect(!url.absoluteString.contains("+"), "a literal + reads as a space")
        let items = query(url)
        #expect(items["title"] == "Problem: Crop + rotate & save fails")
        #expect(items["labels"] == "bug")
        let body = try #require(items["body"])
        #expect(body.hasPrefix("Crop + rotate & save fails"))
        #expect(body.contains("- **Device:** iPhone17,1"))
        #expect(body.contains("paste it here"))
        #expect(body.contains("line 0003"))
        #expect(!body.contains("lines; the email"))
    }

    @Test func issueLinkKeepsTheNewestLogLinesThatFit() throws {
        let report = FeedbackReport(description: "Slow", metadata: [FeedbackField("App", "1.0.6")], logs: logs(2000))
        let url = report.issueURL(repository: repository)
        #expect(url.absoluteString.count <= FeedbackReport.maxIssueURLLength)
        #expect(url.absoluteString.count > FeedbackReport.maxIssueURLLength - 200, "it should fill the room it has")
        let body = try #require(query(url)["body"])
        #expect(body.contains("line 2000"))
        #expect(!body.contains("line 0001"))
        #expect(body.contains("of 2000 lines"))
        #expect(body.hasPrefix("Slow"))
    }

    @Test func issueLinkCutsAHugeDescription() {
        let report = FeedbackReport(description: String(repeating: "word ", count: 5000), logs: logs(10))
        let url = report.issueURL(repository: repository)
        #expect(url.absoluteString.count <= FeedbackReport.maxIssueURLLength)
        #expect(query(url)["body"]?.contains("word word") == true)
    }

    @Test func leftOutPartsStayOut() throws {
        let report = FeedbackReport(kind: .idea, description: "Add a vignette preset")
        let items = query(report.issueURL(repository: repository))
        #expect(items["labels"] == "enhancement")
        let body = try #require(items["body"])
        #expect(!body.contains("App and device"))
        #expect(!body.contains("Logs"))
        #expect(!body.contains("screenshot"))
        #expect(!report.emailBody.contains("Attached"))
    }

    @Test func emailListsWhatIsAttached() {
        let report = FeedbackReport(description: "Hi", metadata: [FeedbackField("OS", "iOS 27.0")], logs: "x", hasScreenshot: true)
        #expect(report.emailSubject == "LightEditor Problem: Hi")
        #expect(report.emailBody.contains("OS: iOS 27.0"))
        #expect(report.emailBody.contains("Attached: a screenshot and the logs from the last 15 minutes."))
        #expect(report.plainText.contains("— Logs from the last 15 minutes —\nx"))
    }

    @Test func metadataDescribesThisDevice() {
        let fields = FeedbackMetadata.current(appVersion: "1.2.3 (4)", extra: [FeedbackField("Screen", "Library")])
        let names = fields.map(\.name)
        #expect(fields.first == FeedbackField("App", "1.2.3 (4)"))
        #expect(names.contains("OS"))
        #expect(names.contains("Device"))
        #expect(names.contains("Memory"))
        #expect(fields.last == FeedbackField("Screen", "Library"))
        #expect(fields.first { $0.name == "OS" }?.value.hasPrefix("macOS 27") == true)
        #expect(fields.first { $0.name == "Device" }?.value.isEmpty == false)
    }

    @Test func logLinesFormat() {
        let date = Date(timeIntervalSince1970: 3600 + 62.25)
        let lines = [
            LogLine(date: date, level: .error, subsystem: Log.subsystem, category: "editor", message: "Decode failed\nsecond line"),
            LogLine(date: date, level: .fault, subsystem: "com.apple.photos", category: "library", message: "Boom"),
        ]
        let text = LogCollector.format(lines, timeZone: TimeZone(identifier: "UTC")!)
        #expect(text == """
        01:01:02.250 editor error: Decode failed
            second line
        01:01:02.250 com.apple.photos library fault: Boom
        """)
    }

    @Test func collectorReadsThisProcessLog() throws {
        let marker = "feedback-test-\(UUID().uuidString)"
        let start = Date.now.addingTimeInterval(-1)
        Logger(subsystem: Log.subsystem, category: "test").notice("\(marker, privacy: .public)")
        Logger(subsystem: "com.example.other", category: "noise").notice("\(marker, privacy: .public)-noise")
        let lines = try LogCollector.collect(since: start)
        #expect(lines.contains { $0.message == marker && $0.category == "test" && $0.level == .notice })
        #expect(!lines.contains { $0.message.hasSuffix("-noise") }, "other subsystems' routine messages stay out")
    }
}
