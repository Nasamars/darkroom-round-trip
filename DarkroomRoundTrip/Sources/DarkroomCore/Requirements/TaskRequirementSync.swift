import Foundation
import RoundTripKit

public enum TaskRequirementSyncError: LocalizedError, Equatable {
    case taskMissing(String)
    case photoNotInTask(String)

    public var errorDescription: String? {
        switch self {
        case let .taskMissing(path): "The task is not at \(path) any more; open it again to update its requirements."
        case let .photoNotInTask(path): "The task does not list \(path)."
        }
    }
}

public struct TaskRequirementSyncResult: Equatable, Sendable {
    public let task: TaskFile
    /// False when the stored requirement was already the same (nothing written).
    public let changed: Bool
    /// Engines whose current sample is now marked "needs re-review".
    public let recheck: [DarkroomEngine]
}

public protocol TaskRequirementSyncing: Sendable {
    func update(taskRoot: URL, persistencePath: String, requirement: FinalRequirement) throws -> TaskRequirementSyncResult
}

/// Changes one photo's requirement in a frozen task. The photo list stays as it is; only the
/// requirement text moves:
/// 1. `task.json` (style, ticked suggestions, note, the merged line, `requirementUpdatedAt`);
/// 2. both selected lists in `Selects/` (unlocked for the write, locked again after);
/// 3. both engines' `Notes/<stem>_处理要求.txt`;
/// 4. outputs already made for the old requirement are marked "needs re-review".
public struct TaskRequirementSync: TaskRequirementSyncing {
    private let clock: @Sendable () -> Date
    private let timeZone: TimeZone

    public init(clock: @escaping @Sendable () -> Date = { Date() }, timeZone: TimeZone = .current) {
        self.clock = clock
        self.timeZone = timeZone
    }

    public func update(taskRoot root: URL, persistencePath: String, requirement: FinalRequirement) throws -> TaskRequirementSyncResult {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: root.appendingPathComponent(TaskFile.fileName).path) else {
            throw TaskRequirementSyncError.taskMissing(root.path)
        }
        var task = try TaskFile.read(in: root)
        // By path; after the originals' folder was moved or renamed, by content (same SHA-256).
        let byContent: () -> Int? = {
            guard let sha = try? FileFingerprinter.fingerprint(of: URL(fileURLWithPath: persistencePath)).sha256 else { return nil }
            return task.photos.firstIndex { $0.sha256 == sha }
        }
        guard let index = task.photos.firstIndex(where: { $0.persistencePath == persistencePath }) ?? byContent() else {
            throw TaskRequirementSyncError.photoNotInTask(persistencePath)
        }
        if task.photos[index].finalRequirement == requirement, task.photos[index].requirement == requirement.line {
            return TaskRequirementSyncResult(task: task, changed: false, recheck: [])
        }
        let now = clock()
        task.photos[index].apply(requirement, at: now)
        try task.encoded().write(to: root.appendingPathComponent(TaskFile.fileName), options: .atomic)

        let selects = root.appendingPathComponent(task.directories.selects, isDirectory: true)
        let rows = TaskRequirementText.rows(task.photos)
        TaskSelectsLock.unlock(selects)
        defer { try? TaskSelectsLock.lock(selects) }
        try TaskRequirementText.json(rows).write(to: selects.appendingPathComponent(TaskDirectory.listJSON), options: .atomic)
        try Data(TaskRequirementText.csv(rows).utf8).write(to: selects.appendingPathComponent(TaskDirectory.listCSV), options: .atomic)

        let photo = task.photos[index]
        let item = TaskPackageItem(source: URL(fileURLWithPath: photo.originalPath), mark: photo.mark, label: photo.scene,
                                   requirement: requirement)
        for engine in DarkroomEngine.allCases {
            let layout = TaskPackageLayout.layout(for: engine)
            let notes = root.appendingPathComponent(engine.folderName, isDirectory: true).appendingPathComponent(layout.notesPath(photo.packagedName))
            guard fileManager.fileExists(atPath: notes.deletingLastPathComponent().path) else { continue }
            let sheet = TaskSheet.render(item: item, packagedName: photo.packagedName, engine: engine, packageName: task.packageName,
                                         createdAt: task.createdAt, timeZone: timeZone)
            try Data(sheet.utf8).write(to: notes, options: .atomic)
        }

        let recheck = try DualReviewService(clock: clock).markForRecheck(packageRoot: root, packagedName: photo.packagedName,
                                                                         note: "要求已修改：\(requirement.line)")
        return TaskRequirementSyncResult(task: task, changed: true, recheck: recheck)
    }
}
