import Foundation
import RoundTripKit

/// The lines under the preview: what happened, the state of the original, and an
/// optional notice (for example sessions that could not be restored at launch).
public struct StatusLines: Equatable, Sendable {
    public let primary: String
    public let original: String?
    public var notice: String? = nil
    /// Short-lived information (copied, synced, moved to the Trash, import progress…).
    /// Shown in the status bar, the only place for status text.
    public var info: String? = nil
    /// False when `original` reports a changed or missing original (shown as a warning).
    public var isOriginalUntouched = true
}

extension OriginalCheck {
    public var isUntouched: Bool {
        if case .untouched = self { return true }
        return false
    }
}

/// Status text. English is the source language; translations live in
/// `Resources/Localizable.xcstrings` (zh-Hans provided).
public struct StatusStrings: Sendable {
    public let bundle: Bundle
    public let timeZone: TimeZone

    /// `bundle == nil` uses this module's resource bundle (system language picks the localization).
    public init(bundle: Bundle? = nil, timeZone: TimeZone = .current) {
        self.bundle = bundle ?? .module
        self.timeZone = timeZone
    }

    public func text(_ key: String) -> String {
        bundle.localizedString(forKey: key, value: key, table: "Localizable")
    }

    public func lines(for phase: CheckoutPhase, hasSelection: Bool) -> StatusLines {
        switch phase {
        case .idle:
            return StatusLines(
                primary: text(hasSelection
                    ? "Ready · ⌘E edits a copy; the original stays untouched."
                    : "Choose a folder, then select a photo."),
                original: nil
            )
        case let .checkingOut(filename):
            return StatusLines(primary: String(format: text("Creating a working copy of %@…"), filename), original: nil)
        case let .checkedOut(summary):
            let primary = String(
                format: text("Opened a copy of %1$@ in %2$@ · session %3$@"),
                summary.filename, editorTitle(summary.editorID), summary.sessionID
            )
            var lines = StatusLines(primary: primary, original: originalLine(summary.original))
            lines.isOriginalUntouched = summary.original.isUntouched
            return lines
        case let .failed(message):
            return StatusLines(primary: String(format: text("Could not edit a copy: %@"), message), original: nil)
        }
    }

    /// Status of a tracked session: export notice, else reclaimed edit, else "opened".
    public func lines(for tracked: TrackedSession) -> StatusLines {
        let primary: String
        if let notice = tracked.notice {
            primary = notice
        } else if tracked.revision > 0 {
            primary = String(
                format: text("Edit #%1$ld detected at %2$@ · ready to compare"),
                tracked.revision, clockTime(tracked.manifest.lastChangeAt ?? tracked.manifest.createdAt)
            )
        } else {
            primary = String(
                format: text("Opened a copy of %1$@ in %2$@ · session %3$@"),
                tracked.source.lastPathComponent, editorTitle(tracked.editorID), tracked.session.sessionID
            )
        }
        var lines = StatusLines(primary: primary, original: originalLine(tracked.original))
        lines.isOriginalUntouched = tracked.original.isUntouched
        return lines
    }

    /// Short per-photo state for the sidebar. A missing original takes precedence.
    public func badge(for tracked: TrackedSession) -> String {
        if tracked.original == .missing { return text("Original missing") }
        switch tracked.stage {
        case .checkedOut: return text("Checked out")
        case let .reclaimed(revision): return String(format: text("Edit #%ld"), revision)
        case .exported: return text("Exported")
        }
    }

    /// "Rated N/M · keep a · alternate b · reject c · undecided d" for the header.
    public func progressLine(_ progress: CullProgress) -> String {
        String(format: text("Rated %1$ld/%2$ld · keep %3$ld · alternate %4$ld · reject %5$ld · undecided %6$ld"),
               progress.rated, progress.total, progress.kept, progress.alternates, progress.rejected, progress.undecided)
    }

    public func markTitle(_ mark: CullMark?) -> String {
        switch mark {
        case .keep: text("Keep")
        case .alternate: text("Alternate")
        case .reject: text("Reject")
        case nil: text("Undecided")
        }
    }

