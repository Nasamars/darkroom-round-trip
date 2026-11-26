import Foundation

public enum DualReviewStoreError: LocalizedError, Equatable {
    case damaged(backupPath: String)
    case newerSchema(found: Int)

    public var errorDescription: String? {
        switch self {
        case let .damaged(backupPath): "The task's review file is damaged; a copy was saved as \(backupPath). It is not overwritten."
        case let .newerSchema(found): "The task's review file was written by a newer version (schema \(found))."
        }
    }
}

/// `<task>/Review/dual-review.json` (tasks from before step 24: `<task>/dual-review.json`):
/// one track per engine and photo. Atomic writes; a damaged
/// file is backed up and refused, never silently replaced.
public struct DualReviewStore: Sendable {
    public static let fileName = "dual-review.json"
    static let currentSchemaVersion = 1

    private struct File: Codable {
        var schemaVersion: Int
        var tracks: [String: DualReviewTrack]
    }

    public let fileURL: URL
    private let clock: @Sendable () -> Date

    public init(packageRoot: URL, clock: @escaping @Sendable () -> Date = { Date() }) {
        fileURL = Self.location(packageRoot)
        self.clock = clock
    }

    /// The `Review/` file, unless only an older task's root-level file exists.
    static func location(_ root: URL) -> URL {
        let fileManager = FileManager.default
        let current = root.appendingPathComponent(TaskDirectory.review, isDirectory: true).appendingPathComponent(fileName)
        let legacy = root.appendingPathComponent(fileName)
        if fileManager.fileExists(atPath: current.path) { return current }
        if fileManager.fileExists(atPath: legacy.path) { return legacy }
        var isDirectory: ObjCBool = false
        let hasReviewFolder = fileManager.fileExists(atPath: current.deletingLastPathComponent().path, isDirectory: &isDirectory)
            && isDirectory.boolValue
        return hasReviewFolder ? current : legacy
    }

    public static func key(_ engine: DarkroomEngine, _ packagedName: String) -> String { "\(engine.rawValue)|\(packagedName)" }

    public func load() throws -> [String: DualReviewTrack] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [:] }
        let data = try Data(contentsOf: fileURL)
        do {
            struct Probe: Decodable { let schemaVersion: Int }
            let version = try JSONDecoder().decode(Probe.self, from: data).schemaVersion
            guard version <= Self.currentSchemaVersion else { throw DualReviewStoreError.newerSchema(found: version) }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(File.self, from: data).tracks
        } catch let error as DualReviewStoreError {
            throw error
        } catch {
            throw DualReviewStoreError.damaged(backupPath: try backUp().path)
        }
    }

    public func save(_ tracks: [String: DualReviewTrack]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(File(schemaVersion: Self.currentSchemaVersion, tracks: tracks)).write(to: fileURL, options: .atomic)
    }

    private func backUp() throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let folder = fileURL.deletingLastPathComponent()
        let stamp = formatter.string(from: clock())
        var candidate = folder.appendingPathComponent("dual-review.corrupt-\(stamp).json")
        var attempt = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("dual-review.corrupt-\(stamp)-\(attempt).json")
            attempt += 1
        }
        try FileManager.default.copyItem(at: fileURL, to: candidate)
        return candidate
    }
}

/// What the UI shows for a task: every photo with both engines side by side.
public struct DualReviewSnapshot: Equatable, Sendable {
    public struct Side: Equatable, Sendable {
        public let engine: DarkroomEngine
        public let track: DualReviewTrack
        public let status: DualTrackStatus
        /// Sample of the **current** version only; `nil` when it is not there yet.
        public let sample: URL?
        /// Where the current version's sample is expected, relative to the package root.
        public let expectedFolder: String
        /// The sample reviewed in the previous version, kept as reference.
        public let previousSample: URL?
    }

    public struct Item: Equatable, Sendable, Identifiable {
        public let packagedName: String
        public let originalPath: String
        public let lightroom: Side
        public let captureOne: Side
        public var id: String { packagedName }

        public func side(_ engine: DarkroomEngine) -> Side { engine == .lightroom ? lightroom : captureOne }
        public var bothSatisfied: Bool { lightroom.status == .satisfied && captureOne.status == .satisfied }
    }

