import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

/// Stand-in for the system Trash: moves into a temporary folder. Tests never touch the real
/// Trash or any real photo library.
private final class FolderTrash: Trashing, @unchecked Sendable {
    let folder: URL
    private let lock = NSLock()
    private(set) var moved: [URL] = []
    var failOn: String?

    init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func trash(_ url: URL) throws -> URL {
        if let failOn, url.lastPathComponent == failOn { throw Failure(errorDescription: "locked") }
        let target = folder.appendingPathComponent("\(UUID().uuidString.prefix(4))-\(url.lastPathComponent)")
        try FileManager.default.moveItem(at: url, to: target)
        lock.withLock { moved.append(url) }
        return target
    }
}

private func freeze(_ name: String, _ keys: [String: CullMark]) -> TaskFreezeRecord {
    TaskFreezeRecord(taskID: name, seriesID: name, revision: 1, packageName: name, taskRoot: "/Tasks/\(name)", frozenAt: verifiedAt,
                     scope: TaskScope(folderPath: "/p", day: nil), marks: keys)
}

// MARK: - Rules

final class RejectTrashRulesTests: XCTestCase {
    private let a = URL(fileURLWithPath: "/p/DSC0001.ARW"), b = URL(fileURLWithPath: "/p/DSC0002.jpg")
    private let c = URL(fileURLWithPath: "/p/DSC0003.jpg"), d = URL(fileURLWithPath: "/p/DSC0004.jpg")

    func testOnlyRejectedUnfrozenPhotosWithoutASessionCanMove() {
        let marks = [CullKey.of(a): CullMark.reject, CullKey.of(b): .keep, CullKey.of(c): .reject, CullKey.of(d): .reject]
        let frozen = freeze("Task_1", [CullKey.of(c): .reject])
        let plan = RejectTrashRules.plan(photos: [a, b, c, d, URL(fileURLWithPath: "/p/x.jpg")], marks: marks,
                                         frozenBy: { $0 == self.c ? frozen : nil }, checkedOut: [d], folderListing: { _ in [] })
        XCTAssertEqual(plan.items.map(\.photo), [a])
        XCTAssertEqual(plan.blocked.map(\.reason), [.notRejected, .frozen(packageName: "Task_1"), .checkedOut, .notRejected])
        XCTAssertEqual(plan.frozenCount, 1)
    }

    func testSidecarsAreTheSameStemXMPInAnyCase() {
        let names = ["DSC0001.ARW", "DSC0001.xmp", "DSC0001.XMP", "DSC0001.ARW.xmp", "DSC00010.xmp", "DSC0001_edit.xmp", "DSC0001.jpg"]
        XCTAssertEqual(RejectTrashRules.sidecarNames(for: "DSC0001.ARW", in: names), ["DSC0001.ARW.xmp", "DSC0001.XMP", "DSC0001.xmp"])
        XCTAssertEqual(RejectTrashRules.sidecarNames(for: "IMG_1.HEIC", in: names), [], "no sidecar is fine")
        let plan = RejectTrashRules.plan(photos: [a], marks: [CullKey.of(a): .reject], frozenBy: { _ in nil }, checkedOut: [],
                                         folderListing: { _ in ["DSC0001.ARW", "DSC0001.xmp"] })
        XCTAssertEqual(plan.items.first?.files, [a, URL(fileURLWithPath: "/p/DSC0001.xmp")])
        XCTAssertEqual(plan.fileCount, 2)
    }

    func testStacksAndAnalysesDropTrashedPhotos() {
        var stacks = StackSet(groups: [[a, b], [c]])
        stacks = stacks.removing([a, c])
        XCTAssertEqual(stacks.entries.map(\.members), [[b]], "the emptied stack disappears")
        let capture = CaptureTime(date: verifiedAt, dayKey: "2026-10-26", source: .exifOriginal)
        let result = ImportResult(
            days: [ImportedDay(dayKey: "2026-10-26", groups: [SimilarGroup(id: "g1", photos: [a, b], label: nil),
                                                              SimilarGroup(id: "g2", photos: [c], label: nil)])],
            analyses: Dictionary(uniqueKeysWithValues: [a, b, c].map { ($0, PhotoAnalysis(url: $0, capture: capture, faceBoxes: [], label: nil, feature: nil)) })
        ).removing([a, c])
        XCTAssertEqual(result.days.flatMap(\.groups).map(\.photos), [[b]])
        XCTAssertEqual(Array(result.analyses.keys), [b])
    }
}

