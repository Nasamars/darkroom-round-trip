import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

// MARK: - Pure rules

final class DualReviewLogicTests: XCTestCase {
    func testStatusFromTrackAndCurrentSampleOnly() {
        let fresh = DualReviewTrack()
        XCTAssertEqual(DualReviewLogic.status(fresh, hasCurrentSample: false), .pendingGeneration)
        XCTAssertEqual(DualReviewLogic.status(fresh, hasCurrentSample: true), .pendingReview)
        let redone = DualReviewTrack(currentVersion: 2)
        XCTAssertEqual(DualReviewLogic.status(redone, hasCurrentSample: false), .needsRedo, "waiting for the new version's sample")
        XCTAssertEqual(DualReviewLogic.status(redone, hasCurrentSample: true), .pendingReview, "new version is back to review")
        let approved = try! DualReviewLogic.approve(fresh, samplePath: "a", at: verifiedAt)
        XCTAssertEqual(DualReviewLogic.status(approved, hasCurrentSample: true), .satisfied)
    }

    func testApproveNeedsTheCurrentSample() throws {
        XCTAssertThrowsError(try DualReviewLogic.approve(DualReviewTrack(), samplePath: nil, at: verifiedAt)) {
            XCTAssertEqual($0 as? DualReviewError, .sampleMissing(version: 1))
        }
        let once = try DualReviewLogic.approve(DualReviewTrack(), samplePath: "Lightroom/Export/v001/a.jpg", at: verifiedAt)
        XCTAssertEqual(try DualReviewLogic.approve(once, samplePath: "x", at: verifiedAt), once, "approving twice changes nothing")
    }

    func testRedoNeedsANoteAndStartsTheNextVersionKeepingHistory() throws {
        for blank in ["", "   ", "\n\t"] {
            XCTAssertThrowsError(try DualReviewLogic.requestRedo(DualReviewTrack(), note: blank, samplePath: "s", at: verifiedAt)) {
                XCTAssertEqual($0 as? DualReviewError, .noteRequired)
            }
        }
        XCTAssertThrowsError(try DualReviewLogic.requestRedo(DualReviewTrack(), note: "sky too cyan", samplePath: nil, at: verifiedAt)) {
            XCTAssertEqual($0 as? DualReviewError, .sampleMissing(version: 1))
        }
        let v2 = try DualReviewLogic.requestRedo(DualReviewTrack(), note: "  sky too cyan \n", samplePath: "C/v001/a.jpg", at: verifiedAt)
        let v3 = try DualReviewLogic.requestRedo(v2, note: "skin too warm", samplePath: "C/v002/a.jpg", at: verifiedAt)
        XCTAssertEqual(v3.currentVersion, 3)
        XCTAssertEqual(v3.history.map(\.version), [1, 2], "old versions are kept")
        XCTAssertEqual(v3.history.map(\.note), ["sky too cyan", "skin too warm"])
        XCTAssertNil(v3.currentDecision)
        XCTAssertEqual(v3.previousDecision?.samplePath, "C/v002/a.jpg")
    }

    func testTaskStatus() {
        XCTAssertEqual(DualReviewLogic.taskStatus([]), .prepared)
        XCTAssertEqual(DualReviewLogic.taskStatus([.pendingGeneration, .pendingGeneration]), .prepared)
        XCTAssertEqual(DualReviewLogic.taskStatus([.pendingReview, .pendingGeneration]), .reviewing)
        XCTAssertEqual(DualReviewLogic.taskStatus([.satisfied, .pendingGeneration]), .reviewing)
        XCTAssertEqual(DualReviewLogic.taskStatus([.satisfied, .needsRedo, .pendingReview]), .awaitingRedo)
        XCTAssertEqual(DualReviewLogic.taskStatus([.satisfied, .satisfied]), .completed, "only when every track is satisfied")
    }

    func testVersionFoldersAndSampleMatching() {
        XCTAssertEqual(DualReviewLogic.versionFolder(engine: .lightroom, version: 1), "Lightroom/Export/v001")
        XCTAssertEqual(DualReviewLogic.versionFolder(engine: .captureOne, version: 12), "CaptureOne/Output/v012")
        let names = ["DSC0001_edit.jpg", "DSC0001.tif", "DSC00010.jpg", ".DSC0001.jpg", "DSC0001.xmp", "IMG_9.jpg"]
        XCTAssertEqual(DualReviewLogic.sampleMatch(packagedName: "DSC0001.ARW", candidates: names), "DSC0001.tif", "exact stem first")
        XCTAssertEqual(DualReviewLogic.sampleMatch(packagedName: "dsc0001.arw", candidates: ["DSC0001-1.JPG", "DSC00010.jpg"]),
                       "DSC0001-1.JPG", "suffixed export; DSC00010 is another photo")
        XCTAssertNil(DualReviewLogic.sampleMatch(packagedName: "DSC0002.ARW", candidates: names))
    }
}