    /// Filter segment title with its count, for example "Keep 3".
    public func filterTitle(_ filter: CullFilter, count: Int? = nil) -> String {
        let title: String
        switch filter {
        case .all: title = text("All")
        case .keep: title = text("Keep")
        case .alternate: title = text("Alternate")
        case .reject: title = text("Reject")
        case .undecided: title = text("Undecided")
        }
        return count.map { "\(title) \($0)" } ?? title
    }

    // MARK: Move rejects to the Trash

    public func trashBlockerText(_ reason: TrashBlocker) -> String {
        switch reason {
        case .notRejected: text("Only photos marked reject can be moved to the Trash.")
        case let .frozen(name): String(format: text("Blocked by the freeze: this photo is in frozen task %@, whose list cannot change."), name)
        case .checkedOut: text("A working copy of this photo is checked out; finish that session first.")
        }
    }

    /// Nothing can move: the reasons, frozen first, each once with its count.
    public func trashRefused(_ plan: TrashPlan) -> String {
        guard !plan.blocked.isEmpty else { return text("No photo is selected.") }
        let order: [TrashBlocker] = plan.blocked.map(\.reason).sorted { rank($0) < rank($1) }
        var seen: [String] = []
        for reason in order {
            let line = trashBlockerText(reason)
            if !seen.contains(line) { seen.append(line) }
        }
        return String(format: text("Nothing was moved to the Trash: %@"), seen.joined(separator: " "))
    }

    private func rank(_ reason: TrashBlocker) -> Int {
        switch reason {
        case .frozen: 0
        case .checkedOut: 1
        case .notRejected: 2
        }
    }

    /// "Move 3 rejected photos (4 files incl. XMP) to the Trash? 1 photo stays: frozen."
    public func trashConfirmTitle(_ plan: TrashPlan) -> String {
        var title = String(format: text("Move %1$ld rejected photos (%2$ld files incl. XMP sidecars) to the Trash?"),
                           plan.photoCount, plan.fileCount)
        if !plan.blocked.isEmpty {
            title += " " + String(format: text("%1$ld photos stay (%2$ld frozen)."), plan.blocked.count, plan.frozenCount)
        }
        return title
    }

    public func trashedLine(_ report: TrashReport, blocked: Int) -> String {
        String(format: text("Moved %1$ld photos (%2$ld files) to the Trash · %3$ld not moved. They can be restored."),
               report.movedPhotos.count, report.files.count, report.failed.count + blocked)
    }

    public func trashFailed(_ report: TrashReport) -> String {
        String(format: text("Some photos could not be moved and were left in place: %@"),
               report.failed.map { "\($0.photo.lastPathComponent) (\($0.message))" }.joined(separator: ", "))
    }

    public func trashRestoredLine(_ restored: Int, of total: Int) -> String {
        String(format: text("Restored %1$ld of %2$ld photos from the Trash."), restored, total)
    }

    /// "Recognized 3 moved or renamed photos by their content; their marks were carried over."
    public func relinkedLine(_ count: Int) -> String {
        String(format: text("Recognized %ld moved or renamed photos by their content; their marks and notes were carried over."), count)
    }

    // MARK: Selection area (left column, header, cards)

    public func categoryTitle(_ category: ContentCategory) -> String {
        switch category {
        case .all: text("All")
        case .landscape: text("Landscape")
        case .people: text("People")
        case .mixed: text("People & scenery")
        case .undetermined: text("Undetermined")
        }
    }

    /// Header line 1: "Stacks decided 2/3 · photos rated 3/4", or only the photos without stacks.
    public func headerProgressLine(stacks: StackProgress?, photos: CullProgress) -> String {
        if let stacks, stacks.totalStacks > 0 { return stackProgressLine(stacks) }
        return String(format: text("Photos rated %1$ld/%2$ld"), photos.rated, photos.total)
    }

    /// Header line 2: "Keep 1 · Alternate 2 · Reject 0 · Undecided 2"
    public func fourStateLine(_ progress: CullProgress) -> String {
        String(format: text("Keep %1$ld · Alternate %2$ld · Reject %3$ld · Undecided %4$ld"),
               progress.kept, progress.alternates, progress.rejected, progress.undecided)
    }

    /// Stack card: "People · 3 photos"
    public func stackCardTitle(_ stack: PhotoStack) -> String {
        String(format: text("%1$@ · %2$ld photos"), stack.label.map(sceneTitle) ?? text("Undetermined"), stack.count)
    }

