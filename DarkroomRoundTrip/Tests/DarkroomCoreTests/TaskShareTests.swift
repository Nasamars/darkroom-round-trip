import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

private let lr1 = ShareOutputCandidate(engine: .lightroom, version: 1, relativePath: "Lightroom/Export/v001/a.jpg")
private let lr2 = ShareOutputCandidate(engine: .lightroom, version: 2, relativePath: "Lightroom/Export/v002/a.jpg")
private let c11 = ShareOutputCandidate(engine: .captureOne, version: 1, relativePath: "CaptureOne/Output/v001/a.tif")

// MARK: - Pure rules

final class TaskShareRulesTests: XCTestCase {
    func testAutomaticScopeAndWhichScopesAreShared() {
        XCTAssertEqual(ShareScope.automatic(for: .landscape), .sceneryStillLife)
        XCTAssertEqual(ShareScope.automatic(for: .people), .pending, "people need a decision")
        XCTAssertEqual(ShareScope.automatic(for: nil), .pending)
        XCTAssertEqual(ShareScope.allCases.filter(\.isShareable), [.friends, .sceneryStillLife])
    }

    func testPriorityManualThenSatisfiedThenDefault() {
        let all = [c11, lr2, lr1]
        var resolved = ShareSelectionRules.resolve(record: nil, candidates: all, satisfied: [])
        XCTAssertEqual(resolved.outputs, [lr2, c11], "default: highest version of each engine, Lightroom first")
        XCTAssertEqual(resolved.source, .defaultBoth)

        resolved = ShareSelectionRules.resolve(record: nil, candidates: all, satisfied: [lr1])
        XCTAssertEqual(resolved.outputs, [lr1])
        XCTAssertEqual(resolved.source, .satisfied, "a satisfied version beats the default")

        resolved = ShareSelectionRules.resolve(record: ShareRecord(manualOutputs: [c11.relativePath]), candidates: all, satisfied: [lr1])
        XCTAssertEqual(resolved.outputs, [c11])
        XCTAssertEqual(resolved.source, .manual, "a manual choice beats everything")

        resolved = ShareSelectionRules.resolve(record: ShareRecord(manualOutputs: []), candidates: all, satisfied: [lr1])
        XCTAssertEqual(resolved.outputs, [])
        XCTAssertEqual(resolved.source, .manual, "manual 'none' is kept, not replaced by a default")

        resolved = ShareSelectionRules.resolve(record: ShareRecord(manualScope: .friends), candidates: all, satisfied: [])
        XCTAssertEqual(resolved.source, .defaultBoth, "a manual scope alone keeps the automatic output choice")

        resolved = ShareSelectionRules.resolve(record: nil, candidates: [lr1, lr2], satisfied: [])
        XCTAssertEqual(resolved.outputs, [lr2])
        XCTAssertEqual(resolved.source, .defaultSingle)

        resolved = ShareSelectionRules.resolve(record: nil, candidates: [], satisfied: [])
        XCTAssertEqual(resolved.outputs, [])
        XCTAssertEqual(resolved.source, ShareOutputSource.none)

        resolved = ShareSelectionRules.resolve(record: nil, candidates: [c11], satisfied: [lr1])
        XCTAssertEqual(resolved.outputs, [c11], "a satisfied sample that is gone does not count")
        XCTAssertEqual(resolved.source, .defaultSingle)

        resolved = ShareSelectionRules.resolve(record: ShareRecord(manualOutputs: [c11.relativePath, "gone.jpg"]), candidates: all, satisfied: [])
        XCTAssertEqual(resolved.outputs, [c11], "manual paths that no longer exist are dropped")
    }

    func testToggleStartsFromWhatIsShown() {
        XCTAssertEqual(ShareSelectionRules.toggled(c11.relativePath, current: [lr2, c11]), [lr2.relativePath], "unticking one of the default pair")
        XCTAssertEqual(ShareSelectionRules.toggled(lr1.relativePath, current: [lr2]), [lr2.relativePath, lr1.relativePath])
        XCTAssertEqual(ShareSelectionRules.toggled(lr2.relativePath, current: [lr2]), [], "unticking the last one is a manual 'none'")
    }

