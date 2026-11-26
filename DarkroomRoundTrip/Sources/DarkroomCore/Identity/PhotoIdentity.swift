import Foundation
import RoundTripKit

/// Recognizes a photo by its content, so marks survive a renamed or moved folder (design
/// review item 3). Marks stay keyed by path (`CullKey`, `marks.json` unchanged); this is only
/// used to carry them over to the new path.
public enum PhotoIdentity {
    /// Bytes read from the start and from the end of the file.
    public static let sampleSize = 64 * 1024

    /// "<size>-<sha256 of first 64 KB + last 64 KB>". Cheap (≤ 128 KB read per photo) and,
    /// for camera files, unique in practice. `nil` when the file cannot be read.
    public static func quick(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        var sample = Data()
        try? handle.seek(toOffset: 0)
        sample.append((try? handle.read(upToCount: sampleSize)) ?? Data())
        if size > UInt64(sampleSize) {
            try? handle.seek(toOffset: size - UInt64(min(UInt64(sampleSize), size - UInt64(sampleSize))))
            sample.append((try? handle.readToEnd()) ?? Data())
        }
        return "\(size)-\(FileFingerprinter.sha256Hex(sample))"
    }
}

/// Pure: which old keys move to which new keys.
public enum PhotoRelink {
    /// - Parameters:
    ///   - current: photos of the open folder with their identity.
    ///   - known: keys that already carry a mark or a requirement.
    ///   - index: identity → the key it was last seen under.
    ///   - exists: whether a file is still at a path (a photo that is still there is never relinked).
    /// - Returns: `old key → new key`, for photos without any decision of their own.
    public static func plan(current: [(key: String, identity: String)], known: Set<String>, index: [String: String],
                            exists: (String) -> Bool) -> [String: String] {
        var moves: [String: String] = [:]
        for (key, identity) in current where !known.contains(key) {
            guard let old = index[identity], old != key, known.contains(old), moves[old] == nil, !exists(old) else { continue }
            moves[old] = key
        }
        return moves
    }
}

public protocol PhotoIndexStoring: Sendable {
    func load() throws -> [String: String]
    func save(_ index: [String: String]) throws
}

/// `<app root>/Culling/photo-index.json`: content identity → path key.
public struct PhotoIndexStore: PhotoIndexStoring {
    public static let fileName = "photo-index.json"
    public let fileURL: URL
    private let clock: @Sendable () -> Date

    public init(appRoot: URL, clock: @escaping @Sendable () -> Date = { Date() }) {
        fileURL = appRoot.appendingPathComponent(CullStore.folderName, isDirectory: true).appendingPathComponent(Self.fileName)
        self.clock = clock
    }

    private var file: TaskStateFile<[String: String]> { TaskStateFile(fileURL: fileURL, schemaVersion: 1, clock: clock) }
    public func load() throws -> [String: String] { try file.load() ?? [:] }
    public func save(_ index: [String: String]) throws { try file.save(index) }
}
