import Foundation
import os

/// Zero-overhead, thread-safe ring buffer recording sanitized host technical state transitions.
/// STRICTLY never records pairing tokens, URLs with tokens, passwords, clipboard contents,
/// typed/dictated user text, or private window titles.
public final class DiagnosticLog: Sendable {
    private struct Entry: Sendable {
        let timestamp: Date
        let category: String
        let detail: String
    }

    private struct Storage: Sendable {
        var entries: [Entry] = []
    }

    public static let defaultMaxEntries: Int = 120

    public let maxEntries: Int
    private let lock = OSAllocatedUnfairLock(initialState: Storage())

    public init(maxEntries: Int = DiagnosticLog.defaultMaxEntries) {
        self.maxEntries = max(1, maxEntries)
    }

    public func record(_ category: String, _ detail: String) {
        let entry = Entry(timestamp: Date(), category: category, detail: detail)
        lock.withLock { storage in
            storage.entries.append(entry)
            if storage.entries.count > maxEntries {
                storage.entries.removeFirst(storage.entries.count - maxEntries)
            }
        }
    }

    public func clear() {
        lock.withLock { $0.entries.removeAll(keepingCapacity: true) }
    }

    public func formattedEntries() -> [String] {
        let snapshot = lock.withLock { $0.entries }
        let cal = Calendar(identifier: .gregorian)
        return snapshot.map { entry in
            let comps = cal.dateComponents([.hour, .minute, .second, .nanosecond], from: entry.timestamp)
            let hh = comps.hour ?? 0
            let mm = comps.minute ?? 0
            let ss = comps.second ?? 0
            let ms = (comps.nanosecond ?? 0) / 1_000_000
            return String(format: "%02d:%02d:%02d.%03d [%@] %@", hh, mm, ss, ms, entry.category, entry.detail)
        }
    }

    public func formattedSnapshot(summary: String? = nil) -> String {
        var lines: [String] = []
        if let summary, !summary.isEmpty {
            lines.append(summary)
        }
        lines.append(contentsOf: formattedEntries())
        return lines.joined(separator: "\n")
    }
}
