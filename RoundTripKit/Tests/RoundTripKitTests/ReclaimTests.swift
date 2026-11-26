import Foundation
import XCTest
@testable import RoundTripKit

// MARK: - Pure evaluator

final class ReclaimEvaluatorTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_793_000_000)
    private let reference = Fixtures.fingerprint("checked out")
    private let edited = Fixtures.fingerprint("edited", size: 2048)
    private let editedAgain = Fixtures.fingerprint("edited again", size: 4096)

    private func s(_ fingerprint: FileFingerprint?, _ offset: TimeInterval) -> FingerprintSample {
        FingerprintSample(fingerprint: fingerprint, takenAt: t0.addingTimeInterval(offset))
    }

    func testUnchangedFingerprintNeverTriggers() {
        let samples = [s(reference, 0), s(reference, 1), s(reference, 10)]
        XCTAssertEqual(ReclaimEvaluator.evaluate(samples, reference: reference), .unchanged)
    }

    func testTimestampOnlyTouchCountsAsUnchanged() {
        let touched = FileFingerprint(size: reference.size, modifiedAt: t0.addingTimeInterval(99),
                                      inode: 7, sha256: reference.sha256)
        XCTAssertEqual(ReclaimEvaluator.evaluate([s(touched, 0), s(touched, 5)], reference: reference), .unchanged)
    }

    func testChangedButNotStableDoesNotTrigger() {
        XCTAssertEqual(ReclaimEvaluator.evaluate([s(edited, 0)], reference: reference), .changing)
        XCTAssertEqual(ReclaimEvaluator.evaluate([s(edited, 0), s(editedAgain, 1)], reference: reference), .changing)
    }

    func testSamplesCloserThanWindowDoNotTrigger() {
        let verdict = ReclaimEvaluator.evaluate([s(edited, 0), s(edited, 0.2)], reference: reference)
        guard case let .awaitingStability(remaining) = verdict else {
            return XCTFail("expected awaitingStability, got \(verdict)")
        }
        // Date has ~1e-7 s resolution at a 2026 epoch, so compare with a tolerance.
        XCTAssertEqual(remaining, StabilityWindow.defaultWindow - 0.2, accuracy: 1e-6)
    }

    func testStableForWindowTriggers() {
        let samples = [s(reference, 0), s(edited, 1), s(edited, 1 + StabilityWindow.defaultWindow)]
        XCTAssertEqual(ReclaimEvaluator.evaluate(samples, reference: reference), .reclaimable(edited))
    }

    func testStabilityIsMeasuredFromTheLastChange() {
        var samples = [s(edited, 0), s(edited, 5), s(editedAgain, 6), s(editedAgain, 6.3)]
        guard case let .awaitingStability(remaining) = ReclaimEvaluator.evaluate(samples, reference: reference) else {
            return XCTFail("expected awaitingStability measured from the second change")
        }
        XCTAssertEqual(remaining, StabilityWindow.defaultWindow - 0.3, accuracy: 1e-6)
        samples.append(s(editedAgain, 6.5))
        XCTAssertEqual(ReclaimEvaluator.evaluate(samples, reference: reference), .reclaimable(editedAgain))
    }

    func testMissingFileDoesNotTrigger() {
        XCTAssertEqual(ReclaimEvaluator.evaluate([s(edited, 0), s(nil, 1)], reference: reference), .missing)
        XCTAssertEqual(ReclaimEvaluator.evaluate([s(nil, 0), s(edited, 1)], reference: reference), .changing)
    }

    func testDefaultWindowIsTheStepOneConstant() {
        let justShort = [s(edited, 0), s(edited, StabilityWindow.defaultWindow - 0.01)]
        let exact = [s(edited, 0), s(edited, StabilityWindow.defaultWindow)]
        XCTAssertNotEqual(ReclaimEvaluator.evaluate(justShort, reference: reference), .reclaimable(edited))
        XCTAssertEqual(ReclaimEvaluator.evaluate(exact, reference: reference), .reclaimable(edited))
    }
}

// MARK: - Fixture with real files

private struct ReclaimFixture {
    let photoFolder: URL
    let source: URL
    let session: RoundTripSession
    let manifest: SessionManifest
    let workingCopy: URL

