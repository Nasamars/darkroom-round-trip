import Foundation
import RoundTripKit

public enum TaskShareError: LocalizedError, Equatable {
    case nothingToShare(TaskShareSummary.EmptyReason)
    case unknownPhoto(String)
    case damaged(backupPath: String)
    case newerSchema(found: Int)

    public var errorDescription: String? {
        switch self {
        case .nothingToShare(.noShareablePhotos): "No photo is marked “friends / group” or “scenery / still life”; no package was created."
        case .nothingToShare(.noOutputs): "The shareable photos have no chosen output; no package was created."
        case let .unknownPhoto(name): "This task has no photo named \(name)."
        case let .damaged(backupPath): "The share record is damaged; a copy was saved as \(backupPath). It is not overwritten."
        case let .newerSchema(found): "The share record was written by a newer version (schema \(found))."
        }
    }
}

/// `<task>/Share/share-review.json`: one record per photo. Absent fields mean automatic,
/// so a manual single choice stays single after a relaunch.
public struct TaskShareStore: Sendable {
    public static let folder = "Share"
    public static let fileName = "share-review.json"
    static let currentSchemaVersion = 1

    private struct File: Codable { var schemaVersion: Int; var records: [String: ShareRecord] }

    public let fileURL: URL
    private let clock: @Sendable () -> Date

    public init(packageRoot: URL, clock: @escaping @Sendable () -> Date = { Date() }) {
        fileURL = packageRoot.appendingPathComponent(Self.folder, isDirectory: true).appendingPathComponent(Self.fileName)
        self.clock = clock
    }

    public func load() throws -> [String: ShareRecord] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [:] }
        let data = try Data(contentsOf: fileURL)
        do {
            struct Probe: Decodable { let schemaVersion: Int }
            let version = try JSONDecoder().decode(Probe.self, from: data).schemaVersion
            guard version <= Self.currentSchemaVersion else { throw TaskShareError.newerSchema(found: version) }
            return try JSONDecoder().decode(File.self, from: data).records
        } catch let error as TaskShareError {
            throw error
        } catch {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let backup = fileURL.deletingLastPathComponent().appendingPathComponent("share-review.corrupt-\(formatter.string(from: clock())).json")
            if !FileManager.default.fileExists(atPath: backup.path) { try FileManager.default.copyItem(at: fileURL, to: backup) }
            throw TaskShareError.damaged(backupPath: backup.path)
        }
    }

    public func save(_ records: [String: ShareRecord]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(File(schemaVersion: Self.currentSchemaVersion, records: records)).write(to: fileURL, options: .atomic)
    }
}

public struct TaskShareSnapshot: Equatable, Sendable {
    public let packageRoot: URL
    public let items: [TaskShareItem]
    public var summary: TaskShareSummary { TaskShareSummary(items: items) }
}

/// `share-manifest.json` inside a generated share package.
public struct TaskShareManifest: Codable, Equatable, Sendable {
    public struct File: Codable, Equatable, Sendable {
        public let packagedName: String
        /// The original photo.
        public let originalPath: String
        public let scope: ShareScope
        public let engine: DarkroomEngine
        public let version: Int
        /// Source sample, relative to the task package root.
        public let sourcePath: String
        /// Copy, relative to the share package folder.
        public let copiedPath: String
        public let size: Int64
        public let sha256: String
        public let selection: ShareOutputSource
    }

    public let schemaVersion: Int
    public let packageName: String
    public let createdAt: Date
    public let photoCount: Int
    public let fileCount: Int
    public let excludedPending: Int
    public let excludedPrivate: Int
    public let excludedMissingOutputs: Int
    public let files: [File]
}

public struct TaskShareResult: Equatable, Sendable {
    public let folder: URL
    public let manifest: TaskShareManifest
}

