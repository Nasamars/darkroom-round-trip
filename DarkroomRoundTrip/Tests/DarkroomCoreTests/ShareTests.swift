import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

// MARK: - Pure logic

final class ShareModelTests: XCTestCase {
    private let original = URL(fileURLWithPath: "/p/DSC0001.ARW")
    private let copy = URL(fileURLWithPath: "/s/DSC0001_edit.tif")

    func testSourcePreferenceEditedThenWorkingCopyThenOriginal() {
        let edited = ShareCandidate(original: original, workingCopy: copy, revision: 2)
        XCTAssertEqual(ShareSourceSelector.choose(edited) { _ in true }.kind, .edited)
        XCTAssertEqual(ShareSourceSelector.choose(edited) { _ in true }.file, copy)

        let unedited = ShareCandidate(original: original, workingCopy: copy, revision: 0)
        XCTAssertEqual(ShareSourceSelector.choose(unedited) { _ in true }.kind, .workingCopy)

        XCTAssertEqual(ShareSourceSelector.choose(edited) { $0 != self.copy }.kind, .original, "copy gone → original")
        let noSession = ShareCandidate(original: original)
        XCTAssertEqual(ShareSourceSelector.choose(noSession) { _ in true }.kind, .original)
        XCTAssertEqual(ShareSourceSelector.choose(noSession) { _ in true }.file, original)
    }

    func testFileNamesAndDayFolders() {
        XCTAssertEqual(SharePlan.fileName(original: original, input: copy, kind: .edited), "DSC0001_edited.tif")
        XCTAssertEqual(SharePlan.fileName(original: original, input: copy, kind: .workingCopy), "DSC0001.tif")
        XCTAssertEqual(SharePlan.fileName(original: original, input: original, kind: .original), "DSC0001.ARW")
        XCTAssertEqual(SharePlan.dayFolder("2026-07-14"), "2026-07-14")
        for bad in [nil, "", "0000-00-00", "2026:07:14", "../etc"] { XCTAssertEqual(SharePlan.dayFolder(bad), "Undated") }
    }

    func testPlanKeepsOrderAndMakesNamesUniquePerDay() {
        func entry(_ path: String, _ day: String?) -> (candidate: ShareCandidate, kind: ShareSourceKind, input: URL, dayKey: String?) {
            let url = URL(fileURLWithPath: path)
            return (ShareCandidate(original: url, dayKey: day), .original, url, day)
        }
        let planned = SharePlan.plan([
            entry("/a/IMG_1.jpg", "2026-07-14"), entry("/b/img_1.JPG", "2026-07-14"),
            entry("/c/IMG_1.jpg", "2026-07-15"), entry("/d/x.jpg", nil)
        ])
        XCTAssertEqual(planned.map(\.relativePath),
                       ["2026-07-14/IMG_1.jpg", "2026-07-14/img_1-2.JPG", "2026-07-15/IMG_1.jpg", "Undated/x.jpg"],
                       "same name on another day is fine; same day gets -2")
    }

    func testResultsTextListsEveryPhoto() {
        let manifest = ShareManifest(schemaVersion: 1, packageName: "P", createdAt: verifiedAt, results: [
            .init(originalPath: "/p/a.ARW", status: .exported, kind: .edited, revision: 2, dayFolder: "2026-07-14",
                  outputPath: "2026-07-14/a_edited.tif", size: 1, sha256: "x", reason: nil),
            .init(originalPath: "/p/b.jpg", status: .exported, kind: .original, revision: 0, dayFolder: "2026-07-14",
                  outputPath: "2026-07-14/b.jpg", size: 1, sha256: "y", reason: nil),
            .init(originalPath: "/p/c.jpg", status: .failed, kind: nil, revision: 0, dayFolder: nil,
                  outputPath: nil, size: nil, sha256: nil, reason: "The original photo does not exist")
        ])
        XCTAssertEqual(ShareResultsText.render(manifest).components(separatedBy: "\n"), [
            "整理包：P", "已导出 2 张，失败 1 张", "",
            "✓ 2026-07-14/a_edited.tif ← 编辑版 #2 · a.ARW",
            "✓ 2026-07-14/b.jpg ← 原件副本 · b.jpg",
            "✗ c.jpg：The original photo does not exist", ""
        ])
    }
}

