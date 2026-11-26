import Foundation

public enum ReviewStoreError: LocalizedError, Equatable {
    /// The decisions file exists but cannot be read; it was copied to `backupPath` first.
    case damaged(backupPath: String)
    case newerSchema(found: Int)

    public var errorDescription: String? {
        switch self {
        case let .damaged(backupPath): "The review decisions file is damaged; a copy was saved as \(backupPath)."
        case let .newerSchema(found): "The review decisions file was written by a newer version (schema \(found))."
        }
    }
}

public protocol ReviewStoring: Sendable {
    /// Missing file → `[:]`. Damaged or newer file → throws; never returns an empty set for it.
    func load() throws -> [ReviewKey: ReviewDecision]
    func save(_ decisions: [ReviewKey: ReviewDecision]) throws
}

/// `<app root>/Review/review-decisions.json`, written atomically.
public struct ReviewStore: ReviewStoring {
    public static let folderName = "Review"
    public static let fileName = "review-decisions.json"
    static let currentSchemaVersion = 1

    private struct File: Codable {
        var schemaVersion: Int
        var decisions: [String: ReviewDecision]
    }

    public let fileURL: URL
    private let clock: @Sendable () -> Date

    public init(fileURL: URL, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.fileURL = fileURL
        self.clock = clock
    }

    public init(appRoot: URL) {
        self.init(fileURL: appRoot.appendingPathComponent(Self.folderName, isDirectory: true)
            .appendingPathComponent(Self.fileName))
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public func load() throws -> [ReviewKey: ReviewDecision] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [:] }
        let data = try Data(contentsOf: fileURL)
        let file: File
        do {
            struct VersionProbe: Decodable { let schemaVersion: Int }
            let version = try JSONDecoder().decode(VersionProbe.self, from: data).schemaVersion
            guard version <= Self.currentSchemaVersion else { throw ReviewStoreError.newerSchema(found: version) }
            file = try Self.decoder.decode(File.self, from: data)
            guard file.decisions.keys.allSatisfy({ ReviewKey(storageKey: $0) != nil }) else { throw CocoaError(.coderReadCorrupt) }
        } catch let error as ReviewStoreError {
            throw error
        } catch {
            throw ReviewStoreError.damaged(backupPath: try backUp().path)
        }
        return Dictionary(uniqueKeysWithValues: file.decisions.compactMap { key, value in
            ReviewKey(storageKey: key).map { ($0, value) }
        })
    }

    public func save(_ decisions: [ReviewKey: ReviewDecision]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let file = File(schemaVersion: Self.currentSchemaVersion,
                        decisions: Dictionary(uniqueKeysWithValues: decisions.map { ($0.key.storageKey, $0.value) }))
        try encoder.encode(file).write(to: fileURL, options: .atomic)
    }

    /// Copies (never moves) the damaged file to `review-decisions.corrupt-<yyyyMMdd-HHmmss>[-n].json`.
    private func backUp() throws -> URL {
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