    init(base: URL) throws {
        photoFolder = base.appendingPathComponent("Pictures/2026_11_02", isDirectory: true)
        try FileManager.default.createDirectory(at: photoFolder, withIntermediateDirectories: true)
        source = photoFolder.appendingPathComponent("DSC0002.jpg")
        try Data("original bytes".utf8).write(to: source)

        session = RoundTripSession(
            layout: RoundTripLayout(root: base.appendingPathComponent("AppSupport", isDirectory: true)),
            persistencePath: source.path,
            sourceURL: source,
            sessionID: "20261112-070000_0badc0de"
        )
        try FileManager.default.createDirectory(at: session.directory, withIntermediateDirectories: true)
        let name = session.workingCopyName(fileExtension: "jpg")
        workingCopy = session.workingCopyURL(named: name)
        try Data("baseline copy".utf8).write(to: workingCopy)

        manifest = SessionManifest(
            sessionID: session.sessionID,
            persistencePath: source.path,
            sourcePath: source.path,
            sourceFingerprint: try FileFingerprinter.fingerprint(of: source),
            workingCopyName: name,
            editorID: "gimp",
            createdAt: Date(timeIntervalSince1970: 1_793_000_000),
            baseline: try FileFingerprinter.fingerprint(of: workingCopy)
        )
        try SessionManifestStore.write(manifest, to: session.directory)
    }

    /// Simulates an editor save, then two samples `gap` seconds apart.
    func save(_ text: String, gap: TimeInterval = StabilityWindow.defaultWindow, at start: Date) throws -> [FingerprintSample] {
        try Data(text.utf8).write(to: workingCopy, options: .atomic)
        return [
            FingerprintSample.take(of: workingCopy, at: start),
            FingerprintSample.take(of: workingCopy, at: start.addingTimeInterval(gap))
        ]
    }
}

// MARK: - Reclaim registration

final class ReclaimServiceTests: XCTestCase {
    private var folder: TemporaryFolder!
    private var fixture: ReclaimFixture!
    private let reclaimTime = Date(timeIntervalSince1970: 1_793_200_000)
    private var service: ReclaimService {
        let time = reclaimTime
        return ReclaimService(clock: { time }, isDecodable: { _ in true })
    }

    override func setUpWithError() throws {
        folder = try TemporaryFolder("Reclaim")
        fixture = try ReclaimFixture(base: folder.url)
    }

    override func tearDownWithError() throws {
        folder.remove()
        folder = nil
        fixture = nil
    }