// MARK: - Real packages on disk

final class SharePackageBuilderTests: XCTestCase {
    private var base: URL!
    private var photos: URL!
    private var destination: URL!
    private var layout: RoundTripLayout!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomShare-\(UUID().uuidString)", isDirectory: true)
        photos = base.appendingPathComponent("Pictures", isDirectory: true)
        destination = base.appendingPathComponent("Shared", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        layout = RoundTripLayout(root: base.appendingPathComponent("AppSupport", isDirectory: true))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    private func builder(copier: SharePackageBuilder.Copier? = nil) -> SharePackageBuilder {
        if let copier { return SharePackageBuilder(layout: layout, copier: copier, clock: { verifiedAt }, timeZone: utc) }
        return SharePackageBuilder(layout: layout, clock: { verifiedAt }, timeZone: utc)
    }

    /// a: edited session (07-14) · b: checked out only (07-14) · c: no session (07-15, from EXIF) · d: original gone.
    private func candidates() throws -> (list: [ShareCandidate], edited: URL, unedited: URL) {
        let a = photos.appendingPathComponent("a.jpg"), b = photos.appendingPathComponent("b.jpg")
        let c = photos.appendingPathComponent("c.jpg"), d = photos.appendingPathComponent("d.jpg")
        try ImportFixtures.write(.meadow(variant: 0), to: a, exifDate: "2026:07:14 09:00:00")
        try ImportFixtures.write(.meadow(variant: 1), to: b, exifDate: "2026:07:14 10:00:00")
        try ImportFixtures.write(.checkerboard(variant: 0), to: c, exifDate: "2026:07:15 08:00:00")
        let service = WorkingCopyService(layout: layout)
        let sessionA = try service.createSession(source: a)
        try EndToEndSmokeTests.reencodeEdited(sessionA.workingCopyURL) // the edit
        let sessionB = try service.createSession(source: b)
        return ([
            ShareCandidate(original: a, workingCopy: sessionA.workingCopyURL, revision: 1, dayKey: "2026-07-14"),
            ShareCandidate(original: b, workingCopy: sessionB.workingCopyURL, revision: 0, dayKey: "2026-07-14"),
            ShareCandidate(original: c),
            ShareCandidate(original: d, dayKey: "2026-07-15")
        ], sessionA.workingCopyURL, sessionB.workingCopyURL)
    }

    private func tree(_ root: URL) -> [String] {
        (FileManager.default.enumerator(atPath: root.path)?.allObjects as? [String] ?? []).sorted()
    }

    func testExportsByDateWithTheRightSourceAndListsEveryResult() throws {
        let (list, edited, unedited) = try candidates()
        let originals = try ["a.jpg", "b.jpg", "c.jpg"].map { try FileFingerprinter.fingerprint(of: photos.appendingPathComponent($0)) }

        let result = try builder().build(candidates: list, packageName: "Darkroom_Share_trip", in: destination)

        XCTAssertEqual(tree(result.folder), [
            "2026-07-14", "2026-07-14/a_edited.jpg", "2026-07-14/b.jpg", "2026-07-15", "2026-07-15/c.jpg",
            "results.txt", "share-manifest.json"
        ])
        XCTAssertEqual(try Data(contentsOf: result.folder.appendingPathComponent("2026-07-14/a_edited.jpg")), try Data(contentsOf: edited))
        XCTAssertEqual(try Data(contentsOf: result.folder.appendingPathComponent("2026-07-14/b.jpg")), try Data(contentsOf: unedited))
        XCTAssertEqual(try Data(contentsOf: result.folder.appendingPathComponent("2026-07-15/c.jpg")),
                       try Data(contentsOf: photos.appendingPathComponent("c.jpg")), "no session → copy of the original")

        let manifest = result.manifest
        XCTAssertEqual(manifest.results.map(\.status), [.exported, .exported, .exported, .failed])
        XCTAssertEqual(manifest.results.map(\.kind), [.edited, .workingCopy, .original, nil])
        XCTAssertEqual(manifest.results.map(\.revision), [1, 0, 0, 0])
        XCTAssertEqual(manifest.results[2].dayFolder, "2026-07-15", "capture day read from EXIF when import had none")
        XCTAssertTrue(manifest.results[3].reason?.contains("d.jpg") == true)
        for exported in manifest.exported {
            let file = result.folder.appendingPathComponent(try XCTUnwrap(exported.outputPath))
            XCTAssertEqual(try FileFingerprinter.fingerprint(of: file).sha256, exported.sha256)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(ShareManifest.self, from: Data(contentsOf: result.folder.appendingPathComponent("share-manifest.json"))),
                       manifest)
        XCTAssertEqual(try String(contentsOf: result.folder.appendingPathComponent("results.txt"), encoding: .utf8),
                       ShareResultsText.render(manifest))

        let zip = try Data(contentsOf: result.archive)
        XCTAssertEqual(result.archive.lastPathComponent, "Darkroom_Share_trip.zip")
        XCTAssertEqual(Array(zip.prefix(2)), [0x50, 0x4B], "a real zip archive (PK header)")
        XCTAssertGreaterThan(zip.count, 1000)

        XCTAssertEqual(try ["a.jpg", "b.jpg", "c.jpg"].map { try FileFingerprinter.fingerprint(of: photos.appendingPathComponent($0)) },
                       originals, "originals are only read")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: photos.path).sorted(), ["a.jpg", "b.jpg", "c.jpg"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path).sorted(),
                       ["Darkroom_Share_trip", "Darkroom_Share_trip.zip"], "no staging or partial files")
    }

    func testGuardrailRefusesThePhotoFolderAndAppStorage() throws {
        let (list, _, _) = try candidates()
        XCTAssertThrowsError(try builder().build(candidates: list, packageName: "P", in: photos)) {
            XCTAssertEqual($0 as? ExportError, .rejected(.insideOriginalFolder))
        }
        XCTAssertThrowsError(try builder().build(candidates: list, packageName: "P", in: layout.roundTripDirectory)) {
            XCTAssertEqual($0 as? ExportError, .rejected(.insideRoundTripStorage))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: photos.path).sorted(), ["a.jpg", "b.jpg", "c.jpg"])
    }

    func testOneFailingCopyIsListedAndTheRestIsExported() throws {
        let (list, _, _) = try candidates()
        struct DiskFull: LocalizedError { var errorDescription: String? { "Disk full" } }
        let flaky = builder { source, target in
            if target.lastPathComponent == "b.jpg" { throw DiskFull() }
            try FileManager.default.copyItem(at: source, to: target)
        }

        let result = try flaky.build(candidates: list, packageName: "P", in: destination)

        XCTAssertEqual(result.manifest.results.map(\.status), [.exported, .failed, .exported, .failed])
        XCTAssertEqual(result.manifest.results[1].reason, "Disk full")
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.folder.appendingPathComponent("2026-07-14/b.jpg").path))
    }

    func testNothingExportedOrExistingPackageWritesNothing() throws {
        let missing = [ShareCandidate(original: photos.appendingPathComponent("gone.jpg"))]
        XCTAssertThrowsError(try builder().build(candidates: missing, packageName: "P", in: destination)) {
            guard case .nothingExported = $0 as? SharePackageError else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try builder().build(candidates: [], packageName: "P", in: destination)) {
            XCTAssertEqual($0 as? SharePackageError, .emptySelection)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), [])

        let (list, _, _) = try candidates()
        _ = try builder().build(candidates: list, packageName: "P", in: destination)
        let manifestBefore = try Data(contentsOf: destination.appendingPathComponent("P/share-manifest.json"))
        XCTAssertThrowsError(try builder().build(candidates: list, packageName: "P", in: destination)) {
            guard case .packageExists = $0 as? SharePackageError else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("P/share-manifest.json")), manifestBefore)
    }
}

