import Foundation
import Observation
import RoundTripKit

public struct CheckoutSummary: Equatable, Sendable {
    public let filename: String
    public let sessionID: String
    public let editorID: String
    public let workingCopy: URL
    public let original: OriginalCheck
}

public enum CheckoutPhase: Equatable, Sendable {
    case idle
    case checkingOut(filename: String)
    case checkedOut(CheckoutSummary)
    case failed(String)
}

/// A checked-out photo whose working copy is being watched for saves.
public struct TrackedSession: Equatable, Sendable {
    public let source: URL
    public let session: RoundTripSession
    public internal(set) var manifest: SessionManifest
    public let editorID: String
    public internal(set) var original: OriginalCheck
    /// Rolling samples since the last reclaim; the decision is `ReclaimEvaluator`'s.
    public internal(set) var samples: [FingerprintSample] = []
    /// Last export message, shown until the next reclaim.
    public internal(set) var notice: String?
    /// False for restored sessions whose working copy is gone: nothing to sample.
    public internal(set) var isMonitored = true

    public var workingCopyURL: URL { session.workingCopyURL(named: manifest.workingCopyName) }
    public var revision: Int { manifest.editRevision }
    public var stage: SessionStage { SessionStage(manifest: manifest) }
}

/// App-layer state for the main window. The SwiftUI views only read it and call it.
/// Uses Observation (design review item 10): a view is updated only when a property it reads
/// changes, instead of the whole window on every change.
@MainActor
@Observable
public final class DarkroomViewModel {
    public static let editorIDs = ["preview", "gimp", "affinityPhoto", "pixelmatorPro", "photoshop"]
    /// Samples kept per session; the stability window needs only the trailing run.
    public static let maxSamples = 20

    public private(set) var folder: URL?
    public private(set) var images: [URL] = [] {
        didSet { sidebar.contentChanged(hasContent: !images.isEmpty || !sessions.isEmpty) }
    }
    /// Left-column content filter (a view filter, like the mark filter).
    public var contentCategory: ContentCategory = .all {
        didSet { keepSelectionVisible() }
    }

    public var categoryCounts: [ContentCategory: Int] { ContentCategory.counts(labels: images.map(label(of:))) }
    public private(set) var phase: CheckoutPhase = .idle
    public private(set) var sessions: [URL: TrackedSession] = [:] {
        didSet { sidebar.contentChanged(hasContent: !images.isEmpty || !sessions.isEmpty) }
    }
    /// Left column: hidden while no folder is loaded and there are no sessions (see `SidebarVisibility`).
    public private(set) var sidebar = SidebarVisibility()

    public func toggleSidebar() { sidebar.toggle() }

    // MARK: Temporary notices (status bar): they clear themselves; errors stay.

    /// Seconds a temporary notice stays in the status bar.
    public var noticeLifetime: Double = 6
    private enum NoticeKind { case freeze, trash, requirement, stack, relink }
    private var noticeClearTasks: [NoticeKind: Task<Void, Never>] = [:]

