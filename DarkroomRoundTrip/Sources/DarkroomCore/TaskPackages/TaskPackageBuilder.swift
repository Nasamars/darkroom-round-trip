import Foundation
import RoundTripKit

public enum TaskPackageError: LocalizedError, Equatable {
    case emptySelection
    case rejectMarkedPhoto(String)
    case packageExists(String)
    case sourceMissing(String)
    case sourceChanged(String)

    public var errorDescription: String? {
        switch self {
        case .emptySelection: "No photos are selected for the task packages."
        case let .rejectMarkedPhoto(path): "A rejected photo cannot be packaged: \(path)"
        case let .packageExists(path): "A task package already exists at \(path)."
        case let .sourceMissing(path): "The original photo is missing: \(path)"
        case let .sourceChanged(path): "The original changed while it was being packaged: \(path)"
        }
    }
}

public struct TaskPackageResult: Equatable, Sendable {
    /// `<destination>/<packageName>`
    public let root: URL
    public let manifests: [DarkroomEngine: TaskManifest]
    /// `task.json`; `nil` only from test doubles.
    public var task: TaskFile? = nil

    public func engineRoot(_ engine: DarkroomEngine) -> URL {
        root.appendingPathComponent(engine.folderName, isDirectory: true)
    }
}

public protocol TaskPackageBuilding: Sendable {
    func build(items: [TaskPackageItem], packageName: String, in destination: URL) throws -> TaskPackageResult
    func build(_ request: TaskBuildRequest) throws -> TaskPackageResult
}

extension TaskPackageBuilding {
    public func build(_ request: TaskBuildRequest) throws -> TaskPackageResult {
        try build(items: request.items, packageName: request.packageName, in: request.destination)
    }
}

/// Creates one task: `task.json`, the frozen `Selects/`, both engines' work folders, and the
/// review, redo, share and log folders (see `TaskDirectory`).
///
/// 1. Guardrail: the task folder must pass `ExportDestinationPolicy` for every original
///    (never inside a photo's folder, never inside the app's storage). An existing task
///    with the same name is never overwritten.
/// 2. Everything is written into a hidden `.building_<name>` folder next to the target,
///    `task.json` first.
/// 3. Copies are byte copies of the originals (APFS clones where possible). RAW stays RAW.
///    `Selects/` copies are locked read-only; the engine copies stay editable (0644).
/// 4. Each original is fingerprinted before and after; any change aborts.
/// 5. One move publishes the finished folder. On failure only the staging folder is removed;
///    originals and other tasks are never touched.
public struct TaskPackageBuilder: TaskPackageBuilding {
    public typealias Copier = @Sendable (URL, URL) throws -> Void

    private let layout: RoundTripLayout
    private let copier: Copier
    private let clock: @Sendable () -> Date
    private let timeZone: TimeZone
    private let idGenerator: @Sendable () -> String

    public init(
        layout: RoundTripLayout,
        copier: @escaping Copier = { try FileManager.default.copyItem(at: $0, to: $1) },
        clock: @escaping @Sendable () -> Date = { Date() },
        timeZone: TimeZone = .current,
        idGenerator: @escaping @Sendable () -> String = { String(UUID().uuidString.prefix(6)) }
    ) {
        self.layout = layout
        self.copier = copier
        self.clock = clock
        self.timeZone = timeZone
        self.idGenerator = idGenerator
    }

    public func build(items: [TaskPackageItem], packageName: String, in destination: URL) throws -> TaskPackageResult {
        try build(TaskBuildRequest(items: items, packageName: packageName, destination: destination))
    }