    func testReclaimRecordMatchesFileFingerprintAndIsPersisted() throws {
        let sourceBefore = try Data(contentsOf: fixture.source)
        let samples = try fixture.save("edited once", at: reclaimTime.addingTimeInterval(-5))

        let result = try service.reclaim(session: fixture.session, manifest: fixture.manifest, samples: samples)

        let fileFingerprint = try FileFingerprinter.fingerprint(of: fixture.workingCopy)
        XCTAssertEqual(result.record.fingerprint, fileFingerprint)
        XCTAssertEqual(result.record.size, Int64("edited once".utf8.count))
        XCTAssertEqual(result.record.revision, 1)
        XCTAssertEqual(result.record.reclaimedAt, reclaimTime)
        XCTAssertEqual(result.record.sourceVerifiedAt, reclaimTime)

        let onDisk = try SessionManifestStore.read(from: fixture.session.directory)
        XCTAssertEqual(onDisk, result.manifest)
        XCTAssertEqual(onDisk.revisions, [result.record])
        XCTAssertEqual(onDisk.editRevision, 1)
        XCTAssertEqual(onDisk.lastAccepted, fileFingerprint)
        XCTAssertEqual(onDisk.baseline, fixture.manifest.baseline)
        XCTAssertEqual(try Data(contentsOf: fixture.source), sourceBefore)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.photoFolder.path), ["DSC0002.jpg"])
    }

    func testSecondSaveBecomesRevisionTwoAndSameContentDoesNotRepeat() throws {
        let first = try service.reclaim(
            session: fixture.session, manifest: fixture.manifest,
            samples: try fixture.save("v1", at: reclaimTime)
        )
        XCTAssertThrowsError(try service.reclaim(
            session: fixture.session, manifest: first.manifest,
            samples: [FingerprintSample.take(of: fixture.workingCopy, at: reclaimTime),
                      FingerprintSample.take(of: fixture.workingCopy, at: reclaimTime.addingTimeInterval(9))]
        )) { XCTAssertEqual($0 as? ReclaimError, .notReclaimable(.unchanged)) }

        let second = try service.reclaim(
            session: fixture.session, manifest: first.manifest,
            samples: try fixture.save("v2", at: reclaimTime.addingTimeInterval(10))
        )
        XCTAssertEqual(second.manifest.revisions.map(\.revision), [1, 2])
        XCTAssertEqual(second.manifest.editRevision, 2)
    }

    func testChangedOriginalBlocksRegistration() throws {
        let manifestBefore = try Data(contentsOf: fixture.session.manifestURL)
        let samples = try fixture.save("edited", at: reclaimTime)
        try Data("someone overwrote the original".utf8).write(to: fixture.source)

        XCTAssertThrowsError(try service.reclaim(session: fixture.session, manifest: fixture.manifest, samples: samples)) {
            XCTAssertEqual($0 as? ReclaimError, .sourceChanged(self.fixture.source.path))
        }
        XCTAssertEqual(try Data(contentsOf: fixture.session.manifestURL), manifestBefore)
    }

    func testOriginalTimestampTouchStillVerifiesAsUnchanged() throws {
        let samples = try fixture.save("edited", at: reclaimTime)
        try FileManager.default.setAttributes(
            [.modificationDate: reclaimTime.addingTimeInterval(-60)], ofItemAtPath: fixture.source.path
        )

        XCTAssertEqual(
            try service.reclaim(session: fixture.session, manifest: fixture.manifest, samples: samples).record.revision, 1
        )
    }

    func testMissingOriginalBlocksRegistration() throws {
        let samples = try fixture.save("edited", at: reclaimTime)
        try FileManager.default.removeItem(at: fixture.source)

        XCTAssertThrowsError(try service.reclaim(session: fixture.session, manifest: fixture.manifest, samples: samples)) {
            XCTAssertEqual($0 as? ReclaimError, .sourceUnavailable(self.fixture.source.path))
        }
    }

    func testWorkingCopyChangedAfterSamplingBlocksRegistration() throws {
        let manifestBefore = try Data(contentsOf: fixture.session.manifestURL)
        let samples = try fixture.save("edited", at: reclaimTime)
        try Data("editor wrote again".utf8).write(to: fixture.workingCopy, options: .atomic)

        XCTAssertThrowsError(try service.reclaim(session: fixture.session, manifest: fixture.manifest, samples: samples)) {
            XCTAssertEqual($0 as? ReclaimError, .workingCopyChangedSinceSample)
        }
        XCTAssertEqual(try Data(contentsOf: fixture.session.manifestURL), manifestBefore)
    }

    func testUnstableOrUndecodableEditIsNotRegistered() throws {
        let tooSoon = try fixture.save("edited", gap: 0.1, at: reclaimTime)
        XCTAssertThrowsError(try service.reclaim(session: fixture.session, manifest: fixture.manifest, samples: tooSoon)) {
            guard case .notReclaimable(.awaitingStability) = $0 as? ReclaimError else {
                return XCTFail("unexpected \($0)")
            }
        }

        let stable = try fixture.save("edited", at: reclaimTime)
        let rejecting = ReclaimService(clock: { Date() }, isDecodable: { _ in false })
        XCTAssertThrowsError(try rejecting.reclaim(session: fixture.session, manifest: fixture.manifest, samples: stable)) {
            XCTAssertEqual($0 as? ReclaimError, .notDecodable(self.fixture.workingCopy.path))
        }
        XCTAssertEqual(try SessionManifestStore.read(from: fixture.session.directory).revisions, [])
    }

    func testManifestWithoutRevisionsFieldStillDecodes() throws {
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(fixture.manifest)) as? [String: Any]
        )
        object.removeValue(forKey: "revisions")
        let decoded = try JSONDecoder().decode(SessionManifest.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(decoded.revisions, [])
    }
}

// MARK: - Editor opening

