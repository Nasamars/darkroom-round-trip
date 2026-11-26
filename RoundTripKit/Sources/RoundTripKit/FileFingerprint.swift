import CryptoKit
import Foundation

/// Cheap file metadata, read with a single `stat`-level call. Used to notice that
/// something may have changed before paying for a content hash.
public struct FileMetadata: Codable, Equatable, Sendable {
    public let size: Int64
    public let modifiedAt: Date
    /// File system object number. Changes when an editor saves by atomic replace.
    public let inode: UInt64?

    public init(size: Int64, modifiedAt: Date, inode: UInt64? = nil) {
        self.size = size
        self.modifiedAt = modifiedAt
        self.inode = inode
    }
}

/// Content-level identity of a file: SHA-256 plus the metadata it was taken with.
public struct FileFingerprint: Codable, Equatable, Sendable {
    public let size: Int64
    public let modifiedAt: Date
    public let inode: UInt64?
    /// Lowercase hex SHA-256 of the file contents.
    public let sha256: String

    public init(size: Int64, modifiedAt: Date, inode: UInt64? = nil, sha256: String) {
        self.size = size
        self.modifiedAt = modifiedAt
        self.inode = inode
        self.sha256 = sha256
    }

    public var metadata: FileMetadata {
        FileMetadata(size: size, modifiedAt: modifiedAt, inode: inode)
    }

    /// True when the bytes are the same, regardless of timestamps or inode.
    public func hasSameContent(as other: FileFingerprint) -> Bool {
        size == other.size && sha256 == other.sha256
    }
}

/// Reads metadata and fingerprints from disk. Blocking: call it off the main thread.
public enum FileFingerprinter {
    public static let chunkSize = 1 << 20

    public static func metadata(of url: URL) throws -> FileMetadata {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = (attributes[.size] as? NSNumber)?.int64Value,
              let modifiedAt = attributes[.modificationDate] as? Date else {
            throw FingerprintError.unreadableAttributes(url)
        }
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        return FileMetadata(size: size, modifiedAt: modifiedAt, inode: inode)
    }

    public static func fingerprint(of url: URL) throws -> FileFingerprint {
        let before = try metadata(of: url)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return FileFingerprint(
            size: before.size,
            modifiedAt: before.modifiedAt,
            inode: before.inode,
            sha256: hexString(hasher.finalize())
        )
    }

    public static func sha256Hex(_ data: Data) -> String {
        hexString(SHA256.hash(data: data))
    }

    private static func hexString<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

public enum FingerprintError: LocalizedError, Equatable {
    case unreadableAttributes(URL)

    public var errorDescription: String? {
        switch self {
        case let .unreadableAttributes(url):
            "Cannot read file attributes: \(url.path)"
        }
    }
}

/// One metadata observation of a file at a point in time. `metadata == nil` means
/// the file did not exist when sampled (for example during an atomic replace).
public struct FileSample: Equatable, Sendable {
    public let metadata: FileMetadata?
    public let takenAt: Date

    public init(metadata: FileMetadata?, takenAt: Date) {
        self.metadata = metadata
        self.takenAt = takenAt
    }
}

public enum StabilityVerdict: Equatable, Sendable {
    /// Fewer than two samples, or two identical samples taken closer than the window.
    case needsMoreSamples
    /// The two latest samples differ: the file is still being written.
    case changing
    /// The latest sample shows no file.
    case missing
    /// The two latest samples are identical and at least `window` apart.
    case stable(FileMetadata)
}

/// Pure decision of whether a file has finished being written.
/// Editors write large TIFFs in chunks, so a file counts as finished only when two
/// consecutive samples agree and are at least `window` seconds apart.
public enum StabilityWindow {
    public static let defaultWindow: TimeInterval = 0.5

    public static func evaluate(
        _ samples: [FileSample],
        window: TimeInterval = defaultWindow
    ) -> StabilityVerdict {
        guard let last = samples.last else { return .needsMoreSamples }
        guard let lastMetadata = last.metadata else { return .missing }
        guard samples.count >= 2 else { return .needsMoreSamples }
        let previous = samples[samples.count - 2]
        guard previous.metadata == lastMetadata else { return .changing }
        guard last.takenAt.timeIntervalSince(previous.takenAt) >= window else {
            return .needsMoreSamples
        }
        return .stable(lastMetadata)
    }
}
