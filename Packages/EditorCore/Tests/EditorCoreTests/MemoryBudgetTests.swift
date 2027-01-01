import CoreImage
import Foundation
import Synchronization
import Testing
@testable import EditorCore

/// Peak memory of the heavy paths on a real 61 MP α7R V RAW, with every stage on
/// (`PreviewReadTests.everything`): opening, a frame at Fit, tiles and a frame at 100%,
/// and a full-size save. On a Mac, Metal's buffers count in the app's footprint as they
/// do on an iPhone, so a path that starts allocating far more shows up here, whatever
/// the cause: a stage at the wrong size, an intermediate that grows, a cache that holds on.
///
/// A Mac's Core Image uses two to three times the memory an iPhone's does for the same
/// render (a full-size save: about 4 GB here, 1.2–1.4 GB on an iPhone 16 Pro), so these
/// aren't device numbers and can't check `MemoryCost`: on devices the gate's
/// over-reservation alarm does (`MemoryAlarm`). Each path is measured warm, its second
/// run, against this Mac model's baseline in Tests/memory-baselines.json: more than 1.5×
/// it plus 128 MB fails, which the regressions found so far (30× to 1000×) pass far
/// beyond. Without a baseline, coarse ceilings apply. `EDITORCORE_MEMORY_RECORD=1`
/// records this Mac's numbers (`just record-memory`), only after a change meant to move them.
///
/// The footprint is the whole process's, so these run alone, with
/// EDITORCORE_MEMORY_BUDGETS=1 and EDITORCORE_RAW_FIXTURES (`scripts/test-all.sh`,
/// `just test-memory`). Each prints a `MEMORY` line.
@Suite(.serialized, .timeLimit(.minutes(3)), .enabled(if: ProcessInfo.processInfo.environment["EDITORCORE_MEMORY_BUDGETS"] == "1"
    && ProcessInfo.processInfo.environment["EDITORCORE_RAW_FIXTURES"] != nil))
struct MemoryBudgetTests {
    /// The highest footprint since `reset`, read every millisecond.
    final class Peak: @unchecked Sendable {
        private let peak = Mutex(0)
        init() {
            Thread { [self] in
                while true {
                    let now = MemorySnapshot.current().footprint
                    peak.withLock { $0 = max($0, now) }
                    usleep(1000)
                }
            }.start()
        }
        func reset() { peak.withLock { $0 = MemorySnapshot.current().footprint } }
        var value: Int { peak.withLock { $0 } }
    }

    static let peak = Peak()
    static let fixture = URL(fileURLWithPath: ProcessInfo.processInfo.environment["EDITORCORE_RAW_FIXTURES"] ?? "")
        .appending(path: "DSC04921.ARW")
    static let screen = CGSize(width: 1206, height: 2622)
    static let background = CIColor(red: 0.1, green: 0.1, blue: 0.1)

    /// Runs `body` once to warm up (kernels compiled, models loaded), then again from a
    /// settled footprint, and checks how far that rose. `body` makes its own objects.
    static func measure(_ name: String, ceiling: Int, _ body: () async throws -> Void) async throws {
        try await body()
        RenderContext.clearCaches()
        try await Task.sleep(for: .milliseconds(300))
        let before = MemorySnapshot.current().footprint
        peak.reset()
        try await body()
        let rose = max(peak.value - before, 0)
        let mb = Double(rose) / Double(1 << 20)
        if ProcessInfo.processInfo.environment["EDITORCORE_MEMORY_RECORD"] == "1" {
            Baselines.record(name, mb)
            print("MEMORY \(name): rose \(MemoryMonitor.format(rose)) (recorded as the \(Baselines.model) baseline)")
            return
        }
        if let baseline = Baselines.value(name) {
            let limit = baseline * 1.5 + 128
            print(String(format: "MEMORY %@: rose %.0f MB (%@ baseline %.0f MB, fails over %.0f MB)", name, mb, Baselines.model, baseline, limit))
            #expect(mb <= limit, "\(name) rose \(Int(mb)) MB, more than 1.5× this Mac's baseline of \(Int(baseline)) MB")
        } else {
            print("MEMORY \(name): rose \(MemoryMonitor.format(rose)) (no baseline for \(Baselines.model); ceiling \(MemoryMonitor.format(ceiling)))")
            #expect(rose <= ceiling, "\(name) rose \(MemoryMonitor.format(rose)), over its ceiling of \(MemoryMonitor.format(ceiling))")
        }
    }

