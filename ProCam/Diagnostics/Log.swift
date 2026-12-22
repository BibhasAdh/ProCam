import Foundation
import os

/// Logs go to OSLog and to an in-memory ring buffer that the Diagnostics screen shows and
/// exports. There is no attached debugger when the app is sideloaded, so this buffer is the
/// main way to see on-device failures.
enum Log {
    static let camera = AppLogger(category: "camera")
    static let capture = AppLogger(category: "capture")
    static let app = AppLogger(category: "app")
}

struct AppLogger: Sendable {
    let category: String
    private let logger: Logger

    init(category: String) {
        self.category = category
        self.logger = Logger(subsystem: "com.procam.app", category: category)
    }

    func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        LogStore.shared.append(level: .info, category: category, message: message)
    }

    func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
        LogStore.shared.append(level: .error, category: category, message: message)
    }
}

struct LogEntry: Sendable, Identifiable {
    enum Level: String, Sendable { case info, error }

    let id = UUID()
    let date: Date
    let level: Level
    let category: String
    let message: String
}

/// Keeps the log in memory and also writes it straight to disk, so the log from a session that
/// crashed can be read on the next launch (see `previousSessionLog`).
final class LogStore: @unchecked Sendable {
    static let shared = LogStore()

    private let lock = NSLock()
    private var entries: [LogEntry] = []
    private let capacity = 500
    private let fileHandle: FileHandle?
    private let previousSessionURL: URL
    private let lineFormatter = ISO8601DateFormatter()

    private init() {
        let fileManager = FileManager.default
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fileManager.temporaryDirectory
        let currentURL = caches.appendingPathComponent("procam-session.log")
        previousSessionURL = caches.appendingPathComponent("procam-previous-session.log")
        try? fileManager.removeItem(at: previousSessionURL)
        if fileManager.fileExists(atPath: currentURL.path) {
            try? fileManager.moveItem(at: currentURL, to: previousSessionURL)
        }
        fileManager.createFile(atPath: currentURL.path, contents: nil)
        fileHandle = try? FileHandle(forWritingTo: currentURL)
    }

    func append(level: LogEntry.Level, category: String, message: String) {
        lock.lock()
        defer { lock.unlock() }
        let entry = LogEntry(date: Date(), level: level, category: category, message: message)
        entries.append(entry)
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
        // Unbuffered write, so the line survives a crash right after it.
        let line = "\(lineFormatter.string(from: entry.date)) [\(level.rawValue)] \(category): \(message)\n"
        try? fileHandle?.write(contentsOf: Data(line.utf8))
    }

    /// The full log of the previous app session, including one that ended in a crash.
    func previousSessionLog() -> String? {
        guard let text = try? String(contentsOf: previousSessionURL, encoding: .utf8), !text.isEmpty else { return nil }
        return text
    }

    func snapshot() -> [LogEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    func exportText() -> String {
        let formatter = ISO8601DateFormatter()
        return snapshot()
            .map { "\(formatter.string(from: $0.date)) [\($0.level.rawValue)] \($0.category): \($0.message)" }
            .joined(separator: "\n")
    }
}
