import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

/// Design review, items 2 (the task folder is the truth for its freeze), 4 (the scope is
/// confirmed before a task is created), 5 (only kept photos are frozen), 7 (automatic scenery
/// is named before sharing).
final class DesignDecisionRuleTests: XCTestCase {
    private func record(_ marks: [String: CullMark], root: String = "/Tasks/T") -> TaskFreezeRecord {
        TaskFreezeRecord(taskID: "T1", seriesID: "T1", revision: 1, packageName: "T", taskRoot: root, frozenAt: verifiedAt,
                         scope: TaskScope(folderPath: "/p", day: nil), marks: marks)
    }

    func testOnlyKeptPhotosAreFrozen() {
        let records = [record(["/p/a.jpg": .keep, "/p/b.jpg": .alternate, "/p/c.jpg": .reject])]
        XCTAssertNotNil(TaskFreezeRules.lock(for: "/p/a.jpg", records: records, revising: nil))
        XCTAssertNil(TaskFreezeRules.lock(for: "/p/b.jpg", records: records, revising: nil))
        XCTAssertNil(TaskFreezeRules.lock(for: "/p/c.jpg", records: records, revising: nil))
        let check = TaskFreezeRules.check(scopeKeys: ["/p/a.jpg", "/p/b.jpg", "/p/c.jpg"],
                                          marks: ["/p/a.jpg": .keep, "/p/b.jpg": .keep, "/p/c.jpg": .reject],
                                          records: records, revising: nil)
        XCTAssertEqual(check.blockers, [.frozen(packageName: "T", count: 1)], "adding a keeper still needs a revision")
    }

    func testAutomaticSceneryIsCountedSeparately() throws {
        let output = ShareOutputCandidate(engine: .lightroom, version: 1, relativePath: "Lightroom/Export/v001/a.jpg")
        func item(_ name: String, _ scope: ShareScope, manual: Bool) -> TaskShareItem {
            TaskShareItem(packagedName: name, originalPath: "/p/\(name)", scope: scope, scopeIsManual: manual,
                          candidates: [output], outputs: [output], source: .defaultSingle)
        }
        let summary = TaskShareSummary(items: [item("a", .sceneryStillLife, manual: false), item("b", .sceneryStillLife, manual: true),
                                               item("c", .friends, manual: true), item("d", .pending, manual: false)])
        XCTAssertEqual(summary.photos, 3)
        XCTAssertEqual(summary.automaticScenery, 1)
        let zh = StatusStrings(bundle: try lprojBundle("zh-Hans"))
        XCTAssertEqual(zh.taskShareConfirmTitle(summary),
                       "生成分享包：3 张照片、3 个成片文件？ 其中 1 张只是因为没检测到人脸才按「风景」默认放行，请先检查。")
        XCTAssertFalse(zh.taskShareConfirmTitle(TaskShareSummary(items: [item("c", .friends, manual: true)])).contains("风景"))
    }

    func testScopeConfirmationText() throws {
        let zh = StatusStrings(bundle: try lprojBundle("zh-Hans"))
        XCTAssertEqual(zh.taskBuildConfirmTitle(TaskBuildConfirmation(scope: TaskScope(folderPath: "/Pictures/Trip", day: "2026-10-26"),
                                                                      scopeCount: 12, keepCount: 5, revision: nil)),
                       "建任务。 范围：文件夹 Trip，拍摄日 2026-10-26 · 共 12 张 · 5 张保留进任务。")
        XCTAssertEqual(zh.taskBuildConfirmTitle(TaskBuildConfirmation(scope: TaskScope(folderPath: "/Pictures/Trip", day: nil),
                                                                      scopeCount: 30, keepCount: 9, revision: 2)),
                       "建修订版 r02。 范围：文件夹 Trip，全部日期 · 共 30 张 · 9 张保留进任务。")
    }
}