    /// Stack card: capture time "09:50"; empty when unknown.
    public func stackCardTime(_ stack: PhotoStack) -> String {
        stack.earliest == .distantFuture ? "" : clockTime(stack.earliest)
    }

    /// Stack card: "Done" when every photo is marked, else "2/3 rated".
    public func stackCardStatus(_ stack: PhotoStack, marks: [String: CullMark], unreviewed: Set<String> = []) -> String {
        let rated = stack.photos.filter { marks[CullKey.of($0)] != nil }.count
        let toLook = stack.photos.filter { unreviewed.contains(CullKey.of($0)) }.count
        if rated == stack.count, toLook > 0 { return String(format: text("%ld automatic alternates to look at"), toLook) }
        return rated == stack.count ? text("Stack done") : String(format: text("%1$ld/%2$ld rated"), rated, stack.count)
    }

    /// Text of the large-preview badge: 保留 / 备选 / 淘汰 / 未决定.
    public func previewBadgeTitle(_ tone: MarkTone) -> String {
        switch tone {
        case .keep: markTitle(.keep)
        case .alternate: markTitle(.alternate)
        case .reject: markTitle(.reject)
        case .undecided: text("Not decided")
        }
    }

    /// "36%"
    public func sharpnessPercent(_ sharpness: Double) -> String { "\(SharpnessScale.percent(sharpness))%" }

    // MARK: Inspector (right column)

    /// "2026-10-26 07:33" of the capture time, in this strings' time zone.
    public func inspectorDateLine(_ analysis: PhotoAnalysis?) -> String? {
        analysis.map { taskDate($0.capture.date) }
    }

    public func shapeTitle(_ shape: PhotoShape) -> String {
        switch shape {
        case .landscape: text("Landscape orientation")
        case .portrait: text("Portrait orientation")
        case .square: text("Square")
        }
    }

    /// Screening rows: people, sharpness, highlights, horizon. Empty when not analyzed.
    public func screeningRows(_ analysis: PhotoAnalysis?) -> [InspectorRow] {
        guard let analysis else { return [] }
        var rows = [InspectorRow(label: text("People"), value: analysis.faceBoxes.isEmpty ? text("None detected")
                                 : String(format: text("%ld people"), analysis.faceBoxes.count))]
        if let metrics = analysis.metrics {
            rows.append(InspectorRow(label: text("Sharpness"), value: sharpnessPercent(metrics.sharpness)))
            rows.append(InspectorRow(label: text("Highlights clipped"), value: Self.percent(metrics.highlightClipping)))
            rows.append(InspectorRow(label: text("Horizon tilt"),
                                     value: metrics.horizonTilt.map { Self.number("%+.1f°", $0) } ?? text("no horizon")))
        }
        return rows
    }

    /// The visual goal of a look (spec §7.3), shown under the style buttons.
    public func styleDescription(_ style: LookStyle) -> String {
        switch style {
        case .leica: text("Natural warm skin, soft gentle contrast, the ambience of the place kept, light grain.")
        case .zeiss: text("Clear and neutral, distinct tonal layers, solid detail, restrained colour.")
        }
    }

    // MARK: Final requirement

    /// "Synced to task X. Old outputs need re-review: Lightroom, Capture One"
    public func requirementSyncedLine(packageName: String, recheck: [DarkroomEngine]) -> String {
        let synced = String(format: text("Requirement updated in task %@."), packageName)
        guard !recheck.isEmpty else { return synced }
        return synced + (synced.hasSuffix("。") ? "" : " ")
            + String(format: text("Old outputs need re-review: %@"), recheck.map(\.displayName).joined(separator: ", "))
    }

    public func requirementSyncFailed(_ message: String) -> String {
        String(format: text("The task could not be updated: %@"), message)
    }

    /// Picker title: "By category: Leica look" or the chosen look.
    public func styleChoiceTitle(_ style: LookStyle?, defaultStyle: LookStyle) -> String {
        guard let style else { return String(format: text("By category: %@"), lookTitle(defaultStyle)) }
        return lookTitle(style)
    }

    // MARK: Task conditions, freeze and revisions

    /// "r02"
    public func revisionName(_ revision: Int) -> String { String(format: "r%02ld", revision) }