    func testSummaryReportsPhotosAndFilesSeparately() {
        func item(_ name: String, _ scope: ShareScope, _ outputs: [ShareOutputCandidate]) -> TaskShareItem {
            TaskShareItem(packagedName: name, originalPath: "/p/\(name)", scope: scope, scopeIsManual: true,
                          candidates: [lr2, c11], outputs: outputs, source: .defaultBoth)
        }
        var items = (1...10).map { item("f\($0).jpg", $0.isMultiple(of: 2) ? .friends : .sceneryStillLife, [lr2, c11]) }
        items += [item("p.jpg", .pending, [lr2, c11]), item("me.jpg", .privateOnly, [lr2, c11]), item("none.jpg", .friends, [])]
        let summary = TaskShareSummary(items: items)
        XCTAssertEqual(summary.photos, 10)
        XCTAssertEqual(summary.files, 20, "10 photos × 2 engines")
        XCTAssertEqual(summary.pending, 1)
        XCTAssertEqual(summary.privateOnly, 1)
        XCTAssertEqual(summary.missingOutputs, 1)
        XCTAssertNil(summary.emptyReason)

        XCTAssertEqual(TaskShareSummary(items: [item("p.jpg", .pending, [lr2]), item("me.jpg", .privateOnly, [lr2])]).emptyReason,
                       .noShareablePhotos)
        XCTAssertEqual(TaskShareSummary(items: [item("none.jpg", .friends, []), item("p.jpg", .pending, [lr2])]).emptyReason,
                       .noOutputs)
        XCTAssertEqual(TaskShareSummary(items: []).emptyReason, .noShareablePhotos)
    }
}

// MARK: - Service on a real task package

