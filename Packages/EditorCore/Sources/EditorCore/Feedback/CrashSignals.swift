import Darwin
import Foundation

/// Notes the signal that ends the app in a crash (a bad memory access, a Swift
/// trap, an uncaught exception's abort) in a one-byte file, so the next launch can
/// tell a crash from iOS ending the app: that sends SIGKILL, which can't be caught,
/// so it leaves no mark. Nothing else is written, and the default handler then runs
/// as before, so the system's own crash report is unchanged.
public enum CrashSignals {
    static let caught: [Int32] = [SIGABRT, SIGBUS, SIGFPE, SIGILL, SIGSEGV, SIGSYS, SIGTRAP]

    public static var defaultURL: URL { ActivityTrail.defaultDirectory.appending(path: "signal") }

    /// The signal the previous launch crashed with, or nil, and clears it. Call
    /// before `install`.
    public static func takePrevious(at url: URL = defaultURL) -> Int32? {
        defer { try? FileManager.default.removeItem(at: url) }
        guard let data = try? Data(contentsOf: url), let byte = data.first, byte > 0 else { return nil }
        return Int32(byte)
    }

    /// Opens the marker file and installs the handlers. Call once at launch.
    public static func install(at url: URL = defaultURL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else { return }
        crashMarkerFD = fd
        for signal in caught {
            var action = sigaction()
            action.__sigaction_u.__sa_handler = crashSignalHandler
            // Back to the default handler once it has run, so re-raising ends the app as before.
            action.sa_flags = SA_RESETHAND
            sigemptyset(&action.sa_mask)
            sigaction(signal, &action, nil)
        }
    }

    /// "SIGSEGV (bad memory access)".
    public static func describe(_ signal: Int32) -> String {
        switch signal {
        case SIGABRT: "SIGABRT (abort: an uncaught exception or a failed check)"
        case SIGBUS: "SIGBUS (bad memory access)"
        case SIGFPE: "SIGFPE (arithmetic error)"
        case SIGILL: "SIGILL (illegal instruction)"
        case SIGSEGV: "SIGSEGV (bad memory access)"
        case SIGSYS: "SIGSYS (bad system call)"
        case SIGTRAP: "SIGTRAP (a Swift runtime check failed)"
        default: "signal \(signal)"
        }
    }
}

/// The marker file, opened before any handler is installed. Read only by the handler.
nonisolated(unsafe) private var crashMarkerFD: Int32 = -1

/// Runs on the crashing thread: only async-signal-safe calls (`write`, `raise`), no
/// allocation, no locks.
private func crashSignalHandler(_ signal: Int32) {
    let fd = crashMarkerFD
    if fd >= 0 {
        var byte = UInt8(truncatingIfNeeded: signal)
        _ = write(fd, &byte, 1)
    }
    // SA_RESETHAND restored the default handler: end the app the way it would have.
    raise(signal)
}
