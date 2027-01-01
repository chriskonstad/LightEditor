import Foundation
import Testing
@testable import EditorCore

/// A system model that ends the app is turned off on that device until the OS
/// changes, and known-bad GPUs never run it.
struct ModelGuardTests {
    struct Setup {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ModelGuardTests-\(UUID().uuidString)")
        var trail: ActivityTrail { ActivityTrail(directory: directory.appending(path: "Trail")) }

        func guardOn(_ build: String, knownBad: Bool = false) -> ModelGuard {
            ModelGuard(directory: directory.appending(path: "Models"), osBuild: build) { _ in knownBad }
        }

        /// A launch that ran `body`, then ended the way `lastEvent` says.
        func launch(_ build: String, lastEvent: TrailEvent.Kind = .foreground, _ body: (ModelGuard) async throws -> Void = { _ in }) async throws {
            let trail = trail
            trail.beginLaunch()
            guardOn(build).examineLastLaunch(trail: trail)
            trail.record(lastEvent, "lifecycle")
            try await body(guardOn(build))
        }
    }

    /// iOS ends the app inside the model: the next launch finds the marker.
    static func endedInside(_ modelGuard: ModelGuard) async {
        let started = AsyncStream<Void>.makeStream()
        let run = Task {
            try await modelGuard.run(.iterativeSegmentation) {
                started.continuation.yield()
                try await Task.sleep(for: .seconds(60))
            }
        }
        for await _ in started.stream { break }
        // A real ending leaves the marker behind; leave the task hanging, as iOS would.
        _ = run
    }

    @Test func aRunThatFinishesLeavesNothingBehind() async throws {
        let setup = Setup()
        try await setup.launch("24A446") { modelGuard in
            let value = try await modelGuard.run(.iterativeSegmentation) { 42 }
            #expect(value == 42)
        }
        try await setup.launch("24A446")
        #expect(setup.guardOn("24A446").isAllowed(.iterativeSegmentation))
    }

    @Test func endingInsideTheModelTurnsItOffUntilTheOSChanges() async throws {
        let setup = Setup()
        try await setup.launch("24A446") { await Self.endedInside($0) }
        try await setup.launch("24A446")
        let modelGuard = setup.guardOn("24A446")
        #expect(!modelGuard.isAllowed(.iterativeSegmentation))
        await #expect(throws: ModelGuard.Blocked.self) { try await modelGuard.run(.iterativeSegmentation) { 1 } }
        #expect(ActivityTrail.read(setup.trail.currentURL).contains { $0.message.contains("off on this device") })
        // An OS update tries it again.
        #expect(setup.guardOn("24B12").isAllowed(.iterativeSegmentation))
    }

    @Test func endingInTheBackgroundDoesNot() async throws {
        let setup = Setup()
        try await setup.launch("24A446", lastEvent: .background) { await Self.endedInside($0) }
        try await setup.launch("24A446")
        #expect(setup.guardOn("24A446").isAllowed(.iterativeSegmentation))
    }

    /// Two at once (a sky and an object mask): the one that returns leaves the marker
    /// for the one still running when iOS ends the app.
    @Test func overlappingRunsKeepTheMarkerUntilTheLastReturns() async throws {
        let setup = Setup()
        try await setup.launch("24A446") { modelGuard in
            await Self.endedInside(modelGuard)
            try await modelGuard.run(.iterativeSegmentation) {}
        }
        try await setup.launch("24A446")
        #expect(!setup.guardOn("24A446").isAllowed(.iterativeSegmentation))
    }

    @Test func knownBadGPUsNeverRunIt() async {
        let modelGuard = Setup().guardOn("24A446", knownBad: true)
        #expect(!modelGuard.isAllowed(.iterativeSegmentation))
        await #expect(throws: ModelGuard.Blocked.self) { try await modelGuard.run(.iterativeSegmentation) { 1 } }
    }

    /// This Mac's GPU runs it in a few megabytes.
    @Test func appleSiliconMacsRunIt() {
        #expect(!ModelGuard.isKnownBad(.iterativeSegmentation))
    }
}