// MARK: - Service on a real task package

final class DualReviewServiceTests: XCTestCase {
    private var base: URL!
    private var root: URL!
    private let service = DualReviewService(clock: { verifiedAt })

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomDual-\(UUID().uuidString)", isDirectory: true)
        let photos = base.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        for name in ["DSC0001.ARW", "DSC0002.jpg"] { try Data(name.utf8).write(to: photos.appendingPathComponent(name)) }
        let items = ["DSC0001.ARW", "DSC0002.jpg"].map { TaskPackageItem(source: photos.appendingPathComponent($0), mark: .keep) }
        let tasks = base.appendingPathComponent("Tasks", isDirectory: true)
        try FileManager.default.createDirectory(at: tasks, withIntermediateDirectories: true)
        root = try TaskPackageBuilder(layout: RoundTripLayout(root: base.appendingPathComponent("AppSupport")), clock: { verifiedAt })
            .build(items: items, packageName: "Task", in: tasks).root
    }

    override func tearDownWithError() throws {
        removeTree(base)
    }

    @discardableResult
    private func sample(_ engine: DarkroomEngine, _ version: Int, _ name: String, _ content: String) throws -> URL {
        let folder = root.appendingPathComponent(DualReviewLogic.versionFolder(engine: engine, version: version), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try Data(content.utf8).write(to: url)
        return url
    }

    func testFreshTaskIsPreparedWithBothEnginesWaiting() throws {
        let snapshot = try service.load(packageRoot: root)
        XCTAssertEqual(snapshot.items.map(\.packagedName), ["DSC0001.ARW", "DSC0002.jpg"])
        XCTAssertEqual(snapshot.items.flatMap { [$0.lightroom.status, $0.captureOne.status] }, Array(repeating: .pendingGeneration, count: 4))
        XCTAssertEqual(snapshot.taskStatus, .prepared)
        XCTAssertEqual(snapshot.items[0].lightroom.expectedFolder, "Lightroom/Export/v001")
        XCTAssertEqual(snapshot.items[0].captureOne.expectedFolder, "CaptureOne/Output/v001")
    }

    func testEnginesAreIndependentAndRedoNeverReusesTheOldSample() throws {
        try sample(.lightroom, 1, "DSC0001.jpg", "lr v1")
        let oldC1 = try sample(.captureOne, 1, "DSC0001_c1.tif", "c1 v1")
        var snapshot = try service.load(packageRoot: root)
        XCTAssertEqual(snapshot.items[0].lightroom.status, .pendingReview)
        XCTAssertEqual(snapshot.taskStatus, .reviewing)

        snapshot = try service.approve(packageRoot: root, packagedName: "DSC0001.ARW", engine: .lightroom)
        XCTAssertThrowsError(try service.requestRedo(packageRoot: root, packagedName: "DSC0001.ARW", engine: .captureOne, note: " ")) {
            XCTAssertEqual($0 as? DualReviewError, .noteRequired)
        }
        snapshot = try service.requestRedo(packageRoot: root, packagedName: "DSC0001.ARW", engine: .captureOne, note: "shadows crushed")

        let item = snapshot.items[0]
        XCTAssertEqual(item.lightroom.status, .satisfied, "Lightroom is not affected by Capture One's redo")
        XCTAssertEqual(item.lightroom.track.currentVersion, 1)
        XCTAssertEqual(item.captureOne.status, .needsRedo)
        XCTAssertEqual(item.captureOne.track.currentVersion, 2)
        XCTAssertNil(item.captureOne.sample, "the v001 image is not shown as the v002 result")
        XCTAssertEqual(item.captureOne.expectedFolder, "CaptureOne/Output/v002")
        XCTAssertEqual(item.captureOne.previousSample, oldC1, "old version kept as reference")
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldC1.path))
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("CaptureOne/Output/v002").path, isDirectory: &isDirectory)
                      && isDirectory.boolValue, "the next version folder is prepared")
        XCTAssertEqual(snapshot.taskStatus, .awaitingRedo)
        XCTAssertThrowsError(try service.approve(packageRoot: root, packagedName: "DSC0001.ARW", engine: .captureOne)) {
            XCTAssertEqual($0 as? DualReviewError, .sampleMissing(version: 2))
        }

        try sample(.captureOne, 2, "DSC0001.tif", "c1 v2")
        snapshot = try service.load(packageRoot: root)
        XCTAssertEqual(snapshot.items[0].captureOne.status, .pendingReview, "new sample → back to review")
        XCTAssertEqual(snapshot.items[0].captureOne.sample?.lastPathComponent, "DSC0001.tif")
    }

    func testCompletedOnlyWhenEveryPhotoIsSatisfiedInBothEngines() throws {
        for engine in DarkroomEngine.allCases {
            try sample(engine, 1, "DSC0001.jpg", "\(engine) 1")
            try sample(engine, 1, "DSC0002.jpg", "\(engine) 2")
        }
        var snapshot = try service.load(packageRoot: root)
        for name in ["DSC0001.ARW", "DSC0002.jpg"] {
            snapshot = try service.approve(packageRoot: root, packagedName: name, engine: .lightroom)
        }
        snapshot = try service.approve(packageRoot: root, packagedName: "DSC0001.ARW", engine: .captureOne)
        XCTAssertEqual(snapshot.progress, DualReviewProgress(photos: 2, bothSatisfied: 1, lightroomSatisfied: 2, captureOneSatisfied: 1))
        XCTAssertEqual(snapshot.taskStatus, .reviewing)

        snapshot = try service.approve(packageRoot: root, packagedName: "DSC0002.jpg", engine: .captureOne)
        XCTAssertEqual(snapshot.taskStatus, .completed)
        XCTAssertEqual(try service.load(packageRoot: root), snapshot, "decisions are persisted in the package")
    }

    func testDamagedReviewFileIsBackedUpAndNeverOverwritten() throws {
        let file = DualReviewStore(packageRoot: root).fileURL
        let damaged = Data("not json".utf8)
        try damaged.write(to: file)
        try sample(.lightroom, 1, "DSC0001.jpg", "lr")

        XCTAssertThrowsError(try service.load(packageRoot: root))
        XCTAssertThrowsError(try service.approve(packageRoot: root, packagedName: "DSC0001.ARW", engine: .lightroom))
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        XCTAssertEqual(file.deletingLastPathComponent().lastPathComponent, "Review", "new tasks keep the review in Review/")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path).contains { $0.hasPrefix("dual-review.corrupt-") })
        XCTAssertThrowsError(try service.approve(packageRoot: root, packagedName: "nope.jpg", engine: .lightroom))
    }
}

