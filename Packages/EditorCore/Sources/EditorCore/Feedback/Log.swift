import os

/// The app's loggers. A problem report includes what they wrote in the last 15
/// minutes (`LogCollector`), so log what would help debug a report, and mark only
/// values that identify nobody (no file names, places or photo IDs) as public.
public enum Log {
    public static let subsystem = Signposts.subsystem
    public static let app = Logger(subsystem: subsystem, category: "app")
    public static let editor = Logger(subsystem: subsystem, category: "editor")
    public static let jobs = Logger(subsystem: subsystem, category: "jobs")
    public static let library = Logger(subsystem: subsystem, category: "library")
}