    public let packageRoot: URL
    public let items: [Item]

    public var taskStatus: DualTaskStatus {
        DualReviewLogic.taskStatus(items.flatMap { [$0.lightroom.status, $0.captureOne.status] })
    }

    public var progress: DualReviewProgress {
        DualReviewProgress(photos: items.count, bothSatisfied: items.filter(\.bothSatisfied).count,
                           lightroomSatisfied: items.filter { $0.lightroom.status == .satisfied }.count,
                           captureOneSatisfied: items.filter { $0.captureOne.status == .satisfied }.count)
    }
}

public protocol DualReviewing: Sendable {
    func load(packageRoot: URL) throws -> DualReviewSnapshot
    func approve(packageRoot: URL, packagedName: String, engine: DarkroomEngine) throws -> DualReviewSnapshot
    func requestRedo(packageRoot: URL, packagedName: String, engine: DarkroomEngine, note: String) throws -> DualReviewSnapshot
}

/// Reads the two packages of step 15 and their samples; records decisions per engine.
/// Samples are only read. A redo creates the next, empty version folder for that engine;
/// earlier version folders are never touched.
public struct DualReviewService: DualReviewing {
    private let clock: @Sendable () -> Date

    public init(clock: @escaping @Sendable () -> Date = { Date() }) {
        self.clock = clock
    }

    public func load(packageRoot: URL) throws -> DualReviewSnapshot {
        let tracks = try DualReviewStore(packageRoot: packageRoot, clock: clock).load()
        return try snapshot(packageRoot: packageRoot, tracks: tracks)
    }

    public func approve(packageRoot: URL, packagedName: String, engine: DarkroomEngine) throws -> DualReviewSnapshot {
        try update(packageRoot: packageRoot, packagedName: packagedName, engine: engine) { track, sample in
            try DualReviewLogic.approve(track, samplePath: sample, at: clock())
        }
    }

