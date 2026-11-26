import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

/// A selects root `Tasks/` with tasks built from `Pictures/` (DSC0001.ARW keep/people,
/// DSC0002.jpg alternate/landscape, DSC0003.jpg keep/no label).
private struct TaskFixture {
    let base: URL
    let pictures: URL
    let tasks: URL

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomOpenTask-\(UUID().uuidString)", isDirectory: true)
        pictures = base.appendingPathComponent("Pictures/2026-10-26", isDirectory: true)
        tasks = base.appendingPathComponent("Tasks", isDirectory: true)
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tasks, withIntermediateDirectories: true)
        for name in ["DSC0001.ARW", "DSC0002.jpg", "DSC0003.jpg"] {
            try Data("original \(name)".utf8).write(to: pictures.appendingPathComponent(name))
        }
    }

    @discardableResult
    func build(_ name: String, at date: Date) throws -> URL {
        let items = [
            TaskPackageItem(source: pictures.appendingPathComponent("DSC0001.ARW"), mark: .keep, label: .people),
            TaskPackageItem(source: pictures.appendingPathComponent("DSC0002.jpg"), mark: .alternate, label: .landscape),
            TaskPackageItem(source: pictures.appendingPathComponent("DSC0003.jpg"), mark: .keep),
        ]
        return try TaskPackageBuilder(layout: RoundTripLayout(root: base.appendingPathComponent("AppSupport")), clock: { date })
            .build(items: items, packageName: name, in: tasks).root
    }

    @discardableResult
    func sample(_ root: URL, _ engine: DarkroomEngine, _ version: Int, _ name: String) throws -> URL {
        let folder = root.appendingPathComponent(DualReviewLogic.versionFolder(engine: engine, version: version), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try Data("\(engine) v\(version) \(name)".utf8).write(to: url)
        return url
    }

    func folder(_ root: URL, _ path: String) throws -> URL {
        let url = root.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func remove() { removeTree(base) }
}

private func same(_ a: URL?, _ b: URL?, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a?.standardizedFileURL.resolvingSymlinksInPath().path, b?.standardizedFileURL.resolvingSymlinksInPath().path,
                   file: file, line: line)
}

// MARK: - Locating the task

final class TaskLocatorTests: XCTestCase {
    private var fixture: TaskFixture!
    override func setUpWithError() throws { fixture = try TaskFixture() }
    override func tearDownWithError() throws { fixture.remove() }

    func testTaskFolderManifestFileAndAnyFolderInsideFindTheTask() throws {
        let root = try fixture.build("Task", at: verifiedAt)
        var location = try TaskLocator.locate(root)
        XCTAssertEqual(location.method, .taskRoot)
        same(location.selected.root, root)
        XCTAssertEqual(location.selected.photoCount, 3)
        XCTAssertEqual(location.selected.createdAt.timeIntervalSince1970, verifiedAt.timeIntervalSince1970, accuracy: 1)

        for engine in DarkroomEngine.allCases {
            location = try TaskLocator.locate(root.appendingPathComponent("\(engine.folderName)/task-manifest.json"))
            XCTAssertEqual(location.method, .manifestFile)
            same(location.selected.root, root)
        }

        let inside: [(String, Int)] = [
            ("Lightroom", 1), ("Lightroom/Import", 2), ("CaptureOne/Selects", 2), ("Lightroom/Export/v001", 3),
            ("Share/Packages/分享包_20261026-073320/Photos/CaptureOne/v001", 6),
        ]
        for (path, levels) in inside {
            location = try TaskLocator.locate(try fixture.folder(root, path))
            XCTAssertEqual(location.method, .insideTask(levels: levels), path)
            same(location.selected.root, root)
        }
        location = try TaskLocator.locate(root.appendingPathComponent("Lightroom/Notes/DSC0001_处理要求.txt"))
        XCTAssertEqual(location.method, .insideTask(levels: 2), "a file counts as its folder")
        same(location.selected.root, root)
    }

