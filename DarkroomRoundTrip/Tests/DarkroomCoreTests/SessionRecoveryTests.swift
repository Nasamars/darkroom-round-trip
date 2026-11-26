import CryptoKit
import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

/// Real session folders on disk, created with RoundTripKit's `WorkingCopyService`, then
/// manifests edited to represent later stages (reclaimed, exported).
private struct RecoveryFixture {
    let base: URL
    let photos: URL
    let layout: RoundTripLayout

    init(base: URL) throws {
        self.base = base
        photos = base.appendingPathComponent("Pictures/2026_11_02", isDirectory: true)
        layout = RoundTripLayout(root: base.appendingPathComponent("AppSupport", isDirectory: true))
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
    }

    @discardableResult
    func session(_ name: String, createdAt: Date = verifiedAt, suffix: String,
                 edit: (inout SessionManifest) -> Void = { _ in }) throws -> CreatedSession {
        let source = photos.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: source.path) {
            try Data("original \(name)".utf8).write(to: source)
        }
        let created = try WorkingCopyService(layout: layout, clock: { createdAt }, suffix: { suffix })
            .createSession(source: source, editorID: "gimp")
        var manifest = created.manifest
        edit(&manifest)
        try SessionManifestStore.write(manifest, to: created.session.directory)
        return CreatedSession(session: created.session, manifest: manifest)
    }

    func recoveryService() -> SessionRecoveryService {
        SessionRecoveryService(layout: layout, clock: { verifiedAt })
    }

    /// Path → SHA-256 of every file under the RoundTrip folder, hidden files included.
    func snapshot() throws -> [String: String] {
        var result: [String: String] = [:]
        guard let enumerator = FileManager.default.enumerator(at: layout.roundTripDirectory, includingPropertiesForKeys: [.isRegularFileKey]) else { return [:] }
        for case let url as URL in enumerator where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            result[url.path] = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
        }
        return result
    }
}

private func reclaimedEdit(_ manifest: inout SessionManifest, at date: Date) {
    let edited = fingerprint("edited \(manifest.sessionID)")
    manifest.revisions = [RevisionRecord(revision: 1, fingerprint: edited, reclaimedAt: date, sourceVerifiedAt: date)]
    manifest.editRevision = 1
    manifest.lastAccepted = edited
    manifest.lastChangeAt = date
}

@MainActor
final class SessionRecoveryTests: XCTestCase {
    private var base: URL!
    private var fixture: RecoveryFixture!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("DarkroomRecovery-\(UUID().uuidString)", isDirectory: true)
        fixture = try RecoveryFixture(base: base)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    private func viewModel() throws -> DarkroomViewModel {
        DarkroomViewModel(
            service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
            strings: StatusStrings(bundle: try lprojBundle("en"), timeZone: utc),
            recovery: fixture.recoveryService()
        )
    }

    // MARK: Normal recovery

    func testNormalRecoveryRebuildsSessionsAndStages() async throws {
        let checkedOut = try fixture.session("a.jpg", suffix: "aaaaaaaa")
        let reclaimed = try fixture.session("b.jpg", suffix: "bbbbbbbb") { reclaimedEdit(&$0, at: verifiedAt) }
        let exported = try fixture.session("c.jpg", suffix: "cccccccc") { manifest in
            reclaimedEdit(&manifest, at: verifiedAt)
            manifest.exports = [ExportRecord(exportedAt: verifiedAt, destinationPath: "/tmp/Exports/c_edit.jpg",
                                             fingerprint: manifest.lastAccepted,
                                             requirementsPath: "/tmp/Exports/c_edit_处理要求.txt", revision: 1)]
            manifest.exportDestination = "/tmp/Exports/c_edit.jpg"
        }

        let report = fixture.recoveryService().recover()

        XCTAssertEqual(report.issues, [])
        XCTAssertEqual(report.sessions.map(\.sourceURL.lastPathComponent), ["a.jpg", "b.jpg", "c.jpg"])
        XCTAssertEqual(report.sessions.map(\.stage), [.checkedOut, .reclaimed(revision: 1), .exported(count: 1, revision: 1)])
        XCTAssertEqual(report.sessions.map(\.manifest), [checkedOut.manifest, reclaimed.manifest, exported.manifest])
        XCTAssertEqual(report.sessions.map(\.session.directory), [checkedOut, reclaimed, exported].map(\.session.directory))
        XCTAssertTrue(report.sessions.allSatisfy { $0.original == .untouched(verifiedAt: verifiedAt) && $0.workingCopyPresent })

        let vm = try viewModel()
        await vm.restoreSessions()
        XCTAssertEqual(vm.sessions.count, 3)
        XCTAssertEqual(vm.statusLines.primary, "Sessions restored: 3 · select one in the sidebar")
        XCTAssertNil(vm.statusLines.notice)
        XCTAssertEqual(vm.trackedSessionsSorted.map { vm.strings.badge(for: $0) }, ["Checked out", "Edit #1", "Exported"])

        await vm.open(folder: fixture.photos)
        vm.selection = reclaimed.session.sourceURL
        XCTAssertTrue(vm.canCompare, "a restored reclaimed edit can be compared again")
        XCTAssertEqual(vm.statusLines.primary, "Edit #1 detected at 07:33 · ready to compare")
        XCTAssertEqual(vm.statusLines.original, "Original untouched · verified 07:33")
    }

