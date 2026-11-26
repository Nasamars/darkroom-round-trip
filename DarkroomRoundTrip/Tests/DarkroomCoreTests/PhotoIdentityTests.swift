import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

/// Design review item 3: marks stay keyed by path (marks.json unchanged); after a folder is
/// moved or renamed, photos are recognized by content and their decisions carried over.
final class PhotoIdentityTests: XCTestCase {
    private var base: URL!
    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomIdentity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { removeTree(base) }

    func testQuickIdentityFollowsContentNotName() throws {
        let big = Data((0..<300_000).map { UInt8($0 % 251) })
        let a = base.appendingPathComponent("a.jpg"), b = base.appendingPathComponent("renamed.jpg")
        try big.write(to: a)
        try big.write(to: b)
        XCTAssertEqual(PhotoIdentity.quick(a), PhotoIdentity.quick(b))
        var changedEnd = big; changedEnd[changedEnd.count - 1] ^= 0xFF
        try changedEnd.write(to: b)
        XCTAssertNotEqual(PhotoIdentity.quick(a), PhotoIdentity.quick(b), "the end of the file counts")
        try Data("tiny".utf8).write(to: b)
        XCTAssertEqual(PhotoIdentity.quick(b)?.hasPrefix("4-"), true, "small files are read whole")
        XCTAssertNil(PhotoIdentity.quick(base.appendingPathComponent("missing.jpg")))
    }

    func testRelinkPlanOnlyMovesDecisionsOfPhotosThatAreGone() {
        let index = ["id-a": "/old/a.jpg", "id-b": "/old/b.jpg", "id-c": "/still/c.jpg", "id-d": "/old/d.jpg"]
        let moves = PhotoRelink.plan(
            current: [("/new/a.jpg", "id-a"), ("/new/b.jpg", "id-b"), ("/copy/c.jpg", "id-c"), ("/new/d.jpg", "id-d"), ("/new/e.jpg", "id-e")],
            known: ["/old/a.jpg", "/old/b.jpg", "/still/c.jpg", "/new/d.jpg"],
            index: index, exists: { $0.hasPrefix("/still") })
        XCTAssertEqual(moves, ["/old/a.jpg": "/new/a.jpg", "/old/b.jpg": "/new/b.jpg"],
                       "c is still at its old place (a copy); d already has its own decision; e is unknown")
    }
}

@MainActor
final class PhotoRelinkViewModelTests: XCTestCase {
    func testMarksAndNotesFollowARenamedFolderAndTheFrozenTaskStillSyncs() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomRelink-\(UUID().uuidString)", isDirectory: true)
        defer { removeTree(base) }
        let old = base.appendingPathComponent("2026-10-26", isDirectory: true)
        let tasks = base.appendingPathComponent("Tasks", isDirectory: true)
        for folder in [old, tasks] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for (name, byte) in [("a.jpg", 1), ("b.jpg", 2), ("c.jpg", 3)] {
            try Data(repeating: UInt8(byte), count: 1000 + byte).write(to: old.appendingPathComponent(name))
        }
        let appRoot = base.appendingPathComponent("AppSupport")
        func launch(_ folder: URL) async throws -> DarkroomViewModel {
            let vm = DarkroomViewModel(service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
                                       strings: StatusStrings(bundle: try lprojBundle("zh-Hans"), timeZone: utc),
                                       cullStore: CullStore(appRoot: appRoot),
                                       packageBuilder: TaskPackageBuilder(layout: RoundTripLayout(root: appRoot), clock: { verifiedAt }, timeZone: utc),
                                       freezeStore: TaskFreezeStore(appRoot: appRoot, clock: { verifiedAt }),
                                       requirementStore: PhotoRequirementStore(appRoot: appRoot, clock: { verifiedAt }),
                                       requirementSync: TaskRequirementSync(clock: { verifiedAt }, timeZone: utc),
                                       photoIndexStore: PhotoIndexStore(appRoot: appRoot, clock: { verifiedAt }), clock: { verifiedAt })
            vm.requirementSyncDelay = 0
            await vm.restoreSessions()
            await vm.open(folder: folder)
            await vm.waitForRelink()
            return vm
        }
        var vm = try await launch(old)
        for (index, mark) in [CullMark.keep, .alternate, .reject].enumerated() {
            vm.selection = vm.images[index]
            vm.setMark(mark)
        }
        vm.selection = vm.images[0]
        vm.setNote("保留晚霞")
        await vm.buildTaskPackages(in: tasks)
        let root = try XCTUnwrap(vm.lastPackage?.root)
        await vm.waitForPendingCullSaves()
        await vm.waitForPendingTaskStateSaves()

        let renamed = base.appendingPathComponent("西湖 2026-10-26", isDirectory: true)
        try FileManager.default.moveItem(at: old, to: renamed)
        vm = try await launch(renamed)
        XCTAssertEqual(vm.images.map { vm.mark(of: $0) }, [.keep, .alternate, .reject], "marks recognized by content")
        XCTAssertEqual(vm.requirement(of: vm.images[0]).note, "保留晚霞")
        XCTAssertEqual(vm.statusLines.info, "按文件内容认出 3 张搬过或改过名的照片，已带回它们的标记和想法。")
        XCTAssertTrue(vm.isFrozen(vm.images[0]), "the freeze follows too")
        XCTAssertFalse(vm.taskBuildCheck.canBuild, "no second task for the same keepers")

        vm.selection = vm.images[0]
        vm.setNote("保留晚霞，压暗天空")
        await vm.waitForPendingTaskStateSaves()
        XCTAssertNil(vm.freezeError)
        XCTAssertEqual(try TaskFile.read(in: root).photos[0].note, "保留晚霞，压暗天空", "matched in task.json by SHA-256")
        await vm.waitForPendingCullSaves()
        let saved = try CullStore(appRoot: appRoot).load()
        XCTAssertEqual(saved[CullKey.of(renamed.appendingPathComponent("a.jpg"))], .keep, "marks.json keeps its path keys")
        XCTAssertNil(saved[CullKey.of(old.appendingPathComponent("a.jpg"))])
    }
}
