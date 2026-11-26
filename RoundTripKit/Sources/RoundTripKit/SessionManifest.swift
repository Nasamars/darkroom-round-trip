import Foundation

/// Contents of `.roundtrip-session.json`, stored inside the session directory.
///
/// The manifest is a cache: revision state can always be re-derived from disk by
/// comparing the working copy's hash with `lastAccepted.sha256`. Every key is written
/// explicitly (optional values as `null`), so startup reconciliation can tell
/// "field missing" (older or damaged file) from "field empty".
public struct SessionManifest: Codable, Equatable, Sendable {
    public static let fileName = ".roundtrip-session.json"
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public let sessionID: String
    /// Session key supplied by the host (form B: the standardized source path).
    public let persistencePath: String
    /// Absolute path of the original at session creation. Read-only for RoundTripKit.
    public let sourcePath: String
    /// Fingerprint of the original at session creation, for "original unchanged" checks.
    public let sourceFingerprint: FileFingerprint
    /// Filename of the working copy inside the session directory.
    public let workingCopyName: String
    /// Kind of original (RAW, HEIC, directly editable). `nil` in manifests written before step 4.
    public let sourceKind: SourceKind?
    /// How the working copy was produced. `nil` in manifests written before step 4.
    public let workingCopyPlan: WorkingCopyPlan?
    public let editorID: String?
    public let createdAt: Date
    /// Fingerprint of the working copy right after it was created.
    public let baseline: FileFingerprint
    /// Last accepted state of the working copy; a new revision needs a different hash.
    public var lastAccepted: FileFingerprint
    public var editRevision: Int
    public var lastChangeAt: Date?
    public var lastSourceCheckAt: Date?
    /// Editing requirements written by the user for this photo; copied into the
    /// `处理要求.txt` companion file on export. `nil` when none were given.
    public var processingRequirements: String?
    /// Final path of the last completed export.
    public var exportDestination: String?
    /// Every completed export, oldest first.
    public var exports: [ExportRecord]
    /// Every reclaimed edit of the working copy, oldest first (`revisions.count == editRevision`).
    public var revisions: [RevisionRecord]
    /// Hidden partial file of an export in progress; removed at next launch if present.
    public var pendingExport: String?
    public var isClosed: Bool

    /// Keys that startup reconciliation requires to be present in the JSON object.
    public static let reconciliationKeys: [String] = CodingKeys.allCases.map(\.rawValue)

    public init(
        sessionID: String,
        persistencePath: String,
        sourcePath: String,
        sourceFingerprint: FileFingerprint,
        workingCopyName: String,
        editorID: String?,
        createdAt: Date,
        baseline: FileFingerprint,
        processingRequirements: String? = nil,
        sourceKind: SourceKind? = nil,
        workingCopyPlan: WorkingCopyPlan? = nil,
        schemaVersion: Int = SessionManifest.currentSchemaVersion
    ) {
        self.sourceKind = sourceKind
        self.workingCopyPlan = workingCopyPlan
        self.processingRequirements = processingRequirements
        self.exports = []
        self.revisions = []
        self.schemaVersion = schemaVersion
        self.sessionID = sessionID
        self.persistencePath = persistencePath
        self.sourcePath = sourcePath
        self.sourceFingerprint = sourceFingerprint
        self.workingCopyName = workingCopyName
        self.editorID = editorID
        self.createdAt = createdAt
        self.baseline = baseline
        self.lastAccepted = baseline
        self.editRevision = 0
        self.lastChangeAt = nil
        self.lastSourceCheckAt = nil
        self.exportDestination = nil
        self.pendingExport = nil
        self.isClosed = false
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case schemaVersion, sessionID, persistencePath, sourcePath, sourceFingerprint
        case workingCopyName, sourceKind, workingCopyPlan, editorID, createdAt, baseline, lastAccepted, editRevision
        case lastChangeAt, lastSourceCheckAt, processingRequirements
        case exportDestination, exports, revisions, pendingExport, isClosed
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        sessionID = try container.decode(String.self, forKey: .sessionID)
        persistencePath = try container.decode(String.self, forKey: .persistencePath)
        sourcePath = try container.decode(String.self, forKey: .sourcePath)
        sourceFingerprint = try container.decode(FileFingerprint.self, forKey: .sourceFingerprint)
        workingCopyName = try container.decode(String.self, forKey: .workingCopyName)
        sourceKind = try container.decodeIfPresent(SourceKind.self, forKey: .sourceKind)
        workingCopyPlan = try container.decodeIfPresent(WorkingCopyPlan.self, forKey: .workingCopyPlan)
        editorID = try container.decodeIfPresent(String.self, forKey: .editorID)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        baseline = try container.decode(FileFingerprint.self, forKey: .baseline)
        lastAccepted = try container.decode(FileFingerprint.self, forKey: .lastAccepted)
        editRevision = try container.decode(Int.self, forKey: .editRevision)
        lastChangeAt = try container.decodeIfPresent(Date.self, forKey: .lastChangeAt)
        lastSourceCheckAt = try container.decodeIfPresent(Date.self, forKey: .lastSourceCheckAt)
        processingRequirements = try container.decodeIfPresent(String.self, forKey: .processingRequirements)
        exportDestination = try container.decodeIfPresent(String.self, forKey: .exportDestination)
        exports = try container.decodeIfPresent([ExportRecord].self, forKey: .exports) ?? []
        revisions = try container.decodeIfPresent([RevisionRecord].self, forKey: .revisions) ?? []
        pendingExport = try container.decodeIfPresent(String.self, forKey: .pendingExport)
        isClosed = try container.decode(Bool.self, forKey: .isClosed)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(sessionID, forKey: .sessionID)
        try container.encode(persistencePath, forKey: .persistencePath)
        try container.encode(sourcePath, forKey: .sourcePath)
        try container.encode(sourceFingerprint, forKey: .sourceFingerprint)
        try container.encode(workingCopyName, forKey: .workingCopyName)
        try container.encode(sourceKind, forKey: .sourceKind)
        try container.encode(workingCopyPlan, forKey: .workingCopyPlan)
        try container.encode(editorID, forKey: .editorID)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(baseline, forKey: .baseline)
        try container.encode(lastAccepted, forKey: .lastAccepted)
        try container.encode(editRevision, forKey: .editRevision)
        try container.encode(lastChangeAt, forKey: .lastChangeAt)
        try container.encode(lastSourceCheckAt, forKey: .lastSourceCheckAt)
        try container.encode(processingRequirements, forKey: .processingRequirements)
        try container.encode(exportDestination, forKey: .exportDestination)
        try container.encode(exports, forKey: .exports)
        try container.encode(revisions, forKey: .revisions)
        try container.encode(pendingExport, forKey: .pendingExport)
        try container.encode(isClosed, forKey: .isClosed)
    }
}

