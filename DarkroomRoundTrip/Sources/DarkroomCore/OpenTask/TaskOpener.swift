import Foundation

/// One photo of an opened task, rebuilt only from files inside the task folder.
public struct OpenedTaskPhoto: Equatable, Sendable, Identifiable {
    public let packagedName: String
    /// Where the original was when the task was built. Shown for information only; never read.
    public let originalPath: String
    public let mark: CullMark
    /// Scene label stored in the manifest (the style of the photo: people / landscape / mixed).
    public let label: SceneLabel?
    /// Copies that exist now, under the current task root.
    public let copies: [DarkroomEngine: URL]
    /// Engines whose manifest lists a copy that is not there any more.
    public let missingEngines: [DarkroomEngine]
    /// Two-engine review state; `nil` when the review record cannot be read.
    public let lightroom: DualReviewSnapshot.Side?
    public let captureOne: DualReviewSnapshot.Side?
    /// Share decision; `nil` when the share record cannot be read.
    public let share: TaskShareItem?

    public var id: String { packagedName }
    public var isMissingCopy: Bool { !missingEngines.isEmpty }
    /// Image to show: the Lightroom copy, else the Capture One copy; `nil` = placeholder.
    public var preview: URL? { copies[.lightroom] ?? copies[.captureOne] }
    public func side(_ engine: DarkroomEngine) -> DualReviewSnapshot.Side? { engine == .lightroom ? lightroom : captureOne }
}

public struct OpenedTask: Equatable, Sendable {
    public let location: TaskLocation
    public let photos: [OpenedTaskPhoto]
    /// Engines without a readable manifest in this task.
    public let missingManifests: [DarkroomEngine]
    public let review: DualReviewSnapshot?
    public let share: TaskShareSnapshot?
    /// Why `review` / `share` is `nil` (for example a damaged record that was backed up).
    public let reviewError: String?
    public let shareError: String?
    /// `task.json` (tasks from step 24 on); `nil` for older tasks.
    public var taskFile: TaskFile? = nil
    /// Listed photos vs. copies; `nil` without `task.json`.
    public var counts: TaskCountReport? = nil
    /// `task.json` exists but cannot be read. The file is left as it is.
    public var taskFileError: String? = nil

    /// The task's current folder; every file is resolved from here.
    public var root: URL { location.selected.root }
    public var packageName: String { location.selected.packageName }
    public var createdAt: Date { location.selected.createdAt }
    /// Photos with at least one missing copy. They stay in the list as placeholders.
    public var missingCopyCount: Int { photos.filter(\.isMissingCopy).count }
}

public protocol TaskOpening: Sendable {
    /// Finds the task for any accepted pick (see `TaskLocator`) and restores it.
    func open(_ picked: URL) throws -> OpenedTask
    /// Restores the task at `location.selected.root` again (refresh, or switching tasks).
    func reload(_ location: TaskLocation) throws -> OpenedTask
}

/// Restores a task from its own folder: copies, manifests, `dual-review.json`, `Share/share-review.json`.
///
/// Every path is taken relative to the task root that was found now. The manifests' original
/// paths (the old date folders) are never used to find anything, so a task folder that was
/// moved or copied elsewhere opens the same way.
public struct TaskOpener: TaskOpening {
    private let reviewer: DualReviewService
    private let sharer: TaskShareService

    public init(clock: @escaping @Sendable () -> Date = { Date() }) {
        reviewer = DualReviewService(clock: clock)
        sharer = TaskShareService(clock: clock)
    }

    public func open(_ picked: URL) throws -> OpenedTask {
        try reload(TaskLocator.locate(picked))
    }

    public func reload(_ location: TaskLocation) throws -> OpenedTask {
        let root = location.selected.root
        guard TaskLocator.isTaskRoot(root) else {
            throw TaskLocateError.notFound(path: root.path, levels: 0)
        }
        // A fresh read, so a refresh sees the manifest as it is now.
        let location = location.switching(to: try TaskLocator.candidate(root))
        var manifests: [DarkroomEngine: TaskManifest] = [:]
        for engine in DarkroomEngine.allCases {
            manifests[engine] = try? TaskPackageVerifier.readManifest(in: root.appendingPathComponent(engine.folderName, isDirectory: true))
        }

        var taskFile: TaskFile?, taskFileError: String?
        if FileManager.default.fileExists(atPath: root.appendingPathComponent(TaskFile.fileName).path) {
            do { taskFile = try TaskFile.read(in: root) } catch { taskFileError = error.localizedDescription }
        }
        var review: DualReviewSnapshot?, reviewError: String?
        do { review = try reviewer.load(packageRoot: root) } catch { reviewError = error.localizedDescription }
        var share: TaskShareSnapshot?, shareError: String?
        do { share = try sharer.load(packageRoot: root) } catch { shareError = error.localizedDescription }

        // Photo order: Lightroom's manifest, then photos only Capture One lists.
        var order: [String] = []
        var entries: [String: [DarkroomEngine: TaskManifest.Entry]] = [:]
        for engine in DarkroomEngine.allCases {
            for entry in manifests[engine]?.entries ?? [] {
                let name = URL(fileURLWithPath: entry.copyPath).lastPathComponent
                if entries[name] == nil { order.append(name) }
                entries[name, default: [:]][engine] = entry
            }
        }
        let photos = order.map { name -> OpenedTaskPhoto in
            let byEngine = entries[name] ?? [:]
            var copies: [DarkroomEngine: URL] = [:], missing: [DarkroomEngine] = []
            for engine in DarkroomEngine.allCases {
                guard let entry = byEngine[engine] else { continue }
                let copy = root.appendingPathComponent(engine.folderName, isDirectory: true).appendingPathComponent(entry.copyPath)
                if FileManager.default.fileExists(atPath: copy.path) { copies[engine] = copy } else { missing.append(engine) }
            }
            let first = (byEngine[.lightroom] ?? byEngine[.captureOne])!
            let reviewed = review?.items.first { $0.packagedName == name }
            return OpenedTaskPhoto(
                packagedName: name, originalPath: first.sourcePath, mark: first.mark, label: first.label,
                copies: copies, missingEngines: missing,
                lightroom: reviewed?.lightroom, captureOne: reviewed?.captureOne,
                share: share?.items.first { $0.packagedName == name }
            )
        }
        return OpenedTask(location: location, photos: photos,
                          missingManifests: DarkroomEngine.allCases.filter { manifests[$0] == nil },
                          review: review, share: share, reviewError: reviewError, shareError: shareError,
                          taskFile: taskFile, counts: try? TaskCountCheck.check(root: root), taskFileError: taskFileError)
    }
}