/// Task package with three photos: DSC0001 (people), DSC0002 (landscape), DSC0003 (no label).
final class TaskShareServiceTests: XCTestCase {
    private var base: URL!
    private var root: URL!
    private let service = TaskShareService(clock: { verifiedAt }, timeZone: utc)
    private let dual = DualReviewService(clock: { verifiedAt })
    private let stamp = "分享包_20261026-073320"

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomTaskShare-\(UUID().uuidString)", isDirectory: true)
        let photos = base.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let labels: [(String, SceneLabel?)] = [("DSC0001.ARW", .people), ("DSC0002.jpg", .landscape), ("DSC0003.jpg", nil)]
        for (name, _) in labels { try Data(name.utf8).write(to: photos.appendingPathComponent(name)) }
        let items = labels.map { TaskPackageItem(source: photos.appendingPathComponent($0.0), mark: .keep, label: $0.1) }
        let tasks = base.appendingPathComponent("Tasks", isDirectory: true)
        try FileManager.default.createDirectory(at: tasks, withIntermediateDirectories: true)
        root = try TaskPackageBuilder(layout: RoundTripLayout(root: base.appendingPathComponent("AppSupport")), clock: { verifiedAt })
            .build(items: items, packageName: "Task", in: tasks).root
    }

    override func tearDownWithError() throws {
        removeTree(base)
    }

    @discardableResult
    private func sample(_ engine: DarkroomEngine, _ version: Int, _ name: String, _ content: String? = nil) throws -> String {
        let folder = DualReviewLogic.versionFolder(engine: engine, version: version)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        try Data((content ?? "\(engine) v\(version) \(name)").utf8).write(to: root.appendingPathComponent(folder).appendingPathComponent(name))
        return "\(folder)/\(name)"
    }

    private func everyPhotoInBothEngines() throws {
        for name in ["DSC0001.jpg", "DSC0002.jpg", "DSC0003.jpg"] {
            try sample(.lightroom, 1, name)
            try sample(.captureOne, 1, name.replacingOccurrences(of: ".jpg", with: ".tif"))
        }
    }

    private var packages: URL { root.appendingPathComponent(TaskShareService.packagesFolder, isDirectory: true) }

    private func packageFolders() throws -> [String] {
        guard FileManager.default.fileExists(atPath: packages.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: packages.path).sorted()
    }

    func testFreshTaskUsesAutomaticScopeAndDefaultBothEngines() throws {
        try everyPhotoInBothEngines()
        try sample(.lightroom, 2, "DSC0001.jpg")
        XCTAssertEqual(try service.load(packageRoot: root).items[0].candidates.count, 2,
                       "a v002 the review never asked for is not offered")
        _ = try dual.requestRedo(packageRoot: root, packagedName: "DSC0001.ARW", engine: .lightroom, note: "warmer")
        let snapshot = try service.load(packageRoot: root)
        XCTAssertEqual(snapshot.items.map(\.packagedName), ["DSC0001.ARW", "DSC0002.jpg", "DSC0003.jpg"])
        XCTAssertEqual(snapshot.items.map(\.scope), [.pending, .sceneryStillLife, .pending])
        XCTAssertEqual(snapshot.items.map(\.scopeIsManual), [false, false, false])
        XCTAssertEqual(snapshot.items.map(\.source), [.defaultBoth, .defaultBoth, .defaultBoth])
        let first = snapshot.items[0]
        XCTAssertEqual(first.candidates.map(\.relativePath),
                       ["Lightroom/Export/v001/DSC0001.jpg", "Lightroom/Export/v002/DSC0001.jpg", "CaptureOne/Output/v001/DSC0001.tif"],
                       "every version of both engines is offered")
        XCTAssertEqual(first.outputs.map(\.relativePath), ["Lightroom/Export/v002/DSC0001.jpg", "CaptureOne/Output/v001/DSC0001.tif"])
        XCTAssertEqual(snapshot.summary, TaskShareSummary(items: snapshot.items))
        XCTAssertEqual(snapshot.summary.photos, 1)
        XCTAssertEqual(snapshot.summary.files, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: TaskShareStore(packageRoot: root).fileURL.path), "loading writes nothing")
    }

    func testOneClickSavesTheScopeAndItSurvivesARelaunch() throws {
        try everyPhotoInBothEngines()
        var snapshot = try service.setScope(packageRoot: root, packagedName: "DSC0001.ARW", scope: .friends)
        XCTAssertEqual(snapshot.items[0].scope, .friends)
        XCTAssertTrue(snapshot.items[0].scopeIsManual)
        snapshot = try service.setScope(packageRoot: root, packagedName: "DSC0002.jpg", scope: .privateOnly)
        let store = root.appendingPathComponent("Share/share-review.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.path))
        let reopened = try TaskShareService(clock: { verifiedAt }, timeZone: utc).load(packageRoot: root)
        XCTAssertEqual(reopened.items.map(\.scope), [.friends, .privateOnly, .pending])
        XCTAssertEqual(reopened, snapshot)
        XCTAssertThrowsError(try service.setScope(packageRoot: root, packagedName: "nope.jpg", scope: .friends)) {
            XCTAssertEqual($0 as? TaskShareError, .unknownPhoto("nope.jpg"))
        }
    }

    func testManualSingleChoiceSurvivesRelaunchAndRestoreDefaultReallyRestores() throws {
        try everyPhotoInBothEngines()
        let c1 = "CaptureOne/Output/v001/DSC0002.tif"
        var snapshot = try service.toggleOutput(packageRoot: root, packagedName: "DSC0002.jpg", relativePath: c1)
        XCTAssertEqual(snapshot.items[1].outputs.map(\.relativePath), ["Lightroom/Export/v001/DSC0002.jpg"])
        XCTAssertEqual(snapshot.items[1].source, .manual)

        let reopened = try TaskShareService(clock: { verifiedAt }, timeZone: utc).load(packageRoot: root)
        XCTAssertEqual(reopened.items[1].outputs.map(\.relativePath), ["Lightroom/Export/v001/DSC0002.jpg"],
                       "a manual single choice is not turned back into both engines")
        XCTAssertEqual(reopened.items[1].source, .manual)
        _ = try dual.requestRedo(packageRoot: root, packagedName: "DSC0002.jpg", engine: .lightroom, note: "warmer")
        try sample(.lightroom, 2, "DSC0002.jpg")
        XCTAssertEqual(try service.load(packageRoot: root).items[1].outputs.map(\.version), [1], "a new version does not override a manual choice")

        snapshot = try service.toggleOutput(packageRoot: root, packagedName: "DSC0002.jpg", relativePath: "Lightroom/Export/v001/DSC0002.jpg")
        XCTAssertEqual(snapshot.items[1].outputs, [], "manual 'none'")
        XCTAssertEqual(snapshot.items[1].source, .manual)
        XCTAssertEqual(try service.load(packageRoot: root).items[1].outputs, [])

        snapshot = try service.resetOutputs(packageRoot: root, packagedName: "DSC0002.jpg")
        XCTAssertEqual(snapshot.items[1].source, .defaultBoth)
        XCTAssertEqual(snapshot.items[1].outputs.map(\.relativePath), ["Lightroom/Export/v002/DSC0002.jpg", c1])
        XCTAssertEqual(try service.load(packageRoot: root).items[1].source, .defaultBoth, "restoring is saved too")

        snapshot = try service.toggleOutput(packageRoot: root, packagedName: "DSC0002.jpg", relativePath: "Elsewhere/x.jpg")
        XCTAssertEqual(snapshot.items[1].source, .defaultBoth, "a path that is not a candidate is ignored")
    }

    func testSatisfiedVersionsFromTheTwoEngineReviewAreUsed() throws {
        try everyPhotoInBothEngines()
        _ = try dual.requestRedo(packageRoot: root, packagedName: "DSC0002.jpg", engine: .lightroom, note: "sky too cyan")
        try sample(.lightroom, 2, "DSC0002.jpg")
        _ = try dual.approve(packageRoot: root, packagedName: "DSC0002.jpg", engine: .lightroom)
        _ = try dual.approve(packageRoot: root, packagedName: "DSC0002.jpg", engine: .captureOne)
        _ = try dual.approve(packageRoot: root, packagedName: "DSC0001.ARW", engine: .captureOne)

        var snapshot = try service.load(packageRoot: root)
        XCTAssertEqual(snapshot.items[1].source, .satisfied)
        XCTAssertEqual(snapshot.items[1].outputs.map(\.relativePath),
                       ["Lightroom/Export/v002/DSC0002.jpg", "CaptureOne/Output/v001/DSC0002.tif"])
        XCTAssertEqual(snapshot.items[1].candidates.count, 3, "the redone v001 is still offered")
        XCTAssertEqual(snapshot.items[0].source, .satisfied)
        XCTAssertEqual(snapshot.items[0].outputs.map(\.relativePath), ["CaptureOne/Output/v001/DSC0001.tif"])

        _ = try dual.requestRedo(packageRoot: root, packagedName: "DSC0003.jpg", engine: .lightroom, note: "crop")
        try sample(.lightroom, 2, "DSC0003.jpg")
        snapshot = try service.load(packageRoot: root)
        XCTAssertEqual(snapshot.items[2].source, .defaultBoth, "a redone version is not a satisfied one")
        XCTAssertEqual(snapshot.items[2].outputs.map(\.version), [2, 1])

        snapshot = try service.toggleOutput(packageRoot: root, packagedName: "DSC0002.jpg", relativePath: "Lightroom/Export/v001/DSC0002.jpg")
        XCTAssertEqual(snapshot.items[1].outputs.map(\.version), [1, 2, 1], "toggling starts from the satisfied pair")
        snapshot = try service.resetOutputs(packageRoot: root, packagedName: "DSC0002.jpg")
        XCTAssertEqual(snapshot.items[1].source, .satisfied, "restore default goes back to the satisfied versions")
    }

    func testOnlyFriendsAndSceneryArePackagedWithLayoutAndManifest() throws {
        try everyPhotoInBothEngines()
        _ = try service.setScope(packageRoot: root, packagedName: "DSC0001.ARW", scope: .friends)
        _ = try service.setScope(packageRoot: root, packagedName: "DSC0003.jpg", scope: .privateOnly)
        _ = try service.toggleOutput(packageRoot: root, packagedName: "DSC0002.jpg", relativePath: "CaptureOne/Output/v001/DSC0002.tif")
        let result = try service.build(packageRoot: root)

        XCTAssertEqual(result.folder.lastPathComponent, stamp)
        XCTAssertEqual(result.folder.deletingLastPathComponent().standardizedFileURL.path, packages.standardizedFileURL.path,
                       "inside the task's Share/Packages folder")
        XCTAssertEqual(try packageFolders(), [stamp], "no staging folder left")
        let manifest = result.manifest
        XCTAssertEqual(manifest.packageName, stamp)
        XCTAssertEqual(manifest.photoCount, 2)
        XCTAssertEqual(manifest.fileCount, 3)
        XCTAssertEqual(manifest.excludedPrivate, 1)
        XCTAssertEqual(manifest.excludedPending, 0)
        XCTAssertEqual(manifest.files.map(\.copiedPath), [
            "Photos/Lightroom/v001/DSC0001.jpg", "Photos/CaptureOne/v001/DSC0001.tif", "Photos/Lightroom/v001/DSC0002.jpg",
        ])
        let first = try XCTUnwrap(manifest.files.first)
        XCTAssertEqual(first.packagedName, "DSC0001.ARW")
        XCTAssertTrue(first.originalPath.hasSuffix("Pictures/DSC0001.ARW"))
        XCTAssertEqual(first.scope, .friends)
        XCTAssertEqual(first.engine, .lightroom)
        XCTAssertEqual(first.version, 1)
        XCTAssertEqual(first.sourcePath, "Lightroom/Export/v001/DSC0001.jpg")
        XCTAssertEqual(first.selection, .defaultBoth)
        XCTAssertEqual(manifest.files[2].selection, .manual, "automatic and manual choices are told apart")
        XCTAssertEqual(manifest.files[2].scope, .sceneryStillLife)
        for file in manifest.files {
            let copy = result.folder.appendingPathComponent(file.copiedPath)
            let print = try FileFingerprinter.fingerprint(of: copy)
            XCTAssertEqual(print.sha256, file.sha256)
            XCTAssertEqual(print.size, file.size)
            XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: root.appendingPathComponent(file.sourcePath)))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.folder.appendingPathComponent("Photos/Lightroom/v001/DSC0003.jpg").path))

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let onDisk = try decoder.decode(TaskShareManifest.self, from: Data(contentsOf: result.folder.appendingPathComponent("share-manifest.json")))
        XCTAssertEqual(onDisk, manifest)
        let json = try String(contentsOf: result.folder.appendingPathComponent("share-manifest.json"), encoding: .utf8)
        for key in ["\"scope\"", "\"originalPath\"", "\"copiedPath\"", "\"sourcePath\"", "\"selection\" : \"manual\""] {
            XCTAssertTrue(json.contains(key), key)
        }
    }

    func testNothingShareableIsRefusedWithAReasonAndNoFolder() throws {
        try everyPhotoInBothEngines()
        _ = try service.setScope(packageRoot: root, packagedName: "DSC0002.jpg", scope: .pending)
        XCTAssertThrowsError(try service.build(packageRoot: root)) {
            XCTAssertEqual($0 as? TaskShareError, .nothingToShare(.noShareablePhotos))
        }
        _ = try service.setScope(packageRoot: root, packagedName: "DSC0002.jpg", scope: .friends)
        for path in ["Lightroom/Export/v001/DSC0002.jpg", "CaptureOne/Output/v001/DSC0002.tif"] {
            _ = try service.toggleOutput(packageRoot: root, packagedName: "DSC0002.jpg", relativePath: path)
        }
        XCTAssertThrowsError(try service.build(packageRoot: root)) {
            XCTAssertEqual($0 as? TaskShareError, .nothingToShare(.noOutputs))
        }
        XCTAssertEqual(try packageFolders(), [], "no empty package")
    }

    func testExistingPackagesAreKeptAndANewOneGetsItsOwnName() throws {
        try everyPhotoInBothEngines()
        let first = try service.build(packageRoot: root)
        let marker = first.folder.appendingPathComponent("note.txt")
        try Data("mine".utf8).write(to: marker)
        let second = try service.build(packageRoot: root)
        let third = try service.build(packageRoot: root)
        XCTAssertEqual(second.folder.lastPathComponent, "\(stamp)-2")
        XCTAssertEqual(third.folder.lastPathComponent, "\(stamp)-3")
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "mine")
        XCTAssertEqual(try packageFolders(), [stamp, "\(stamp)-2", "\(stamp)-3"])
    }

    func testFailureRemovesOnlyTheUnfinishedPackage() throws {
        try everyPhotoInBothEngines()
        _ = try service.setScope(packageRoot: root, packagedName: "DSC0001.ARW", scope: .friends)
        let earlier = try service.build(packageRoot: root)
        let counter = Counter()
        let failing = TaskShareService(clock: { verifiedAt }, copier: { source, target in
            if counter.next() == 3 { throw Failure(errorDescription: "disk full") }
            try FileManager.default.copyItem(at: source, to: target)
        }, timeZone: utc)
        XCTAssertThrowsError(try failing.build(packageRoot: root)) { XCTAssertEqual($0.localizedDescription, "disk full") }
        XCTAssertEqual(try packageFolders(), [earlier.folder.lastPathComponent], "the partial package is gone, the earlier one stays")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: earlier.folder.appendingPathComponent("Photos/Lightroom/v001").path).count, 2)

        let corrupting = TaskShareService(clock: { verifiedAt }, copier: { _, target in
            try Data("other".utf8).write(to: target)
        }, timeZone: utc)
        XCTAssertThrowsError(try corrupting.build(packageRoot: root))
        XCTAssertEqual(try packageFolders(), [earlier.folder.lastPathComponent], "a copy that does not match is never published")
    }

    func testDamagedShareRecordIsBackedUpAndNeverOverwritten() throws {
        try everyPhotoInBothEngines()
        let file = TaskShareStore(packageRoot: root).fileURL
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let damaged = Data("{ broken".utf8)
        try damaged.write(to: file)
        XCTAssertThrowsError(try service.load(packageRoot: root)) {
            guard case .damaged? = $0 as? TaskShareError else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try service.setScope(packageRoot: root, packagedName: "DSC0001.ARW", scope: .friends))
        XCTAssertThrowsError(try service.build(packageRoot: root))
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
            .contains { $0.hasPrefix("share-review.corrupt-") && $0.hasSuffix(".json") })

        try Data(#"{"schemaVersion": 9, "records": {}}"#.utf8).write(to: file)
        XCTAssertThrowsError(try service.load(packageRoot: root)) {
            XCTAssertEqual($0 as? TaskShareError, .newerSchema(found: 9))
        }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

// MARK: - View model and texts

@MainActor
final class TaskShareViewModelTests: XCTestCase {
    func testConfirmBeforeCreatingThroughTheViewModel() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomTaskShareVM-\(UUID().uuidString)", isDirectory: true)
        defer { removeTree(base) }
        let photos = base.appendingPathComponent("Pictures", isDirectory: true)
        let tasks = base.appendingPathComponent("Tasks", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tasks, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: photos.appendingPathComponent("a.jpg"))
        let layout = RoundTripLayout(root: base.appendingPathComponent("AppSupport"))
        let vm = DarkroomViewModel(service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
                                   strings: StatusStrings(bundle: try lprojBundle("en"), timeZone: utc),
                                   packageBuilder: TaskPackageBuilder(layout: layout, clock: { verifiedAt }),
                                   taskSharer: TaskShareService(clock: { verifiedAt }, timeZone: utc), clock: { verifiedAt })
        await vm.open(folder: photos)
        XCTAssertNil(vm.taskShareCandidateRoot)
        vm.setMark(.keep)
        await vm.buildTaskPackages(in: tasks)
        let root = try XCTUnwrap(vm.taskShareCandidateRoot)
        for engine in DarkroomEngine.allCases {
            let folder = root.appendingPathComponent(DualReviewLogic.versionFolder(engine: engine, version: 1), isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("\(engine)".utf8).write(to: folder.appendingPathComponent("a.jpg"))
        }
        await vm.openTaskShare(packageRoot: root)
        let item = try XCTUnwrap(vm.taskShare?.items.first)
        XCTAssertEqual(item.scope, .pending)

        vm.requestTaskShareBuild()
        XCTAssertNil(vm.taskSharePendingConfirmation, "nothing to confirm")
        XCTAssertEqual(vm.errorMessage,
                       "No package created: no photo is marked “Friends / group” or “Scenery / still life”.")
        vm.errorMessage = nil

        await vm.setShareScope("a.jpg", .friends)
        XCTAssertEqual(vm.taskShare?.items.first?.scope, .friends)
        XCTAssertEqual(vm.strings.taskShareSummaryLine(try XCTUnwrap(vm.taskShare?.summary)),
                       "Share 1 photos · 2 output files · to confirm 0 · only me 0 · no output 0")
        vm.requestTaskShareBuild()
        let pending = try XCTUnwrap(vm.taskSharePendingConfirmation)
        XCTAssertEqual(vm.strings.taskShareConfirmTitle(pending), "Create a share package with 1 photos and 2 output files?")
        vm.cancelTaskShareBuild()
        await vm.confirmTaskShareBuild()
        XCTAssertNil(vm.lastTaskShare, "nothing is created without confirming")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(TaskShareService.packagesFolder).path))

        await vm.toggleShareOutput("a.jpg", "CaptureOne/Output/v001/a.jpg")
        XCTAssertEqual(vm.taskShare?.items.first?.source, .manual)
        await vm.resetShareOutputs("a.jpg")
        XCTAssertEqual(vm.taskShare?.items.first?.source, .defaultBoth)

        vm.requestTaskShareBuild()
        await vm.confirmTaskShareBuild()
        XCTAssertNil(vm.errorMessage)
        let result = try XCTUnwrap(vm.lastTaskShare)
        XCTAssertEqual(vm.strings.taskShareCreatedLine(result), "Created 分享包_20261026-073320: 1 photos, 2 output files")
        XCTAssertNil(vm.taskSharePendingConfirmation)
        vm.closeTaskShare()
        XCTAssertNil(vm.taskShare)
    }

    func testChineseShareTexts() throws {
        let zh = StatusStrings(bundle: try lprojBundle("zh-Hans"))
        XCTAssertEqual(ShareScope.allCases.map(zh.shareScopeTitle), ["待确认", "有朋友 / 合照", "风景 / 静物", "仅自己"])
        XCTAssertEqual(zh.shareCandidateTitle(lr2), "Lightroom v002")
        XCTAssertEqual(zh.taskShareEmptyReason(.noShareablePhotos), "未生成分享包：没有照片标为“有朋友 / 合照”或“风景 / 静物”。")
        XCTAssertEqual(zh.taskShareEmptyReason(.noOutputs), "未生成分享包：可分享的照片都没有选中成片版本。")
        for source in [ShareOutputSource.manual, .satisfied, .defaultBoth, .defaultSingle, .none] {
            XCTAssertNotEqual(zh.shareSourceTitle(source), StatusStrings(bundle: try lprojBundle("en")).shareSourceTitle(source), "\(source)")
        }
        let summary = TaskShareSummary(items: [])
        XCTAssertNotEqual(zh.taskShareSummaryLine(summary), StatusStrings(bundle: try lprojBundle("en")).taskShareSummaryLine(summary))
        XCTAssertEqual(zh.text("Restore default"), "恢复默认选择")
    }
}