/// One reclaimed (accepted) edit of the working copy.
public struct RevisionRecord: Codable, Equatable, Sendable {
    /// 1-based revision number.
    public let revision: Int
    /// Fingerprint of the edited working copy at reclaim time.
    public let fingerprint: FileFingerprint
    public let size: Int64
    public let reclaimedAt: Date
    /// When the original was re-verified unchanged, immediately before this record was written.
    public let sourceVerifiedAt: Date

    public init(revision: Int, fingerprint: FileFingerprint, reclaimedAt: Date, sourceVerifiedAt: Date) {
        self.revision = revision
        self.fingerprint = fingerprint
        self.size = fingerprint.size
        self.reclaimedAt = reclaimedAt
        self.sourceVerifiedAt = sourceVerifiedAt
    }
}

/// One completed export of the working copy.
public struct ExportRecord: Codable, Equatable, Sendable {
    public let exportedAt: Date
    /// Final path of the exported image.
    public let destinationPath: String
    /// Fingerprint of the exported file, verified equal in content to the working copy.
    public let fingerprint: FileFingerprint
    /// Path of the `处理要求.txt` companion written next to it.
    public let requirementsPath: String
    /// Working-copy revision that was exported.
    public let revision: Int

    public init(exportedAt: Date, destinationPath: String, fingerprint: FileFingerprint, requirementsPath: String, revision: Int) {
        self.exportedAt = exportedAt
        self.destinationPath = destinationPath
        self.fingerprint = fingerprint
        self.requirementsPath = requirementsPath
        self.revision = revision
    }
}

public enum SessionManifestError: LocalizedError, Equatable {
    case newerSchema(found: Int, supported: Int)

    public var errorDescription: String? {
        switch self {
        case let .newerSchema(found, supported):
            "Session manifest schema \(found) is newer than supported \(supported); opened read-only."
        }
    }
}

/// Reads and atomically writes manifests. Blocking: call it off the main thread.
public enum SessionManifestStore {
    public static func url(in sessionDirectory: URL) -> URL {
        sessionDirectory.appendingPathComponent(SessionManifest.fileName)
    }

    /// Atomic write (temporary file + rename). Refuses to write a manifest whose
    /// schema is newer than this build supports, so an older app never downgrades it.
    public static func write(_ manifest: SessionManifest, to sessionDirectory: URL) throws {
        guard manifest.schemaVersion <= SessionManifest.currentSchemaVersion else {
            throw SessionManifestError.newerSchema(
                found: manifest.schemaVersion,
                supported: SessionManifest.currentSchemaVersion
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(manifest)
        try data.write(to: url(in: sessionDirectory), options: .atomic)
    }

    /// Decodes the manifest. Throws `SessionManifestError.newerSchema` for future
    /// schemas and the underlying decoding error for damaged files; the caller decides
    /// whether to rebuild (never deletes anything here).
    public static func read(from sessionDirectory: URL) throws -> SessionManifest {
        let data = try Data(contentsOf: url(in: sessionDirectory))
        struct VersionProbe: Decodable { let schemaVersion: Int }
        let version = try JSONDecoder().decode(VersionProbe.self, from: data).schemaVersion
        guard version <= SessionManifest.currentSchemaVersion else {
            throw SessionManifestError.newerSchema(
                found: version,
                supported: SessionManifest.currentSchemaVersion
            )
        }
        return try JSONDecoder().decode(SessionManifest.self, from: data)
    }

    /// Reconciliation keys absent from a manifest file's top-level JSON object.
    /// An empty result means the file carries every field reconciliation needs.
    public static func missingReconciliationKeys(in data: Data) throws -> [String] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return SessionManifest.reconciliationKeys
        }
        return SessionManifest.reconciliationKeys.filter { object[$0] == nil }
    }
}