@MainActor
final class DesignDecisionViewModelTests: XCTestCase {
    private var base: URL!
    private var models: [DarkroomViewModel] = []

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomDecisions-\(UUID().uuidString)", isDirectory: true)
        for folder in ["Pictures", "Tasks"] {
            try FileManager.default.createDirectory(at: base.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for name in ["a.jpg", "b.jpg", "c.jpg"] { try Data(name.utf8).write(to: base.appendingPathComponent("Pictures/\(name)")) }
    }

    override func tearDown() async throws {
        for vm in models { await vm.waitForPendingTaskStateSaves() }
        removeTree(base)
    }

    private func model(appData: String = "AppSupport") async throws -> DarkroomViewModel {
        let appRoot = base.appendingPathComponent(appData)
        let vm = DarkroomViewModel(service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
                                   strings: StatusStrings(bundle: try lprojBundle("zh-Hans"), timeZone: utc),
                                   cullStore: CullStore(appRoot: appRoot),
                                   packageBuilder: TaskPackageBuilder(layout: RoundTripLayout(root: appRoot), clock: { verifiedAt }, timeZone: utc),
                                   taskOpener: TaskOpener(clock: { verifiedAt }),
                                   freezeStore: TaskFreezeStore(appRoot: appRoot, clock: { verifiedAt }),
                                   requirementStore: PhotoRequirementStore(appRoot: appRoot, clock: { verifiedAt }),
                                   requirementSync: TaskRequirementSync(clock: { verifiedAt }, timeZone: utc), clock: { verifiedAt })
        vm.requirementSyncDelay = 0
        models.append(vm)
        await vm.restoreSessions()
        await vm.open(folder: base.appendingPathComponent("Pictures"))
        return vm
    }

    private func markAll(_ vm: DarkroomViewModel) {
        for (index, mark) in [CullMark.keep, .alternate, .reject].enumerated() {
            vm.selection = vm.images[index]
            vm.setMark(mark)
        }
    }

    func testTheScopeIsConfirmedBeforeTheFolderIsChosen() async throws {
        let vm = try await model()
        markAll(vm)
        XCTAssertTrue(vm.requestBuildTask())
        let pending = try XCTUnwrap(vm.pendingBuildConfirmation)
        XCTAssertEqual(pending.scope.day, nil)
        XCTAssertEqual([pending.scopeCount, pending.keepCount], [3, 1])
        vm.cancelBuildScope()
        XCTAssertNil(vm.pendingBuildConfirmation)
        XCTAssertFalse(vm.confirmBuildScope(), "nothing to confirm after cancelling")
        XCTAssertTrue(vm.requestBuildTask())
        XCTAssertTrue(vm.confirmBuildScope())
        XCTAssertTrue(vm.requestBuildTask())
        vm.dayFilter = "2026-10-27"
        XCTAssertFalse(vm.confirmBuildScope(), "the scope changed while the dialog was open")
    }

    func testAFreshAppDataFolderGetsTheFreezeBackWhenTheTaskIsOpened() async throws {
        let first = try await model()
        markAll(first)
        await first.buildTaskPackages(in: base.appendingPathComponent("Tasks"))
        let root = try XCTUnwrap(first.lastPackage?.root)
        XCTAssertTrue(first.isFrozen(first.images[0]))
        await first.waitForPendingTaskStateSaves()

        let other = try await model(appData: "OtherMac")
        XCTAssertFalse(other.isFrozen(other.images[0]), "nothing is known about the task yet")
        await other.openTask(at: root)
        XCTAssertTrue(other.isFrozen(other.images[0]), "task.json is the truth")
        XCTAssertFalse(other.isFrozen(other.images[1]), "only kept photos")
        await other.waitForPendingTaskStateSaves()
        XCTAssertEqual(try TaskFreezeStore(appRoot: base.appendingPathComponent("OtherMac")).load().records.map(\.taskID),
                       [try TaskFile.read(in: root).taskID], "and remembered")
    }

    func testAMovedTaskIsSyncedAtItsNewPlaceAfterOpeningIt() async throws {
        let vm = try await model()
        markAll(vm)
        await vm.buildTaskPackages(in: base.appendingPathComponent("Tasks"))
        let old = try XCTUnwrap(vm.lastPackage?.root)
        let moved = base.appendingPathComponent("Archive/\(old.lastPathComponent)", isDirectory: true)
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: old, to: moved)

        await vm.openTask(at: moved)
        XCTAssertEqual(vm.freezeRecords.first?.taskRoot, moved.standardizedFileURL.path)
        vm.selection = vm.images[0]
        vm.setNote("搬走以后改的")
        await vm.waitForPendingTaskStateSaves()
        XCTAssertNil(vm.freezeError)
        XCTAssertEqual(try TaskFile.read(in: moved).photos[0].note, "搬走以后改的")
    }
}
