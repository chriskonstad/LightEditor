import Foundation
import Testing
@testable import EditorCore

/// After a crash: the activity trail that survives it, how the next launch decides
/// what happened, and the report it offers.
@Suite struct CrashReportTests {
    private static let mb = 1 << 20

    private func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "CrashReportTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func memory(_ usedMB: Int, of limitMB: Int = 3000) -> MemorySnapshot {
        MemorySnapshot(footprint: usedMB * Self.mb, available: (limitMB - usedMB) * Self.mb)
    }

    private func event(_ seconds: Double, _ kind: TrailEvent.Kind, _ message: String = "", used: Int? = nil, job: Int? = nil) -> TrailEvent {
        TrailEvent(date: Date(timeIntervalSince1970: 1_800_000_000 + seconds), kind: kind, message: message, memory: used.map { memory($0) }, job: job)
    }

    private let launch = LaunchRecord(appVersion: "1.0.20 (2612301200)", started: Date(timeIntervalSince1970: 1_800_000_000), debugger: false)

    // MARK: Trail

    @Test func theTrailNamesWhatAnEditHolds() {
        var recipe = Recipe()
        #expect(recipe.trailSummary == "no edits")
        recipe.setScalar(.exposure, 0.3, at: testClock.now())
        recipe.setScalar(.clarity, 20, at: testClock.now())
        for (index, adjustments) in [[ParamKey.exposure: -0.5, .dehaze: 20], [.localTemperature: 10], [:]].enumerated() {
            let shape = MaskShape.linear(start: NormalizedPoint(x: 0.5, y: 0), end: NormalizedPoint(x: 0.5, y: 0.5))
            recipe.setMask(MaskLayer(name: "Mask", order: Double(index + 1), components: [MaskComponent(shape: shape)],
                                     adjustments: adjustments, isEnabled: index != 1), at: testClock.now())
        }
        let stroke = [BrushStroke(points: [NormalizedPoint(x: 0.5, y: 0.5)], radius: 0.02)]
        for (index, (kind, engine)) in [(RetouchSpot.Kind.heal, RemoveEngine.standard), (.heal, .standard), (.remove, .diffusion), (.remove, .standard)].enumerated() {
            recipe.setRetouch(RetouchSpot(order: Double(index + 1), kind: kind, strokes: stroke, engine: engine), at: testClock.now())
        }
        let summary = recipe.trailSummary
        #expect(summary.hasPrefix("9 settings: "))
        #expect(summary.contains("; masks: Linear gradient (Exposure, Dehaze), Linear gradient (Temperature, off), Linear gradient (no adjustments); "))
        #expect(summary.hasSuffix("; retouch: 2 Remove (standard, diffusion), 2 Heal"))
    }

    @Test func theTrailSurvivesAndMovesAsideAtTheNextLaunch() throws {
        let directory = temporaryDirectory()
        let trail = ActivityTrail(directory: directory)
        trail.beginLaunch()
        trail.record(.launch, "Launched", memory: memory(200))
        trail.record(TrailEvent(kind: .jobStarted, message: "Decoding RAW 9", memory: memory(600), job: 1))
        let written = ActivityTrail.read(trail.currentURL)
        #expect(written.map(\.kind) == [.launch, .jobStarted])
        #expect(written[1].job == 1)
        #expect(written[1].memory == memory(600))

        trail.beginLaunch()
        #expect(ActivityTrail.read(trail.previousURL).count == 2)
        #expect(ActivityTrail.read(trail.currentURL).isEmpty)
    }

    @Test func aLineCutShortByACrashIsSkipped() throws {
        let directory = temporaryDirectory()
        let trail = ActivityTrail(directory: directory)
        trail.beginLaunch()
        trail.record(.note, "Opened a RAW photo", memory: nil)
        let handle = try FileHandle(forWritingTo: trail.currentURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"t":1800000000000,"k":"jobSt"#.utf8))
        try handle.close()
        #expect(ActivityTrail.read(trail.currentURL).map(\.message) == ["Opened a RAW photo"])
    }

    @Test func theTrailKeepsItsNewestHalfPastItsLimit() {
        let directory = temporaryDirectory()
        let trail = ActivityTrail(directory: directory, maxBytes: 4096)
        trail.beginLaunch()
        for index in 0..<200 { trail.record(.note, "line \(index)", memory: nil) }
        let data = (try? Data(contentsOf: trail.currentURL)) ?? Data()
        #expect(data.count <= 4096)
        let events = ActivityTrail.read(trail.currentURL)
        #expect(events.last?.message == "line 199")
        #expect(events.first?.message != "line 0")
        #expect(events.count > 10)
    }

    @Test func theTrailFormatsEachLineWithItsMemory() {
        let text = ActivityTrail.format([event(0, .jobStarted, "Decoding RAW 9", used: 1240)], timeZone: TimeZone(identifier: "UTC")!)
        #expect(text == "08:00:00.000  1.21/2.93 GB  job started: Decoding RAW 9")
    }

    // MARK: How it ended

    @Test func goingToTheBackgroundOrQuittingIsNotACrash() {
        let backgrounded = [event(0, .launch), event(1, .foreground), event(5, .background, used: 900)]
        #expect(LastSession.examine(events: backgrounded, launch: launch, signal: nil) == nil)
        let quit = [event(0, .launch), event(1, .foreground), event(5, .terminate)]
        #expect(LastSession.examine(events: quit, launch: launch, signal: nil) == nil)
        // Never on screen (launched in the background), then gone.
        #expect(LastSession.examine(events: [event(0, .launch)], launch: launch, signal: nil) == nil)
        #expect(LastSession.examine(events: [], launch: launch, signal: nil) == nil)
    }

    @Test func aCaughtSignalIsACrash() throws {
        let events = [event(0, .launch), event(1, .foreground), event(2, .note, "Opened a RAW photo"),
                      event(3, .jobStarted, "Decoding RAW 9", used: 700, job: 1)]
        let report = try #require(LastSession.examine(events: events, launch: launch, signal: SIGSEGV))
        #expect(report.cause == .crashed(signal: SIGSEGV))
        #expect(report.headline == "LightEditor crashed while decoding RAW 9")
        #expect(report.runningJobs == ["Decoding RAW 9"])
        #expect(report.fields.first?.value == "Crashed: SIGSEGV (bad memory access)")
        // Even in the background (a crash during a background export).
        let background = [event(0, .launch), event(1, .foreground), event(2, .background)]
        #expect(LastSession.examine(events: background, launch: launch, signal: SIGABRT)?.inBackground == true)
    }

    @Test func endingWithMemoryNearlyFullIsOutOfMemory() throws {
        let events = [event(0, .launch), event(1, .foreground), event(10, .memory, "Memory", used: 2500)]
        let report = try #require(LastSession.examine(events: events, launch: launch, signal: nil))
        #expect(report.cause == .outOfMemory)
        #expect(report.headline == "LightEditor ran out of memory")
        #expect(report.lastMemory == memory(2500))
    }

    @Test func endingRightAfterAMemoryWarningIsOutOfMemory() throws {
        let events = [event(0, .launch), event(1, .foreground), event(30, .pressure, "Memory warning", used: 1400), event(40, .note, "Opened")]
        #expect(LastSession.examine(events: events, launch: launch, signal: nil)?.cause == .outOfMemory)
    }

    @Test func endingDuringAHeavyJobIsOutOfMemory() throws {
        // Diffusion started with half the memory used; a spike past the limit between
        // two readings leaves no reading of its own.
        let events = [event(0, .launch), event(1, .foreground),
                      event(5, .jobStarted, "Decoding RAW 9", used: 900, job: 1), event(6, .jobEnded, "Decoding RAW 9, finished", used: 1000, job: 1),
                      event(7, .jobStarted, "Removing with diffusion", used: 1600, job: 2)]
        let report = try #require(LastSession.examine(events: events, launch: launch, signal: nil))
        #expect(report.cause == .outOfMemory)
        #expect(report.runningJobs == ["Removing with diffusion"])
        #expect(report.alertMessage.contains("while removing with diffusion"))
        #expect(report.peakMemory == memory(1600))
    }

    @Test func endingWithNothingToGoOnIsUnknown() throws {
        let events = [event(0, .launch), event(1, .foreground), event(2, .memory, "Memory", used: 400)]
        let report = try #require(LastSession.examine(events: events, launch: launch, signal: nil))
        #expect(report.cause == .unknown)
        #expect(report.headline == "LightEditor quit unexpectedly")
    }

    @Test func theSystemsReportSettlesTheCause() throws {
        let events = [event(0, .launch), event(1, .foreground), event(2, .memory, "Memory", used: 400)]
        var report = try #require(LastSession.examine(events: events, launch: launch, signal: nil))
        report.diagnostics = [SystemDiagnostic(kind: .memoryException, date: report.ended, appVersion: "1.0.20", build: "2612301200")]
        #expect(report.effectiveCause == .outOfMemory)
        report.diagnostics = [SystemDiagnostic(kind: .crash, date: report.ended, appVersion: "1.0.20", build: "2612301200", category: "badAccess", signal: 11)]
        #expect(report.effectiveCause == .crashed(signal: 11))
        #expect(report.fields.contains { $0.name == "System report" && $0.value.contains("badAccess") })
    }

    @Test func aLaunchUnderADebuggerOrUITestIsNotOffered() throws {
        let directory = temporaryDirectory()
        let files = LastSession.Files(directory: directory)
        let trail = ActivityTrail(directory: directory)
        // A launch that crashed, driven by a debugger.
        LastSession.beginLaunch(LaunchRecord(appVersion: "1", debugger: true), trail: trail, files: files, signal: nil)
        trail.record(.launch, "Launched", memory: nil)
        trail.record(.foreground, "On screen", memory: nil)
        #expect(LastSession.beginLaunch(LaunchRecord(appVersion: "1", debugger: false), trail: trail, files: files, signal: SIGSEGV) == nil)

        // The same crash without one is offered, and stays pending until cleared.
        trail.record(.launch, "Launched", memory: nil)
        trail.record(.foreground, "On screen", memory: nil)
        let offered = try #require(LastSession.beginLaunch(LaunchRecord(appVersion: "2", debugger: false), trail: trail, files: files, signal: SIGSEGV))
        #expect(offered.cause == .crashed(signal: SIGSEGV))
        #expect(LastSession.pending(files: files) == offered)
        LastSession.clearPending(files: files)
        #expect(LastSession.pending(files: files) == nil)
    }

    @Test func aResetForgetsEarlierLaunchesButNotThisOne() throws {
        let directory = temporaryDirectory()
        let files = LastSession.Files(directory: directory)
        let trail = ActivityTrail(directory: directory)
        // An earlier launch that crashed, then a launch that resets (as UI tests do) and is killed.
        LastSession.beginLaunch(LaunchRecord(appVersion: "1", debugger: false), trail: trail, files: files, signal: nil)
        trail.record(.launch, "Launched", memory: nil)
        LastSession.beginLaunch(LaunchRecord(appVersion: "2", debugger: false), trail: trail, files: files, signal: SIGSEGV)
        trail.record(.launch, "Launched", memory: nil)
        LastSession.reset(files: files, trail: trail)
        #expect(LastSession.pending(files: files) == nil)
        trail.record(.foreground, "On screen", memory: nil)

        let offered = try #require(LastSession.beginLaunch(LaunchRecord(appVersion: "3", debugger: false), trail: trail, files: files, signal: nil))
        #expect(offered.appVersion == "2")
        #expect(offered.events.map(\.message) == ["Launched", "On screen"])
    }

    @Test func theCrashMarkerIsReadOnceAtTheNextLaunch() throws {
        let url = temporaryDirectory().appending(path: "signal")
        #expect(CrashSignals.takePrevious(at: url) == nil)
        try Data([UInt8(SIGTRAP)]).write(to: url)
        #expect(CrashSignals.takePrevious(at: url) == SIGTRAP)
        #expect(CrashSignals.takePrevious(at: url) == nil)
    }

    // MARK: The report

    @Test func aCrashReportSaysHowItQuitAndCarriesTheTrail() throws {
        let events = [event(0, .launch), event(1, .foreground), event(7, .jobStarted, "Removing with diffusion", used: 1600, job: 2)]
        let crash = try #require(LastSession.examine(events: events, launch: launch, signal: nil))
        let report = FeedbackReport(
            kind: .problem,
            description: crash.headline,
            metadata: [FeedbackField("App", "1.0.21 (1)")],
            logs: ActivityTrail.format(crash.events),
            crash: crash.fields,
            logsTitle: FeedbackReport.crashLogsTitle
        )
        #expect(report.title == "Problem: LightEditor ran out of memory while removing with diffusion")
        #expect(report.plainText.contains("— How it quit —\nWhat happened: Ended with no crash while memory was nearly full"))
        #expect(report.plainText.contains("Running: Removing with diffusion"))
        #expect(report.plainText.contains("— What LightEditor did before it quit —"))
        #expect(report.emailBody.contains("Attached: what LightEditor did before it quit."))
        let body = report.issueBody(logLines: nil)
        #expect(body.contains("### How it quit\n\n- **What happened:**"))
        #expect(body.contains("<summary>What LightEditor did before it quit</summary>"))
        // Ordinary reports are unchanged.
        let plain = FeedbackReport(kind: .problem, description: "x", logs: "y")
        #expect(!plain.plainText.contains("How it quit"))
        #expect(plain.plainText.contains("— Logs from the last 15 minutes —"))
    }
}