    public func build(_ request: TaskBuildRequest) throws -> TaskPackageResult {
        let fileManager = FileManager.default
        let items = request.items
        guard !items.isEmpty else { throw TaskPackageError.emptySelection }
        if let rejected = items.first(where: { $0.mark == .reject }) {
            throw TaskPackageError.rejectMarkedPhoto(rejected.source.path)
        }
        let name = RoundTripLayout.sanitizedStem(request.packageName + ".pkg")
        let root = request.destination.standardizedFileURL.appendingPathComponent(name, isDirectory: true)
        let context = ExportContext(
            sourcePaths: items.map(\.source.path),
            sessionDirectory: layout.roundTripDirectory.appendingPathComponent(".no-session", isDirectory: true).path,
            roundTripDirectory: layout.roundTripDirectory.path
        )
        if case let .failure(rejection) = ExportDestinationPolicy.validate(destination: root, context: context) {
            throw ExportError.rejected(rejection)
        }
        guard !fileManager.fileExists(atPath: root.path) else { throw TaskPackageError.packageExists(root.path) }

        var fingerprints: [FileFingerprint] = []
        for item in items {
            guard fileManager.fileExists(atPath: item.source.path) else { throw TaskPackageError.sourceMissing(item.source.path) }
            fingerprints.append(try FileFingerprinter.fingerprint(of: item.source))
        }

        let staging = root.deletingLastPathComponent().appendingPathComponent(".building_\(name)", isDirectory: true)
        let stagingSelects = staging.appendingPathComponent(TaskDirectory.selects, isDirectory: true)
        TaskSelectsLock.unlock(stagingSelects) // our own leftover from an interrupted run
        try? fileManager.removeItem(at: staging)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        var published = false
        defer {
            if !published {
                TaskSelectsLock.unlock(stagingSelects)
                try? fileManager.removeItem(at: staging)
            }
        }

        let names = TaskPackageNaming.uniqueNames(for: items.map(\.source))
        let createdAt = clock()

        // 1. task.json first.
        let task = taskFile(request: request, name: name, names: names, fingerprints: fingerprints, createdAt: createdAt)
        try task.encoded().write(to: staging.appendingPathComponent(TaskFile.fileName), options: .atomic)

        // 2. The fixed folders and each engine's versioned output folder.
        for folder in TaskDirectory.fixedFolders {
            try fileManager.createDirectory(at: staging.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true)
        }
        for engine in DarkroomEngine.allCases {
            try fileManager.createDirectory(at: staging.appendingPathComponent(TaskDirectory.redo).appendingPathComponent(engine.folderName),
                                            withIntermediateDirectories: true)
        }

        // 3. Selects: copies + the selected list in two formats.
        for (index, item) in items.enumerated() {
            let copy = stagingSelects.appendingPathComponent(names[index])
            try copier(item.source, copy)
            guard try FileFingerprinter.fingerprint(of: copy).hasSameContent(as: fingerprints[index]) else {
                throw ExportError.contentMismatch
            }
        }
        let rows = TaskRequirementText.rows(task.photos)
        try TaskRequirementText.json(rows).write(to: stagingSelects.appendingPathComponent(TaskDirectory.listJSON), options: .atomic)
        try Data(TaskRequirementText.csv(rows).utf8).write(to: stagingSelects.appendingPathComponent(TaskDirectory.listCSV), options: .atomic)

        // 4. One work folder per engine, new for every task.
        var manifests: [DarkroomEngine: TaskManifest] = [:]
        for engine in DarkroomEngine.allCases {
            let layout = TaskPackageLayout.layout(for: engine)
            let engineRoot = staging.appendingPathComponent(engine.folderName, isDirectory: true)
            for folder in layout.allFolders {
                try fileManager.createDirectory(at: engineRoot.appendingPathComponent(folder, isDirectory: true),
                                                withIntermediateDirectories: true)
            }
            try fileManager.createDirectory(at: staging.appendingPathComponent(DualReviewLogic.versionFolder(engine: engine, version: 1),
                                                                               isDirectory: true),
                                            withIntermediateDirectories: true)
            var entries: [TaskManifest.Entry] = []
            for (index, item) in items.enumerated() {
                let fileName = names[index]
                let copy = engineRoot.appendingPathComponent(layout.photoPath(fileName))
                try copier(item.source, copy)
                try fileManager.setAttributes([.posixPermissions: 0o644, .immutable: false], ofItemAtPath: copy.path)
                let copied = try FileFingerprinter.fingerprint(of: copy)
                guard copied.hasSameContent(as: fingerprints[index]) else { throw ExportError.contentMismatch }

                let notesPath = layout.notesPath(fileName)
                let sheet = TaskSheet.render(item: item, packagedName: fileName, engine: engine, packageName: name,
                                             createdAt: createdAt, timeZone: timeZone)
                try Data(sheet.utf8).write(to: engineRoot.appendingPathComponent(notesPath), options: .atomic)

                var sidecarPath: String?
                if layout.writesXMPSidecarsForRAW, item.isRAW {
                    let path = layout.sidecarPath(fileName)
                    try Data(XMPSidecar.render(fileName: fileName, mark: item.mark).utf8)
                        .write(to: engineRoot.appendingPathComponent(path), options: .atomic)
                    sidecarPath = path
                }
                entries.append(TaskManifest.Entry(
                    sourcePath: item.source.path, persistencePath: CullKey.of(item.source), mark: item.mark,
                    label: item.label, copyPath: layout.photoPath(fileName), size: copied.size, sha256: copied.sha256,
                    notesPath: notesPath, sidecarPath: sidecarPath
                ))
            }
            let manifest = TaskManifest(schemaVersion: TaskManifest.currentSchemaVersion, engine: engine,
                                        packageName: name, createdAt: createdAt, folders: layout.allFolders, entries: entries)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(manifest).write(to: engineRoot.appendingPathComponent(TaskPackageLayout.manifestName), options: .atomic)
            manifests[engine] = manifest
        }

        // 5. Log, freeze, final check, publish.
        try Data(logLine(task).utf8).write(to: staging.appendingPathComponent(TaskDirectory.logs).appendingPathComponent(TaskDirectory.logFile),
                                           options: .atomic)
        try TaskSelectsLock.lock(stagingSelects)
        for (index, item) in items.enumerated() {
            if try FileFingerprinter.fingerprint(of: item.source) != fingerprints[index] {
                throw TaskPackageError.sourceChanged(item.source.path)
            }
        }
        try fileManager.moveItem(at: staging, to: root)
        published = true
        return TaskPackageResult(root: root, manifests: manifests, task: task)
    }

