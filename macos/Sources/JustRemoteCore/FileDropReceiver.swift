import AppKit
import CryptoKit
import Foundation
import os

/// Streams chunked remote file drops (`<= 50 MB`) cleanly to temp files and moves them atomically into `~/Downloads`
/// with strict path-traversal sanitization, automatic `name (1).ext` deduplication, and guaranteed cleanup on disconnect.
public final class FileDropReceiver: @unchecked Sendable {
    public static let maxFileBytes: Int = 50 * 1024 * 1024 // 50 MB
    public static let maxConcurrentPerSession: Int = 4

    public enum FileDropError: Error, Sendable, Equatable {
        case invalidTransferID
        case tooManyTransfers
        case fileTooLarge
        case transferNotFound
        case invalidChunkIndex
        case invalidBase64
        case emptyFile
        case integrityMismatch
        case ioFailed(String)

        public var userMessage: String {
            switch self {
            case .invalidTransferID: return HostNotice.invalidTransferID.rawValue
            case .tooManyTransfers: return HostNotice.tooManyTransfers.rawValue
            case .fileTooLarge: return HostNotice.fileTooLarge.rawValue
            case .transferNotFound: return HostNotice.transferNotFound.rawValue
            case .invalidChunkIndex: return HostNotice.invalidChunkIndex.rawValue
            case .invalidBase64: return HostNotice.invalidBase64.rawValue
            case .emptyFile: return HostNotice.emptyFile.rawValue
            case .integrityMismatch: return HostNotice.integrityMismatch.rawValue
            case .ioFailed(let detail):
                return detail == HostNotice.temporaryFile.rawValue ? detail : HostNotice.saveFailed.rawValue
            }
        }
    }

    private struct TransferKey: Hashable {
        let sessionID: UUID
        let transferID: String
    }

    private final class ActiveTransfer: @unchecked Sendable {
        let sanitizedName: String
        let expectedBytes: Int
        let tempURL: URL
        var handle: FileHandle?
        var nextIndex: Int = 0
        var receivedBytes: Int = 0
        var hasher = SHA256()

        init(sanitizedName: String, expectedBytes: Int, tempURL: URL, handle: FileHandle) {
            self.sanitizedName = sanitizedName
            self.expectedBytes = expectedBytes
            self.tempURL = tempURL
            self.handle = handle
        }

        func closeAndRemoveTemp() {
            try? handle?.close()
            handle = nil
            try? FileManager.default.removeItem(at: tempURL)
        }
    }

    private let destinationDirectory: URL
    private let isDryRun: Bool
    private let lock = OSAllocatedUnfairLock<[TransferKey: ActiveTransfer]>(initialState: [:])

    public init(
        destinationDirectory: URL = FileDropReceiver.defaultDownloadsDirectory(),
        isDryRun: Bool = false
    ) {
        self.destinationDirectory = destinationDirectory
        self.isDryRun = isDryRun
    }

    deinit {
        cancelAll()
    }

