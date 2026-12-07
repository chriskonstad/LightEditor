import CoreImage
import Foundation
import Synchronization
import Testing
@testable import EditorCore

@Suite struct RenderAvailabilityTests {
    @Test func backgroundWithoutGPUPausesAndResumesOnGPUGrantOrForeground() async throws {
        let availability = RenderAvailability()
        #expect(await availability.isGPUPermitted)

        await availability.setInBackground(true)
        #expect(await !availability.isGPUPermitted)

        let paused = Mutex(false)
        let waiter = Task {
            try await availability.waitUntilGPUPermitted {
                paused.withLock { $0 = true }
            }
        }
        try await Task.sleep(for: .milliseconds(30))
        #expect(paused.withLock { $0 })

        // Background GPU access granted (e.g. BGContinuedProcessingTask with .gpu) unblocks immediately.
        await availability.beginBackgroundGPU()
        #expect(await availability.isGPUPermitted)
        try await waiter.value

        // When background GPU ends while still backgrounded, a new wait pauses until foreground returns.
        await availability.endBackgroundGPU()
        #expect(await !availability.isGPUPermitted)
        let waiter2 = Task { try await availability.waitUntilGPUPermitted() }
        try await Task.sleep(for: .milliseconds(30))
        await availability.setInBackground(false)
        try await waiter2.value
    }

    @Test func cancellingWhilePausedThrowsCancellationError() async throws {
        let availability = RenderAvailability()
        await availability.setInBackground(true)
        let waiter = Task { try await availability.waitUntilGPUPermitted() }
        try await Task.sleep(for: .milliseconds(30))
        waiter.cancel()
        await #expect(throws: CancellationError.self) {
            try await waiter.value
        }
    }

    @Test func bulkExportSurvivesStandbyAndDeliversFilesIncrementally() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "BulkStandby-\(UUID().uuidString)", directoryHint: .isDirectory)
        let sourceDir = root.appending(path: "Source", directoryHint: .isDirectory)
        let exportDir = root.appending(path: "Export", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Create three tiny test photos in a FilesLibrary.
        let colors: [CIColor] = [.red, .green, .blue]
        for (index, color) in colors.enumerated() {
            let image = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
            let url = sourceDir.appending(path: "photo-\(index + 1).jpg")
            try RenderContext.shared.writeJPEGRepresentation(of: image, to: url, colorSpace: RenderContext.displayP3)
        }
        let library = FilesLibrary(directory: sourceDir)
        let list = await library.assets(in: .recents)
        let assets = (0..<list.count).map { list[$0] }
        #expect(assets.count == 3)

        let availability = RenderAvailability()
        let delivered = Mutex<[URL]>([])
        let sawPaused = Mutex(false)
        let decoder = RawDecoder(cache: DecodeCache(directory: nil))

        let exportTask = Task {
            try await BulkExporter.export(
                assets,
                from: library,
                options: ExportOptions(format: .jpeg, quality: 0.85),
                luts: nil,
                decoder: decoder,
                availability: availability,
                into: exportDir,
                detail: { text in
                    if text.contains("Paused") { sawPaused.withLock { $0 = true } }
                },
                onFile: { url, index in
                    delivered.withLock { $0.append(url) }
                    if index == 0 {
                        // Simulate the phone going to standby after photo 1 finishes.
                        await availability.setInBackground(true)
                        Task {
                            try? await Task.sleep(for: .milliseconds(80))
                            await availability.beginBackgroundGPU()
                        }
                    }
                },
                progress: { _, _ in }
            )
        }

        _ = try await exportTask.value
        #expect(sawPaused.withLock { $0 })
        let files = delivered.withLock { $0 }
        #expect(files.count == 3)
        for url in files {
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }
}