    func testUpwardSearchStopsAtTheFixedLimit() throws {
        XCTAssertEqual(TaskLocator.maxUpwardLevels, 6)
        let root = try fixture.build("Task", at: verifiedAt)
        let seven = try fixture.folder(root, "a/b/c/d/e/f/g")
        XCTAssertThrowsError(try TaskLocator.locate(seven)) {
            XCTAssertEqual($0 as? TaskLocateError, .notFound(path: seven.standardizedFileURL.path, levels: 6), "7 levels is beyond the limit")
        }
        XCTAssertNoThrow(try TaskLocator.locate(seven.deletingLastPathComponent()), "6 levels is still found")
        XCTAssertThrowsError(try TaskLocator.locate(fixture.pictures), "a date folder of originals is not a task")
        XCTAssertThrowsError(try TaskLocator.locate(fixture.base.appendingPathComponent("nope"))) {
            guard case .notFound? = $0 as? TaskLocateError else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try TaskLocator.locate(URL(fileURLWithPath: "/")), "stops at the volume root")
    }

    func testSelectsRootOpensTheNewestTaskByManifestDate() throws {
        let older = try fixture.build("Zeta", at: verifiedAt)
        let newest = try fixture.build("Alpha", at: verifiedAt.addingTimeInterval(86_400))
        let middle = try fixture.build("Mid", at: verifiedAt.addingTimeInterval(3_600))
        // Folder dates say the opposite; they change when folders are moved, so they are not used.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: newest.path)
        _ = try fixture.folder(fixture.tasks, ".building_Late/Lightroom")
        try Data("{}".utf8).write(to: fixture.tasks.appendingPathComponent(".building_Late/Lightroom/task-manifest.json"))
        _ = try fixture.folder(fixture.tasks, "Notes")

        let location = try TaskLocator.locate(fixture.tasks)
        XCTAssertEqual(location.method, .selectsRoot(fixture.tasks.standardizedFileURL))
        same(location.selected.root, newest)
        XCTAssertEqual(location.selected.packageName, "Alpha")
        XCTAssertEqual(location.siblings.map(\.packageName), ["Alpha", "Mid", "Zeta"], "newest first; hidden and non-task folders skipped")
        same(location.siblings[1].root, middle)
        same(location.siblings[2].root, older)
        XCTAssertEqual(location.switching(to: location.siblings[2]).siblings, location.siblings)
    }

    func testATaskWithOnlyOneEngineManifestIsStillATask() throws {
        let root = try fixture.build("Task", at: verifiedAt)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Lightroom"))
        XCTAssertTrue(TaskLocator.isTaskRoot(root))
        XCTAssertEqual(try TaskLocator.locate(root).selected.photoCount, 3, "read from Capture One's manifest")
        try Data("broken".utf8).write(to: root.appendingPathComponent("CaptureOne/task-manifest.json"))
        XCTAssertThrowsError(try TaskLocator.locate(root)) {
            guard case .unreadableManifest? = $0 as? TaskLocateError else { return XCTFail("\($0)") }
        }
    }
}

// MARK: - Restoring the task

final class TaskOpenerTests: XCTestCase {
    private var fixture: TaskFixture!
    private let opener = TaskOpener(clock: { verifiedAt })
    private let dual = DualReviewService(clock: { verifiedAt })
    private let sharer = TaskShareService(clock: { verifiedAt })
    override func setUpWithError() throws { fixture = try TaskFixture() }
    override func tearDownWithError() throws { fixture.remove() }

    /// Lightroom satisfied for DSC0001; Capture One redone for DSC0002 (now v002); DSC0001 shared with friends.
    private func reviewAndShare(_ root: URL) throws {
        try fixture.sample(root, .lightroom, 1, "DSC0001.jpg")
        try fixture.sample(root, .captureOne, 1, "DSC0002.tif")
        _ = try dual.approve(packageRoot: root, packagedName: "DSC0001.ARW", engine: .lightroom)
        _ = try dual.requestRedo(packageRoot: root, packagedName: "DSC0002.jpg", engine: .captureOne, note: "sky too cyan")
        _ = try sharer.setScope(packageRoot: root, packagedName: "DSC0001.ARW", scope: .friends)
    }