    public func blockerText(_ blocker: TaskBuildBlocker) -> String {
        switch blocker {
        case .emptyScope: text("There are no photos in the current scope.")
        case let .undecided(count): String(format: text("%ld photos are still undecided; decide every photo first."), count)
        case .noKeep: text("No photo is kept; keep at least one.")
        case let .frozen(name, count):
            String(format: text("%1$ld photos are already in frozen task %2$@; change them with a new revision."), count, name)
        case .freezeRecordsUnreadable: text("The task freeze records cannot be read; creating tasks is paused.")
        }
    }

    /// "Cannot create the task: …" with every unmet condition.
    public func taskBuildBlocked(_ check: TaskBuildCheck) -> String {
        let reasons = check.blockers.map(blockerText)
        // Chinese sentences end with "。" and need no space between them.
        let joined = reasons.joined(separator: reasons.allSatisfy { $0.hasSuffix("。") } ? "" : " ")
        return String(format: text("Cannot create the task: %@"), joined)
    }

    /// "Scope 12 photos · kept 5 · alternates 2 · rejected 4 · undecided 1"
    public func taskConditionsLine(_ check: TaskBuildCheck) -> String {
        String(format: text("Scope %1$ld photos · kept %2$ld · alternates %3$ld · rejected %4$ld · undecided %5$ld"),
               check.scopeCount, check.keep, check.alternate, check.reject, check.undecided)
    }

    public func frozenPhotoNotice(_ record: TaskFreezeRecord) -> String {
        String(format: text("Locked: this photo is in frozen task %@. Start a new revision to change the list."), record.packageName)
    }

    public func frozenBanner(_ record: TaskFreezeRecord) -> String {
        String(format: text("List frozen by task %1$@ (%2$@)."), record.packageName, revisionName(record.revision))
    }

    public func revisionBanner(_ draft: TaskFreezeRecord, next: Int) -> String {
        String(format: text("Editing revision %1$@ of %2$@. The old task stays as it is."), revisionName(next), draft.packageName)
    }

    public func revisionCreatedLine(_ record: TaskFreezeRecord, parent: TaskFreezeRecord) -> String {
        String(format: text("Created revision %1$@ of %2$@: %3$@"), revisionName(record.revision), parent.packageName, record.packageName)
    }

    /// "r02 · frozen · revised from X (r01)"
    public func taskRevisionLine(_ task: TaskFile) -> String {
        var line = String(format: text("%@ · frozen"), revisionName(task.revision))
        if let parent = task.revisionOf {
            line += " · " + String(format: text("revised from %1$@ (%2$@)"), parent.packageName, revisionName(parent.revision))
        }
        return line
    }

    /// "Count check: 12 listed · 12 copies · 3 extra files not counted"
    public func taskCountLine(_ report: TaskCountReport) -> String {
        String(format: text(report.isConsistent
                            ? "Count check: %1$ld listed · %2$ld copies · %3$ld extra files not counted"
                            : "Count mismatch: %1$ld listed · %2$ld copies · %3$ld extra files not counted"),
               report.listed, report.selectsCopies, report.extras.count)
    }

    // MARK: Open an existing task

    public func taskNotFound(path: String, levels: Int) -> String {
        String(format: text("No task found in %1$@ or up to %2$ld folder levels above it."), path, levels)
    }

    /// "2026-10-26 07:33" in this strings' time zone.
    public func taskDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    /// "Task Darkroom_x · created 2026-10-26 07:33 · 12 photos"
    public func taskCandidateTitle(_ candidate: TaskCandidate) -> String {
        String(format: text("Task %1$@ · created %2$@ · %3$ld photos"),
               candidate.packageName, taskDate(candidate.createdAt), candidate.photoCount)
    }

    /// How the opened task was found, so it is clear which task is open.
    public func taskLocationLine(_ location: TaskLocation) -> String {
        let root = location.selected.root.path
        switch location.method {
        case .taskRoot: return String(format: text("Opened task folder %@"), root)
        case .manifestFile: return String(format: text("Opened from its task manifest: %@"), root)
        case let .insideTask(levels): return String(format: text("Found %1$ld folder levels up: %2$@"), levels, root)
        case let .selectsRoot(folder):
            return String(format: text("Newest of %1$ld tasks in %2$@: %3$@"), location.siblings.count, folder.path, root)
        }
    }