// MARK: - Service

final class RejectTrashServiceTests: XCTestCase {
    private var base: URL!
    private var photos: URL!
    private var trash: FolderTrash!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomTrash-\(UUID().uuidString)", isDirectory: true)
        photos = base.appendingPathComponent("Drill", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        for name in ["DSC0001.ARW", "DSC0001.xmp", "DSC0002.jpg"] { try Data(name.utf8).write(to: photos.appendingPathComponent(name)) }
        trash = try FolderTrash(folder: base.appendingPathComponent("FakeTrash"))
    }

    override func tearDownWithError() throws { removeTree(base) }

    private func plan(_ names: [String]) -> TrashPlan {
        let urls = names.map { photos.appendingPathComponent($0) }
        return RejectTrashRules.plan(photos: urls, marks: Dictionary(uniqueKeysWithValues: urls.map { (CullKey.of($0), .reject) }),
                                     frozenBy: { _ in nil }, checkedOut: [],
                                     folderListing: { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [] })
    }

    private func listing() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: photos.path).sorted() }

    func testThePhotoAndItsXMPMoveTogetherAndAMissingXMPIsFine() throws {
        let report = RejectTrashService(trasher: trash).execute(plan(["DSC0001.ARW", "DSC0002.jpg"]))
        XCTAssertEqual(report.movedPhotos.map(\.lastPathComponent), ["DSC0001.ARW", "DSC0002.jpg"])
        XCTAssertEqual(report.files.map(\.original.lastPathComponent), ["DSC0001.ARW", "DSC0001.xmp", "DSC0002.jpg"])
        XCTAssertTrue(report.failed.isEmpty, "DSC0002 has no XMP and that is not an error")
        XCTAssertEqual(try listing(), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trash.folder.path).count, 3, "in the Trash, not deleted")
    }

    func testMovedFilesCanBeRestoredAndNothingIsOverwritten() throws {
        let service = RejectTrashService(trasher: trash)
        let report = service.execute(plan(["DSC0001.ARW", "DSC0002.jpg"]))
        try Data("new file".utf8).write(to: photos.appendingPathComponent("DSC0002.jpg"))
        let restored = service.restore(report.files)
        XCTAssertEqual(restored.map(\.original.lastPathComponent), ["DSC0001.ARW", "DSC0001.xmp"])
        XCTAssertEqual(try listing(), ["DSC0001.ARW", "DSC0001.xmp", "DSC0002.jpg"])
        XCTAssertEqual(try String(contentsOf: photos.appendingPathComponent("DSC0001.ARW"), encoding: .utf8), "DSC0001.ARW")
        XCTAssertEqual(try String(contentsOf: photos.appendingPathComponent("DSC0002.jpg"), encoding: .utf8), "new file",
                       "a file that is there now is never replaced")
    }

    func testAPhotoWhoseSidecarCannotMoveStaysWhole() throws {
        trash.failOn = "DSC0001.xmp"
        let report = RejectTrashService(trasher: trash).execute(plan(["DSC0001.ARW", "DSC0002.jpg"]))
        XCTAssertEqual(report.movedPhotos.map(\.lastPathComponent), ["DSC0002.jpg"])
        XCTAssertEqual(report.failed.map(\.photo.lastPathComponent), ["DSC0001.ARW"])
        XCTAssertEqual(try listing(), ["DSC0001.ARW", "DSC0001.xmp"], "the photo was put back next to its XMP")
    }
}

// MARK: - View model

@MainActor
final class RejectTrashViewModelTests: XCTestCase {
    private var base: URL!
    private var photos: URL!
    private var trash: FolderTrash!
    private var models: [DarkroomViewModel] = []

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomTrashVM-\(UUID().uuidString)", isDirectory: true)
        photos = base.appendingPathComponent("Drill", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        for name in ["a.jpg", "b.ARW", "b.xmp", "c.jpg", "d.jpg"] { try Data(name.utf8).write(to: photos.appendingPathComponent(name)) }
        trash = try FolderTrash(folder: base.appendingPathComponent("FakeTrash"))
    }

