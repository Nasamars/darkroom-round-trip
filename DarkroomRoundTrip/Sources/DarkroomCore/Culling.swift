import Foundation

/// A culling decision: keep (P), alternate (A), reject (X).
/// The fourth state, undecided (U), is the absence of a mark.
public enum CullMark: String, Codable, Equatable, Sendable, CaseIterable {
    case keep
    case alternate
    case reject
}

/// Filmstrip filter: everything, or one of the four states.
public enum CullFilter: String, Equatable, Sendable, CaseIterable {
    case all
    case keep
    case alternate
    case reject
    case undecided

    public func includes(_ mark: CullMark?) -> Bool {
        switch self {
        case .all: true
        case .keep: mark == .keep
        case .alternate: mark == .alternate
        case .reject: mark == .reject
        case .undecided: mark == nil
        }
    }
}

/// Four-state counts over the photos of the open folder.
public struct CullProgress: Equatable, Sendable {
    public let total: Int
    public let kept: Int
    public let alternates: Int
    public let rejected: Int
    public let undecided: Int
    /// Photos with any mark (keep, alternate or reject).
    public var rated: Int { kept + alternates + rejected }

    public init(images: [URL], marks: [String: CullMark]) {
        let values = images.map { marks[CullKey.of($0)] }
        total = images.count
        kept = values.filter { $0 == .keep }.count
        alternates = values.filter { $0 == .alternate }.count
        rejected = values.filter { $0 == .reject }.count
        undecided = values.filter { $0 == nil }.count
    }

    public func count(for filter: CullFilter) -> Int {
        switch filter {
        case .all: total
        case .keep: kept
        case .alternate: alternates
        case .reject: rejected
        case .undecided: undecided
        }
    }
}

/// Marks are keyed by the photo's persistence path: in form B the standardized
/// absolute path of the original, the same key the round-trip sessions use.
public enum CullKey {
    public static func of(_ url: URL) -> String { url.standardizedFileURL.path }
}

/// On-disk format of `Culling/marks.json`.
/// Schema 1: keep / reject. Schema 2 adds `alternate`; schema-1 files are still read,
/// and a build that only knows schema 1 refuses schema-2 files as "newer" instead of
/// treating an unknown `alternate` value as damage.
struct CullMarksFile: Codable, Equatable {
    static let currentSchemaVersion = 2
    var schemaVersion: Int
    var marks: [String: CullMark]
}

public enum CullStoreError: LocalizedError, Equatable {
    /// The marks file exists but cannot be read. It was copied to `backupPath` first.
    case damaged(backupPath: String)
    case newerSchema(found: Int)

    public var errorDescription: String? {
        switch self {
        case let .damaged(backupPath): "The culling marks file is damaged; a copy was saved as \(backupPath)."
        case let .newerSchema(found): "The culling marks file was written by a newer version (schema \(found))."
        }
    }
}

public protocol CullStoring: Sendable {
    /// Missing file → `[:]`. Damaged or newer file → throws; never returns an empty set for it.
    func load() throws -> [String: CullMark]
    func save(_ marks: [String: CullMark]) throws
}

/// JSON file in the app's storage, written atomically.
public struct CullStore: CullStoring {
    public static let folderName = "Culling"
    public static let fileName = "marks.json"

    public let fileURL: URL
    private let clock: @Sendable () -> Date

    public init(fileURL: URL, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.fileURL = fileURL
        self.clock = clock
    }

    /// `<app root>/Culling/marks.json`, next to (not inside) the `RoundTrip/` sessions.
    public init(appRoot: URL) {
        self.init(fileURL: appRoot
            .appendingPathComponent(Self.folderName, isDirectory: true)
            .appendingPathComponent(Self.fileName))
    }

    public func load() throws -> [String: CullMark] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [:] }
        let data = try Data(contentsOf: fileURL)
        let file: CullMarksFile
        do {
            struct VersionProbe: Decodable { let schemaVersion: Int }
            let version = try JSONDecoder().decode(VersionProbe.self, from: data).schemaVersion
            guard version <= CullMarksFile.currentSchemaVersion else { throw CullStoreError.newerSchema(found: version) }
            file = try JSONDecoder().decode(CullMarksFile.self, from: data)
        } catch let error as CullStoreError {
            throw error
        } catch {
            throw CullStoreError.damaged(backupPath: try backUpDamagedFile().path)
        }
        return file.marks
    }

    public func save(_ marks: [String: CullMark]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(CullMarksFile(schemaVersion: CullMarksFile.currentSchemaVersion, marks: marks))
        try data.write(to: fileURL, options: .atomic)
    }

    /// Copies (never moves) the damaged file to `marks.corrupt-<yyyyMMdd-HHmmss>[-n].json`.
    private func backUpDamagedFile() throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let folder = fileURL.deletingLastPathComponent()
        let stem = fileURL.deletingPathExtension().lastPathComponent
        let stamp = formatter.string(from: clock())
        var candidate = folder.appendingPathComponent("\(stem).corrupt-\(stamp).json")
        var attempt = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(stem).corrupt-\(stamp)-\(attempt).json")
            attempt += 1
        }
        try FileManager.default.copyItem(at: fileURL, to: candidate)
        return candidate
    }
}