    func testRestoresEverythingFromTheTaskWithoutTheOriginals() throws {
        let root = try fixture.build("Task", at: verifiedAt)
        try reviewAndShare(root)
        try FileManager.default.removeItem(at: fixture.base.appendingPathComponent("Pictures"))

        let task = try opener.open(root)
        XCTAssertEqual(task.packageName, "Task")
        XCTAssertEqual(task.photos.map(\.packagedName), ["DSC0001.ARW", "DSC0002.jpg", "DSC0003.jpg"])
        XCTAssertEqual(task.photos.map(\.mark), [.keep, .alternate, .keep])
        XCTAssertEqual(task.photos.map(\.label), [.people, .landscape, nil])
        XCTAssertEqual(task.missingCopyCount, 0)
        XCTAssertEqual(task.missingManifests, [])
        same(task.photos[0].copies[.lightroom], root.appendingPathComponent("Lightroom/Import/DSC0001.ARW"))
        same(task.photos[0].copies[.captureOne], root.appendingPathComponent("CaptureOne/Selects/DSC0001.ARW"))
        same(task.photos[0].preview, root.appendingPathComponent("Lightroom/Import/DSC0001.ARW"))
        XCTAssertTrue(task.photos[0].originalPath.hasSuffix("Pictures/2026-10-26/DSC0001.ARW"), "kept for information")

        XCTAssertEqual(task.photos[0].lightroom?.status, .satisfied)
        XCTAssertEqual(task.photos[0].captureOne?.status, .pendingGeneration)
        XCTAssertEqual(task.photos[1].captureOne?.status, .needsRedo)
        XCTAssertEqual(task.photos[1].captureOne?.track.currentVersion, 2)
        XCTAssertEqual(task.photos[1].captureOne?.track.history.first?.note, "sky too cyan")
        XCTAssertEqual(task.review?.taskStatus, .awaitingRedo)

        XCTAssertEqual(task.photos.map { $0.share?.scope }, [.friends, .sceneryStillLife, .pending])
        XCTAssertEqual(task.photos[0].share?.scopeIsManual, true)
        XCTAssertEqual(task.share?.summary.photos, 2, "DSC0001 friends + DSC0002 scenery (automatic)")
        XCTAssertNil(task.reviewError)
        XCTAssertNil(task.shareError)
    }

