import Foundation
import Testing
@testable import EditorCore

/// When memory alarms go off (`MemoryAlarm`): what scripts/test-ui.sh fails a run on,
/// and what problem reports show.
@Suite struct MemoryAlarmTests {
    static let iPhone16Pro = 6 << 30

    /// The climb that ended the app on an iPhone 16 Pro: 0.3 to 1.7 GB in a quarter
    /// second, on the way to 6 GB.
    @Test func aFastClimbRaisesOne() {
        var climb = MemoryClimb(memoryLimit: Self.iPhone16Pro)
        let start = ContinuousClock.now
        #expect(climb.add(300 << 20, reserved: 0, at: start) == nil)
        #expect(climb.add(1_700 << 20, reserved: 0, at: start + .milliseconds(250)) == 1_400 << 20)
    }

    /// A heavy zoomed-in frame swings about 0.5 GB; a full-size save climbs inside what it
    /// reserved; and memory that grows a little at a time never climbs a whole limit in a second.
    @Test func everydayUseDoesNot() {
        let start = ContinuousClock.now
        var frames = MemoryClimb(memoryLimit: Self.iPhone16Pro)
        for step in 0..<12 {
            #expect(frames.add((step % 2 == 0 ? 400 : 900) << 20, reserved: 0, at: start + .milliseconds(250 * step)) == nil)
        }
        var save = MemoryClimb(memoryLimit: Self.iPhone16Pro)
        _ = save.add(350 << 20, reserved: 0, at: start)
        #expect(save.add(1_500 << 20, reserved: 1_300 << 20, at: start + .milliseconds(500)) == nil)
        var slow = MemoryClimb(memoryLimit: Self.iPhone16Pro)
        for step in 0..<20 {
            #expect(slow.add((300 + step * 150) << 20, reserved: 0, at: start + .milliseconds(250 * step)) == nil)
        }
    }

    /// 15% of the app's limit, and never more than 1 GB (a Mac, or the simulator's 48 GB).
    @Test func theLimitScalesWithTheDevice() {
        #expect(MemoryClimb(memoryLimit: Self.iPhone16Pro).limit == Self.iPhone16Pro / 100 * 15)
        #expect(MemoryClimb(memoryLimit: 48 << 30).limit == 1 << 30)
    }

    /// A job's estimate (`MemoryCost`) may be off a little, not by half again and 256 MB.
    @Test func aJobOverrunsItsReservation() {
        #expect(!MemoryCost.isOverrun(reserved: 1_200 << 20, rose: 1_500 << 20))
        #expect(MemoryCost.isOverrun(reserved: 1_200 << 20, rose: 2_100 << 20))
        // Small jobs: twice the estimate, but only 150 MB more.
        #expect(!MemoryCost.isOverrun(reserved: 150 << 20, rose: 300 << 20))
    }
}