// MARK: - View model

private final class RecordingShareBuilder: SharePackageBuilding, @unchecked Sendable {
    private let lock = NSLock()
    var failure: Error?
    private var _calls: [([ShareCandidate], String)] = []
    var calls: [([ShareCandidate], String)] { lock.withLock { _calls } }

    func build(candidates: [ShareCandidate], packageName: String, in destination: URL) throws -> ShareResult {
        lock.withLock { _calls.append((candidates, packageName)) }
        if let failure { throw failure }
        let results = candidates.enumerated().map { index, candidate in
            index == 0
                ? ShareManifest.Result(originalPath: candidate.original.path, status: .failed, kind: nil, revision: 0, dayFolder: nil,
                                       outputPath: nil, size: nil, sha256: nil, reason: "Disk full")
                : ShareManifest.Result(originalPath: candidate.original.path, status: .exported, kind: .original, revision: 0,
                                       dayFolder: "2026-07-14", outputPath: "2026-07-14/\(candidate.original.lastPathComponent)",
                                       size: 1, sha256: "x", reason: nil)
        }
        return ShareResult(folder: destination.appendingPathComponent(packageName),
                           archive: destination.appendingPathComponent("\(packageName).zip"),
                           manifest: ShareManifest(schemaVersion: 1, packageName: packageName, createdAt: verifiedAt, results: results))
    }
}