    private func taskFile(request: TaskBuildRequest, name: String, names: [String], fingerprints: [FileFingerprint],
                          createdAt: Date) -> TaskFile {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let taskID = "T\(formatter.string(from: createdAt))-\(idGenerator())"
        let photos = request.items.enumerated().map { index, item in
            TaskFile.Photo(
                index: index + 1, packagedName: names[index], originalPath: item.source.path,
                persistencePath: CullKey.of(item.source), size: fingerprints[index].size, sha256: fingerprints[index].sha256,
                selectsCopy: "\(TaskDirectory.selects)/\(names[index])", mark: item.mark, scene: item.label,
                style: item.requirement.style, styleIsDefault: item.requirement.styleIsDefault,
                suggestions: item.requirement.suggestions, note: item.requirement.note,
                requirement: item.requirement.line, requirementUpdatedAt: nil
            )
        }
        return TaskFile(
            schemaVersion: TaskFile.currentSchemaVersion, taskID: taskID, seriesID: request.seriesID ?? taskID,
            revision: request.revision, revisionOf: request.revisionOf, packageName: name, createdAt: createdAt, frozen: true,
            scope: request.scope, photoCount: photos.count,
            directories: .init(selects: TaskDirectory.selects,
                               selectedLists: [TaskDirectory.listJSON, TaskDirectory.listCSV].map { "\(TaskDirectory.selects)/\($0)" },
                               review: TaskDirectory.review, redo: TaskDirectory.redo, share: TaskDirectory.share, logs: TaskDirectory.logs),
            workspaces: DarkroomEngine.allCases.map { engine in
                TaskFile.Workspace(engine: engine, folder: engine.folderName, workspaceID: "\(taskID)-\(engine.rawValue)",
                                   outputs: (DualReviewLogic.versionFolder(engine: engine, version: 1) as NSString).deletingLastPathComponent)
            },
            photos: photos
        )
    }

    private func logLine(_ task: TaskFile) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        var line = "\(formatter.string(from: task.createdAt)) 创建任务 \(task.taskID) r\(String(format: "%02d", task.revision))，\(task.photoCount) 张，已冻结"
        if let parent = task.revisionOf {
            line += "；修订自 \(parent.taskID) r\(String(format: "%02d", parent.revision))（\(parent.packageName)）"
        }
        return line + "\n"
    }
}

/// Re-checks a package folder against its `task-manifest.json`.
public enum TaskPackageVerifier {
    public enum Problem: Hashable, Sendable {
        case unreadableManifest
        case missingFolder(String)
        case missingFile(String)
        case contentMismatch(String)
        /// A photo in the package's photo folder that the manifest does not list.
        case unlistedFile(String)
    }

    public static func readManifest(in engineRoot: URL) throws -> TaskManifest {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(TaskManifest.self, from: Data(contentsOf: engineRoot.appendingPathComponent(TaskPackageLayout.manifestName)))
    }

    /// Empty result = the package matches its manifest exactly.
    public static func verify(engineRoot: URL) -> [Problem] {
        guard let manifest = try? readManifest(in: engineRoot) else { return [.unreadableManifest] }
        let fileManager = FileManager.default
        var problems: [Problem] = []
        for folder in manifest.folders {
            var isDirectory: ObjCBool = false
            if !fileManager.fileExists(atPath: engineRoot.appendingPathComponent(folder).path, isDirectory: &isDirectory) || !isDirectory.boolValue {
                problems.append(.missingFolder(folder))
            }
        }
        for entry in manifest.entries {
            let copy = engineRoot.appendingPathComponent(entry.copyPath)
            if let fingerprint = try? FileFingerprinter.fingerprint(of: copy) {
                if fingerprint.size != entry.size || fingerprint.sha256 != entry.sha256 { problems.append(.contentMismatch(entry.copyPath)) }
            } else {
                problems.append(.missingFile(entry.copyPath))
            }
            for path in [entry.notesPath] + [entry.sidecarPath].compactMap({ $0 })
            where !fileManager.fileExists(atPath: engineRoot.appendingPathComponent(path).path) {
                problems.append(.missingFile(path))
            }
        }
        let photosFolder = TaskPackageLayout.layout(for: manifest.engine).photosFolder
        let listed = Set(manifest.entries.flatMap { [$0.copyPath, $0.sidecarPath].compactMap { $0 } })
        let present = (try? fileManager.contentsOfDirectory(atPath: engineRoot.appendingPathComponent(photosFolder).path)) ?? []
        for name in present.sorted() where !name.hasPrefix(".") && !listed.contains("\(photosFolder)/\(name)") {
            problems.append(.unlistedFile("\(photosFolder)/\(name)"))
        }
        return problems
    }
}