    private func scheduleNoticeClear(_ kind: NoticeKind, _ text: String) {
        noticeClearTasks[kind]?.cancel()
        let lifetime = noticeLifetime
        noticeClearTasks[kind] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(lifetime, 0) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            // Only the notice that was scheduled; a newer one has its own timer.
            switch kind {
            case .freeze: if freezeNotice == text { freezeNotice = nil }
            case .trash: if trashNotice == text { trashNotice = nil }
            case .requirement: if requirementNotice == text { requirementNotice = nil }
            case .stack: if stackNotice == text { stackNotice = nil }
            case .relink: if relinkNotice == text { relinkNotice = nil }
            }
        }
    }
    /// The column was opened or closed by the user (toolbar button or dragging it shut).
    public func setSidebarVisible(_ visible: Bool) {
        guard visible != sidebar.isVisible else { return }
        sidebar.setManually(visible)
    }
    public private(set) var comparison = ComparisonState()
    public private(set) var isExporting = false
    public var editorID = "preview"
    /// Set when something fails; the view shows it as an alert.
    public var errorMessage: String?
    public var selection: URL? {
        didSet {
            guard oldValue != selection else { return }
            // A selection set from outside a filmstrip click collapses the multi-selection.
            if !isApplyingClick { selectionSet = PhotoSelectionSet(single: selection) }
            comparison = ComparisonState()
            previewLook = nil
            lookNotice = nil
            packageNotice = nil
            freezeNotice = nil
            if phase != .idle, !isBusy { phase = .idle }
        }
    }

    /// False when the change signal source could not start; fallback polling still runs.
    public private(set) var isSignalActive = false
    /// Session folders that could not be restored at launch (shown in the status area).
    public private(set) var recoveryIssues: [RecoveryIssue] = []
    /// Culling marks, keyed by `CullKey.of(photo)`.
    public private(set) var marks: [String: CullMark] = [:]
    public var filter: CullFilter = .all {
        didSet { keepSelectionVisible() }
    }
    /// Set when the marks file cannot be read or written (shown in the status area).
    public private(set) var cullError: String?

    private let service: CheckoutPerforming
    public let strings: StatusStrings
    private let signalSource: ChangeSignalSource?
    private let recovery: SessionRecovering?
    private let cullStore: CullStoring?
    /// True after the marks file failed to load: marks stay in memory, but the damaged
    /// file is never overwritten (its contents were backed up and may still be needed).
    private var cullWritesBlocked = false
    private var pendingCullSave: Task<Void, Never>?
    private var isPolling = false
    private var monitorTask: Task<Void, Never>?
    private var signalTask: Task<Void, Never>?
    private var signalPending = false
    private var waiter: (token: UUID, continuation: CheckedContinuation<Void, Never>)?

    public init(
        service: CheckoutPerforming,
        strings: StatusStrings = StatusStrings(),
        signalSource: ChangeSignalSource? = nil,
        recovery: SessionRecovering? = nil,
        cullStore: CullStoring? = nil,
        importer: PhotoImporting? = nil,
        renderedExporter: RenderedExporting? = nil,
        packageBuilder: TaskPackageBuilding? = nil,
        reviewStore: ReviewStoring? = nil,
        shareBuilder: SharePackageBuilding? = nil,
        dualReviewer: DualReviewing? = nil,
        taskSharer: TaskSharing? = nil,
        taskOpener: TaskOpening? = nil,
        freezeStore: TaskFreezeStoring? = nil,
        requirementStore: PhotoRequirementStoring? = nil,
        requirementSync: TaskRequirementSyncing? = nil,
        clipboard: ClipboardWriting? = nil,
        rejectTrasher: RejectTrashing? = nil,
        autoAlternateStore: AutoAlternateStoring? = nil,
        photoIndexStore: PhotoIndexStoring? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.taskSharer = taskSharer
        self.taskOpener = taskOpener
        self.freezeStore = freezeStore
        self.requirementStore = requirementStore
        self.requirementSync = requirementSync
        self.clipboard = clipboard
        self.rejectTrasher = rejectTrasher
        self.autoAlternateStore = autoAlternateStore
        self.photoIndexStore = photoIndexStore
        self.dualReviewer = dualReviewer
        self.shareBuilder = shareBuilder
        self.reviewStore = reviewStore
        self.packageBuilder = packageBuilder
        self.clock = clock
        self.service = service
        self.strings = strings
        self.signalSource = signalSource
        self.recovery = recovery
        self.cullStore = cullStore
        self.importer = importer
        self.renderedExporter = renderedExporter
    }

    // MARK: Two-engine review (Lightroom vs. Capture One), separate from the round-trip review

    /// The open task's photos with both engines' samples; `nil` = not reviewing a task.
    public private(set) var dualReview: DualReviewSnapshot?
    /// Packaged file name of the photo shown side by side.
    public var dualSelection: String?

    private let dualReviewer: DualReviewing?

    public var canOpenDualReview: Bool { dualReviewer != nil && (openedTask != nil || lastPackage != nil) }

    public var dualSelectedItem: DualReviewSnapshot.Item? {
        guard let dualReview else { return nil }
        return dualReview.items.first { $0.packagedName == dualSelection } ?? dualReview.items.first
    }

    /// Opens a task package folder (the one with `Lightroom/` and `CaptureOne/`).
    public func openDualReview(packageRoot: URL) async {
        guard let dualReviewer else { return }
        await runDual { try dualReviewer.load(packageRoot: packageRoot) }
        if dualSelection == nil || dualReview?.items.contains(where: { $0.packagedName == dualSelection }) != true {
            dualSelection = dualReview?.items.first?.packagedName
        }
    }

    /// Opens the opened task, else the package built last in this session.
    public func openLastPackageReview() async {
        guard let root = openedTask?.root ?? lastPackage?.root else { return }
        await openDualReview(packageRoot: root)
    }

    /// Rescans the version folders for new samples (after exporting from an engine).
    public func refreshDualReview() async {
        guard let root = dualReview?.packageRoot else { return }
        await openDualReview(packageRoot: root)
    }

    public func closeDualReview() { dualReview = nil }

    public func approveDual(_ engine: DarkroomEngine) async {
        guard let dualReviewer, let root = dualReview?.packageRoot, let name = dualSelectedItem?.packagedName else { return }
        await runDual { try dualReviewer.approve(packageRoot: root, packagedName: name, engine: engine) }
    }

    /// Requires a concrete note; the next version starts empty and must get a new sample.
    public func requestDualRedo(_ engine: DarkroomEngine, note: String) async {
        guard let dualReviewer, let root = dualReview?.packageRoot, let name = dualSelectedItem?.packagedName else { return }
        await runDual { try dualReviewer.requestRedo(packageRoot: root, packagedName: name, engine: engine, note: note) }
    }

    private func runDual(_ work: @escaping @Sendable () throws -> DualReviewSnapshot) async {
        do {
            dualReview = try await Task.detached(priority: .userInitiated) { try work() }.value
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Open an existing task

    /// The task opened from disk. Everything in it is resolved from its current root.
    public private(set) var openedTask: OpenedTask?
    /// Photo selected in the opened task's list (packaged name).
    public var openedTaskSelection: String?
    private let taskOpener: TaskOpening?

    public var openedTaskSelectedPhoto: OpenedTaskPhoto? {
        guard let openedTask else { return nil }
        return openedTask.photos.first { $0.packagedName == openedTaskSelection } ?? openedTask.photos.first
    }

    /// Accepts a selects root, a task folder, a folder inside a task, or a `task-manifest.json`.
    public func openTask(at picked: URL) async {
        guard let taskOpener else { return }
        await runOpenTask { try taskOpener.open(picked) }
    }

    /// Opens another task of the same selects root.
    public func switchOpenedTask(to root: URL) async {
        guard let taskOpener, let location = openedTask?.location,
              let candidate = location.siblings.first(where: { $0.root == root }) else { return }
        await runOpenTask { try taskOpener.reload(location.switching(to: candidate)) }
    }

    /// Reads the task again from its current root (never from the original date folders).
    public func refreshOpenedTask() async {
        guard let taskOpener, let location = openedTask?.location else { return }
        await runOpenTask { try taskOpener.reload(location) }
    }

    public func closeOpenedTask() {
        openedTask = nil
        openedTaskSelection = nil
    }

    private func runOpenTask(_ work: @escaping @Sendable () throws -> OpenedTask) async {
        do {
            let opened = try await Task.detached(priority: .userInitiated) { try work() }.value
            openedTask = opened
            if let file = opened.taskFile, freezeRecordsReadable {
                let registered = TaskFreezeRules.registering(file, root: opened.root, into: freezeRecords)
                if registered != freezeRecords {
                    freezeRecords = registered
                    persistFreezeState()
                }
            }
            if !opened.photos.contains(where: { $0.packagedName == openedTaskSelection }) {
                openedTaskSelection = opened.photos.first?.packagedName
            }
        } catch let TaskLocateError.notFound(path, levels) {
            errorMessage = strings.taskNotFound(path: path, levels: levels)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Task share page (scopes + engine/version choice → share package)

    public private(set) var taskShare: TaskShareSnapshot?
    /// Counts awaiting the user's confirmation before a package is generated.
    public private(set) var taskSharePendingConfirmation: TaskShareSummary?
    public private(set) var lastTaskShare: TaskShareResult?

    private let taskSharer: TaskSharing?

    /// Task to share: the open two-engine review, else the opened task, else the package built last.
    public var taskShareCandidateRoot: URL? { dualReview?.packageRoot ?? openedTask?.root ?? lastPackage?.root }

    public func openTaskShare(packageRoot: URL) async {
        guard let taskSharer else { return }
        lastTaskShare = nil
        taskSharePendingConfirmation = nil
        await runShare { try taskSharer.load(packageRoot: packageRoot) }
    }

    public func closeTaskShare() {
        taskShare = nil
        taskSharePendingConfirmation = nil
    }

    /// One click = saved. The four scope buttons.
    public func setShareScope(_ packagedName: String, _ scope: ShareScope) async {
        guard let taskSharer, let root = taskShare?.packageRoot else { return }
        await runShare { try taskSharer.setScope(packageRoot: root, packagedName: packagedName, scope: scope) }
    }

    public func toggleShareOutput(_ packagedName: String, _ relativePath: String) async {
        guard let taskSharer, let root = taskShare?.packageRoot else { return }
        await runShare { try taskSharer.toggleOutput(packageRoot: root, packagedName: packagedName, relativePath: relativePath) }
    }

    public func resetShareOutputs(_ packagedName: String) async {
        guard let taskSharer, let root = taskShare?.packageRoot else { return }
        await runShare { try taskSharer.resetOutputs(packageRoot: root, packagedName: packagedName) }
    }

    /// Step 1: show the counts. With nothing to share, explain why instead.
    public func requestTaskShareBuild() {
        guard let summary = taskShare?.summary else { return }
        if let reason = summary.emptyReason {
            errorMessage = strings.taskShareEmptyReason(reason)
            taskSharePendingConfirmation = nil
        } else {
            taskSharePendingConfirmation = summary
        }
    }

    public func cancelTaskShareBuild() { taskSharePendingConfirmation = nil }

    /// Step 2: the user confirmed the counts.
    public func confirmTaskShareBuild() async {
        guard taskSharePendingConfirmation != nil, let taskSharer, let root = taskShare?.packageRoot else { return }
        taskSharePendingConfirmation = nil
        do {
            lastTaskShare = try await Task.detached(priority: .userInitiated) { try taskSharer.build(packageRoot: root) }.value
        } catch let TaskShareError.nothingToShare(reason) {
            errorMessage = strings.taskShareEmptyReason(reason)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runShare(_ work: @escaping @Sendable () throws -> TaskShareSnapshot) async {
        do {
            taskShare = try await Task.detached(priority: .userInitiated) { try work() }.value
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Export by date + shareable package

    public private(set) var isSharing = false
    /// Last share result; its per-photo list is shown until dismissed.
    public private(set) var shareResult: ShareResult?

    private let shareBuilder: SharePackageBuilding?

    /// Kept (P) photos of the open folder with their session state and capture day.
    public var shareCandidates: [ShareCandidate] {
        images.filter { mark(of: $0) == .keep }.map { url in
            let tracked = sessions[url]
            return ShareCandidate(original: url, workingCopy: tracked?.workingCopyURL, revision: tracked?.revision ?? 0,
                                  dayKey: importResult?.analyses[url]?.capture.dayKey)
        }
    }

    public var canShare: Bool { shareBuilder != nil && !isSharing && !shareCandidates.isEmpty }

    public func dismissShareResult() { shareResult = nil }

    /// "Darkroom_Share_<folder>_<yyyyMMdd-HHmm>"
    public func defaultShareName(at date: Date) -> String {
        defaultPackageName(at: date).replacingOccurrences(of: "Darkroom_", with: "Darkroom_Share_")
    }

    public func buildSharePackage(in destination: URL) async {
        guard canShare, let shareBuilder else { return }
        let candidates = shareCandidates
        let name = defaultShareName(at: clock())
        isSharing = true
        defer { isSharing = false }
        do {
            shareResult = try await Task.detached(priority: .userInitiated) {
                try shareBuilder.build(candidates: candidates, packageName: name, in: destination)
            }.value
        } catch let ExportError.rejected(rejection) {
            errorMessage = strings.exportRefused(rejection)
        } catch {
            errorMessage = strings.exportFailed(error.localizedDescription)
        }
    }

    // MARK: Multi-selection and batch check-out

    /// ⌘/⇧ selection over the visible filmstrip; `selection` is its primary photo.
    public private(set) var selectionSet = PhotoSelectionSet()
    public private(set) var batchProgress: (done: Int, total: Int)?
    /// Result of the last batch; failures are listed one by one in the UI.
    public private(set) var batchReport: BatchReport?

    private var isApplyingClick = false

    /// Selected photos in filmstrip order.
    public var selectedPhotos: [URL] { selectionSet.ordered(in: visibleImages) }

    public var isBatchRunning: Bool { batchProgress != nil }

    /// Filmstrip / group click with the modifier held at click time.
    public func click(_ url: URL, modifier: PhotoSelectionSet.Modifier) {
        var updated = selectionSet
        updated.click(url, modifier: modifier, visible: visibleImages)
        selectionSet = updated
        isApplyingClick = true
        selection = updated.primary
        isApplyingClick = false
    }

    public func dismissBatchReport() { batchReport = nil }

    /// ⌘E: one photo → normal check-out; several → batch.
    public func checkOutSelection() async {
        if selectedPhotos.count > 1 {
            await batchCheckOut()
        } else {
            await checkOut()
        }
    }

    /// Creates a session and working copy for every selected photo, in filmstrip order.
    /// Only the first success is opened in the editor; failures are recorded and skipped.
    public func batchCheckOut() async {
        let sources = selectedPhotos
        guard !sources.isEmpty, !isBusy, !isBatchRunning else { return }
        let editor = editorID
        let service = self.service
        batchReport = nil
        batchProgress = (0, sources.count)
        let report = await BatchCheckout.run(
            sources: sources,
            editorID: editor,
            create: { try await service.createSession(source: $0, editorID: editor) },
            open: { try await service.reopen(session: $0.session, manifest: $0.manifest, editorID: editor) },
            progress: { [weak self] done, total in await MainActor.run { self?.batchProgress = (done, total) } }
        )
        for entry in report.entries {
            guard let created = entry.created else { continue }
            let original = await service.verifyOriginal(of: created.manifest)
            sessions[entry.source] = TrackedSession(source: entry.source, session: created.session,
                                                    manifest: created.manifest, editorID: editor, original: original)
        }
        batchProgress = nil
        batchReport = report
    }

    // MARK: Review queue (original vs. edited)

    public private(set) var reviewDecisions: [ReviewKey: ReviewDecision] = [:]
    /// True while the user steps through the queue; the comparison view is shown.
    public private(set) var isReviewing = false
    public private(set) var reviewError: String?

    private let reviewStore: ReviewStoring?
    private var reviewWritesBlocked = false
    private var pendingReviewSave: Task<Void, Never>?

    /// Every tracked session with a reclaimed edit, at its current revision.
    public var reviewItems: [ReviewItem] {
        ReviewQueue.items(
            candidates: sessions.values.map { ReviewCandidate(source: $0.source, sessionID: $0.session.sessionID, revision: $0.revision) },
            decisions: reviewDecisions
        )
    }

    public var reviewProgress: ReviewProgress { ReviewQueue.progress(reviewItems) }

    public var currentReviewItem: ReviewItem? { selection.flatMap { url in reviewItems.first { $0.source == url } } }

    /// Starts at the first pending edit (or the first item when all are reviewed) and shows the comparison.
    public func startReview() {
        let items = reviewItems
        guard let first = ReviewQueue.nextPending(after: nil, in: items) ?? items.first else { return }
        isReviewing = true
        show(first)
    }

    public func stopReview() {
        isReviewing = false
        comparison.deactivate()
    }

    /// Approves the edit shown now, saves the decision and moves to the next pending one.
    public func approveCurrent(note: String? = nil) { decideCurrent(.approved, note: note) }

    /// Sends the edit back for more work, saves the decision and moves to the next pending one.
    public func sendBackCurrent(note: String? = nil) { decideCurrent(.sentBack, note: note) }

    /// Reopens the working copy of a sent-back edit; the next save becomes a new pending revision.
    public func reopenCurrentInEditor() async {
        guard let item = currentReviewItem, item.status == .sentBack, let tracked = sessions[item.source] else { return }
        do {
            try await service.reopen(session: tracked.session, manifest: tracked.manifest, editorID: editorID)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func waitForPendingReviewSaves() async { await pendingReviewSave?.value }

    private func decideCurrent(_ verdict: ReviewDecision.Verdict, note: String?) {
        guard let item = currentReviewItem else { return }
        reviewDecisions[item.key] = ReviewDecision(verdict: verdict, note: note, decidedAt: clock())
        persistReviewDecisions()
        if isReviewing, let next = ReviewQueue.nextPending(after: item.source, in: reviewItems) {
            show(next)
        }
    }

    private func show(_ item: ReviewItem) {
        if selection != item.source { selection = item.source }
        if !comparison.isActive { comparison.activate() }
    }

    private func persistReviewDecisions() {
        guard let reviewStore, !reviewWritesBlocked else { return }
        let snapshot = reviewDecisions
        let previous = pendingReviewSave
        pendingReviewSave = Task { [weak self] in
            await previous?.value
            let failure = await Task.detached(priority: .utility) { () -> String? in
                do { try reviewStore.save(snapshot); return nil } catch { return error.localizedDescription }
            }.value
            if let failure { self?.reviewError = failure }
        }
    }

    private func loadReviewDecisions() async {
        guard let reviewStore else { return }
        do {
            let loaded = try await Task.detached(priority: .userInitiated) { try reviewStore.load() }.value
            reviewDecisions = loaded.merging(reviewDecisions) { _, live in live }
            reviewError = nil
        } catch {
            reviewWritesBlocked = true
            reviewError = strings.reviewLoadFailed(error.localizedDescription)
        }
    }

    // MARK: Task packages (Lightroom + Capture One)

    public private(set) var isBuildingPackages = false
    public private(set) var packageNotice: String?
    public private(set) var lastPackage: TaskPackageResult?

    private let packageBuilder: TaskPackageBuilding?
    private let clock: @Sendable () -> Date

    // MARK: Task scope, conditions, freeze and revisions

    /// Freeze records of created tasks (see `TaskFreezeRules`).
    public private(set) var freezeRecords: [TaskFreezeRecord] = []
    /// False after the freeze file failed to load: nothing is overwritten and no task is created.
    public private(set) var freezeRecordsReadable = true
    /// The task whose list is being changed in a new revision; `nil` = no revision open.
    public private(set) var revisionDraft: TaskFreezeRecord?
    /// Why the last mark or requirement change was refused (frozen photo).
    public private(set) var freezeNotice: String? {
        didSet { if let freezeNotice { scheduleNoticeClear(.freeze, freezeNotice) } }
    }
    public private(set) var freezeError: String?
    /// The user's final style and notes per photo (`CullKey`).
    public private(set) var requirements: [String: PhotoRequirement] = [:]
    private let freezeStore: TaskFreezeStoring?
    private let requirementStore: PhotoRequirementStoring?
    private var pendingFreezeSave: Task<Void, Never>?
    private var pendingRequirementSave: Task<Void, Never>?
    private var requirementWritesBlocked = false

    /// The open folder, narrowed to the chosen capture day. A revision keeps its task's scope.
    public var taskScope: TaskScope? {
        guard let folder else { return nil }
        return TaskScope(folderPath: CullKey.of(folder), day: revisionDraft?.scope.day ?? dayFilter)
    }

    public var scopeImages: [URL] {
        guard let scope = taskScope else { return [] }
        return images.filter { scope.day == nil || importResult?.analyses[$0]?.capture.dayKey == scope.day }
    }

    public var taskBuildCheck: TaskBuildCheck {
        TaskFreezeRules.check(scopeKeys: scopeImages.map(CullKey.of), marks: marks, records: freezeRecords,
                              revising: revisionDraft?.seriesID, recordsReadable: freezeRecordsReadable)
    }

    /// The frozen task that holds `url`'s decision, if any (a revision being edited does not hold).
    public func freezeHolder(of url: URL) -> TaskFreezeRecord? {
        TaskFreezeRules.lock(for: CullKey.of(url), records: freezeRecords, revising: revisionDraft?.seriesID)
    }

    public func isFrozen(_ url: URL) -> Bool { freezeHolder(of: url) != nil }

    /// The newest frozen task holding photos of the current scope (what "New Revision" revises).
    public var revisableTask: TaskFreezeRecord? {
        guard revisionDraft == nil else { return nil }
        let holders = scopeImages.compactMap(freezeHolder(of:))
        guard let newest = holders.max(by: { $0.frozenAt < $1.frozenAt }) else { return nil }
        return TaskFreezeRules.latest(series: newest.seriesID, records: freezeRecords)
    }

    public var nextRevisionNumber: Int? {
        revisionDraft.map { TaskFreezeRules.nextRevision(series: $0.seriesID, records: freezeRecords) }
    }

    /// Where a revision goes by default: next to the task it revises.
    public var revisionDefaultFolder: URL? {
        revisionDraft.map { URL(fileURLWithPath: $0.taskRoot).deletingLastPathComponent() }
    }

    /// Unlocks the list of `revisableTask` for a new revision. The old task stays untouched.
    public func startRevision() {
        guard let task = revisableTask else { return }
        revisionDraft = task
        dayFilter = task.scope.day
        freezeNotice = nil
        persistFreezeState()
    }

    /// Drops the revision and puts every decision, style and note back as frozen.
    public func cancelRevision() {
        guard let draft = revisionDraft else { return }
        for (key, mark) in draft.marks { marks[key] = mark }
        for key in draft.marks.keys { requirements[key] = draft.requirements[key] }
        revisionDraft = nil
        persistMarks()
        persistRequirements()
        persistFreezeState()
    }

    // MARK: Move rejects to the Trash (separate from marking, redo and revisions)

    /// The plan waiting for the user's confirmation; nothing moves until `confirmTrashRejects`.
    public private(set) var pendingTrash: TrashPlan?
    /// Last executed move, kept so it can be put back.
    public private(set) var lastTrash: TrashReport?
    public private(set) var trashNotice: String? {
        didSet { if let trashNotice { scheduleNoticeClear(.trash, trashNotice) } }
    }
    private let rejectTrasher: RejectTrashing?

    public enum TrashScope: Sendable { case selection, allRejected }

    public func trashPlan(_ scope: TrashScope) -> TrashPlan {
        let photos: [URL]
        switch scope {
        case .selection: photos = selectedPhotos.isEmpty ? (selection.map { [$0] } ?? []) : selectedPhotos
        case .allRejected: photos = images.filter { mark(of: $0) == .reject }
        }
        return RejectTrashRules.plan(photos: photos, marks: marks, frozenBy: freezeHolder(of:), checkedOut: Set(sessions.keys),
                                     folderListing: { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [] })
    }

    public var canTrashRejects: Bool { rejectTrasher != nil && !trashPlan(.selection).items.isEmpty }

    /// Step 1: show what would move. With nothing movable, say why (frozen first).
    public func requestTrashRejects(_ scope: TrashScope = .selection) {
        guard rejectTrasher != nil else { return }
        let plan = trashPlan(scope)
        if plan.items.isEmpty {
            pendingTrash = nil
            errorMessage = strings.trashRefused(plan)
        } else {
            pendingTrash = plan
        }
    }

    public func cancelTrashRejects() { pendingTrash = nil }

    /// Step 2: only after an explicit confirmation. Re-checks the plan first (marks or the
    /// freeze may have changed while the dialog was open).
    public func confirmTrashRejects() async {
        guard let rejectTrasher, let pending = pendingTrash else { return }
        pendingTrash = nil
        let fresh = RejectTrashRules.plan(photos: pending.items.map(\.photo), marks: marks, frozenBy: freezeHolder(of:),
                                          checkedOut: Set(sessions.keys),
                                          folderListing: { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [] })
        guard !fresh.items.isEmpty else {
            errorMessage = strings.trashRefused(fresh)
            return
        }
        let report = await Task.detached(priority: .userInitiated) { rejectTrasher.execute(fresh) }.value
        removeFromList(Set(report.movedPhotos))
        lastTrash = report.movedPhotos.isEmpty ? lastTrash : report
        trashNotice = strings.trashedLine(report, blocked: fresh.blocked.count + pending.blocked.count)
        if !report.failed.isEmpty { errorMessage = strings.trashFailed(report) }
    }

    /// Puts the last moved photos (and sidecars) back and lists them again as rejected.
    public func restoreLastTrash() async {
        guard let rejectTrasher, let report = lastTrash else { return }
        let restored = await Task.detached(priority: .userInitiated) { rejectTrasher.restore(report.files) }.value
        lastTrash = nil
        let back = report.movedPhotos.filter { photo in restored.contains { $0.original == photo } }
        for photo in back { marks[CullKey.of(photo)] = .reject }
        persistMarks()
        if let folder { await open(folder: folder) }
        if let first = back.first, images.contains(first) { selection = first }
        trashNotice = strings.trashRestoredLine(back.count, of: report.movedPhotos.count)
    }

    /// No ghost entries: the photo leaves the list, stacks, analyses, marks and requirements.
    private func removeFromList(_ gone: Set<URL>) {
        guard !gone.isEmpty else { return }
        let visibleBefore = visibleImages
        images.removeAll { gone.contains($0) }
        importResult = importResult?.removing(gone)
        stackSet = stackSet.removing(gone)
        selectedStackIDs = selectedStackIDs.filter { stackSet.entry($0) != nil }
        if let open = openStackID, stackSet.entry(open) == nil { openStackID = nil }
        setUnreviewed(unreviewedAlternates.subtracting(gone.map(CullKey.of)))
        for photo in gone {
            marks[CullKey.of(photo)] = nil
            requirements[CullKey.of(photo)] = nil
        }
        persistMarks()
        persistRequirements()
        if let current = selection, gone.contains(current) {
            let index = visibleBefore.firstIndex(of: current) ?? 0
            selection = visibleBefore.dropFirst(index).first { !gone.contains($0) }
                ?? visibleBefore.prefix(index).last { !gone.contains($0) }
        }
        selectionSet = PhotoSelectionSet(single: selection)
    }

    // MARK: Final requirement (style + ticked suggestions + note)

    /// Last "copied" / "synced to the task" message.
    public private(set) var requirementNotice: String? {
        didSet { if let requirementNotice { scheduleNoticeClear(.requirement, requirementNotice) } }
    }
    private let requirementSync: TaskRequirementSyncing?
    private let clipboard: ClipboardWriting?
    private var pendingRequirementSync: Task<Void, Never>?

    public func requirement(of url: URL) -> PhotoRequirement { requirements[CullKey.of(url)] ?? PhotoRequirement() }

    /// Rule-based suggestions for one photo, each shown as a checkbox.
    public func requirementSuggestions(of url: URL) -> [RequirementSuggestion] {
        let analysis = importResult?.analyses[url]
        return RequirementSuggestionRules.suggestions(label: analysis?.label, hasFaces: !(analysis?.faceBoxes.isEmpty ?? true),
                                                      metrics: analysis?.metrics)
    }

    public func isChecked(_ suggestion: RequirementSuggestion, of url: URL) -> Bool {
        requirement(of: url).isChecked(suggestion)
    }

    public func finalRequirement(of url: URL) -> FinalRequirement {
        FinalRequirement.resolve(label: label(of: url), suggestions: requirementSuggestions(of: url), requirement: requirement(of: url))
    }

    public func analysis(of url: URL) -> PhotoAnalysis? { importResult?.analyses[url] }

    /// The two style buttons: choosing the category's own style puts the photo back on the
    /// default (so it follows the category again); the other style is a manual choice.
    public func chooseStyle(_ style: LookStyle) {
        guard let selection else { return }
        setFinalStyle(style == RequirementSuggestionRules.defaultStyle(for: label(of: selection)) ? nil : style)
    }

    /// `nil` puts the photo back on the category default.
    public func setFinalStyle(_ style: LookStyle?) {
        updateRequirement { $0.style = style }
    }

    /// Saved on every change ("as you type").
    public func setNote(_ note: String) {
        updateRequirement { $0.note = note.isEmpty ? nil : note }
    }

    /// Ticks or unticks one suggestion of the selected photo; saved per photo.
    public func toggleSuggestion(_ suggestion: RequirementSuggestion) {
        guard let selection else { return }
        let checked = isChecked(suggestion, of: selection)
        updateRequirement { requirement in
            // Back on the default → forget the override.
            if !checked == suggestion.isCheckedByDefault { requirement.checks[suggestion.id] = nil } else { requirement.checks[suggestion.id] = !checked }
        }
    }

    /// Puts the selected photo's final requirement on the clipboard.
    public func copyFinalRequirement() {
        guard let selection, let clipboard else { return }
        clipboard.write(finalRequirement(of: selection).text)
        requirementNotice = strings.text("Final requirement copied.")
    }

    /// Requirements stay editable after freezing (the photo list does not). A kept photo of a
    /// frozen task is written through to that task.
    private func updateRequirement(_ change: (inout PhotoRequirement) -> Void) {
        guard let selection else { return }
        let key = CullKey.of(selection)
        var requirement = requirements[key] ?? PhotoRequirement()
        change(&requirement)
        guard requirement != (requirements[key] ?? PhotoRequirement()) else { return }
        requirements[key] = requirement.isEmpty ? nil : requirement
        persistRequirements()
        syncFrozenRequirement(selection)
    }

    /// Seconds without changes before a frozen task's files are rewritten (one write per pause,
    /// not per keystroke). Tests set 0.
    public var requirementSyncDelay: Double = 0.8
    private var queuedRequirementSyncs: [String: URL] = [:]
    private var requirementSyncDebounce: Task<Void, Never>?

    /// Queues the write-through to the frozen task; the latest requirement is written after a pause.
    private func syncFrozenRequirement(_ url: URL) {
        let key = CullKey.of(url)
        guard requirementSync != nil, let holder = freezeHolder(of: url), holder.marks[key] == .keep else { return }
        queuedRequirementSyncs[key] = url
        requirementSyncDebounce?.cancel()
        let delay = requirementSyncDelay
        requirementSyncDebounce = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            self?.flushRequirementSyncs()
        }
    }

    /// Writes every queued requirement now (after the pause, or before waiting / quitting).
    public func flushRequirementSyncs() {
        requirementSyncDebounce?.cancel()
        requirementSyncDebounce = nil
        let queued = queuedRequirementSyncs.values.sorted { $0.path < $1.path }
        queuedRequirementSyncs = [:]
        for url in queued { performRequirementSync(url) }
    }

    private func performRequirementSync(_ url: URL) {
        let key = CullKey.of(url)
        guard let requirementSync, let holder = freezeHolder(of: url), holder.marks[key] == .keep else { return }
        let root = URL(fileURLWithPath: holder.taskRoot), final = finalRequirement(of: url)
        let previous = pendingRequirementSync
        pendingRequirementSync = Task { [weak self] in
            await previous?.value
            let outcome = await Task.detached(priority: .utility) { () -> Result<TaskRequirementSyncResult, Error> in
                Result { try requirementSync.update(taskRoot: root, persistencePath: key, requirement: final) }
            }.value
            guard let self else { return }
            switch outcome {
            case let .success(result):
                if let index = freezeRecords.firstIndex(where: { $0.taskID == holder.taskID }) {
                    freezeRecords[index].requirements[key] = requirements[key]
                    persistFreezeState()
                }
                if result.changed { requirementNotice = strings.requirementSyncedLine(packageName: holder.packageName, recheck: result.recheck) }
            case let .failure(error):
                freezeError = strings.requirementSyncFailed(error.localizedDescription)
            }
        }
    }

    /// True (and a notice) when `url` belongs to a frozen task.
    private func refuseIfFrozen(_ url: URL) -> Bool {
        guard let holder = freezeHolder(of: url) else { return false }
        freezeNotice = strings.frozenPhotoNotice(holder)
        return true
    }

    private func persistFreezeState() {
        guard let freezeStore, freezeRecordsReadable else { return }
        let state = TaskFreezeState(records: freezeRecords, revisingSeriesID: revisionDraft?.seriesID)
        let previous = pendingFreezeSave
        pendingFreezeSave = Task { [weak self] in
            await previous?.value
            let failure = await Task.detached(priority: .utility) { () -> String? in
                do { try freezeStore.save(state); return nil } catch { return error.localizedDescription }
            }.value
            if let failure { self?.freezeError = failure }
        }
    }

    // MARK: Recognize moved or renamed photos by content (design review item 3)

    private let photoIndexStore: PhotoIndexStoring?
    private var photoIndex: [String: String] = [:]
    private var photoIndexLoaded = false
    /// Identity of each photo of the open folder.
    private var identities: [URL: String] = [:]
    private var relinkTask: Task<Void, Never>?
    private var pendingIndexSave: Task<Void, Never>?

    public func waitForRelink() async { await relinkTask?.value }

    private func startRelink(_ urls: [URL], folder: URL) {
        guard let photoIndexStore else { return }
        relinkTask?.cancel()
        identities = [:]
        relinkTask = Task { [weak self] in
            let loadIndex = !(self?.photoIndexLoaded ?? true)
            let (found, stored) = await Task.detached(priority: .utility) { () -> ([URL: String], [String: String]?) in
                var found: [URL: String] = [:]
                for url in urls {
                    if Task.isCancelled { break }
                    if let identity = PhotoIdentity.quick(url) { found[url] = identity }
                }
                return (found, loadIndex ? ((try? photoIndexStore.load()) ?? [:]) : nil)
            }.value
            guard let self, !Task.isCancelled, self.folder == folder else { return }
            if let stored {
                photoIndex = stored.merging(photoIndex) { _, live in live }
                photoIndexLoaded = true
            }
            identities = found
            applyRelink()
        }
    }

    private func applyRelink() {
        let known = Set(marks.keys).union(requirements.keys)
        let current = images.compactMap { url in identities[url].map { (key: CullKey.of(url), identity: $0) } }
        let moves = PhotoRelink.plan(current: current, known: known, index: photoIndex,
                                     exists: { FileManager.default.fileExists(atPath: $0) })
        if !moves.isEmpty {
            for (old, new) in moves {
                if let mark = marks.removeValue(forKey: old) { marks[new] = mark }
                if let requirement = requirements.removeValue(forKey: old) { requirements[new] = requirement }
            }
            setUnreviewed(Set(unreviewedAlternates.map { moves[$0] ?? $0 }))
            freezeRecords = freezeRecords.map { record in
                var marks = record.marks, requirements = record.requirements
                for (old, new) in moves {
                    if let mark = marks.removeValue(forKey: old) { marks[new] = mark }
                    if let requirement = requirements.removeValue(forKey: old) { requirements[new] = requirement }
                }
                return TaskFreezeRecord(taskID: record.taskID, seriesID: record.seriesID, revision: record.revision,
                                        packageName: record.packageName, taskRoot: record.taskRoot, frozenAt: record.frozenAt,
                                        scope: record.scope, marks: marks, requirements: requirements)
            }
            persistMarks()
            persistRequirements()
            persistFreezeState()
            relinkNotice = strings.relinkedLine(moves.count)
        }
        updatePhotoIndex()
    }

    /// Shown once after marks were carried over to moved or renamed photos.
    public private(set) var relinkNotice: String? {
        didSet { if let relinkNotice { scheduleNoticeClear(.relink, relinkNotice) } }
    }

    /// Remembers under which key each decided photo of the open folder lives now.
    private func updatePhotoIndex() {
        guard let photoIndexStore, photoIndexLoaded else { return }
        var changed = false
        for url in images {
            let key = CullKey.of(url)
            guard let identity = identities[url], marks[key] != nil || requirements[key] != nil, photoIndex[identity] != key else { continue }
            photoIndex[identity] = key
            changed = true
        }
        guard changed else { return }
        let snapshot = photoIndex
        let previous = pendingIndexSave
        pendingIndexSave = Task {
            await previous?.value
            _ = await Task.detached(priority: .utility) { try? photoIndexStore.save(snapshot) }.value
        }
    }

    private func persistRequirements() {
        updatePhotoIndex()
        guard let requirementStore, !requirementWritesBlocked else { return }
        let snapshot = requirements
        let previous = pendingRequirementSave
        pendingRequirementSave = Task { [weak self] in
            await previous?.value
            let failure = await Task.detached(priority: .utility) { () -> String? in
                do { try requirementStore.save(snapshot); return nil } catch { return error.localizedDescription }
            }.value
            if let failure { self?.freezeError = failure }
        }
    }

    /// Waits for queued freeze and requirement saves (tests, quit).
    public func waitForPendingTaskStateSaves() async {
        flushRequirementSyncs()
        await pendingRequirementSync?.value
        await pendingFreezeSave?.value
        await pendingRequirementSave?.value
        await pendingAutoAlternateSave?.value
        await pendingIndexSave?.value
    }

    private func loadTaskState() async {
        if let freezeStore {
            do {
                let state = try await Task.detached(priority: .userInitiated) { try freezeStore.load() }.value
                freezeRecords = state.records + freezeRecords.filter { live in !state.records.contains { $0.taskID == live.taskID } }
                if revisionDraft == nil, let series = state.revisingSeriesID {
                    revisionDraft = TaskFreezeRules.latest(series: series, records: freezeRecords)
                }
                freezeRecordsReadable = true
                freezeError = nil
            } catch {
                freezeRecordsReadable = false
                freezeError = error.localizedDescription
            }
        }
        if let requirementStore {
            do {
                let loaded = try await Task.detached(priority: .userInitiated) { try requirementStore.load() }.value
                requirements = loaded.merging(requirements) { _, live in live }
            } catch {
                requirementWritesBlocked = true
                freezeError = error.localizedDescription
            }
        }
    }

    /// Kept (P) photos of the scope, in folder order, with their final requirements.
    public var packageItems: [TaskPackageItem] {
        scopeImages.filter { mark(of: $0) == .keep }.map { url in
            TaskPackageItem(source: url, mark: .keep, label: label(of: url), suggestions: suggestions(of: url),
                            requirement: finalRequirement(of: url))
        }
    }

    /// The toolbar button: with unmet conditions, explain them (no folder picker) and return
    /// false. Warnings about the task appear only here, not in the culling screen.
    /// Returns true when a scope confirmation is now waiting (`pendingBuildConfirmation`).
    public func requestBuildTask() -> Bool {
        guard packageBuilder != nil, !isBuildingPackages else { return false }
        let check = taskBuildCheck
        guard check.canBuild, let scope = taskScope else {
            errorMessage = strings.taskBuildBlocked(check)
            return false
        }
        pendingBuildConfirmation = TaskBuildConfirmation(scope: scope, scopeCount: check.scopeCount, keepCount: check.keep,
                                                         revision: nextRevisionNumber)
        return true
    }

    /// The scope said before a task is created; the folder picker comes only after "Continue".
    public private(set) var pendingBuildConfirmation: TaskBuildConfirmation?

    /// "Continue": true when the confirmed scope is still the current one (nothing changed meanwhile).
    public func confirmBuildScope() -> Bool {
        guard let pending = pendingBuildConfirmation else { return false }
        pendingBuildConfirmation = nil
        return pending.scope == taskScope && taskBuildCheck.canBuild
    }

    public func cancelBuildScope() { pendingBuildConfirmation = nil }

    /// The two-engine review's launcher: explanation and recent task packages.
    public var isShowingReviewLauncher = false

    public var recentTaskPackages: [RecentTaskPackage] {
        var extra: [RecentTaskPackage] = []
        if let task = openedTask { extra.append(RecentTaskPackage(root: task.root, name: task.packageName, createdAt: task.createdAt)) }
        if let built = lastPackage {
            extra.append(RecentTaskPackage(root: built.root, name: built.root.lastPathComponent, createdAt: built.task?.createdAt))
        }
        return RecentTaskPackage.list(records: freezeRecords, extra: extra)
    }

    public var canBuildPackages: Bool { packageBuilder != nil && !isBuildingPackages && taskBuildCheck.canBuild }

    /// "Darkroom_<folder>_<yyyyMMdd-HHmm>"
    public func defaultPackageName(at date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = strings.timeZone
        formatter.dateFormat = "yyyyMMdd-HHmm"
        return "Darkroom_\(folder?.lastPathComponent ?? "Photos")_\(formatter.string(from: date))"
    }

    /// Creates the task (or the open revision) for the kept photos of the scope inside
    /// `destination`. Refuses with every unmet condition when the scope is not ready.
    public func buildTaskPackages(in destination: URL) async {
        guard let packageBuilder, !isBuildingPackages else { return }
        let check = taskBuildCheck
        guard check.canBuild, let scope = taskScope else {
            errorMessage = strings.taskBuildBlocked(check)
            return
        }
        let items = packageItems
        let scopeKeys = scopeImages.map(CullKey.of)
        var request = TaskBuildRequest(items: items, packageName: defaultPackageName(at: clock()), destination: destination, scope: scope)
        let draft = revisionDraft
        if let draft {
            let revision = TaskFreezeRules.nextRevision(series: draft.seriesID, records: freezeRecords)
            request.revision = revision
            request.revisionOf = draft.link
            request.seriesID = draft.seriesID
            request.packageName = TaskRevisionNaming.packageName(base: TaskRevisionNaming.base(of: draft.packageName), revision: revision)
        }
        isBuildingPackages = true
        defer { isBuildingPackages = false }
        do {
            let built = request
            let result = try await Task.detached(priority: .userInitiated) { try packageBuilder.build(built) }.value
            lastPackage = result
            let task = result.task
            let record = TaskFreezeRecord(
                taskID: task?.taskID ?? result.root.lastPathComponent, seriesID: task?.seriesID ?? result.root.lastPathComponent,
                revision: task?.revision ?? request.revision, packageName: result.root.lastPathComponent,
                taskRoot: result.root.path, frozenAt: task?.createdAt ?? clock(), scope: scope,
                marks: Dictionary(uniqueKeysWithValues: scopeKeys.compactMap { key in marks[key].map { (key, $0) } }),
                requirements: Dictionary(uniqueKeysWithValues: scopeKeys.compactMap { key in requirements[key].map { (key, $0) } })
            )
            freezeRecords.append(record)
            revisionDraft = nil
            freezeNotice = nil
            persistFreezeState()
            packageNotice = draft.map { strings.revisionCreatedLine(record, parent: $0) }
                ?? strings.packagesCreatedLine(count: items.count, packageName: result.root.lastPathComponent,
                                               folderName: destination.lastPathComponent)
        } catch let ExportError.rejected(rejection) {
            errorMessage = strings.exportRefused(rejection)
        } catch {
            errorMessage = strings.exportFailed(error.localizedDescription)
        }
    }

    // MARK: Looks (Leica / Zeiss)

    /// Look shown in the preview; `nil` = as shot. Reset when the selection changes.
    public var previewLook: LookStyle?
    public private(set) var isExportingLook = false
    /// Last rendered-export message for the selected photo.
    public private(set) var lookNotice: String?

    private let renderedExporter: RenderedExporting?

    public var canExportLook: Bool { selection != nil && previewLook != nil && renderedExporter != nil && !isExportingLook }

    /// Renders the selected original with `previewLook` and exports it into `folder` as JPEG.
    /// Guardrail refusals and failures go to `errorMessage`; the original is only read.
    public func exportLook(to folder: URL) async {
        guard canExportLook, let source = selection, let style = previewLook, let renderedExporter else { return }
        isExportingLook = true
        defer { isExportingLook = false }
        do {
            let written = try await Task.detached(priority: .userInitiated) {
                try renderedExporter.export(source: source, style: style, to: folder)
            }.value
            if selection == source {
                lookNotice = strings.lookExportedLine(fileName: written.lastPathComponent, style: style,
                                                      folderName: folder.lastPathComponent)
            }
        } catch let ExportError.rejected(rejection) {
            errorMessage = strings.exportRefused(rejection)
        } catch {
            errorMessage = strings.exportFailed(error.localizedDescription)
        }
    }

    // MARK: Import and grouping

    /// Day → similarity groups for the open folder; `nil` until the first import finishes.
    public private(set) var importResult: ImportResult?
    public private(set) var isImporting = false
    /// Photos analyzed so far in the running import; `nil` when no import runs.
    public private(set) var importProgress: ImportProgress?
    /// Bumped on every new import, so a cancelled import's late progress is ignored.
    private var importGeneration = 0
    /// Stacks are the first screen after import; the filmstrip lists every photo.
    public var browseMode: BrowseMode = .stacks

    public enum BrowseMode: String, CaseIterable, Sendable {
        case stacks, strip
    }

    // MARK: Stacks (merge similar photos first, then pick inside the stack)

    public private(set) var stackSet = StackSet()
    /// Stack shown for picking; `nil` = the stack overview.
    public private(set) var openStackID: String?
    /// Stacks ⌘-clicked in the overview, for merging.
    public private(set) var selectedStackIDs: Set<String> = []
    /// Capture day filter ("yyyy-MM-dd"); `nil` = all days.
    public var dayFilter: String?
    /// Face-based scene filter; `nil` = all scenes.
    public var sceneFilter: SceneLabel?

    /// All stacks, sharpest photo first in each, ordered by capture time.
    public var stacks: [PhotoStack] { PhotoStacking.stacks(stackSet, analyses: importResult?.analyses ?? [:]) }

    public var visibleStacks: [PhotoStack] {
        PhotoStacking.visible(stacks, day: dayFilter, scene: sceneFilter, cull: filter, marks: marks)
            .filter { contentCategory.includes($0.label) }
    }

    public var openStack: PhotoStack? { openStackID.flatMap { id in stacks.first { $0.id == id } } }

    public var stackProgress: StackProgress { PhotoStacking.progress(stacks, marks: marks, unreviewed: unreviewedAlternates) }

    /// Days present in the analyzed photos, for the day filter.
    public var availableDays: [String] {
        Array(Set((importResult?.analyses.values).map { $0.map(\.capture.dayKey) } ?? [])).sorted()
    }

    public func isDecided(_ stack: PhotoStack) -> Bool { PhotoStacking.isDecided(stack, marks: marks, unreviewed: unreviewedAlternates) }

    /// Alternates filled in automatically by "keep this one" and not looked at yet. They are
    /// real alternates in `marks.json`, but the stack counts as decided only once the user has
    /// seen them: by "Finish stack, next" or by marking the photo by hand (design review item 6).
    public private(set) var unreviewedAlternates: Set<String> = []
    private let autoAlternateStore: AutoAlternateStoring?
    private var pendingAutoAlternateSave: Task<Void, Never>?

    public func isUnreviewedAlternate(_ url: URL) -> Bool { unreviewedAlternates.contains(CullKey.of(url)) }

    private func setUnreviewed(_ keys: Set<String>) {
        guard keys != unreviewedAlternates else { return }
        unreviewedAlternates = keys
        guard let autoAlternateStore else { return }
        let snapshot = keys
        let previous = pendingAutoAlternateSave
        pendingAutoAlternateSave = Task {
            await previous?.value
            _ = await Task.detached(priority: .utility) { try? autoAlternateStore.save(snapshot) }.value
        }
    }

    private func loadAutoAlternates() async {
        guard let autoAlternateStore else { return }
        if let loaded = try? await Task.detached(priority: .userInitiated, operation: { try autoAlternateStore.load() }).value {
            // Only photos that are still alternates; a later hand mark wins.
            unreviewedAlternates = loaded.union(unreviewedAlternates).filter { marks[$0] == .alternate }
        }
    }

    /// Opens a stack for picking and shows its cover (the sharpest photo).
    public func openStack(_ id: String) {
        guard let stack = stacks.first(where: { $0.id == id }) else { return }
        openStackID = id
        selectedStackIDs = []
        selection = stack.cover
    }

    public func closeStack() { openStackID = nil }

    /// ⌘-click in the overview.
    public func toggleStackSelection(_ id: String) {
        if selectedStackIDs.contains(id) { selectedStackIDs.remove(id) } else { selectedStackIDs.insert(id) }
    }

    /// Photos the user marked by hand in this session (including back to undecided). The
    /// automatic "others become alternate" rule never touches them. Memory only: after a
    /// relaunch every saved mark is protected anyway because the rule only fills undecided photos.
    public private(set) var manuallyMarked: Set<String> = []
    /// Shown when "finish stack, next" finds no undecided stack left.
    public private(set) var stackNotice: String? {
        didSet { if let stackNotice { scheduleNoticeClear(.stack, stackNotice) } }
    }

    /// Keeps `photo`; other undecided photos of its stack that were not set by hand become
    /// alternate. Saves in the unchanged four-state format. Stays on the current stack.
    public func pick(_ photo: URL) {
        guard let stack = stacks.first(where: { $0.photos.contains(photo) }) else { return }
        if let frozen = stack.photos.first(where: isFrozen) { _ = refuseIfFrozen(frozen); return }
        manuallyMarked.insert(CullKey.of(photo))
        let updated = PhotoStacking.pick(photo, in: stack, marks: marks, manual: manuallyMarked)
        selection = photo
        guard updated != marks else { return }
        let filled = PhotoStacking.autoFilled(before: marks, after: updated, in: stack)
        marks = updated
        setUnreviewed(unreviewedAlternates.union(filled).subtracting([CullKey.of(photo)]))
        persistMarks()
    }

    /// Sets one photo's mark inside a stack (keep, alternate, reject, or `nil` = undecided).
    /// Only that photo changes; the stack stays open.
    public func markInStack(_ photo: URL, _ mark: CullMark?) {
        selection = photo
        setMark(mark)
    }

    /// "Finish stack, next": the only way (besides choosing a stack by hand) to leave the
    /// open stack. Opens the next undecided stack after it; with none left, back to the overview.
    public func finishStackAndAdvance() {
        guard let current = openStackID else { return }
        // Finishing the stack means its automatic alternates were looked at.
        if let stack = openStack { setUnreviewed(unreviewedAlternates.subtracting(stack.photos.map(CullKey.of))) }
        if let next = PhotoStacking.nextUndecided(after: current, in: visibleStacks, marks: marks, unreviewed: unreviewedAlternates,
                                                  skippingCurrent: true) {
            stackNotice = nil
            openStack(next.id)
        } else {
            openStackID = nil
            stackNotice = strings.text("Every stack is decided.")
        }
    }

    /// Takes the selected photo out of the open stack into a stack of its own.
    public func splitSelectedOut() {
        guard let photo = selection, let open = openStack, open.photos.contains(photo), open.count > 1 else { return }
        stackSet.split(photo)
        if let remaining = openStack { selection = remaining.cover }
    }

    /// Every photo of the open stack becomes its own stack; back to the overview.
    public func splitOpenStack() {
        guard let id = openStackID else { return }
        stackSet.splitAll(id)
        openStackID = nil
    }

    /// Merges the ⌘-selected stacks, in overview order, into the first one.
    public func mergeSelectedStacks() {
        let ids = stacks.map(\.id).filter(selectedStackIDs.contains)
        guard ids.count >= 2 else { return }
        stackSet.merge(ids)
        selectedStackIDs = []
    }

    private let importer: PhotoImporting?
    private var importTask: Task<Void, Never>?

    public func waitForImport() async { await importTask?.value }

    public func label(of url: URL) -> SceneLabel? { importResult?.analyses[url]?.label }

    public func metrics(of url: URL) -> PhotoMetrics? { importResult?.analyses[url]?.metrics }

    /// Hints only: they never change a photo's culling mark.
    public func suggestions(of url: URL) -> [EditSuggestion] { importResult?.analyses[url]?.suggestions ?? [] }

    /// Groups filtered by the culling filter; empty groups and days are dropped.
    public var displayDays: [ImportedDay] {
        (importResult?.days ?? []).compactMap { day in
            let groups = day.groups.compactMap { group -> SimilarGroup? in
                let photos = group.photos.filter { filter.includes(mark(of: $0)) }
                return photos.isEmpty ? nil : SimilarGroup(id: group.id, photos: photos, label: group.label)
            }
            return groups.isEmpty ? nil : ImportedDay(dayKey: day.dayKey, groups: groups)
        }
    }

    /// Analyzes the listed photos off the main actor (read-only). A newer folder cancels an older import.
    /// Progress hops arrive out of order; the count only grows, and only for the current import.
    private func updateImportProgress(_ done: Int, _ total: Int, generation: Int) {
        guard generation == importGeneration, isImporting else { return }
        importProgress = ImportProgress(done: max(done, importProgress?.done ?? 0), total: total)
    }

    private func startImport(_ urls: [URL], folder: URL) {
        guard let importer else { return }
        importTask?.cancel()
        importResult = nil
        stackSet = StackSet()
        openStackID = nil
        manuallyMarked = []
        stackNotice = nil
        selectedStackIDs = []
        dayFilter = nil
        sceneFilter = nil
        isImporting = true
        importGeneration += 1
        let generation = importGeneration
        importProgress = ImportProgress(done: 0, total: urls.count)
        let report: @Sendable (Int, Int) -> Void = { [weak self] done, total in
            Task { @MainActor in self?.updateImportProgress(done, total, generation: generation) }
        }
        importTask = Task { [weak self] in
            let worker = Task.detached(priority: .utility) { await importer.importPhotos(urls, progress: report) }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard let self, let result, !Task.isCancelled, self.folder == folder, self.importGeneration == generation else { return }
            self.importResult = result
            self.stackSet = StackSet(importResult: result, allPhotos: urls)
            self.isImporting = false
            self.importProgress = nil
        }
    }

    public static func live() -> DarkroomViewModel {
        let root = AppPaths.roundTripRoot()
        let layout = RoundTripLayout(root: root)
        // FSEvents needs an existing directory to watch.
        try? FileManager.default.createDirectory(at: layout.roundTripDirectory, withIntermediateDirectories: true)
        return DarkroomViewModel(
            service: RoundTripCheckoutService(layout: layout),
            signalSource: DirectoryWatcher(directories: [layout.roundTripDirectory]),
            recovery: SessionRecoveryService(layout: layout),
            cullStore: CullStore(appRoot: root),
            importer: PhotoImporter(),
            renderedExporter: RenderedExportService(layout: layout),
            packageBuilder: TaskPackageBuilder(layout: layout),
            reviewStore: ReviewStore(appRoot: root),
            shareBuilder: SharePackageBuilder(layout: layout),
            dualReviewer: DualReviewService(),
            taskSharer: TaskShareService(),
            taskOpener: TaskOpener(),
            freezeStore: TaskFreezeStore(appRoot: root),
            requirementStore: PhotoRequirementStore(appRoot: root),
            requirementSync: TaskRequirementSync(),
            clipboard: SystemClipboard(),
            rejectTrasher: RejectTrashService(),
            autoAlternateStore: AutoAlternateStore(appRoot: root),
            photoIndexStore: PhotoIndexStore(appRoot: root)
        )
    }

    // MARK: Culling

    /// Photos of the open folder that pass `filter` (the filmstrip).
    public var visibleImages: [URL] {
        images.filter { filter.includes(marks[CullKey.of($0)]) && contentCategory.includes(label(of: $0)) }
    }

    public var cullProgress: CullProgress { CullProgress(images: images, marks: marks) }

    public func mark(of url: URL) -> CullMark? { marks[CullKey.of(url)] }

    public var selectedMark: CullMark? { selection.flatMap(mark(of:)) }

    /// P = keep, X = reject, U = clear (`nil`). Applies to the selected photo and is saved.
    public func setMark(_ mark: CullMark?) {
        guard let selection, !refuseIfFrozen(selection) else { return }
        let key = CullKey.of(selection)
        manuallyMarked.insert(key)
        setUnreviewed(unreviewedAlternates.subtracting([key]))
        guard marks[key] != mark else { return }
        marks[key] = mark
        persistMarks()
    }

    /// Waits until every queued marks save has finished (used by tests and on quit).
    public func waitForPendingCullSaves() async {
        await pendingCullSave?.value
    }

    /// Saves off the main thread; each save waits for the previous one, so the file
    /// always ends with the latest marks.
    private func persistMarks() {
        updatePhotoIndex()
        guard let cullStore, !cullWritesBlocked else { return }
        let snapshot = marks
        let previous = pendingCullSave
        pendingCullSave = Task { [weak self] in
            await previous?.value
            let failure = await Task.detached(priority: .utility) { () -> String? in
                do {
                    try cullStore.save(snapshot)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let failure { self?.cullError = failure }
        }
    }

    private func loadMarks() async {
        guard let cullStore else { return }
        do {
            let loaded = try await Task.detached(priority: .userInitiated) { try cullStore.load() }.value
            // Marks set before loading finished win over stored ones.
            marks = loaded.merging(marks) { _, live in live }
            cullError = nil
        } catch {
            cullWritesBlocked = true
            cullError = strings.cullLoadFailed(error.localizedDescription)
        }
    }

    private func keepSelectionVisible() {
        let visible = visibleImages
        selectionSet.restrict(to: visible)
        if let selection, images.contains(selection), !visible.contains(selection) {
            self.selection = visible.first
        }
    }

    // MARK: Startup recovery

    /// Rebuilds sessions from the manifests on disk. Read-only and repeatable: running it
    /// again with the same disk state gives the same `sessions` and `recoveryIssues`.
    /// Merge rule per photo: a session already in memory with the same ID is kept as is
    /// (it is live and may have unsaved samples); otherwise the newer session wins.
    public func restoreSessions() async {
        await loadMarks()
        await loadReviewDecisions()
        await loadTaskState()
        await loadAutoAlternates()
        guard let recovery else { return }
        let report = await Task.detached(priority: .userInitiated) { recovery.recover() }.value
        recoveryIssues = report.issues
        for (source, recovered) in report.latestPerSource.sorted(by: { $0.key.path < $1.key.path }) {
            if let existing = sessions[source] {
                if existing.session.sessionID == recovered.session.sessionID { continue }
                if existing.manifest.createdAt > recovered.manifest.createdAt { continue }
            }
            var tracked = TrackedSession(
                source: source,
                session: recovered.session,
                manifest: recovered.manifest,
                editorID: recovered.manifest.editorID ?? EditorApplicationResolver.defaultEditorID,
                original: recovered.original
            )
            tracked.isMonitored = recovered.workingCopyPresent
            sessions[source] = tracked
        }
    }

    /// All tracked sessions for the sidebar, by file name then path.
    public var trackedSessionsSorted: [TrackedSession] {
        sessions.values.sorted {
            let lhs = $0.source.lastPathComponent, rhs = $1.source.lastPathComponent
            return lhs == rhs ? $0.source.path < $1.source.path : lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
    }

    // MARK: Derived state

    public var isBusy: Bool {
        if case .checkingOut = phase { return true }
        return false
    }

    public var canCheckOut: Bool { selection != nil && !isBusy }

    public var selectedSession: TrackedSession? { selection.flatMap { sessions[$0] } }

    /// Comparison needs a reclaimed edited version of the selected photo.
    public var canCompare: Bool { (selectedSession?.revision ?? 0) > 0 }

    public var canExport: Bool { comparison.isActive && canCompare && !isExporting }

    public var statusLines: StatusLines {
        var lines: StatusLines
        switch phase {
        case .checkingOut, .failed:
            lines = strings.lines(for: phase, hasSelection: selection != nil)
        case .idle, .checkedOut:
            if let shareResult {
                lines = StatusLines(primary: strings.shareSummary(shareResult), original: nil)
            } else if let batchProgress {
                lines = StatusLines(primary: strings.batchProgressLine(done: batchProgress.done, total: batchProgress.total), original: nil)
            } else if let batchReport {
                lines = StatusLines(primary: strings.batchSummary(batchReport), original: nil)
            } else if let lookNotice {
                lines = StatusLines(primary: lookNotice, original: nil)
            } else if let packageNotice {
                lines = StatusLines(primary: packageNotice, original: nil)
            } else if let tracked = selectedSession {
                lines = strings.lines(for: tracked)
            } else if selection == nil, !sessions.isEmpty {
                lines = StatusLines(primary: strings.restoredLine(count: sessions.count), original: nil)
            } else {
                lines = strings.lines(for: .idle, hasSelection: selection != nil)
            }
        }
        let notices = [cullError, reviewError, freezeError, strings.recoveryNotice(recoveryIssues, root: recoveryRootForMessages)]
            .compactMap { $0 }
        lines.notice = notices.isEmpty ? nil : notices.joined(separator: " · ")
        var info: [String] = []
        if isImporting { info.append(strings.importProgressLine(importProgress, count: images.count)) }
        if let draft = revisionDraft, let next = nextRevisionNumber { info.append(strings.revisionBanner(draft, next: next)) }
        info += [freezeNotice, trashNotice, stackNotice, requirementNotice, relinkNotice].compactMap { $0 }
        lines.info = info.isEmpty ? nil : info.joined(separator: " · ")
        return lines
    }

    /// Issue paths are shown relative to the RoundTrip folder they were found in.
    private var recoveryRootForMessages: URL? {
        recoveryIssues.first?.directory.deletingLastPathComponent().deletingLastPathComponent()
    }

    // MARK: Folder and check-out

    public func open(folder: URL) async {
        do {
            let listed = try await Task.detached(priority: .userInitiated) { try ImageFolder.list(folder) }.value
            if let draft = revisionDraft, draft.scope.folderPath != CullKey.of(folder) { cancelRevision() }
            self.folder = folder
            images = listed
            selection = listed.first
            phase = .idle
            startImport(listed, folder: folder)
            startRelink(listed, folder: folder)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Full chain for the selected photo. Never throws; failures end in `.failed`.
    public func checkOut() async {
        guard let source = selection, !isBusy else { return }
        let editor = editorID
        phase = .checkingOut(filename: source.lastPathComponent)
        do {
            let created = try await service.checkOut(source: source, editorID: editor)
            let original = await service.verifyOriginal(of: created.manifest)
            sessions[source] = TrackedSession(
                source: source, session: created.session, manifest: created.manifest,
                editorID: editor, original: original
            )
            comparison = ComparisonState()
            phase = .checkedOut(CheckoutSummary(
                filename: source.lastPathComponent,
                sessionID: created.session.sessionID,
                editorID: editor,
                workingCopy: created.workingCopyURL,
                original: original
            ))
        } catch {
            let message = error.localizedDescription
            phase = .failed(message)
            errorMessage = message
        }
    }

    // MARK: Reclaim (change signals + fallback polling)

    /// Samples when the signal source reports a change under a tracked session, again one
    /// stability window later while the file is still settling, and otherwise every
    /// `fallback` seconds. If the signal source cannot start, fallback polling alone runs.
    public func startMonitoring(
        window: TimeInterval = StabilityWindow.defaultWindow,
        fallback: TimeInterval = MonitorSchedule.fallbackInterval
    ) {
        guard monitorTask == nil else { return }
        if let signalSource {
            do {
                try signalSource.start()
                isSignalActive = true
                let events = signalSource.events
                signalTask = Task { [weak self] in
                    for await paths in events { self?.signalChange(paths: paths) }
                }
            } catch {
                isSignalActive = false
            }
        }
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let followUp = await self.pollOnce()
                let delay = MonitorSchedule.nextDelay(
                    needsFollowUp: followUp, signalPending: self.takePendingSignal(),
                    window: window, fallback: fallback
                )
                await self.sleepOrWake(delay)
            }
        }
    }

    public func stopMonitoring() {
        monitorTask?.cancel()
        monitorTask = nil
        signalTask?.cancel()
        signalTask = nil
        signalSource?.stop()
        isSignalActive = false
        resumeWaiter(token: nil)
    }

    /// Entry point for change signals. Paths outside every tracked session are ignored.
    public func signalChange(paths: [String]) {
        let relevant = sessions.values.contains { ChangeSignal.anyMatches(paths, directory: $0.session.directory) }
        guard relevant else { return }
        if waiter != nil {
            resumeWaiter(token: nil)
        } else {
            signalPending = true // a round is running; poll again right after it
        }
    }

    private func takePendingSignal() -> Bool {
        defer { signalPending = false }
        return signalPending
    }

    private func sleepOrWake(_ seconds: TimeInterval) async {
        guard seconds > 0, !Task.isCancelled else { return }
        let token = UUID()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiter = (token, continuation)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                self?.resumeWaiter(token: token)
            }
        }
    }

    /// Resumes the sleeping monitor; `token == nil` wakes it regardless of which sleep it is in.
    private func resumeWaiter(token: UUID?) {
        guard let current = waiter, token == nil || current.token == token else { return }
        waiter = nil
        current.continuation.resume()
    }

    /// One sampling round over all tracked sessions. Also called on app activation.
    /// The reclaim decision is RoundTripKit's `ReclaimEvaluator`; this only samples and
    /// hands over to `ReclaimService` when the evaluator says `.reclaimable`.
    /// Returns true when some session should be sampled again one window later.
    @discardableResult
    public func pollOnce(now: Date = Date()) async -> Bool {
        guard !isPolling else { return false }
        isPolling = true
        defer { isPolling = false }
        var needsFollowUp = false

        for source in Array(sessions.keys) {
            guard var tracked = sessions[source], tracked.isMonitored else { continue }
            let sample = await service.sample(workingCopy: tracked.workingCopyURL, previous: tracked.samples.last, at: now)
            tracked.samples.append(sample)
            if tracked.samples.count > Self.maxSamples {
                tracked.samples.removeFirst(tracked.samples.count - Self.maxSamples)
            }
            let verdict = ReclaimEvaluator.evaluate(tracked.samples, reference: tracked.manifest.lastAccepted)
            needsFollowUp = needsFollowUp || MonitorSchedule.needsFollowUp(verdict)
            if case .reclaimable = verdict {
                do {
                    let result = try await service.reclaim(
                        session: tracked.session, manifest: tracked.manifest, samples: tracked.samples
                    )
                    tracked.manifest = result.manifest
                    tracked.original = .untouched(verifiedAt: result.record.sourceVerifiedAt)
                    tracked.samples = []
                    tracked.notice = nil
                } catch ReclaimError.sourceChanged {
                    tracked.original = .changed
                } catch ReclaimError.sourceUnavailable {
                    tracked.original = .missing
                } catch {
                    // Still writing, not decodable yet, etc.: keep sampling.
                }
            }
            sessions[source] = tracked
        }
        return needsFollowUp
    }

    // MARK: Comparison

    public func toggleComparison() {
        if comparison.isActive {
            comparison.deactivate()
        } else if canCompare {
            comparison.activate()
        }
    }

    public func setSliderFraction(_ fraction: Double) { comparison.setSlider(fraction) }
    public func spaceDown() { comparison.pressSpace() }
    public func spaceUp() { comparison.releaseSpace() }

    // MARK: Export

    /// Exports the edited version of the selected photo into `folder` as
    /// `<working copy name>` plus its `_处理要求.txt`. Guardrail refusals are shown verbatim.
    public func export(to folder: URL) async {
        guard canExport, let source = selection, var tracked = sessions[source] else { return }
        isExporting = true
        defer { isExporting = false }
        let destination = folder.appendingPathComponent(tracked.manifest.workingCopyName)
        do {
            let result = try await service.export(session: tracked.session, manifest: tracked.manifest, to: destination)
            tracked.manifest = result.manifest
            tracked.notice = strings.exportedLine(fileName: destination.lastPathComponent, folderName: folder.lastPathComponent)
            sessions[source] = tracked
        } catch let ExportError.rejected(rejection) {
            errorMessage = strings.exportRefused(rejection)
        } catch {
            errorMessage = strings.exportFailed(error.localizedDescription)
        }
    }
}