    override func tearDown() async throws {
        for vm in models {
            await vm.waitForPendingTaskStateSaves()
            await vm.waitForPendingCullSaves()
        }
        removeTree(base)
    }

    private func model(language: String = "en") async throws -> DarkroomViewModel {
        let appRoot = base.appendingPathComponent("AppSupport", isDirectory: true)
        let vm = DarkroomViewModel(
            service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
            strings: StatusStrings(bundle: try lprojBundle(language), timeZone: utc),
            cullStore: CullStore(appRoot: appRoot),
            packageBuilder: TaskPackageBuilder(layout: RoundTripLayout(root: appRoot), clock: { verifiedAt }, timeZone: utc),
            freezeStore: TaskFreezeStore(appRoot: appRoot, clock: { verifiedAt }),
            requirementStore: PhotoRequirementStore(appRoot: appRoot, clock: { verifiedAt }),
            rejectTrasher: RejectTrashService(trasher: trash),
            clock: { verifiedAt }
        )
        models.append(vm)
        await vm.restoreSessions()
        await vm.open(folder: photos)
        return vm
    }

    private func names(_ urls: [URL]) -> [String] { urls.map(\.lastPathComponent) }

    private func mark(_ vm: DarkroomViewModel, _ marks: [String: CullMark]) {
        for (name, mark) in marks {
            vm.selection = vm.images.first { $0.lastPathComponent == name }
            vm.setMark(mark)
        }
    }