    /// "All 12 copies present" or "3 of 12 photos are missing their copy"
    public func taskCopiesLine(_ task: OpenedTask) -> String {
        task.missingCopyCount == 0
            ? String(format: text("All %ld copies present"), task.photos.count)
            : String(format: text("%1$ld of %2$ld photos are missing their copy"), task.missingCopyCount, task.photos.count)
    }

    /// "Copy missing: Lightroom, Capture One"
    public func taskMissingCopy(_ photo: OpenedTaskPhoto) -> String {
        String(format: text("Copy missing: %@"), photo.missingEngines.map(\.displayName).joined(separator: ", "))
    }

    /// "Lightroom v002 · To review"
    public func taskEngineLine(_ side: DualReviewSnapshot.Side) -> String {
        "\(side.engine.displayName) \(DualReviewLogic.versionName(side.track.currentVersion)) · \(dualStatusTitle(side.status))"
    }

    public func taskMissingManifests(_ engines: [DarkroomEngine]) -> String {
        String(format: text("Manifest missing: %@"), engines.map(\.displayName).joined(separator: ", "))
    }

    public func taskReviewUnavailable(_ message: String) -> String {
        String(format: text("Review record unavailable: %@"), message)
    }

    public func taskFileUnavailable(_ message: String) -> String {
        String(format: text("task.json cannot be read and was left unchanged: %@"), message)
    }

    public func taskShareUnavailable(_ message: String) -> String {
        String(format: text("Share record unavailable: %@"), message)
    }

    // MARK: Task share page

    public func shareScopeTitle(_ scope: ShareScope) -> String {
        switch scope {
        case .pending: text("To confirm")
        case .friends: text("Friends / group")
        case .sceneryStillLife: text("Scenery / still life")
        case .privateOnly: text("Only me")
        }
    }

    public func shareSourceTitle(_ source: ShareOutputSource) -> String {
        switch source {
        case .manual: text("Manual choice")
        case .satisfied: text("Satisfied version")
        case .defaultBoth: text("Default: both engines")
        case .defaultSingle: text("Default: only engine with a version")
        case .none: text("No version available")
        }
    }

    /// "Lightroom v002"
    public func shareCandidateTitle(_ candidate: ShareOutputCandidate) -> String {
        "\(candidate.engine.displayName) \(DualReviewLogic.versionName(candidate.version))"
    }

    /// "Share 10 photos · 20 output files · to confirm 2 · only me 1 · no output 0"
    public func taskShareSummaryLine(_ summary: TaskShareSummary) -> String {
        String(format: text("Share %1$ld photos · %2$ld output files · to confirm %3$ld · only me %4$ld · no output %5$ld"),
               summary.photos, summary.files, summary.pending, summary.privateOnly, summary.missingOutputs)
    }

    public func taskShareConfirmTitle(_ summary: TaskShareSummary) -> String {
        let title = String(format: text("Create a share package with %1$ld photos and %2$ld output files?"), summary.photos, summary.files)
        guard summary.automaticScenery > 0 else { return title }
        return title + " " + String(format: text("%ld of them are shared only because no face was found (scenery by default); check them first."),
                                    summary.automaticScenery)
    }

    /// "Scope: folder Trip, day 2026-10-26 · 12 photos · 5 kept go into the task."
    public func taskBuildConfirmTitle(_ confirmation: TaskBuildConfirmation) -> String {
        let folder = URL(fileURLWithPath: confirmation.scope.folderPath).lastPathComponent
        let day = confirmation.scope.day.map { String(format: text("day %@"), $0) } ?? text("all days")
        let head = confirmation.revision.map { String(format: text("Create revision %@."), revisionName($0)) } ?? text("Create a task.")
        return head + " " + String(format: text("Scope: folder %1$@, %2$@ · %3$ld photos · %4$ld kept go into the task."),
                                   folder, day, confirmation.scopeCount, confirmation.keepCount)
    }

