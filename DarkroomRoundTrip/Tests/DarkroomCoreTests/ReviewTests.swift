import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

// MARK: - Queue logic (pure)

final class ReviewQueueTests: XCTestCase {
    private func candidate(_ name: String, _ session: String, _ revision: Int) -> ReviewCandidate {
        ReviewCandidate(source: URL(fileURLWithPath: "/p/\(name)"), sessionID: session, revision: revision)
    }

    private func decision(_ verdict: ReviewDecision.Verdict, _ minutes: Double = 0) -> ReviewDecision {
        ReviewDecision(verdict: verdict, decidedAt: verifiedAt.addingTimeInterval(minutes * 60))
    }

    func testOnlyReclaimedEditsAreQueuedInNameOrderAndStartPending() {
        let items = ReviewQueue.items(candidates: [
            candidate("img10.jpg", "s10", 1), candidate("img2.jpg", "s2", 2), candidate("img1.jpg", "s1", 0)
        ], decisions: [:])
        XCTAssertEqual(items.map(\.source.lastPathComponent), ["img2.jpg", "img10.jpg"], "revision 0 has no edit to review")
        XCTAssertEqual(items.map(\.status), [.pending, .pending])
        XCTAssertEqual(items.map(\.key.storageKey), ["s2#2", "s10#1"])
    }

    func testDecisionAppliesOnlyToItsRevisionAndOlderOneIsContext() {
        let decisions: [ReviewKey: ReviewDecision] = [
            ReviewKey(sessionID: "s1", revision: 1): decision(.sentBack, 1),
            ReviewKey(sessionID: "s2", revision: 1): decision(.approved, 2),
            ReviewKey(sessionID: "s2", revision: 2): decision(.sentBack, 3)
        ]
        let items = ReviewQueue.items(candidates: [candidate("a.jpg", "s1", 2), candidate("b.jpg", "s2", 3)], decisions: decisions)

        XCTAssertEqual(items.map(\.status), [.pending, .pending], "a new revision is reviewed again")
        XCTAssertEqual(items[0].previousDecision?.verdict, .sentBack)
        XCTAssertEqual(items[1].previousDecision, decision(.sentBack, 3), "the latest earlier revision is the context")
        XCTAssertNil(items[0].decision)
    }

    func testProgressCounts() {
        let decisions: [ReviewKey: ReviewDecision] = [
            ReviewKey(sessionID: "s1", revision: 1): decision(.approved),
            ReviewKey(sessionID: "s2", revision: 1): decision(.sentBack)
        ]
        let items = ReviewQueue.items(candidates: [candidate("a", "s1", 1), candidate("b", "s2", 1), candidate("c", "s3", 1)],
                                      decisions: decisions)
        let progress = ReviewQueue.progress(items)
        XCTAssertEqual([progress.total, progress.approved, progress.sentBack, progress.pending, progress.reviewed], [3, 1, 1, 1, 2])
        XCTAssertFalse(progress.isComplete)
        XCTAssertFalse(ReviewQueue.progress([]).isComplete, "an empty queue is not a completed review")
    }

    func testNextPendingWrapsAroundAndStopsWhenDone() {
        var decisions: [ReviewKey: ReviewDecision] = [ReviewKey(sessionID: "sb", revision: 1): decision(.approved)]
        let candidates = [candidate("a", "sa", 1), candidate("b", "sb", 1), candidate("c", "sc", 1)]
        var items = ReviewQueue.items(candidates: candidates, decisions: decisions)
        XCTAssertEqual(ReviewQueue.nextPending(after: nil, in: items)?.key.sessionID, "sa")
        XCTAssertEqual(ReviewQueue.nextPending(after: URL(fileURLWithPath: "/p/a"), in: items)?.key.sessionID, "sc", "skips reviewed b")
        XCTAssertEqual(ReviewQueue.nextPending(after: URL(fileURLWithPath: "/p/c"), in: items)?.key.sessionID, "sa", "wraps around")
        decisions[ReviewKey(sessionID: "sa", revision: 1)] = decision(.approved)
        decisions[ReviewKey(sessionID: "sc", revision: 1)] = decision(.sentBack)
        items = ReviewQueue.items(candidates: candidates, decisions: decisions)
        XCTAssertNil(ReviewQueue.nextPending(after: nil, in: items))
        XCTAssertTrue(ReviewQueue.progress(items).isComplete)
        XCTAssertNil(ReviewQueue.nextPending(after: nil, in: []))
    }

    func testKeysAndNotes() {
        let key = ReviewKey(sessionID: "20261112-063005_a1b2c3d4", revision: 3)
        XCTAssertEqual(ReviewKey(storageKey: key.storageKey), key)
        for bad in ["", "abc", "#2", "s#0", "s#x", "s#-1"] { XCTAssertNil(ReviewKey(storageKey: bad), bad) }
        XCTAssertEqual(ReviewDecision(verdict: .sentBack, note: "  sky too cyan \n", decidedAt: verifiedAt).note, "sky too cyan")
        XCTAssertNil(ReviewDecision(verdict: .approved, note: "   ", decidedAt: verifiedAt).note)
    }
}