public protocol TaskSharing: Sendable {
    func load(packageRoot: URL) throws -> TaskShareSnapshot
    func setScope(packageRoot: URL, packagedName: String, scope: ShareScope) throws -> TaskShareSnapshot
    func toggleOutput(packageRoot: URL, packagedName: String, relativePath: String) throws -> TaskShareSnapshot
    func resetOutputs(packageRoot: URL, packagedName: String) throws -> TaskShareSnapshot
    func build(packageRoot: URL) throws -> TaskShareResult
}

/// Share page of a task package (step 15) using the two-engine review (step 21).
///
/// Candidates are every sample of every version in both engines; satisfied versions come
/// from `dual-review.json`. Packages go to `<task>/Share/Packages/分享包_<yyyyMMdd-HHmmss>/`,
/// files under `Photos/<Engine>/<vNNN>/`. Built in a hidden staging folder and published with
/// one move; on failure only the staging folder is removed. Existing packages are never touched.
public struct TaskShareService: TaskSharing {
    public typealias Copier = @Sendable (URL, URL) throws -> Void
    public static let packagesFolder = "Share/Packages"

    private let clock: @Sendable () -> Date
    private let copier: Copier
    private let timeZone: TimeZone

    public init(clock: @escaping @Sendable () -> Date = { Date() },
                copier: @escaping Copier = { try FileManager.default.copyItem(at: $0, to: $1) },
                timeZone: TimeZone = .current) {
        self.clock = clock
        self.copier = copier
        self.timeZone = timeZone
    }

    public func load(packageRoot: URL) throws -> TaskShareSnapshot {
        try snapshot(packageRoot, records: TaskShareStore(packageRoot: packageRoot, clock: clock).load())
    }

    public func setScope(packageRoot: URL, packagedName: String, scope: ShareScope) throws -> TaskShareSnapshot {
        try update(packageRoot, packagedName) { record, _ in record.manualScope = scope }
    }

    public func toggleOutput(packageRoot: URL, packagedName: String, relativePath: String) throws -> TaskShareSnapshot {
        try update(packageRoot, packagedName) { record, item in
            guard item.candidates.contains(where: { $0.relativePath == relativePath }) else { return }
            record.manualOutputs = ShareSelectionRules.toggled(relativePath, current: item.outputs)
        }
    }

    /// Back to the automatic choice (satisfied versions, else the default).
    public func resetOutputs(packageRoot: URL, packagedName: String) throws -> TaskShareSnapshot {
        try update(packageRoot, packagedName) { record, _ in record.manualOutputs = nil }
    }

    public func build(packageRoot: URL) throws -> TaskShareResult {
        let fileManager = FileManager.default
        let current = try load(packageRoot: packageRoot)
        let summary = current.summary
        if let reason = summary.emptyReason { throw TaskShareError.nothingToShare(reason) }

        let packages = packageRoot.appendingPathComponent(Self.packagesFolder, isDirectory: true)
        try fileManager.createDirectory(at: packages, withIntermediateDirectories: true)
        let name = uniquePackageName(in: packages)
        let staging = packages.appendingPathComponent(".building_\(name)", isDirectory: true)
        try? fileManager.removeItem(at: staging)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        var published = false
        defer { if !published { try? fileManager.removeItem(at: staging) } }

        var files: [TaskShareManifest.File] = []
        for item in current.items where item.isIncluded {
            for output in item.outputs {
                let source = packageRoot.appendingPathComponent(output.relativePath)
                let folder = "Photos/\(output.engine.folderName)/\(DualReviewLogic.versionName(output.version))"
                let taken = Set(files.filter { $0.copiedPath.hasPrefix(folder + "/") }.map { URL(fileURLWithPath: $0.copiedPath).lastPathComponent.lowercased() })
                var fileName = source.lastPathComponent, counter = 2
                while taken.contains(fileName.lowercased()) {
                    fileName = "\(source.deletingPathExtension().lastPathComponent)-\(counter).\(source.pathExtension)"
                    counter += 1
                }
                let copiedPath = "\(folder)/\(fileName)"
                let target = staging.appendingPathComponent(copiedPath)
                try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                let expected = try FileFingerprinter.fingerprint(of: source)
                try copier(source, target)
                let copied = try FileFingerprinter.fingerprint(of: target)
                guard copied.hasSameContent(as: expected) else { throw ExportError.contentMismatch }
                files.append(.init(packagedName: item.packagedName, originalPath: item.originalPath, scope: item.scope,
                                   engine: output.engine, version: output.version, sourcePath: output.relativePath,
                                   copiedPath: copiedPath, size: copied.size, sha256: copied.sha256, selection: item.source))
            }
        }
        let manifest = TaskShareManifest(
            schemaVersion: 1, packageName: name, createdAt: clock(), photoCount: summary.photos, fileCount: files.count,
            excludedPending: summary.pending, excludedPrivate: summary.privateOnly,
            excludedMissingOutputs: summary.missingOutputs, files: files
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: staging.appendingPathComponent("share-manifest.json"), options: .atomic)
        let folder = packages.appendingPathComponent(name, isDirectory: true)
        try fileManager.moveItem(at: staging, to: folder)
        published = true
        return TaskShareResult(folder: folder, manifest: manifest)
    }