    /// Why no package is created.
    public func taskShareEmptyReason(_ reason: TaskShareSummary.EmptyReason) -> String {
        switch reason {
        case .noShareablePhotos: text("No package created: no photo is marked “Friends / group” or “Scenery / still life”.")
        case .noOutputs: text("No package created: the shareable photos have no output version selected.")
        }
    }
    public func taskShareCreatedLine(_ result: TaskShareResult) -> String {
        String(format: text("Created %1$@: %2$ld photos, %3$ld output files"),
               result.manifest.packageName, result.manifest.photoCount, result.manifest.fileCount)
    }

    // MARK: Two-engine review

    public func dualStatusTitle(_ status: DualTrackStatus) -> String {
        switch status {
        case .pendingGeneration: text("Waiting for sample")
        case .pendingReview: text("To review")
        case .satisfied: text("Satisfied")
        case .needsRedo: text("Needs redo")
        case .needsRecheck: text("Needs re-review")
        }
    }

    public func dualTaskTitle(_ status: DualTaskStatus) -> String {
        switch status {
        case .prepared: text("Prepared")
        case .reviewing: text("Reviewing")
        case .awaitingRedo: text("Awaiting redo")
        case .completed: text("Completed")
        }
    }

    /// "Task: Reviewing · both satisfied 1/3 · Lightroom 2/3 · Capture One 1/3"
    public func dualProgressLine(_ snapshot: DualReviewSnapshot) -> String {
        let p = snapshot.progress
        return String(format: text("Task: %1$@ · both satisfied %2$ld/%3$ld · Lightroom %4$ld/%3$ld · Capture One %5$ld/%3$ld"),
                      dualTaskTitle(snapshot.taskStatus), p.bothSatisfied, p.photos, p.lightroomSatisfied, p.captureOneSatisfied)
    }

    /// Shown instead of an image when the current version has no sample. Never an older image.
    public func dualMissingSample(_ side: DualReviewSnapshot.Side) -> String {
        String(format: text("No %1$@ sample yet. Export it to %2$@"),
               DualReviewLogic.versionName(side.track.currentVersion), side.expectedFolder)
    }

    public func dualHistoryLine(_ event: DualReviewEvent) -> String {
        let version = DualReviewLogic.versionName(event.version)
        switch event.verdict {
        case .satisfied: return String(format: text("%@: satisfied"), version)
        case .needsRedo: return String(format: text("%1$@: redo — %2$@"), version, event.note ?? "")
        case .recheck: return String(format: text("%@: requirement changed, review again"), version)
        }
    }

    // MARK: Export by date + share

    /// "Exported 3 photos into 2 date folders · 1 failed · Darkroom_Share_x.zip"
    public func shareSummary(_ result: ShareResult) -> String {
        let exported = result.manifest.exported
        let days = Set(exported.compactMap(\.dayFolder)).count
        var parts = [String(format: text("Exported %1$ld photos into %2$ld date folders"), exported.count, days)]
        if !result.manifest.failed.isEmpty { parts.append(String(format: text("%ld failed"), result.manifest.failed.count)) }
        parts.append(result.archive.lastPathComponent)
        return parts.joined(separator: " · ")
    }

    public func shareResultLine(_ result: ShareManifest.Result) -> String {
        let name = URL(fileURLWithPath: result.originalPath).lastPathComponent
        switch result.status {
        case .exported:
            let kind: String = switch result.kind {
            case .edited: String(format: text("edited #%ld"), result.revision)
            case .workingCopy: text("working copy")
            case .original, nil: text("copy of the original")
            }
            return String(format: text("%1$@ → %2$@ (%3$@)"), name, result.outputPath ?? "", kind)
        case .failed:
            return String(format: text("%1$@: failed: %2$@"), name, result.reason ?? "")
        }
    }

    // MARK: Batch check-out

    public func batchProgressLine(done: Int, total: Int) -> String {
        String(format: text("Checking out %1$ld/%2$ld…"), done, total)
    }

    /// "Checked out 3 of 4 · opened a.jpg in GIMP · 1 failed"
    public func batchSummary(_ report: BatchReport) -> String {
        var parts: [String] = []
        if let opened = report.opened {
            parts.append(String(format: text("Checked out %1$ld of %2$ld · opened %3$@ in %4$@"),
                                report.checkedOut, report.entries.count, opened.source.lastPathComponent, editorTitle(report.editorID)))
        } else {
            parts.append(String(format: text("Checked out %1$ld of %2$ld · no editor opened"), report.checkedOut, report.entries.count))
        }
        if !report.failures.isEmpty { parts.append(String(format: text("%ld failed"), report.failures.count)) }
        return parts.joined(separator: " · ")
    }