    func testRejectMarkAloneNeverMovesAFile() async throws {
        let vm = try await model()
        mark(vm, ["a.jpg": .reject, "b.ARW": .reject])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: photos.path).count, 5)
        XCTAssertNil(vm.pendingTrash)
        XCTAssertTrue(trash.moved.isEmpty)
    }

    func testNothingMovesWithoutConfirmationAndOnlyRejectsAreOffered() async throws {
        let vm = try await model()
        mark(vm, ["a.jpg": .keep, "b.ARW": .reject, "c.jpg": .reject])
        vm.selection = vm.images.first { $0.lastPathComponent == "a.jpg" }
        vm.requestTrashRejects()
        XCTAssertNil(vm.pendingTrash)
        XCTAssertEqual(vm.errorMessage, "Nothing was moved to the Trash: Only photos marked reject can be moved to the Trash.")
        vm.errorMessage = nil

        await vm.confirmTrashRejects()
        XCTAssertTrue(trash.moved.isEmpty, "confirming without a request does nothing")
        vm.requestTrashRejects(.allRejected)
        let plan = try XCTUnwrap(vm.pendingTrash)
        XCTAssertEqual(names(plan.items.map(\.photo)), ["b.ARW", "c.jpg"])
        XCTAssertEqual(vm.strings.trashConfirmTitle(plan), "Move 2 rejected photos (3 files incl. XMP sidecars) to the Trash?")
        XCTAssertTrue(trash.moved.isEmpty, "asking is not moving")
        vm.cancelTrashRejects()
        await vm.confirmTrashRejects()
        XCTAssertTrue(trash.moved.isEmpty, "cancelled: nothing moves")
        XCTAssertEqual(vm.images.count, 4)

        vm.requestTrashRejects(.allRejected)
        await vm.confirmTrashRejects()
        XCTAssertEqual(names(trash.moved), ["b.ARW", "b.xmp", "c.jpg"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: photos.path).sorted(), ["a.jpg", "d.jpg"])
    }

    func testTheListAndEverythingDerivedDropTheMovedPhotos() async throws {
        let vm = try await model()
        mark(vm, ["b.ARW": .reject, "c.jpg": .reject])
        vm.selection = vm.images.first { $0.lastPathComponent == "b.ARW" }
        vm.requestTrashRejects()
        await vm.confirmTrashRejects()
        XCTAssertEqual(names(vm.images), ["a.jpg", "c.jpg", "d.jpg"], "no ghost entry")
        XCTAssertEqual(vm.selection?.lastPathComponent, "c.jpg", "selection moves to the next photo")
        XCTAssertNil(vm.mark(of: photos.appendingPathComponent("b.ARW")))
        XCTAssertEqual(vm.cullProgress.count(for: .reject), 1)
        XCTAssertFalse(vm.visibleImages.contains { $0.lastPathComponent == "b.ARW" })
        XCTAssertFalse(vm.stackSet.entries.flatMap(\.members).contains { $0.lastPathComponent == "b.ARW" })
        XCTAssertEqual(vm.trashNotice, "Moved 1 photos (2 files) to the Trash · 0 not moved. They can be restored.")
        await vm.waitForPendingCullSaves()
        XCTAssertNil(try CullStore(appRoot: base.appendingPathComponent("AppSupport")).load()[CullKey.of(photos.appendingPathComponent("b.ARW"))],
                     "the saved marks drop it too")

        await vm.restoreLastTrash()
        XCTAssertEqual(names(vm.images), ["a.jpg", "b.ARW", "c.jpg", "d.jpg"])
        XCTAssertEqual(vm.mark(of: vm.images[1]), .reject, "back as rejected")
        XCTAssertTrue(FileManager.default.fileExists(atPath: photos.appendingPathComponent("b.xmp").path))
        XCTAssertEqual(vm.trashNotice, "Restored 1 of 1 photos from the Trash.")
        XCTAssertNil(vm.lastTrash)
    }

    /// Design review item 5: a task freezes its kept photos only. A kept photo of a frozen task is
    /// blocked with a clear reason; the rejects of its scope can go to the Trash without a revision.
    func testKeptPhotosOfAFrozenTaskAreBlockedButItsRejectsCanBeTrashed() async throws {
        let vm = try await model(language: "zh-Hans")
        mark(vm, ["a.jpg": .keep, "b.ARW": .reject, "c.jpg": .reject, "d.jpg": .alternate])
        let tasks = base.appendingPathComponent("Tasks", isDirectory: true)
        try FileManager.default.createDirectory(at: tasks, withIntermediateDirectories: true)
        await vm.buildTaskPackages(in: tasks)
        let task = try XCTUnwrap(vm.lastPackage?.root.lastPathComponent)

        vm.selection = vm.images.first { $0.lastPathComponent == "a.jpg" }
        vm.requestTrashRejects()
        XCTAssertNil(vm.pendingTrash)
        XCTAssertEqual(vm.errorMessage, "没有移入废纸篓：被冻结拦住：这张照片在冻结的任务 \(task) 中，冻结名单不能动。")
        vm.errorMessage = nil

        vm.requestTrashRejects(.allRejected)
        XCTAssertEqual(vm.pendingTrash?.items.map(\.photo.lastPathComponent), ["b.ARW", "c.jpg"], "no revision needed for rejects")
        XCTAssertTrue(trash.moved.isEmpty, "still only after confirming")
        await vm.confirmTrashRejects()
        XCTAssertEqual(trash.moved.map(\.lastPathComponent), ["b.ARW", "b.xmp", "c.jpg"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: base.appendingPathComponent("Drill/a.jpg").path), "the kept photo stays")
    }

    func testThePlanIsCheckedAgainOnConfirm() async throws {
        let vm = try await model()
        mark(vm, ["a.jpg": .keep, "b.ARW": .reject, "c.jpg": .reject, "d.jpg": .reject])
        vm.requestTrashRejects(.allRejected)
        XCTAssertEqual(vm.pendingTrash?.photoCount, 3)
        mark(vm, ["b.ARW": .keep])
        await vm.confirmTrashRejects()
        XCTAssertEqual(trash.moved.map(\.lastPathComponent), ["c.jpg", "d.jpg"], "b is no longer a reject when confirming")
    }

    func testChineseConfirmText() throws {
        let zh = StatusStrings(bundle: try lprojBundle("zh-Hans"))
        let plan = TrashPlan(items: [TrashItem(photo: URL(fileURLWithPath: "/p/a.ARW"), sidecars: [URL(fileURLWithPath: "/p/a.xmp")])],
                             blocked: [(URL(fileURLWithPath: "/p/b.jpg"), .frozen(packageName: "T"))])
        XCTAssertEqual(zh.trashConfirmTitle(plan), "把 1 张淘汰照片（含同名 XMP 共 2 个文件）移入废纸篓？ 另有 1 张不移（其中 1 张被冻结）。")
        XCTAssertEqual(zh.text("Move Rejects to Trash…"), "淘汰照片移入废纸篓…")
    }
}