    // MARK: Helpers

    private func update(_ root: URL, _ name: String, _ change: (inout ShareRecord, TaskShareItem) -> Void) throws -> TaskShareSnapshot {
        let store = TaskShareStore(packageRoot: root, clock: clock)
        var records = try store.load()
        guard let item = try snapshot(root, records: records).items.first(where: { $0.packagedName == name }) else {
            throw TaskShareError.unknownPhoto(name)
        }
        var record = records[name] ?? ShareRecord()
        change(&record, item)
        records[name] = record
        try store.save(records)
        return try snapshot(root, records: records)
    }

    private func snapshot(_ root: URL, records: [String: ShareRecord]) throws -> TaskShareSnapshot {
        let review = try DualReviewService(clock: clock).load(packageRoot: root)
        let manifest = try TaskPackageVerifier.readManifest(in: root.appendingPathComponent(DarkroomEngine.lightroom.folderName))
        let labels = Dictionary(manifest.entries.map { (URL(fileURLWithPath: $0.copyPath).lastPathComponent, $0.label) }) { first, _ in first }
        let items = review.items.map { photo -> TaskShareItem in
            var candidates: [ShareOutputCandidate] = []
            var satisfied: [ShareOutputCandidate] = []
            for engine in DarkroomEngine.allCases {
                let side = photo.side(engine)
                for version in 1...side.track.currentVersion {
                    let folder = DualReviewLogic.versionFolder(engine: engine, version: version)
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(folder).path)) ?? []
                    if let match = DualReviewLogic.sampleMatch(packagedName: photo.packagedName, candidates: names) {
                        candidates.append(ShareOutputCandidate(engine: engine, version: version, relativePath: "\(folder)/\(match)"))
                    }
                }
                if let decision = side.track.currentDecision, decision.verdict == .satisfied, let path = decision.samplePath,
                   let candidate = candidates.first(where: { $0.relativePath == path }) {
                    satisfied.append(candidate)
                }
            }
            let record = records[photo.packagedName]
            let resolved = ShareSelectionRules.resolve(record: record, candidates: candidates, satisfied: satisfied)
            let label = labels[photo.packagedName] ?? nil
            return TaskShareItem(packagedName: photo.packagedName, originalPath: photo.originalPath,
                                 scope: record?.manualScope ?? ShareScope.automatic(for: label),
                                 scopeIsManual: record?.manualScope != nil,
                                 candidates: ShareSelectionRules.sorted(candidates), outputs: resolved.outputs, source: resolved.source)
        }
        return TaskShareSnapshot(packageRoot: root, items: items)
    }

    /// `分享包_<yyyyMMdd-HHmmss>`, with `-2`, `-3` … if that name is taken.
    private func uniquePackageName(in folder: URL) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = "分享包_\(formatter.string(from: clock()))"
        var name = base, counter = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) {
            name = "\(base)-\(counter)"
            counter += 1
        }
        return name
    }
}