    /// One line per photo, for the report list.
    public func batchEntryLine(_ entry: BatchEntry) -> String {
        let name = entry.source.lastPathComponent
        switch entry.outcome {
        case .opened: return String(format: text("%@: opened in the editor"), name)
        case .checkedOut: return String(format: text("%@: checked out"), name)
        case let .createdButNotOpened(reason): return String(format: text("%1$@: checked out, editor did not open: %2$@"), name, reason)
        case let .failed(reason): return String(format: text("%1$@: failed: %2$@"), name, reason)
        }
    }

    // MARK: Review queue

    /// "Review 2/5 · approved 1 · sent back 1 · pending 3"
    public func reviewProgressLine(_ progress: ReviewProgress) -> String {
        guard progress.total > 0 else { return text("Nothing to review yet") }
        if progress.isComplete {
            return String(format: text("Review complete: approved %1$ld · sent back %2$ld"), progress.approved, progress.sentBack)
        }
        return String(format: text("Review %1$ld/%2$ld · approved %3$ld · sent back %4$ld · pending %5$ld"),
                      progress.reviewed, progress.total, progress.approved, progress.sentBack, progress.pending)
    }

    public func reviewStatusTitle(_ status: ReviewItem.Status) -> String {
        switch status {
        case .pending: text("Pending review")
        case .approved: text("Approved")
        case .sentBack: text("Sent back")
        }
    }

    public func reviewLoadFailed(_ message: String) -> String {
        String(format: text("Review decisions not loaded, new decisions are not saved: %@"), message)
    }

    // MARK: Task packages

    public func packagesCreatedLine(count: Int, packageName: String, folderName: String) -> String {
        String(format: text("Created Lightroom and Capture One packages for %1$ld photos: %2$@ in %3$@"),
               count, packageName, folderName)
    }

    // MARK: Looks

    public func lookTitle(_ style: LookStyle?) -> String {
        switch style {
        case .leica: text("Leica look")
        case .zeiss: text("Zeiss look")
        case nil: text("As shot")
        }
    }

    public func lookExportedLine(fileName: String, style: LookStyle, folderName: String) -> String {
        String(format: text("Exported %1$@ (%2$@) to %3$@"), fileName, lookTitle(style), folderName)
    }

    // MARK: Metrics and suggestions

    /// "Sharpness 0.0247 · highlights clipped 3.1 % · tilt +5.0°"
    public func metricsLine(_ metrics: PhotoMetrics) -> String {
        let tilt = metrics.horizonTilt.map { String(format: "%+.1f°", locale: Locale(identifier: "en_US_POSIX"), $0) }
            ?? text("no horizon")
        return String(format: text("Sharpness %1$@ · highlights clipped %2$@ · tilt %3$@"),
                      Self.number("%.4f", metrics.sharpness), Self.percent(metrics.highlightClipping), tilt)
    }

    public func suggestionText(_ suggestion: EditSuggestion) -> String {
        switch suggestion {
        case let .recoverHighlights(fraction):
            return String(format: text("Pull highlights down: %@ of pixels are clipped"), Self.percent(fraction))
        case let .straighten(degrees, direction):
            let key = direction == .clockwise ? "Level the horizon: rotate %@ clockwise" : "Level the horizon: rotate %@ counterclockwise"
            return String(format: text(key), Self.number("%.1f°", degrees))
        case let .rejectCandidate(sharpness):
            return String(format: text("Looks soft (sharpness %@): reject candidate"), Self.number("%.4f", sharpness))
        }
    }