    func testAMovedTaskIsResolvedFromItsNewRootAndRefreshStaysThere() throws {
        let oldRoot = try fixture.build("Task", at: verifiedAt)
        try reviewAndShare(oldRoot)
        try fixture.sample(oldRoot, .captureOne, 2, "DSC0002.tif")
        let elsewhere = fixture.base.appendingPathComponent("Archive/2027", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let newRoot = elsewhere.appendingPathComponent("Task", isDirectory: true)
        try FileManager.default.moveItem(at: oldRoot, to: newRoot)
        try FileManager.default.removeItem(at: fixture.base.appendingPathComponent("Pictures"))

        var task = try opener.open(newRoot.appendingPathComponent("CaptureOne/Output/v002"))
        XCTAssertEqual(task.location.method, .insideTask(levels: 3))
        same(task.root, newRoot)
        XCTAssertEqual(task.missingCopyCount, 0, "copies are found under the new root")
        let paths = task.photos.flatMap { photo in
            Array(photo.copies.values) + DarkroomEngine.allCases.compactMap { photo.side($0)?.sample }
                + DarkroomEngine.allCases.compactMap { photo.side($0)?.previousSample }
        }
        XCTAssertEqual(paths.count, 6 + 2 + 1)
        let newPath = newRoot.resolvingSymlinksInPath().path, oldPath = oldRoot.resolvingSymlinksInPath().path
        for url in paths {
            XCTAssertTrue(url.resolvingSymlinksInPath().path.hasPrefix(newPath + "/"), url.path)
            XCTAssertFalse(url.resolvingSymlinksInPath().path.hasPrefix(oldPath + "/"), url.path)
        }
        same(task.photos[1].captureOne?.sample, newRoot.appendingPathComponent("CaptureOne/Output/v002/DSC0002.tif"))
        same(task.photos[1].captureOne?.previousSample, newRoot.appendingPathComponent("CaptureOne/Output/v001/DSC0002.tif"))
        XCTAssertEqual(task.photos[0].lightroom?.status, .satisfied)
        XCTAssertEqual(task.photos[0].share?.scope, .friends)

        try fixture.sample(newRoot, .lightroom, 1, "DSC0003.jpg")
        _ = try sharer.setScope(packageRoot: newRoot, packagedName: "DSC0003.jpg", scope: .privateOnly)
        task = try opener.reload(task.location)
        same(task.root, newRoot)
        XCTAssertEqual(task.photos[2].lightroom?.status, .pendingReview, "refresh reads the new root")
        XCTAssertEqual(task.photos[2].share?.scope, .privateOnly)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldRoot.path))
    }

    func testMissingCopiesAreCountedAndKeptAsPlaceholders() throws {
        let root = try fixture.build("Task", at: verifiedAt)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Lightroom/Import/DSC0001.ARW"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("Lightroom/Import/DSC0002.jpg"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("CaptureOne/Selects/DSC0002.jpg"))

        let task = try opener.open(root)
        XCTAssertEqual(task.photos.count, 3, "missing photos stay in the list")
        XCTAssertEqual(task.missingCopyCount, 2)
        XCTAssertEqual(task.photos.map(\.missingEngines), [[.lightroom], [.lightroom, .captureOne], []])
        same(task.photos[0].preview, root.appendingPathComponent("CaptureOne/Selects/DSC0001.ARW")) // falls back to the other copy
        XCTAssertNil(task.photos[1].preview, "placeholder, not a stand-in image")
        XCTAssertFalse(task.photos[2].isMissingCopy)

        let en = StatusStrings(bundle: try lprojBundle("en"), timeZone: utc)
        XCTAssertEqual(en.taskCopiesLine(task), "2 of 3 photos are missing their copy")
        XCTAssertEqual(en.taskMissingCopy(task.photos[1]), "Copy missing: Lightroom, Capture One")
        let zh = StatusStrings(bundle: try lprojBundle("zh-Hans"), timeZone: utc)
        XCTAssertEqual(zh.taskCopiesLine(task), "3 张照片中有 2 张缺少副本")
        XCTAssertEqual(zh.taskMissingCopy(task.photos[0]), "副本缺失：Lightroom")
        XCTAssertEqual(zh.taskCopiesLine(try opener.open(try fixture.build("Full", at: verifiedAt))), "3 张照片副本齐全")
    }

    func testDamagedRecordsAndAMissingManifestNeverHideThePhotos() throws {
        let root = try fixture.build("Task", at: verifiedAt)
        let reviewFile = DualReviewStore(packageRoot: root).fileURL
        try Data("not json".utf8).write(to: reviewFile)
        var task = try opener.open(root)
        XCTAssertEqual(task.photos.count, 3)
        XCTAssertNil(task.review)
        XCTAssertNotNil(task.reviewError)
        XCTAssertNil(task.photos[0].lightroom)
        XCTAssertEqual(try Data(contentsOf: reviewFile), Data("not json".utf8))
        try FileManager.default.removeItem(at: reviewFile)

        try FileManager.default.removeItem(at: root.appendingPathComponent("Lightroom/task-manifest.json"))
        task = try opener.open(root)
        XCTAssertEqual(task.missingManifests, [.lightroom])
        XCTAssertEqual(task.photos.map(\.packagedName), ["DSC0001.ARW", "DSC0002.jpg", "DSC0003.jpg"], "from Capture One's manifest")
        XCTAssertEqual(task.missingCopyCount, 0, "only copies a readable manifest lists are expected")
        XCTAssertNotNil(task.reviewError, "the review needs Lightroom's manifest and says so")
    }
}

// MARK: - View model and texts