private final class RecordingLauncher: EditorLaunching, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [(file: URL, app: URL)] = []
    var calls: [(file: URL, app: URL)] { lock.withLock { _calls } }

    func open(_ file: URL, withApplicationAt application: URL) async throws {
        lock.withLock { _calls.append((file, application)) }
    }
}

final class EditorOpenServiceTests: XCTestCase {
    private var folder: TemporaryFolder!
    private var fixture: ReclaimFixture!
    private let fakeApps: [String: URL] = [
        "org.gimp.gimp-2.10": URL(fileURLWithPath: "/Applications/GIMP.app"),
        "com.apple.Preview": URL(fileURLWithPath: "/System/Applications/Preview.app")
    ]

    override func setUpWithError() throws {
        folder = try TemporaryFolder("Open")
        fixture = try ReclaimFixture(base: folder.url)
    }

    override func tearDownWithError() throws {
        folder.remove()
        folder = nil
        fixture = nil
    }

    private func makeService(_ launcher: RecordingLauncher) -> EditorOpenService {
        let apps = fakeApps
        return EditorOpenService(launcher: launcher) { EditorApplicationResolver.resolve($0) { apps[$0] } }
    }

    func testOpensOnlyTheWorkingCopyWithTheRecordedEditor() async throws {
        let launcher = RecordingLauncher()

        let opened = try await makeService(launcher).open(session: fixture.session, manifest: fixture.manifest)

        XCTAssertEqual(opened, fixture.workingCopy)
        XCTAssertEqual(launcher.calls.map(\.file), [fixture.workingCopy])
        XCTAssertEqual(launcher.calls.map(\.app), [URL(fileURLWithPath: "/Applications/GIMP.app")])
        XCTAssertFalse(launcher.calls.contains { $0.file == fixture.source })
    }

    func testMissingEditorIDFallsBackToPreview() async throws {
        let launcher = RecordingLauncher()
        let manifest = SessionManifest(
            sessionID: fixture.manifest.sessionID, persistencePath: fixture.manifest.persistencePath,
            sourcePath: fixture.manifest.sourcePath, sourceFingerprint: fixture.manifest.sourceFingerprint,
            workingCopyName: fixture.manifest.workingCopyName, editorID: nil,
            createdAt: fixture.manifest.createdAt, baseline: fixture.manifest.baseline
        )

        try await makeService(launcher).open(session: fixture.session, manifest: manifest)

        XCTAssertEqual(launcher.calls.map(\.app), [URL(fileURLWithPath: "/System/Applications/Preview.app")])
    }

    func testUninstalledEditorOrMissingCopyLaunchesNothing() async throws {
        let launcher = RecordingLauncher()
        let service = makeService(launcher)
        var photoshop = fixture.manifest
        photoshop = SessionManifest(
            sessionID: photoshop.sessionID, persistencePath: photoshop.persistencePath,
            sourcePath: photoshop.sourcePath, sourceFingerprint: photoshop.sourceFingerprint,
            workingCopyName: photoshop.workingCopyName, editorID: "photoshop",
            createdAt: photoshop.createdAt, baseline: photoshop.baseline
        )
        do {
            try await service.open(session: fixture.session, manifest: photoshop)
            XCTFail("expected editorNotInstalled")
        } catch {
            XCTAssertEqual(error as? EditorOpenError, .editorNotInstalled("photoshop"))
        }

        try FileManager.default.removeItem(at: fixture.workingCopy)
        do {
            try await service.open(session: fixture.session, manifest: fixture.manifest)
            XCTFail("expected workingCopyMissing")
        } catch {
            XCTAssertEqual(error as? EditorOpenError, .workingCopyMissing(fixture.workingCopy.path))
        }
        XCTAssertTrue(launcher.calls.isEmpty)
    }

    func testCustomEditorResolvesOnlyExistingPath() throws {
        let app = folder.url.appendingPathComponent("My Editor.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)

        XCTAssertEqual(EditorApplicationResolver.resolve("custom:\(app.path)") { _ in nil }?.path, app.path)
        XCTAssertNil(EditorApplicationResolver.resolve("custom:/nope/Gone.app") { _ in nil })
        XCTAssertNil(EditorApplicationResolver.resolve("unknown-editor") { _ in URL(fileURLWithPath: "/x.app") })
    }
}
