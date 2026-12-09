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

final class LogStore: @unchecked Sendable {
    static let shared = LogStore()

    private let lock = NSLock()
    private var entries: [LogEntry] = []
    private let capacity = 500

    func append(level: LogEntry.Level, category: String, message: String) {
        lock.lock()
        defer { lock.unlock() }
        entries.append(LogEntry(date: Date(), level: level, category: category, message: message))
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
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