@MainActor
final class OpenTaskViewModelTests: XCTestCase {
    func testOpenNewestSwitchRefreshAndCloseThroughTheViewModel() async throws {
        let fixture = try TaskFixture()
        defer { fixture.remove() }
        let older = try fixture.build("Older", at: verifiedAt)
        let newest = try fixture.build("Newest", at: verifiedAt.addingTimeInterval(60))
        let vm = DarkroomViewModel(service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
                                   strings: StatusStrings(bundle: try lprojBundle("en"), timeZone: utc),
                                   dualReviewer: DualReviewService(clock: { verifiedAt }),
                                   taskSharer: TaskShareService(clock: { verifiedAt }, timeZone: utc),
                                   taskOpener: TaskOpener(clock: { verifiedAt }), clock: { verifiedAt })
        XCTAssertFalse(vm.canOpenDualReview)

        await vm.openTask(at: fixture.base.appendingPathComponent("Pictures"))
        XCTAssertEqual(vm.errorMessage, "No task found in \(fixture.base.appendingPathComponent("Pictures").standardizedFileURL.path) or up to 6 folder levels above it.")
        XCTAssertNil(vm.openedTask)
        vm.errorMessage = nil

        await vm.openTask(at: fixture.tasks)
        let task = try XCTUnwrap(vm.openedTask)
        same(task.root, newest)
        XCTAssertEqual(vm.strings.taskCandidateTitle(task.location.selected), "Task Newest · created 2026-10-26 07:34 · 3 photos")
        XCTAssertEqual(vm.strings.taskLocationLine(task.location),
                       "Newest of 2 tasks in \(fixture.tasks.standardizedFileURL.path): \(task.root.path)")
        XCTAssertEqual(vm.openedTaskSelectedPhoto?.packagedName, "DSC0001.ARW")
        same(vm.taskShareCandidateRoot, newest)
        XCTAssertTrue(vm.canOpenDualReview)

        vm.openedTaskSelection = "DSC0003.jpg"
        await vm.switchOpenedTask(to: try XCTUnwrap(task.location.siblings.last?.root))
        same(vm.openedTask?.root, older)
        XCTAssertEqual(vm.openedTask?.location.siblings.count, 2, "the other tasks stay listed")
        XCTAssertEqual(vm.openedTaskSelection, "DSC0003.jpg", "same photo name stays selected")

        try fixture.sample(older, .lightroom, 1, "DSC0003.jpg")
        await vm.openLastPackageReview()
        same(vm.dualReview?.packageRoot, older)
        vm.closeDualReview()
        await vm.refreshOpenedTask()
        XCTAssertEqual(vm.openedTaskSelectedPhoto?.lightroom?.status, .pendingReview)

        vm.closeOpenedTask()
        XCTAssertNil(vm.openedTask)
        XCTAssertNil(vm.openedTaskSelection)
    }

    func testLocationAndChineseTexts() throws {
        let zh = StatusStrings(bundle: try lprojBundle("zh-Hans"), timeZone: utc)
        let candidate = TaskCandidate(root: URL(fileURLWithPath: "/T/Task"), packageName: "Task", createdAt: verifiedAt, photoCount: 3)
        XCTAssertEqual(zh.taskCandidateTitle(candidate), "任务 Task · 创建于 2026-10-26 07:33 · 3 张照片")
        XCTAssertEqual(zh.taskLocationLine(TaskLocation(selected: candidate, method: .taskRoot)), "已打开任务目录 /T/Task")
        XCTAssertEqual(zh.taskLocationLine(TaskLocation(selected: candidate, method: .manifestFile)), "从任务清单打开：/T/Task")
        XCTAssertEqual(zh.taskLocationLine(TaskLocation(selected: candidate, method: .insideTask(levels: 2))), "向上 2 层找到任务：/T/Task")
        XCTAssertEqual(zh.taskLocationLine(TaskLocation(selected: candidate, method: .selectsRoot(URL(fileURLWithPath: "/T")),
                                                        siblings: [candidate, candidate])),
                       "/T 下共 2 个任务，已打开最新的：/T/Task")
        XCTAssertEqual(zh.taskNotFound(path: "/x", levels: 6), "在 /x 及其向上 6 层内没有找到任务。")
        XCTAssertEqual(zh.text("Open Task…"), "打开已有任务…")
        XCTAssertEqual(zh.taskMissingManifests([.lightroom]), "缺少任务清单：Lightroom")
    }
}
