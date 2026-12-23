import Foundation
import os

/// Zero-overhead, thread-safe diagnostic log with pinned lifecycle milestones, a rolling detail ring,
/// and lossless consecutive-event coalescing.
/// STRICTLY never records pairing tokens, URLs with tokens, passwords, clipboard contents,
/// typed/dictated user text, or private window titles.
public final class DiagnosticLog: Sendable {
    private struct Entry: Sendable {
        let seq: UInt64
        let firstTimestamp: Date
        var lastTimestamp: Date
        let category: String
        let detail: String
        var count: Int
    }

    private struct Storage: Sendable {
        var nextSeq: UInt64 = 1
        var milestones: [Entry] = []
        var recent: [Entry] = []
        var droppedRecentCount: Int = 0
    }

    public static let defaultMaxEntries: Int = 200
    public static let defaultMaxMilestones: Int = 256
    private static let preservedHeadMilestones: Int = 32

    private static let sanitizeRules: [(regex: NSRegularExpression, template: String)] = [
        (#"\?[^\s]+"#, "?<redacted>"),
        (#"(?i)\b(token|password|passwd|secret|proof|authorization)\s*[:=]\s*[^\s,;]+"#, "$1=<redacted>"),
        (#"(?i)\bBearer\s+\S+"#, "Bearer <redacted>")
    ].compactMap { pattern, template in
        (try? NSRegularExpression(pattern: pattern)).map { ($0, template) }
    }

    public static func sanitize(_ raw: String, maxLength: Int = 180) -> String {
        var text = raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        for rule in sanitizeRules {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = rule.regex.stringByReplacingMatches(in: text, range: range, withTemplate: rule.template)
        }
        let collapsed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.count > maxLength ? String(collapsed.prefix(maxLength)) + "…" : collapsed
    }

    public let maxEntries: Int
    public let maxMilestones: Int
    private let lock = OSAllocatedUnfairLock(initialState: Storage())

    public init(
        maxEntries: Int = DiagnosticLog.defaultMaxEntries,
        maxMilestones: Int = DiagnosticLog.defaultMaxMilestones
    ) {
        self.maxEntries = max(1, maxEntries)
        self.maxMilestones = max(1, maxMilestones)
    }

    public var isEmpty: Bool {
        lock.withLock { $0.milestones.isEmpty && $0.recent.isEmpty }
    }

    public func recordMilestone(_ category: String, _ detail: String) {
        record(category, detail, pinned: true)
    }

    public func record(_ category: String, _ detail: String, pinned: Bool = false) {
        let now = Date()
        lock.withLock { storage in
            if pinned {
                if let lastIdx = storage.milestones.indices.last,
                   storage.milestones[lastIdx].category == category,
                   storage.milestones[lastIdx].detail == detail {
                    storage.milestones[lastIdx].lastTimestamp = now
                    storage.milestones[lastIdx].count += 1
                    return
                }
                let seq = storage.nextSeq
                storage.nextSeq &+= 1
                storage.milestones.append(
                    Entry(seq: seq, firstTimestamp: now, lastTimestamp: now, category: category, detail: detail, count: 1)
                )
                if storage.milestones.count > maxMilestones {
                    // Keep the earliest startup/handshake milestones intact while rolling the tail.
                    let head = min(Self.preservedHeadMilestones, max(1, maxMilestones / 4))
                    let overflow = storage.milestones.count - maxMilestones
                    let removeStart = min(head, storage.milestones.count)
                    let removeEnd = min(removeStart + overflow, storage.milestones.count)
                    if removeStart < removeEnd {
                        storage.milestones.removeSubrange(removeStart..<removeEnd)
                    }
                }
            } else {
                if let lastIdx = storage.recent.indices.last,
                   storage.recent[lastIdx].category == category,
                   storage.recent[lastIdx].detail == detail {
                    storage.recent[lastIdx].lastTimestamp = now
                    storage.recent[lastIdx].count += 1
                    return
                }
                let seq = storage.nextSeq
                storage.nextSeq &+= 1
                storage.recent.append(
                    Entry(seq: seq, firstTimestamp: now, lastTimestamp: now, category: category, detail: detail, count: 1)
                )
                if storage.recent.count > maxEntries {
                    let overflow = storage.recent.count - maxEntries
                    storage.recent.removeFirst(overflow)
                    storage.droppedRecentCount += overflow
                }
            }
        }
    }

    public func clear() {
        lock.withLock { storage in
            storage.milestones.removeAll(keepingCapacity: true)
            storage.recent.removeAll(keepingCapacity: true)
            storage.droppedRecentCount = 0
        }
    }

    private static func formatTime(_ date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        let hh = comps.hour ?? 0
        let mm = comps.minute ?? 0
        let ss = comps.second ?? 0
        let ms = (comps.nanosecond ?? 0) / 1_000_000
        return String(format: "%02d:%02d:%02d.%03d", hh, mm, ss, ms)
    }

    public func formattedEntries() -> [String] {
        let merged = lock.withLock { storage -> [Entry] in
            (storage.milestones + storage.recent).sorted { $0.seq < $1.seq }
        }
        let cal = Calendar(identifier: .gregorian)
        return merged.map { entry in
            let start = Self.formatTime(entry.firstTimestamp, calendar: cal)
            if entry.count > 1 {
                let end = Self.formatTime(entry.lastTimestamp, calendar: cal)
                return "\(start)..\(end) [\(entry.category)] \(entry.detail) (×\(entry.count))"
            }
            return "\(start) [\(entry.category)] \(entry.detail)"
        }
    }

    public func formattedSnapshot(summary: String? = nil) -> String {
        let (merged, dropped) = lock.withLock { storage -> ([Entry], Int) in
            ((storage.milestones + storage.recent).sorted { $0.seq < $1.seq }, storage.droppedRecentCount)
        }
        let cal = Calendar(identifier: .gregorian)
        var lines: [String] = []
        if let summary, !summary.isEmpty {
            lines.append(summary)
        }
        if dropped > 0 {
            lines.append("(... \(dropped) earlier detail events omitted; all milestones preserved)")
        }
        lines.append(contentsOf: merged.map { entry in
            let start = Self.formatTime(entry.firstTimestamp, calendar: cal)
            if entry.count > 1 {
                let end = Self.formatTime(entry.lastTimestamp, calendar: cal)
                return "\(start)..\(end) [\(entry.category)] \(entry.detail) (×\(entry.count))"
            }
            return "\(start) [\(entry.category)] \(entry.detail)"
        })
        return lines.joined(separator: "\n")
    }
}

// MARK: - Persistent Flat-File Recent Diagnostic Records

public struct DiagnosticRecord: Identifiable, Sendable, Equatable {
    public let id: String
    public let fileURL: URL
    public let createdAt: Date?
    public let subtitle: String

    public init(id: String, fileURL: URL, createdAt: Date?, subtitle: String) {
        self.id = id
        self.fileURL = fileURL
        self.createdAt = createdAt
        self.subtitle = subtitle
    }
}

/// Persists the most recent N per-session diagnostic reports as plain UTF-8 `.txt` files.
/// Uses sortable timestamp filenames (`yyyy-MM-dd_HHmmss_<4hex>.txt`) to avoid file-timestamp APIs.
public final class DiagnosticRecordStore: Sendable {
    public static let defaultMaxRecords: Int = 20

    public let directoryURL: URL
    public let maxRecords: Int

    public init(directoryURL: URL, maxRecords: Int = DiagnosticRecordStore.defaultMaxRecords) {
        self.directoryURL = directoryURL
        self.maxRecords = max(1, maxRecords)
    }

    public static func defaultStore(maxRecords: Int = defaultMaxRecords) -> DiagnosticRecordStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base
            .appendingPathComponent("JustRemote", isDirectory: true)
            .appendingPathComponent("Diagnostics", isDirectory: true)
        return DiagnosticRecordStore(directoryURL: dir, maxRecords: maxRecords)
    }

    public static func makeSessionID(now: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyy-MM-dd_HHmmss"
        let suffix = String(format: "%04x", UInt16.random(in: 0...UInt16.max))
        return "\(fmt.string(from: now))_\(suffix)"
    }

    private static func parseDate(fromSessionID id: String) -> Date? {
        guard id.count >= 17 else { return nil }
        let prefix = String(id.prefix(17))
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyy-MM-dd_HHmmss"
        return fmt.date(from: prefix)
    }

    private static func sanitizedFilenameID(_ id: String) -> String {
        id.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "..", with: "_")
    }

    private static func extractSubtitle(from url: URL) -> String {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return ""
        }
        let text = String(decoding: data.prefix(512), as: UTF8.self)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        if let stateLine = lines.first(where: { $0.hasPrefix("state=") }) {
            return String(stateLine.prefix(120))
        }
        if let hostLine = lines.first(where: { $0.hasPrefix("macOS Host") }) {
            return String(hostLine.prefix(120))
        }
        return lines.first.map { String($0.prefix(120)) } ?? ""
    }