// MARK: - View model

@MainActor
final class DualReviewViewModelTests: XCTestCase {
    func testOpenApproveRedoAndTextsThroughTheViewModel() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomDualVM-\(UUID().uuidString)", isDirectory: true)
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
                                   dualReviewer: DualReviewService(clock: { verifiedAt }), clock: { verifiedAt })
        await vm.open(folder: photos)
        XCTAssertFalse(vm.canOpenDualReview, "no task package yet")
        vm.setMark(.keep)
        await vm.buildTaskPackages(in: tasks)
        XCTAssertTrue(vm.canOpenDualReview)
        let root = try XCTUnwrap(vm.lastPackage?.root)
        for engine in DarkroomEngine.allCases {
            let folder = root.appendingPathComponent(DualReviewLogic.versionFolder(engine: engine, version: 1), isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("\(engine)".utf8).write(to: folder.appendingPathComponent("a.jpg"))
        }

        await vm.openLastPackageReview()
        XCTAssertEqual(vm.dualSelectedItem?.packagedName, "a.jpg")
        XCTAssertFalse(vm.isReviewing, "separate from the original-vs-edit review")
        XCTAssertEqual(vm.strings.dualProgressLine(try XCTUnwrap(vm.dualReview)),
                       "Task: Reviewing · both satisfied 0/1 · Lightroom 0/1 · Capture One 0/1")

        await vm.approveDual(.lightroom)
        await vm.requestDualRedo(.captureOne, note: "")
        XCTAssertEqual(vm.errorMessage, "Describe what must be redone before requesting a new version.")
        vm.errorMessage = nil
        await vm.requestDualRedo(.captureOne, note: "crop too tight")

        let side = try XCTUnwrap(vm.dualSelectedItem?.captureOne)
        XCTAssertEqual(vm.dualSelectedItem?.lightroom.status, .satisfied)
        XCTAssertEqual(vm.strings.dualMissingSample(side), "No v002 sample yet. Export it to CaptureOne/Output/v002")
        XCTAssertEqual(vm.strings.dualHistoryLine(try XCTUnwrap(side.track.history.first)), "v001: redo — crop too tight")
        XCTAssertEqual(vm.strings.dualProgressLine(try XCTUnwrap(vm.dualReview)),
                       "Task: Awaiting redo · both satisfied 0/1 · Lightroom 1/1 · Capture One 0/1")
        vm.closeDualReview()
        XCTAssertNil(vm.dualReview)
    }

    func testChineseStatusTitles() throws {
        let zh = StatusStrings(bundle: try lprojBundle("zh-Hans"))
        XCTAssertEqual(DualTrackStatus.allCases.map(zh.dualStatusTitle), ["待生成", "待审核", "满意", "需重做", "需重审"])
        XCTAssertEqual([DualTaskStatus.prepared, .reviewing, .awaitingRedo, .completed].map(zh.dualTaskTitle),
                       ["已准备", "审核中", "待重做", "已完成"])
    }
}