    /// Per-model baselines in MB, in Tests/memory-baselines.json: `{ "Mac16,7": { "name": MB } }`.
    enum Baselines {
        static let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "memory-baselines.json")
        static var model: String { PerformanceBudgetTests.Baselines.model }

        static func all() -> [String: [String: Double]] {
            guard let data = try? Data(contentsOf: file) else { return [:] }
            return (try? JSONDecoder().decode([String: [String: Double]].self, from: data)) ?? [:]
        }

        static func value(_ name: String) -> Double? { all()[model]?[name] }

        static func record(_ name: String, _ mb: Double) {
            var all = all()
            all[model, default: [:]][name] = mb.rounded()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? encoder.encode(all).write(to: file, options: .atomic)
        }
    }

    /// Renders `frame` into a screen-sized buffer, as the canvas draws it.
    static func draw(_ frame: CIImage) throws {
        _ = try RenderBenchmark.time(frame, rect: CGRect(origin: .zero, size: screen))
    }

    @Test func heavyPaths() async throws {
        let recipe = PreviewReadTests.everything()
        let decoder = RawDecoder(cache: DecodeCache(directory: nil))
        func source() -> PhotoSource { PhotoSource(url: Self.fixture, key: UUID().uuidString) }
        let base = try await decoder.decode(source(), rawStage: RawStageParams(), longEdge: 2560)
        let proxy = try base.downscaled(toLongEdge: 1280)

        try await Self.measure("opening: the 2560 px decode", ceiling: 2 << 30) {
            _ = try await RawDecoder(cache: DecodeCache(directory: nil)).decode(source(), rawStage: RawStageParams(), longEdge: 2560)
        }

        try await Self.measure("a frame at Fit", ceiling: 3 << 30) {
            var inputs = GradeInputs(defaults: PhotoDefaults())
            inputs.presenceGuide = proxy.image
            inputs.glowGuide = base.image
            let graded = GradeGraph.apply(recipe, to: base.image, inputs: inputs)
            let scale = PreviewRenderer.fitScale(for: graded.extent.size, drawableSize: Self.screen)
            let size = CGSize(width: graded.extent.width * scale, height: graded.extent.height * scale)
            let rect = CGRect(x: (Self.screen.width - size.width) / 2, y: (Self.screen.height - size.height) / 2, width: size.width, height: size.height)
            try Self.draw(PreviewRenderer.frame(image: graded, before: nil, split: nil, in: rect, drawableSize: Self.screen, background: Self.background))
        }

        let (full, _) = try await decoder.lazyImage(source(), rawStage: RawStageParams(), longEdge: nil)
        let middle = CGRect(x: full.extent.midX - Self.screen.width / 2, y: full.extent.midY - Self.screen.height / 2,
                            width: Self.screen.width, height: Self.screen.height).integral
        func screenOfTiles() async throws -> TileCache {
            let tiles = TileCache(source: full, level: 1, limit: 8) {}
            tiles.request(middle.insetBy(dx: -96, dy: -96))
            while tiles.pendingCount > 0 { try await Task.sleep(for: .milliseconds(10)) }
            return tiles
        }
        try await Self.measure("a screen's tiles at 100%", ceiling: 2 << 30) {
            _ = try await screenOfTiles()
        }

        let tiles = try await screenOfTiles()
        try await Self.measure("a frame at 100%", ceiling: 6 << 30) {
            var inputs = GradeInputs(defaults: PhotoDefaults())
            inputs.presenceGuide = base.image
            let graded = GradeGraph.apply(recipe, to: tiles.image(over: base.image), inputs: inputs)
            // The middle of the graded frame on screen, one pixel for one.
            let rect = CGRect(x: Self.screen.width / 2 - graded.extent.width / 2, y: Self.screen.height / 2 - graded.extent.height / 2,
                              width: graded.extent.width, height: graded.extent.height)
            try Self.draw(PreviewRenderer.frame(image: graded, before: nil, split: nil, in: rect, drawableSize: Self.screen, background: Self.background))
        }
        tiles.trim()

        try await Self.measure("a full-size save", ceiling: 10 << 30) {
            _ = try await Exporter.render(source: source(), recipe: recipe, luts: nil, options: ExportOptions(format: .heic), decoder: decoder)
        }
    }
}
