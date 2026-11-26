import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

/// Fixes from the design review: write-through after a pause (item 8), notices that clear
/// themselves (item 11), localized toolbar texts (item 12).
private final class CountingSync: TaskRequirementSyncing, @unchecked Sendable {
    private let lock = NSLock()
    private let real = TaskRequirementSync(clock: { verifiedAt }, timeZone: utc)
    private(set) var notes: [String?] = []
    func update(taskRoot: URL, persistencePath: String, requirement: FinalRequirement) throws -> TaskRequirementSyncResult {
        lock.withLock { notes.append(requirement.note) }
        return try real.update(taskRoot: taskRoot, persistencePath: persistencePath, requirement: requirement)
    }
}

@MainActor
final class ReviewFixesTests: XCTestCase {
    private var base: URL!
    private var models: [DarkroomViewModel] = []

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomFixes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("Pictures"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("Tasks"), withIntermediateDirectories: true)
        for name in ["a.jpg", "b.jpg"] { try Data(name.utf8).write(to: base.appendingPathComponent("Pictures/\(name)")) }
    }

    override func tearDown() async throws {
        for vm in models { await vm.waitForPendingTaskStateSaves() }
        removeTree(base)
    }

    private func frozenModel(_ sync: CountingSync) async throws -> (DarkroomViewModel, URL) {
        let appRoot = base.appendingPathComponent("AppSupport")
        let vm = DarkroomViewModel(service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
                                   strings: StatusStrings(bundle: try lprojBundle("zh-Hans"), timeZone: utc),
                                   packageBuilder: TaskPackageBuilder(layout: RoundTripLayout(root: appRoot), clock: { verifiedAt }, timeZone: utc),
                                   freezeStore: TaskFreezeStore(appRoot: appRoot, clock: { verifiedAt }),
                                   requirementStore: PhotoRequirementStore(appRoot: appRoot, clock: { verifiedAt }),
                                   requirementSync: sync, clock: { verifiedAt })
        models.append(vm)
        await vm.open(folder: base.appendingPathComponent("Pictures"))
        for (index, mark) in [CullMark.keep, .reject].enumerated() {
            vm.selection = vm.images[index]
            vm.setMark(mark)
        }
        await vm.buildTaskPackages(in: base.appendingPathComponent("Tasks"))
        return (vm, try XCTUnwrap(vm.lastPackage?.root))
    }

    func testTypingAfterFreezingWritesTheTaskOnceAfterAPause() async throws {
        let sync = CountingSync()
        let (vm, root) = try await frozenModel(sync)
        vm.requirementSyncDelay = 0.2
        vm.selection = vm.images[0]
        for typed in ["天", "天空", "天空压暗"] { vm.setNote(typed) }
        XCTAssertEqual(sync.notes, [], "no write per keystroke")
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(sync.notes, ["天空压暗"], "one write, with the latest text")
        XCTAssertEqual(try TaskFile.read(in: root).photos[0].note, "天空压暗")
        XCTAssertEqual(vm.requirement(of: vm.images[0]).note, "天空压暗", "the app's own copy is saved at once")
    }

    func testWaitingOrQuittingFlushesAQueuedWriteImmediately() async throws {
        let sync = CountingSync()
        let (vm, root) = try await frozenModel(sync)
        vm.requirementSyncDelay = 60
        vm.selection = vm.images[0]
        vm.setNote("保留蓝调")
        await vm.waitForPendingTaskStateSaves()
        XCTAssertEqual(sync.notes, ["保留蓝调"])
        XCTAssertEqual(try TaskFile.read(in: root).photos[0].note, "保留蓝调")
    }

    func testTemporaryNoticesClearThemselvesAndErrorsStay() async throws {
        let (vm, _) = try await frozenModel(CountingSync())
        vm.noticeLifetime = 0.1
        vm.selection = vm.images[0]
        vm.setMark(.alternate)
        vm.errorMessage = "kept"
        XCTAssertNotNil(vm.freezeNotice, "refused change of a frozen photo is announced")
        XCTAssertNotNil(vm.statusLines.info)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertNil(vm.freezeNotice, "gone after its lifetime")
        XCTAssertNil(vm.statusLines.info)
        XCTAssertEqual(vm.errorMessage, "kept", "errors are not cleared by the timer")
    }

    func testToolbarTextsAreTranslated() throws {
        let zh = StatusStrings(bundle: try lprojBundle("zh-Hans"))
        XCTAssertEqual(["Open Folder", "Edit a Copy", "Editor", "OK"].map(zh.text), ["打开文件夹", "编辑副本", "编辑器", "好"])
    }
}
