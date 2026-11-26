import Foundation

/// A task package found on disk: a folder holding `Lightroom/task-manifest.json`
/// and/or `CaptureOne/task-manifest.json`.
public struct TaskCandidate: Equatable, Sendable {
    public let root: URL
    public let packageName: String
    public let createdAt: Date
    public let photoCount: Int

    public init(root: URL, packageName: String, createdAt: Date, photoCount: Int) {
        self.root = root
        self.packageName = packageName
        self.createdAt = createdAt
        self.photoCount = photoCount
    }
}

/// How the picked location led to the task.
public enum TaskLocateMethod: Equatable, Sendable {
    /// The task folder itself.
    case taskRoot
    /// A `task-manifest.json` file of the task.
    case manifestFile
    /// A folder (or file) inside the task, `levels` folders below the task root.
    case insideTask(levels: Int)
    /// A selects root holding several tasks; the newest one was opened.
    case selectsRoot(URL)
}

public struct TaskLocation: Equatable, Sendable {
    /// The task that is opened. Its `root` is where the task is now, not where it was built.
    public let selected: TaskCandidate
    public let method: TaskLocateMethod
    /// Every task of the selects root, newest first. Only filled for `.selectsRoot`.
    public let siblings: [TaskCandidate]

    public init(selected: TaskCandidate, method: TaskLocateMethod, siblings: [TaskCandidate] = []) {
        self.selected = selected
        self.method = method
        self.siblings = siblings
    }

    /// Same location with another task of the selects root opened.
    public func switching(to candidate: TaskCandidate) -> TaskLocation {
        TaskLocation(selected: candidate, method: method, siblings: siblings)
    }
}

public enum TaskLocateError: LocalizedError, Equatable {
    /// Neither the picked location, its child folders (as a selects root), nor any of the
    /// `levels` folders above it is a task.
    case notFound(path: String, levels: Int)
    /// The folder looks like a task but no manifest can be read.
    case unreadableManifest(String)

    public var errorDescription: String? {
        switch self {
        case let .notFound(path, levels): "No task found in \(path) or up to \(levels) folder levels above it."
        case let .unreadableManifest(path): "The task manifest cannot be read: \(path)"
        }
    }
}

/// Finds the task for whatever the user picked. Reads only manifests; never the original photos.
///
/// Accepted picks:
/// 1. A task folder → that task.
/// 2. A `task-manifest.json` → its task (`<task>/<Engine>/task-manifest.json`).
/// 3. A selects root (the folder task packages were built into) → the newest task, by the
///    manifest's `createdAt` (folder dates change when folders are moved or copied).
/// 4. A folder or file inside a task → walk up at most `maxUpwardLevels` folders.
public enum TaskLocator {
    /// The deepest folder the app creates inside a task is
    /// `Share/Packages/<package>/Photos/<Engine>/<vNNN>`: six levels below the task root.
    /// The walk never goes further up than that.
    public static let maxUpwardLevels = 6

    public static func locate(_ picked: URL) throws -> TaskLocation {
        let picked = picked.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: picked.path, isDirectory: &isDirectory) else {
            throw TaskLocateError.notFound(path: picked.path, levels: maxUpwardLevels)
        }
        if !isDirectory.boolValue, picked.lastPathComponent == TaskPackageLayout.manifestName {
            let root = picked.deletingLastPathComponent().deletingLastPathComponent()
            if isTaskRoot(root) { return TaskLocation(selected: try candidate(root), method: .manifestFile) }
        }
        // Any other file counts as its folder.
        let start = isDirectory.boolValue ? picked : picked.deletingLastPathComponent()
        if isTaskRoot(start) { return TaskLocation(selected: try candidate(start), method: .taskRoot) }
        let tasks = tasks(inSelectsRoot: start)
        if let newest = tasks.first { return TaskLocation(selected: newest, method: .selectsRoot(start), siblings: tasks) }
        var folder = start, level = 0
        while level < maxUpwardLevels {
            let parent = folder.deletingLastPathComponent().standardizedFileURL
            guard parent.path != folder.path else { break } // reached "/"
            folder = parent
            level += 1
            if isTaskRoot(folder) { return TaskLocation(selected: try candidate(folder), method: .insideTask(levels: level)) }
        }
        throw TaskLocateError.notFound(path: picked.path, levels: maxUpwardLevels)
    }

    /// A folder with at least one engine manifest file.
    public static func isTaskRoot(_ folder: URL) -> Bool {
        DarkroomEngine.allCases.contains {
            FileManager.default.fileExists(atPath: manifestURL(folder, $0).path)
        }
    }

    /// Direct child folders that are tasks, newest first (ties: name, descending).
    /// Hidden folders (such as `.building_…` leftovers) and unreadable tasks are skipped.
    public static func tasks(inSelectsRoot folder: URL) -> [TaskCandidate] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }
            .map { folder.appendingPathComponent($0, isDirectory: true) }
            .filter(isTaskRoot)
            .compactMap { try? candidate($0) }
            .sorted { $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : $0.root.lastPathComponent > $1.root.lastPathComponent }
    }

    /// Lightroom manifest first, Capture One if Lightroom's is missing or unreadable.
    public static func candidate(_ root: URL) throws -> TaskCandidate {
        for engine in DarkroomEngine.allCases {
            if let manifest = try? TaskPackageVerifier.readManifest(in: root.appendingPathComponent(engine.folderName, isDirectory: true)) {
                return TaskCandidate(root: root, packageName: manifest.packageName, createdAt: manifest.createdAt,
                                     photoCount: manifest.entries.count)
            }
        }
        throw TaskLocateError.unreadableManifest(root.path)
    }

    static func manifestURL(_ root: URL, _ engine: DarkroomEngine) -> URL {
        root.appendingPathComponent(engine.folderName, isDirectory: true).appendingPathComponent(TaskPackageLayout.manifestName)
    }
}