    private static func number(_ format: String, _ value: Double) -> String {
        String(format: format, locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private static func percent(_ fraction: Double) -> String { number("%.1f %%", fraction * 100) }

    public func sceneTitle(_ label: SceneLabel) -> String {
        switch label {
        case .people: text("People")
        case .landscape: text("Landscape")
        case .mixed: text("People & scenery")
        }
    }

    /// "2026-07-14 · 12 photos"
    public func dayHeader(_ day: ImportedDay) -> String {
        String(format: text("%1$@ · %2$ld photos"), day.dayKey, day.photoCount)
    }

    /// "Analyzed 12 / 140 photos…"; before the first count arrives, the plain grouping line.
    public func importProgressLine(_ progress: ImportProgress?, count: Int) -> String {
        guard let progress else { return analyzingLine(count: count) }
        return String(format: text("Analyzed %1$ld / %2$ld photos…"), progress.done, progress.total)
    }

    public func analyzingLine(count: Int) -> String {
        String(format: text("Grouping %ld photos by day and similarity…"), count)
    }

    public func browseModeTitle(_ mode: DarkroomViewModel.BrowseMode) -> String {
        switch mode {
        case .stacks: text("Stacks")
        case .strip: text("Filmstrip")
        }
    }

    // MARK: Stacks

    /// "Stacks decided 3/8 · photos rated 10/24"
    public func stackProgressLine(_ progress: StackProgress) -> String {
        String(format: text("Stacks decided %1$ld/%2$ld · photos rated %3$ld/%4$ld"),
               progress.decidedStacks, progress.totalStacks, progress.ratedPhotos, progress.totalPhotos)
    }

    public func dayFilterTitle(_ day: String?) -> String { day ?? text("All days") }

    public func sceneFilterTitle(_ scene: SceneLabel?) -> String { scene.map(sceneTitle) ?? text("All scenes") }

    public func mergeTitle(count: Int) -> String { String(format: text("Merge %ld stacks"), count) }

    public func cullLoadFailed(_ message: String) -> String {
        String(format: text("Culling marks not loaded, new marks are not saved: %@"), message)
    }

    public func restoredLine(count: Int) -> String {
        String(format: text("Sessions restored: %ld · select one in the sidebar"), count)
    }

    /// `nil` when every session folder was restored.
    public func recoveryNotice(_ issues: [RecoveryIssue], root: URL?) -> String? {
        guard let first = issues.first else { return nil }
        let name: String = {
            let path = first.directory.standardizedFileURL.path
            guard let root, path.hasPrefix(root.standardizedFileURL.path + "/") else { return first.directory.lastPathComponent }
            return String(path.dropFirst(root.standardizedFileURL.path.count + 1))
        }()
        let detail: String
        switch first.kind {
        case .damagedManifest: detail = String(format: text("%@: session file is damaged (left untouched)"), name)
        case .newerSchema: detail = String(format: text("%@: saved by a newer app version (left untouched)"), name)
        case .missingManifest: detail = String(format: text("%@: session file is missing"), name)
        case .locationMismatch: detail = String(format: text("%@: session file points elsewhere (left untouched)"), name)
        }
        return String(format: text("Sessions not restored: %1$ld · %2$@"), issues.count, detail)
    }

    public func exportedLine(fileName: String, folderName: String) -> String {
        String(format: text("Exported %1$@ and its processing notes to %2$@"), fileName, folderName)
    }

    public func exportFailed(_ message: String) -> String {
        String(format: text("Export failed: %@"), message)
    }

    public func exportRefused(_ rejection: ExportRejection) -> String {
        let reason: String
        switch rejection {
        case .isOriginal: reason = text("That is the original photo.")
        case .insideOriginalFolder: reason = text("That folder holds the original photo; choose another folder so it stays clean.")
        case .insideSessionDirectory: reason = text("That is the app's working folder for this edit.")
        case .insideRoundTripStorage: reason = text("That folder is the app's private round-trip storage.")
        case .insideTaskOutput: reason = text("That is a task's Output folder.")
        case .insideTaskSelection: reason = text("That is a task's Selection/RAW folder.")
        }
        return String(format: text("Export refused: %@"), reason)
    }

    public func clockTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    public func originalLine(_ check: OriginalCheck) -> String {
        switch check {
        case let .untouched(verifiedAt):
            return String(format: text("Original untouched · verified %@"), clockTime(verifiedAt))
        case .changed:
            return text("Original changed since the copy was made — please check it.")
        case .missing:
            return text("Original not found · not verified")
        }
    }

    public func editorTitle(_ editorID: String) -> String {
        switch editorID {
        case "preview": text("Preview")
        case "gimp": "GIMP"
        case "affinityPhoto": "Affinity Photo"
        case "pixelmatorPro": "Pixelmator Pro"
        case "photoshop": "Photoshop"
        default: editorID
        }
    }
}
