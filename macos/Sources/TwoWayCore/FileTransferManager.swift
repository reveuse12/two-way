import Foundation
import CryptoKit
import Darwin

public struct PendingIncomingTransfer: Identifiable, Sendable {
    public var id: String { offer.transferId }
    public let offer: FileOfferPayload
    public let requiresConfirmation: Bool
}

public enum FileTransferError: Error, LocalizedError {
    case hashMismatch(expected: String, actual: String)
    case sizeMismatch(expected: UInt64, actual: UInt64)
    case invalidFileName

    public var errorDescription: String? {
        switch self {
        case .hashMismatch(let expected, let actual):
            return "SHA-256 mismatch (expected \(expected), got \(actual))"
        case .sizeMismatch(let expected, let actual):
            return "File size mismatch (expected \(expected), got \(actual))"
        case .invalidFileName:
            return "Invalid file name"
        }
    }
}

public enum FileGuard {
    public static let guardedExtensions: Set<String> = [
        "app", "dmg", "pkg", "sh", "command", "zip", "scpt", "workflow", "mpkg", "tool"
    ]

    public static func requiresExecutableConfirmation(fileName: String) -> Bool {
        let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        return guardedExtensions.contains(ext)
    }

    public static func sanitizedFileName(_ raw: String) throws -> String {
        let base = URL(fileURLWithPath: raw).lastPathComponent
        guard !base.isEmpty, base != ".", base != ".." else {
            throw FileTransferError.invalidFileName
        }
        return base
    }

    public static func applyQuarantine(to url: URL) {
        let value = "0081;\(String(format: "%08x", Int(Date().timeIntervalSince1970)));TwoWay;"
        _ = value.withCString { cStr in
            setxattr(url.path, "com.apple.quarantine", cStr, strlen(cStr), 0, 0)
        }
    }
}

public final class IncomingFileWriter: @unchecked Sendable {
    public let offer: FileOfferPayload
    public let destinationDir: URL
    private let tempURL: URL
    private var fileHandle: FileHandle?
    private var hasher = SHA256()
    private var bytesWritten: UInt64 = 0

    public init(offer: FileOfferPayload, destinationDir: URL? = nil) throws {
        self.offer = offer
        let defaultDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
            .appendingPathComponent("TwoWay", isDirectory: true)
        self.destinationDir = destinationDir ?? defaultDir
        try FileManager.default.createDirectory(at: self.destinationDir, withIntermediateDirectories: true)

        self.tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("twoway-\(offer.transferId).part")
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        self.fileHandle = try FileHandle(forWritingTo: tempURL)
    }

    public func appendChunk(_ data: Data) throws {
        try fileHandle?.write(contentsOf: data)
        hasher.update(data: data)
        bytesWritten += UInt64(data.count)
    }

    public func finalize() throws -> URL {
        try fileHandle?.close()
        fileHandle = nil

        guard bytesWritten == offer.fileSize else {
            try? FileManager.default.removeItem(at: tempURL)
            throw FileTransferError.sizeMismatch(expected: offer.fileSize, actual: bytesWritten)
        }

        let actualHash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard actualHash.lowercased() == offer.sha256Hash.lowercased() else {
            try? FileManager.default.removeItem(at: tempURL)
            throw FileTransferError.hashMismatch(expected: offer.sha256Hash, actual: actualHash)
        }

        let cleanName = try FileGuard.sanitizedFileName(offer.fileName)
        let targetURL = uniqueDestinationURL(for: cleanName)
        try FileManager.default.moveItem(at: tempURL, to: targetURL)
        FileGuard.applyQuarantine(to: targetURL)
        return targetURL
    }

    public func abort() {
        try? fileHandle?.close()
        fileHandle = nil
        try? FileManager.default.removeItem(at: tempURL)
    }

    private func uniqueDestinationURL(for fileName: String) -> URL {
        let candidate = destinationDir.appendingPathComponent(fileName)
        if !FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        let stem = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        var index = 1
        while true {
            let numbered = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let next = destinationDir.appendingPathComponent(numbered)
            if !FileManager.default.fileExists(atPath: next.path) {
                return next
            }
            index += 1
        }
    }
}