    public func requestRedo(packageRoot: URL, packagedName: String, engine: DarkroomEngine, note: String) throws -> DualReviewSnapshot {
        try update(packageRoot: packageRoot, packagedName: packagedName, engine: engine) { track, sample in
            let next = try DualReviewLogic.requestRedo(track, note: note, samplePath: sample, at: clock())
            let folder = packageRoot.appendingPathComponent(DualReviewLogic.versionFolder(engine: engine, version: next.currentVersion),
                                                            isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try writeRedoRequest(packageRoot: packageRoot, packagedName: packagedName, engine: engine, track: next)
            return next
        }
    }

    /// After a requirement change: every engine whose current sample exists is marked for
    /// another look. Returns the engines that were marked now.
    @discardableResult
    public func markForRecheck(packageRoot: URL, packagedName: String, note: String) throws -> [DarkroomEngine] {
        let store = DualReviewStore(packageRoot: packageRoot, clock: clock)
        var tracks = try store.load()
        guard try packagedNames(packageRoot).contains(where: { $0.packagedName == packagedName }) else {
            throw DualReviewError.unknownPhoto(packagedName)
        }
        var marked: [DarkroomEngine] = []
        for engine in DarkroomEngine.allCases {
            let key = DualReviewStore.key(engine, packagedName)
            let track = tracks[key] ?? DualReviewTrack()
            let sample = currentSample(packageRoot: packageRoot, engine: engine, version: track.currentVersion, packagedName: packagedName)
            let updated = DualReviewLogic.markForRecheck(track, samplePath: sample.map { relativePath($0, root: packageRoot) },
                                                         note: note, at: clock())
            if updated != track {
                tracks[key] = updated
                marked.append(engine)
            }
        }
        if !marked.isEmpty { try store.save(tracks) }
        return marked
    }

    /// `Redo/<Engine>/<stem>_v001_重做要求.txt` for each redo of a single output (tasks with a `Redo/` folder).
    /// This is about one photo's output version; changing the task's photo list is a task revision instead.
    private func writeRedoRequest(packageRoot: URL, packagedName: String, engine: DarkroomEngine, track: DualReviewTrack) throws {
        let redo = packageRoot.appendingPathComponent(TaskDirectory.redo, isDirectory: true)
        guard FileManager.default.fileExists(atPath: redo.path), let event = track.history.last else { return }
        let folder = redo.appendingPathComponent(engine.folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stem = (packagedName as NSString).deletingPathExtension
        let formatter = ISO8601DateFormatter()
        let text = [
            "重做要求",
            "照片：\(packagedName)",
            "软件：\(engine.displayName)",
            "重做版本：\(DualReviewLogic.versionName(event.version)) → \(DualReviewLogic.versionName(track.currentVersion))",
            "原样片：\(event.samplePath ?? "无")",
            "新版本放到：\(DualReviewLogic.versionFolder(engine: engine, version: track.currentVersion))",
            "要求：\(event.note ?? "")",
            "时间：\(formatter.string(from: event.decidedAt))",
        ].joined(separator: "\n") + "\n"
        try Data(text.utf8).write(to: folder.appendingPathComponent("\(stem)_\(DualReviewLogic.versionName(event.version))_重做要求.txt"),
                                  options: .atomic)
    }

    private func update(packageRoot: URL, packagedName: String, engine: DarkroomEngine,
                        _ change: (DualReviewTrack, String?) throws -> DualReviewTrack) throws -> DualReviewSnapshot {
        let store = DualReviewStore(packageRoot: packageRoot, clock: clock)
        var tracks = try store.load()
        let names = try packagedNames(packageRoot)
        guard names.contains(where: { $0.packagedName == packagedName }) else { throw DualReviewError.unknownPhoto(packagedName) }
        let key = DualReviewStore.key(engine, packagedName)
        let track = tracks[key] ?? DualReviewTrack()
        let sample = currentSample(packageRoot: packageRoot, engine: engine, version: track.currentVersion, packagedName: packagedName)
        tracks[key] = try change(track, sample.map { relativePath($0, root: packageRoot) })
        try store.save(tracks)
        return try snapshot(packageRoot: packageRoot, tracks: tracks)
    }

    private func snapshot(packageRoot: URL, tracks: [String: DualReviewTrack]) throws -> DualReviewSnapshot {
        let items = try packagedNames(packageRoot).map { entry in
            DualReviewSnapshot.Item(
                packagedName: entry.packagedName, originalPath: entry.originalPath,
                lightroom: side(.lightroom, entry.packagedName, packageRoot, tracks),
                captureOne: side(.captureOne, entry.packagedName, packageRoot, tracks)
            )
        }
        return DualReviewSnapshot(packageRoot: packageRoot, items: items)
    }

    private func side(_ engine: DarkroomEngine, _ name: String, _ root: URL, _ tracks: [String: DualReviewTrack]) -> DualReviewSnapshot.Side {
        let track = tracks[DualReviewStore.key(engine, name)] ?? DualReviewTrack()
        let sample = currentSample(packageRoot: root, engine: engine, version: track.currentVersion, packagedName: name)
        let previous = track.previousDecision?.samplePath.map { root.appendingPathComponent($0) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        return .init(engine: engine, track: track, status: DualReviewLogic.status(track, hasCurrentSample: sample != nil),
                     sample: sample, expectedFolder: DualReviewLogic.versionFolder(engine: engine, version: track.currentVersion),
                     previousSample: previous)
    }

    /// Photos of the task, in manifest order; both packages must list the same photos.
    private func packagedNames(_ root: URL) throws -> [(packagedName: String, originalPath: String)] {
        let lightroom = try TaskPackageVerifier.readManifest(in: root.appendingPathComponent(DarkroomEngine.lightroom.folderName))
        return lightroom.entries.map { (URL(fileURLWithPath: $0.copyPath).lastPathComponent, $0.sourcePath) }
    }

    /// Only the current version's folder is searched; older versions never stand in.
    private func currentSample(packageRoot: URL, engine: DarkroomEngine, version: Int, packagedName: String) -> URL? {
        let folder = packageRoot.appendingPathComponent(DualReviewLogic.versionFolder(engine: engine, version: version), isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return DualReviewLogic.sampleMatch(packagedName: packagedName, candidates: names).map { folder.appendingPathComponent($0) }
    }

    private func relativePath(_ url: URL, root: URL) -> String {
        let base = root.standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
    }
}