    public static func defaultDownloadsDirectory() -> URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }

    /// Strips path components, Windows backslashes, leading dots, and control chars; falls back to `"SharedFile"`.
    public static func sanitizeFileName(_ raw: String) -> String {
        let normalizedSeparators = raw.replacingOccurrences(of: "\\", with: "/")
        let lastComponent = (normalizedSeparators as NSString).lastPathComponent
        var cleaned = String(lastComponent.unicodeScalars.filter { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F && scalar != "/" && scalar != ":"
        }).trimmingCharacters(in: .whitespacesAndNewlines)

        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)

        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return "SharedFile"
        }
        if cleaned.count > 180 {
            let ext = (cleaned as NSString).pathExtension
            let stem = (cleaned as NSString).deletingPathExtension
            if !ext.isEmpty && ext.count <= 16 {
                cleaned = String(stem.prefix(160)) + "." + ext
            } else {
                cleaned = String(cleaned.prefix(180))
            }
        }
        return cleaned
    }

    /// Computes a collision-free URL inside `directory` using macOS-style `name (1).ext` deduplication.
    public static func uniqueDestinationURL(in directory: URL, sanitizedName: String) -> URL {
        let fm = FileManager.default
        let initial = directory.appendingPathComponent(sanitizedName, isDirectory: false)
        if !fm.fileExists(atPath: initial.path) {
            return initial
        }

        let ns = sanitizedName as NSString
        let ext = ns.pathExtension
        let stem = ext.isEmpty ? sanitizedName : ns.deletingPathExtension

        for n in 1...999 {
            let candidateName = ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName, isDirectory: false)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        let suffix = UUID().uuidString.prefix(6)
        let fallbackName = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
        return directory.appendingPathComponent(fallbackName, isDirectory: false)
    }

    public func start(sessionID: UUID, id: String, fileName: String, totalBytes: Int) throws {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty, trimmedID.count <= 128 else {
            throw FileDropError.invalidTransferID
        }
        guard totalBytes >= 0, totalBytes <= Self.maxFileBytes else {
            throw FileDropError.fileTooLarge
        }

        let sanitized = Self.sanitizeFileName(fileName)
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("JustRemote-drop-\(UUID().uuidString).tmp", isDirectory: false)

        guard FileManager.default.createFile(atPath: tempURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw FileDropError.ioFailed(HostNotice.temporaryFile.rawValue)
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: tempURL)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw FileDropError.ioFailed(error.localizedDescription)
        }

        let key = TransferKey(sessionID: sessionID, transferID: trimmedID)
        let transfer = ActiveTransfer(
            sanitizedName: sanitized,
            expectedBytes: totalBytes,
            tempURL: tempURL,
            handle: handle
        )

        let added: Bool = lock.withLock { map in
            if let existing = map.removeValue(forKey: key) {
                existing.closeAndRemoveTemp()
            }
            let sessionCount = map.keys.reduce(into: 0) { count, k in
                if k.sessionID == sessionID { count += 1 }
            }
            if sessionCount >= Self.maxConcurrentPerSession {
                return false
            }
            map[key] = transfer
            return true
        }

        if !added {
            transfer.closeAndRemoveTemp()
            throw FileDropError.tooManyTransfers
        }
    }

    public func appendChunk(sessionID: UUID, id: String, index: Int, dataBase64: String) throws {
        guard let chunkData = Data(base64Encoded: dataBase64) else {
            throw FileDropError.invalidBase64
        }
        let key = TransferKey(sessionID: sessionID, transferID: id)

        try lock.withLock { map in
            guard let transfer = map[key], let handle = transfer.handle else {
                throw FileDropError.transferNotFound
            }
            guard index == transfer.nextIndex else {
                throw FileDropError.invalidChunkIndex
            }
            let newTotal = transfer.receivedBytes + chunkData.count
            let declaredCeiling = transfer.expectedBytes > 0 ? min(Self.maxFileBytes, transfer.expectedBytes) : Self.maxFileBytes
            guard newTotal <= Self.maxFileBytes, newTotal <= declaredCeiling else {
                map.removeValue(forKey: key)?.closeAndRemoveTemp()
                throw FileDropError.fileTooLarge
            }
            do {
                try handle.write(contentsOf: chunkData)
                transfer.hasher.update(data: chunkData)
                transfer.receivedBytes = newTotal
                transfer.nextIndex += 1
            } catch {
                map.removeValue(forKey: key)?.closeAndRemoveTemp()
                throw FileDropError.ioFailed(error.localizedDescription)
            }
        }
    }

    public func finish(
        sessionID: UUID,
        id: String,
        revealInFinder: Bool,
        expectedSHA256: String? = nil
    ) throws -> (savedName: String, url: URL) {
        let key = TransferKey(sessionID: sessionID, transferID: id)
        guard let transfer = lock.withLock({ $0.removeValue(forKey: key) }) else {
            throw FileDropError.transferNotFound
        }

        do {
            try transfer.handle?.synchronize()
            try transfer.handle?.close()
            transfer.handle = nil
        } catch {
            transfer.closeAndRemoveTemp()
            throw FileDropError.ioFailed(error.localizedDescription)
        }

        guard transfer.receivedBytes > 0 else {
            transfer.closeAndRemoveTemp()
            throw FileDropError.emptyFile
        }

        if transfer.expectedBytes > 0 && transfer.receivedBytes != transfer.expectedBytes {
            transfer.closeAndRemoveTemp()
            throw FileDropError.integrityMismatch
        }

        if let expectedHash = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines), !expectedHash.isEmpty {
            let actualHash = transfer.hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard actualHash.caseInsensitiveCompare(expectedHash) == .orderedSame else {
                transfer.closeAndRemoveTemp()
                throw FileDropError.integrityMismatch
            }
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
            let destURL = Self.uniqueDestinationURL(in: destinationDirectory, sanitizedName: transfer.sanitizedName)
            try fm.moveItem(at: transfer.tempURL, to: destURL)
            if revealInFinder && !isDryRun {
                Task { @MainActor in
                    NSWorkspace.shared.activateFileViewerSelecting([destURL])
                }
            }
            return (destURL.lastPathComponent, destURL)
        } catch {
            transfer.closeAndRemoveTemp()
            throw FileDropError.ioFailed(error.localizedDescription)
        }
    }

    public func cancelTransfers(for sessionID: UUID) {
        let removed: [ActiveTransfer] = lock.withLock { map in
            let keys = map.keys.filter { $0.sessionID == sessionID }
            return keys.compactMap { map.removeValue(forKey: $0) }
        }
        for transfer in removed {
            transfer.closeAndRemoveTemp()
        }
    }

    public func cancelAll() {
        let all: [ActiveTransfer] = lock.withLock { map in
            let values = Array(map.values)
            map.removeAll()
            return values
        }
        for transfer in all {
            transfer.closeAndRemoveTemp()
        }
    }
}
