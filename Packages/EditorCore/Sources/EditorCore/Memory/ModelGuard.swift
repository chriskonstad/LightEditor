import Foundation
import Metal
import Synchronization

/// System models that can take the app past its memory limit on some devices, where
/// nothing in the app can stop them once they start.
///
/// Vision's iterative segmentation (sky and object masks) climbed past an A12Z iPad
/// Pro's 4.5 GB limit in under a second, from a 512 px image and at its fast quality
/// too; cancelling returned at once while the GPU went on allocating, and it offers no
/// other device there. An iPhone 16 Pro runs it in about 300 MB. So a model runs only
/// where it isn't known to misbehave, and inside `run`, which leaves a marker until it
/// returns. A launch that ends with the marker still there turns the model off on this
/// device until the OS changes (`examineLastLaunch`), so a chip nobody has measured
/// costs one crash, not one per try.
public final class ModelGuard: Sendable {
    public enum Model: String, Sendable, CaseIterable {
        /// `GenerateIterativeSegmentationRequest`: sky and object masks.
        case iterativeSegmentation

        var displayName: String {
            switch self {
            case .iterativeSegmentation: "Vision's iterative segmentation (sky and object masks)"
            }
        }
    }

    public struct Blocked: Error, Sendable {
        public let model: Model
    }

    public static let shared = ModelGuard(directory: ActivityTrail.defaultDirectory.appending(path: "Models", directoryHint: .isDirectory))

    let directory: URL
    let osBuild: String
    let knownBad: @Sendable (Model) -> Bool
    /// Runs in progress per model, so the marker stays until the last one returns.
    private let running = Mutex<[Model: Int]>([:])

    init(directory: URL, osBuild: String = FeedbackMetadata.osBuild ?? "unknown",
         knownBad: @escaping @Sendable (Model) -> Bool = { ModelGuard.isKnownBad($0) }) {
        self.directory = directory
        self.osBuild = osBuild
        self.knownBad = knownBad
    }

    /// A12-family GPUs (A12, A12X, A12Z: Apple family 5) run iterative segmentation out
    /// of memory. The simulator runs it on the CPU.
    static func isKnownBad(_ model: Model) -> Bool {
        switch model {
        case .iterativeSegmentation:
            #if targetEnvironment(simulator)
            false
            #else
            !(MTLCreateSystemDefaultDevice()?.supportsFamily(.apple6) ?? false)
            #endif
        }
    }

    private func marker(_ model: Model) -> URL { directory.appending(path: "\(model.rawValue).running") }
    private func block(_ model: Model) -> URL { directory.appending(path: "\(model.rawValue).blocked") }

    /// Whether `model` may run on this device.
    public func isAllowed(_ model: Model) -> Bool {
        if knownBad(model) { return false }
        guard let blockedOn = try? String(contentsOf: block(model), encoding: .utf8) else { return true }
        return blockedOn != osBuild
    }

    /// Runs `body`, which uses `model`, or throws `Blocked` where it may not run.
    public func run<T>(_ model: Model, _ body: () async throws -> T) async throws -> T {
        guard isAllowed(model) else { throw Blocked(model: model) }
        let first = running.withLock { count in
            count[model, default: 0] += 1
            return count[model] == 1
        }
        if first {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: marker(model).path, contents: nil)
        }
        defer {
            let last = running.withLock { count in
                count[model, default: 1] -= 1
                return count[model] == 0
            }
            if last { try? FileManager.default.removeItem(at: marker(model)) }
        }
        return try await body()
    }

    /// At launch, before anything runs a model: a marker the last launch left means it
    /// ended inside that model, so the model stays off here until the OS changes. Not
    /// when it ended in the background, where iOS ends apps for its own reasons.
    public func examineLastLaunch(trail: ActivityTrail = .shared) {
        let lifecycle: Set<TrailEvent.Kind> = [.launch, .foreground, .background, .terminate]
        let lastLifecycle = ActivityTrail.read(trail.previousURL).last { lifecycle.contains($0.kind) }?.kind
        let inBackground = lastLifecycle == .background || lastLifecycle == .terminate
        for model in Model.allCases where FileManager.default.fileExists(atPath: marker(model).path) {
            try? FileManager.default.removeItem(at: marker(model))
            if inBackground { continue }
            try? Data(osBuild.utf8).write(to: block(model), options: .atomic)
            trail.record(.note, "The last launch ended inside \(model.displayName), so it's off on this device until the OS updates")
        }
    }
}