    func testNewestSessionPerPhotoWins() throws {
        try fixture.session("a.jpg", createdAt: verifiedAt, suffix: "11111111")
        let newer = try fixture.session("a.jpg", createdAt: verifiedAt.addingTimeInterval(3600), suffix: "22222222")

        let report = fixture.recoveryService().recover()

        XCTAssertEqual(report.sessions.count, 2, "older sessions are still reported, never discarded")
        XCTAssertEqual(report.latestPerSource.values.map(\.session.sessionID), [newer.session.sessionID])
    }

    // MARK: Original missing

    func testMissingOriginalIsKeptAndMarked() async throws {
        let created = try fixture.session("gone.jpg", suffix: "dddddddd") { reclaimedEdit(&$0, at: verifiedAt) }
        try FileManager.default.removeItem(at: created.session.sourceURL)

        let report = fixture.recoveryService().recover()

        XCTAssertEqual(report.sessions.count, 1)
        XCTAssertEqual(report.sessions.first?.original, .missing)
        XCTAssertEqual(report.sessions.first?.stage, .reclaimed(revision: 1))
        XCTAssertEqual(report.issues, [])

        let vm = try viewModel()
        await vm.restoreSessions()
        let tracked = try XCTUnwrap(vm.sessions[created.session.sourceURL])
        XCTAssertEqual(vm.strings.badge(for: tracked), "Original missing")
        vm.selection = created.session.sourceURL
        XCTAssertEqual(vm.statusLines.original, "Original not found · not verified")
        XCTAssertFalse(vm.statusLines.isOriginalUntouched)
        XCTAssertTrue(vm.canCompare, "the edited version is still there")
    }

    func testMissingWorkingCopyIsKeptButNotSampled() async throws {
        let created = try fixture.session("nocopy.jpg", suffix: "eeeeeeee")
        try FileManager.default.removeItem(at: created.workingCopyURL)

        let report = fixture.recoveryService().recover()
        XCTAssertEqual(report.sessions.first?.workingCopyPresent, false)

        let fake = FakeCheckout(result: .failure(Failure(errorDescription: "unused")))
        let vm = DarkroomViewModel(service: fake, strings: StatusStrings(bundle: try lprojBundle("en"), timeZone: utc),
                                   recovery: fixture.recoveryService())
        await vm.restoreSessions()
        let followUp = await vm.pollOnce(now: verifiedAt)
        XCTAssertEqual(vm.sessions.count, 1)
        XCTAssertEqual(fake.sampleCount, 0, "a session without a working copy is listed but not polled")
        XCTAssertFalse(followUp)
    }

    // MARK: Damaged manifests

    func testDamagedManifestIsSkippedReportedAndLeftUntouched() async throws {
        let good = try fixture.session("good.jpg", suffix: "aaaaaaaa")
        let damaged = try fixture.session("bad.jpg", suffix: "bbbbbbbb")
        let garbage = Data(#"{"schemaVersion":1,"sessionID":"#.utf8)
        try garbage.write(to: damaged.session.manifestURL)

        let report = fixture.recoveryService().recover()

        XCTAssertEqual(report.sessions.map(\.manifest), [good.manifest])
        XCTAssertEqual(report.issues.count, 1)
        XCTAssertEqual(report.issues.first?.directory.standardizedFileURL, damaged.session.directory.standardizedFileURL)
        guard case .damagedManifest = report.issues.first?.kind else { return XCTFail("kind \(String(describing: report.issues.first))") }
        XCTAssertEqual(try Data(contentsOf: damaged.session.manifestURL), garbage, "the damaged file must not be rewritten or zeroed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: damaged.workingCopyURL.path))

        let vm = try viewModel()
        await vm.restoreSessions()
        XCTAssertEqual(vm.sessions.keys.map(\.lastPathComponent), ["good.jpg"])
        let relative = "\(damaged.session.photoDirectory.lastPathComponent)/\(damaged.session.sessionID)"
        XCTAssertEqual(vm.statusLines.notice, "Sessions not restored: 1 · \(relative): session file is damaged (left untouched)")
    }

    func testOtherUnrestorableFoldersAreReportedAndStagingIsIgnored() throws {
        try fixture.session("good.jpg", suffix: "aaaaaaaa")
        let future = try fixture.session("future.jpg", suffix: "bbbbbbbb")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: future.session.manifestURL)) as? [String: Any])
        object["schemaVersion"] = SessionManifest.currentSchemaVersion + 1
        try JSONSerialization.data(withJSONObject: object).write(to: future.session.manifestURL)
        let empty = try fixture.session("empty.jpg", suffix: "cccccccc")
        try FileManager.default.removeItem(at: empty.session.manifestURL)
        let staging = empty.session.photoDirectory.appendingPathComponent(".building_20261112-000000_dddddddd", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        let report = fixture.recoveryService().recover()

        XCTAssertEqual(report.sessions.map(\.sourceURL.lastPathComponent), ["good.jpg"])
        let kinds = report.issues.map(\.kind)
        XCTAssertEqual(kinds.count, 2)
        XCTAssertTrue(kinds.contains(.newerSchema(found: SessionManifest.currentSchemaVersion + 1)))
        XCTAssertTrue(kinds.contains(.missingManifest))
        XCTAssertFalse(report.issues.contains { $0.directory.lastPathComponent.hasPrefix(".building_") })
        XCTAssertTrue(FileManager.default.fileExists(atPath: staging.path), "recovery never deletes anything")
    }