// MARK: - Store

final class ReviewStoreTests: XCTestCase {
    private var folder: URL!
    private var store: ReviewStore!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomReviewStore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = ReviewStore(fileURL: folder.appendingPathComponent("review-decisions.json"), clock: { verifiedAt })
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testRoundTripAndMissingFile() throws {
        XCTAssertEqual(try store.load(), [:])
        let decisions: [ReviewKey: ReviewDecision] = [
            ReviewKey(sessionID: "s1", revision: 1): ReviewDecision(verdict: .approved, decidedAt: verifiedAt),
            ReviewKey(sessionID: "s1", revision: 2): ReviewDecision(verdict: .sentBack, note: "crop tighter", decidedAt: verifiedAt)
        ]
        try store.save(decisions)
        XCTAssertEqual(try store.load(), decisions)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, 1)
        XCTAssertEqual((object["decisions"] as? [String: Any])?.keys.sorted(), ["s1#1", "s1#2"])
    }

    func testDamagedOrUnknownKeyFileIsBackedUpAndRefused() throws {
        for damaged in [Data("{\"schemaVersion\":1,\"decisions\":".utf8),
                        Data(#"{"schemaVersion":1,"decisions":{"no-revision":{"verdict":"approved","decidedAt":"2026-10-26T07:33:20Z"}}}"#.utf8)] {
            try damaged.write(to: store.fileURL)
            XCTAssertThrowsError(try store.load()) { error in
                guard case let .damaged(backup) = error as? ReviewStoreError else { return XCTFail("\(error)") }
                XCTAssertEqual(try? Data(contentsOf: URL(fileURLWithPath: backup)), damaged)
            }
            XCTAssertEqual(try Data(contentsOf: store.fileURL), damaged, "left in place")
        }
        try Data(#"{"schemaVersion":5,"decisions":{}}"#.utf8).write(to: store.fileURL)
        XCTAssertThrowsError(try store.load()) { XCTAssertEqual($0 as? ReviewStoreError, .newerSchema(found: 5)) }
    }
}

// MARK: - View model with real sessions on disk

@MainActor
final class ReviewViewModelTests: XCTestCase {
    private var base: URL!
    private var photos: URL!
    private var layout: RoundTripLayout!
    private var reviewStore: ReviewStore!
    private var sessionDirectories: [String: URL] = [:]

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomReview-\(UUID().uuidString)", isDirectory: true)
        photos = base.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let root = base.appendingPathComponent("AppSupport", isDirectory: true)
        layout = RoundTripLayout(root: root)
        reviewStore = ReviewStore(appRoot: root)
        // a, b, c have a reclaimed edit; d is checked out only.
        for (name, revision, suffix) in [("a.jpg", 1, "aaaaaaaa"), ("b.jpg", 1, "bbbbbbbb"), ("c.jpg", 1, "cccccccc"), ("d.jpg", 0, "dddddddd")] {
            try makeSession(name, revision: revision, suffix: suffix)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    private func makeSession(_ name: String, revision: Int, suffix: String) throws {
        let source = photos.appendingPathComponent(name)
        try Data("original \(name)".utf8).write(to: source)
        let created = try WorkingCopyService(layout: layout, clock: { verifiedAt }, suffix: { suffix })
            .createSession(source: source, editorID: "gimp")
        sessionDirectories[name] = created.session.directory
        try setRevision(name, revision)
    }

    private func setRevision(_ name: String, _ revision: Int) throws {
        let directory = try XCTUnwrap(sessionDirectories[name])
        var manifest = try SessionManifestStore.read(from: directory)
        manifest.editRevision = revision
        manifest.revisions = (0..<revision).map { index in
            RevisionRecord(revision: index + 1, fingerprint: fingerprint("\(name) v\(index + 1)"), reclaimedAt: verifiedAt, sourceVerifiedAt: verifiedAt)
        }
        if let last = manifest.revisions.last { manifest.lastAccepted = last.fingerprint }
        try SessionManifestStore.write(manifest, to: directory)
    }

    private func launch(_ fake: FakeCheckout = FakeCheckout(result: .failure(Failure(errorDescription: "unused")))) async throws -> DarkroomViewModel {
        let vm = DarkroomViewModel(service: fake, strings: StatusStrings(bundle: try lprojBundle("en"), timeZone: utc),
                                   recovery: SessionRecoveryService(layout: layout, clock: { verifiedAt }),
                                   reviewStore: reviewStore, clock: { verifiedAt })
        await vm.restoreSessions()
        await vm.open(folder: photos)
        return vm
    }

    private func current(_ vm: DarkroomViewModel) -> String? { vm.currentReviewItem?.source.lastPathComponent }

    func testWalkThroughTheQueueWithComparisonAndProgress() async throws {
        let vm = try await launch()
        XCTAssertEqual(vm.reviewItems.map(\.source.lastPathComponent), ["a.jpg", "b.jpg", "c.jpg"])
        XCTAssertEqual(vm.strings.reviewProgressLine(vm.reviewProgress), "Review 0/3 · approved 0 · sent back 0 · pending 3")

        vm.startReview()
        XCTAssertTrue(vm.isReviewing)
        XCTAssertEqual(current(vm), "a.jpg")
        XCTAssertEqual(vm.comparison.display, .slider(fraction: 0.5), "each edit is shown original vs. edited")

        vm.approveCurrent()
        XCTAssertEqual(current(vm), "b.jpg")
        XCTAssertTrue(vm.comparison.isActive)
        vm.sendBackCurrent(note: "sky too cyan")
        XCTAssertEqual(current(vm), "c.jpg")
        vm.approveCurrent()

        XCTAssertEqual(vm.reviewItems.map(\.status), [.approved, .sentBack, .approved])
        XCTAssertEqual(vm.strings.reviewProgressLine(vm.reviewProgress), "Review complete: approved 2 · sent back 1")
        XCTAssertEqual(current(vm), "c.jpg", "stays on the last item when nothing is pending")

        await vm.waitForPendingReviewSaves()
        let saved = try reviewStore.load()
        XCTAssertEqual(saved.count, 3)
        XCTAssertEqual(saved.values.filter { $0.verdict == .sentBack }.compactMap(\.note), ["sky too cyan"])

        vm.stopReview()
        XCTAssertFalse(vm.isReviewing)
        XCTAssertFalse(vm.comparison.isActive)
    }

    func testDecisionsSurviveRestartAndANewRevisionComesBackPending() async throws {
        let first = try await launch()
        first.startReview()
        first.approveCurrent()          // a
        first.sendBackCurrent()         // b
        await first.waitForPendingReviewSaves()

        let second = try await launch() // relaunch: same disk state
        XCTAssertEqual(second.reviewItems.map(\.status), [.approved, .sentBack, .pending])
        second.startReview()
        XCTAssertEqual(current(second), "c.jpg", "review resumes at the first pending edit")

        try setRevision("b.jpg", 2)     // the sent-back photo was edited again
        let third = try await launch()
        let b = try XCTUnwrap(third.reviewItems.first { $0.source.lastPathComponent == "b.jpg" })
        XCTAssertEqual(b.key.revision, 2)
        XCTAssertEqual(b.status, .pending)
        XCTAssertEqual(b.previousDecision?.verdict, .sentBack)
        XCTAssertEqual(third.strings.reviewProgressLine(third.reviewProgress), "Review 1/3 · approved 1 · sent back 0 · pending 2")
    }

    func testReopenOnlyForSentBackEdits() async throws {
        let fake = FakeCheckout(result: .failure(Failure(errorDescription: "unused")))
        let vm = try await launch(fake)
        vm.editorID = "photoshop"
        vm.startReview()
        await vm.reopenCurrentInEditor()
        XCTAssertTrue(fake.reopened.isEmpty, "a pending edit is not reopened")

        vm.stopReview()          // outside review mode a decision does not advance,
        vm.sendBackCurrent()     // so a.jpg stays selected and is now sent back
        XCTAssertEqual(current(vm), "a.jpg")
        await vm.reopenCurrentInEditor()
        XCTAssertEqual(fake.reopened.map(\.1), ["photoshop"])
        XCTAssertEqual(fake.reopened.first?.0, try SessionManifestStore.read(from: XCTUnwrap(sessionDirectories["a.jpg"])).sessionID)
    }

    func testDamagedDecisionsFileIsReportedAndNeverOverwritten() async throws {
        try FileManager.default.createDirectory(at: reviewStore.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let damaged = Data("not json".utf8)
        try damaged.write(to: reviewStore.fileURL)

        let vm = try await launch()
        XCTAssertTrue(vm.statusLines.notice?.hasPrefix("Review decisions not loaded, new decisions are not saved: ") == true)
        vm.startReview()
        vm.approveCurrent()
        await vm.waitForPendingReviewSaves()
        XCTAssertEqual(vm.reviewProgress.approved, 1, "decisions still work in memory")
        XCTAssertEqual(try Data(contentsOf: reviewStore.fileURL), damaged)
    }
}

// MARK: - Real reopen wiring (fake launcher)

final class ReopenWiringTests: XCTestCase {
    func testReopenOpensTheExistingWorkingCopyWithTheChosenEditor() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomReopen-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let photos = base.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let source = photos.appendingPathComponent("a.jpg")
        try Data("original".utf8).write(to: source)
        let launcher = RecordingLauncher()
        let apps = ["preview": URL(fileURLWithPath: "/System/Applications/Preview.app"),
                    "gimp": URL(fileURLWithPath: "/Applications/GIMP.app")]
        let service = RoundTripCheckoutService(layout: RoundTripLayout(root: base.appendingPathComponent("AppSupport")),
                                               launcher: launcher, resolveEditor: { apps[$0] })

        let created = try await service.checkOut(source: source, editorID: "preview")
        try await service.reopen(session: created.session, manifest: created.manifest, editorID: "gimp")

        XCTAssertEqual(launcher.opened, [created.workingCopyURL, created.workingCopyURL], "same working copy, no new session")
        let sessionsOnDisk = try FileManager.default.contentsOfDirectory(atPath: created.session.photoDirectory.path)
        XCTAssertEqual(sessionsOnDisk, [created.session.sessionID])
    }
}