@MainActor
final class ShareViewModelTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomShareVM-\(UUID().uuidString)/2026_07_14", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["a.jpg", "b.jpg", "c.jpg"] { try Data(name.utf8).write(to: folder.appendingPathComponent(name)) }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
    }

    func testOnlyKeptPhotosWithTheirSessionStateAreExported() async throws {
        let source = folder.appendingPathComponent("b.jpg").standardizedFileURL
        let created = makeCreatedSession(source: source, root: folder, sessionID: "sb")
        let fake = FakeCheckout(result: .success(created))
        fake.scriptedFingerprints = [fingerprint("edited")]
        fake.reclaimResult = .success(reclaimed(created, edited: fingerprint("edited"), at: verifiedAt))
        let builder = RecordingShareBuilder()
        let vm = DarkroomViewModel(service: fake, strings: StatusStrings(bundle: try lprojBundle("en"), timeZone: utc),
                                   shareBuilder: builder, clock: { verifiedAt })
        await vm.open(folder: folder)
        XCTAssertFalse(vm.canShare)

        vm.selection = vm.images[0]; vm.setMark(.keep)
        vm.selection = vm.images[1]; vm.setMark(.keep)
        await vm.checkOut()
        await vm.pollOnce(now: verifiedAt)
        await vm.pollOnce(now: verifiedAt.addingTimeInterval(1)) // b now has an edit
        vm.selection = vm.images[2]; vm.setMark(.reject)

        await vm.buildSharePackage(in: URL(fileURLWithPath: "/tmp/Shared", isDirectory: true))

        let candidates = try XCTUnwrap(builder.calls.first?.0)
        XCTAssertEqual(candidates.map(\.original.lastPathComponent), ["a.jpg", "b.jpg"])
        XCTAssertNil(candidates[0].workingCopy)
        XCTAssertEqual(candidates[1].workingCopy, created.workingCopyURL)
        XCTAssertEqual(candidates[1].revision, 1)
        XCTAssertEqual(builder.calls.first?.1, "Darkroom_Share_2026_07_14_20261026-0733")
        XCTAssertEqual(vm.statusLines.primary,
                       "Exported 1 photos into 1 date folders · 1 failed · Darkroom_Share_2026_07_14_20261026-0733.zip")
        XCTAssertEqual(vm.shareResult?.manifest.results.map(vm.strings.shareResultLine),
                       ["a.jpg: failed: Disk full", "b.jpg → 2026-07-14/b.jpg (copy of the original)"])
        vm.dismissShareResult()
        XCTAssertNil(vm.shareResult)
    }

    func testRefusalIsShownInChinese() async throws {
        let builder = RecordingShareBuilder()
        builder.failure = ExportError.rejected(.insideRoundTripStorage)
        let vm = DarkroomViewModel(service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
                                   strings: StatusStrings(bundle: try lprojBundle("zh-Hans"), timeZone: utc),
                                   shareBuilder: builder)
        await vm.open(folder: folder)
        vm.setMark(.keep)

        await vm.buildSharePackage(in: folder)

        XCTAssertEqual(vm.errorMessage, "导出被拒绝：这是应用私有的往返存储目录。")
        XCTAssertNil(vm.shareResult)
        XCTAssertEqual(StatusStrings(bundle: try lprojBundle("zh-Hans")).shareResultLine(
            .init(originalPath: "/p/a.ARW", status: .exported, kind: .edited, revision: 2, dayFolder: "2026-07-14",
                  outputPath: "2026-07-14/a_edited.tif", size: 1, sha256: "x", reason: nil)),
            "a.ARW → 2026-07-14/a_edited.tif（编辑版 #2）")
    }
}