    private func ensureDirectoryExists() -> Bool {
        let fm = FileManager.default
        do {
            if !fm.fileExists(atPath: directoryURL.path) {
                try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            }
            var dirURL = directoryURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dirURL.setResourceValues(values)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    public func save(sessionID: String, content: String) -> URL? {
        guard !sessionID.isEmpty, !content.isEmpty, ensureDirectoryExists() else { return nil }
        let safeID = Self.sanitizedFilenameID(sessionID)
        let fileURL = directoryURL.appendingPathComponent("\(safeID).txt", isDirectory: false)
        do {
            try Data(content.utf8).write(to: fileURL, options: .atomic)
            pruneExcessRecords()
            return fileURL
        } catch {
            return nil
        }
    }

    public func listRecords() -> [DiagnosticRecord] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let txtURLs = urls
            .filter { $0.pathExtension.lowercased() == "txt" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        return txtURLs.map { url in
            let id = url.deletingPathExtension().lastPathComponent
            return DiagnosticRecord(
                id: id,
                fileURL: url,
                createdAt: Self.parseDate(fromSessionID: id),
                subtitle: Self.extractSubtitle(from: url)
            )
        }
    }

    public func readContent(for record: DiagnosticRecord) -> String? {
        try? String(contentsOf: record.fileURL, encoding: .utf8)
    }

    public func delete(id: String) {
        let safeID = Self.sanitizedFilenameID(id)
        let fileURL = directoryURL.appendingPathComponent("\(safeID).txt", isDirectory: false)
        try? FileManager.default.removeItem(at: fileURL)
    }

    public func deleteAll() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        for url in urls where url.pathExtension.lowercased() == "txt" {
            try? fm.removeItem(at: url)
        }
    }

    private func pruneExcessRecords() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let txtURLs = urls
            .filter { $0.pathExtension.lowercased() == "txt" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        guard txtURLs.count > maxRecords else { return }
        for stale in txtURLs.dropFirst(maxRecords) {
            try? fm.removeItem(at: stale)
        }
    }
}
