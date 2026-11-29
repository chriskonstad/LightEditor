import Foundation
import OSLog

/// One log message, as a problem report shows it.
public struct LogLine: Sendable, Equatable {
    public enum Level: String, Sendable {
        case debug, info, notice, error, fault
    }

    public var date: Date
    public var level: Level
    public var subsystem: String
    public var category: String
    public var message: String

    public init(date: Date, level: Level, subsystem: String, category: String, message: String) {
        self.date = date
        self.level = level
        self.subsystem = subsystem
        self.category = category
        self.message = message
    }
}

/// Reads this launch's recent log messages for a problem report.
///
/// `OSLogStore` only sees the current process, so a report covers this launch, back
/// to at most `window` ago. It keeps everything LightEditor logged, plus errors and
/// faults from Apple's frameworks, which often explain a failure (a Photos or Metal
/// error), and leaves out the frameworks' routine chatter.
public enum LogCollector {
    public static let window: Duration = .seconds(15 * 60)
    /// Enough for 15 busy minutes; older lines go first.
    public static let maxLines = 3000

    /// Blocks while it reads (about 1.5 s on a Mac), so call it off the main thread.
    public static func collect(since start: Date = .now.addingTimeInterval(-Double(window.components.seconds)), subsystem: String = Log.subsystem) throws -> [LogLine] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        // Filtering in the store is several times faster than reading every entry
        // (9 s on a Mac) and filtering here.
        let filter = NSPredicate(format: "subsystem == %@ OR messageType == error OR messageType == fault", subsystem)
        let entries = try store.getEntries(at: store.position(date: start), matching: filter)
        var lines: [LogLine] = []
        for case let entry as OSLogEntryLog in entries {
            try Task.checkCancellation()
            guard entry.date >= start else { continue }
            let level = LogLine.Level(entry.level)
            lines.append(LogLine(date: entry.date, level: level, subsystem: entry.subsystem, category: entry.category, message: entry.composedMessage))
        }
        return Array(lines.suffix(maxLines))
    }

    /// One line per message: "14:02:11.123 editor error: Couldn't decode".
    /// Other subsystems show theirs, so Apple's messages stand out from ours.
    public static func format(_ lines: [LogLine], subsystem: String = Log.subsystem, timeZone: TimeZone = .current) -> String {
        var style = Date.VerbatimFormatStyle(
            format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits).\(secondFraction: .fractional(3))",
            timeZone: timeZone,
            calendar: Calendar(identifier: .gregorian)
        )
        style.locale = Locale(identifier: "en_US_POSIX")
        return lines.map { line in
            let source = line.subsystem == subsystem ? line.category : "\(line.subsystem) \(line.category)"
            let message = line.message.replacing("\n", with: "\n    ")
            return "\(line.date.formatted(style)) \(source) \(line.level.rawValue): \(message)"
        }
        .joined(separator: "\n")
    }
}

extension LogLine.Level {
    init(_ level: OSLogEntryLog.Level) {
        switch level {
        case .debug: self = .debug
        case .info: self = .info
        case .error: self = .error
        case .fault: self = .fault
        default: self = .notice
        }
    }
}