    // MARK: Empty storage

    func testEmptyOrMissingStorageRestoresNothing() async throws {
        XCTAssertEqual(fixture.recoveryService().recover(), .empty, "storage folder does not exist yet")
        try FileManager.default.createDirectory(at: fixture.layout.roundTripDirectory, withIntermediateDirectories: true)
        XCTAssertEqual(fixture.recoveryService().recover(), .empty, "storage folder exists but is empty")

        let vm = try viewModel()
        await vm.restoreSessions()
        XCTAssertTrue(vm.sessions.isEmpty)
        XCTAssertTrue(vm.recoveryIssues.isEmpty)
        XCTAssertNil(vm.statusLines.notice)
        XCTAssertEqual(vm.statusLines.primary, "Choose a folder, then select a photo.")
    }

    // MARK: Idempotency

    func testRecoveryIsRepeatableAndReadOnly() async throws {
        try fixture.session("a.jpg", suffix: "aaaaaaaa")
        try fixture.session("b.jpg", suffix: "bbbbbbbb") { reclaimedEdit(&$0, at: verifiedAt) }
        let broken = try fixture.session("c.jpg", suffix: "cccccccc")
        try Data("not json".utf8).write(to: broken.session.manifestURL)
        let before = try fixture.snapshot()

        let first = fixture.recoveryService().recover()
        let second = fixture.recoveryService().recover()

        XCTAssertEqual(first, second)
        XCTAssertEqual(try fixture.snapshot(), before, "recovery must not create, change or delete any file")

        let vm = try viewModel()
        await vm.restoreSessions()
        let sessionsAfterFirst = vm.sessions
        let issuesAfterFirst = vm.recoveryIssues
        await vm.restoreSessions()
        XCTAssertEqual(vm.sessions, sessionsAfterFirst)
        XCTAssertEqual(vm.recoveryIssues, issuesAfterFirst)
        XCTAssertEqual(try fixture.snapshot(), before)
    }
}

final class SessionStageTests: XCTestCase {
    func testStageIsDerivedFromManifest() {
        var manifest = makeCreatedSession(source: URL(fileURLWithPath: "/p/a.jpg"), root: URL(fileURLWithPath: "/r")).manifest
        XCTAssertEqual(SessionStage(manifest: manifest), .checkedOut)
        reclaimedEdit(&manifest, at: verifiedAt)
        XCTAssertEqual(SessionStage(manifest: manifest), .reclaimed(revision: 1))
        manifest.exports = [ExportRecord(exportedAt: verifiedAt, destinationPath: "/x", fingerprint: manifest.lastAccepted,
                                         requirementsPath: "/y", revision: 1)]
        XCTAssertEqual(SessionStage(manifest: manifest), .exported(count: 1, revision: 1))
    }

    func testChineseBadgesAndNotice() throws {
        let strings = StatusStrings(bundle: try lprojBundle("zh-Hans"), timeZone: utc)
        let issue = RecoveryIssue(directory: URL(fileURLWithPath: "/r/RoundTrip/a-123/s1"), kind: .damagedManifest(reason: "x"))
        XCTAssertEqual(strings.recoveryNotice([issue], root: URL(fileURLWithPath: "/r/RoundTrip")),
                       "未能恢复的会话：1 个 · a-123/s1：会话文件已损坏（原样保留）")
        XCTAssertNil(strings.recoveryNotice([], root: nil))
        XCTAssertEqual(strings.restoredLine(count: 2), "已恢复会话：2 个 · 请在侧栏中选择")
    }
}
