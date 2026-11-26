import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

/// Step 32: presentation rules of the selection area. No mark, scope or file format changes.
final class SelectionPresentationTests: XCTestCase {
    func testSharpnessPercentRuleAndItsBoundaries() {
        XCTAssertEqual(SharpnessScale.percent(0), 0)
        XCTAssertEqual(SharpnessScale.percent(-0.01), 0)
        XCTAssertEqual(SharpnessScale.percent(.nan), 0)
        XCTAssertEqual(SharpnessScale.percent(.infinity), 0)
        XCTAssertEqual(SharpnessScale.percent(0.00005), 0, "below the floor clamps to 0")
        XCTAssertEqual(SharpnessScale.percent(SharpnessScale.floor), 0)
        XCTAssertEqual(SharpnessScale.percent(SharpnessScale.ceiling), 100)
        XCTAssertEqual(SharpnessScale.percent(0.5), 100, "above the ceiling clamps to 100")
        XCTAssertEqual(SharpnessScale.percent(0.00017), 9, "blurred fixture")
        XCTAssertEqual(SharpnessScale.percent(SuggestionThresholds.standard.minimumSharpness), 48, "the soft threshold")
        XCTAssertEqual(SharpnessScale.percent(0.025), 89, "sharp fixture")
        let values = stride(from: -4.0, through: -1.0, by: 0.1).map { SharpnessScale.percent(pow(10, $0)) }
        XCTAssertEqual(values, values.sorted(), "monotonic")
        XCTAssertEqual(StatusStrings(bundle: try! lprojBundle("zh-Hans")).sharpnessPercent(0.025), "89%")
    }

    func testContentCategoriesCountAndFilter() {
        let labels: [SceneLabel?] = [.landscape, .landscape, .people, .mixed, nil]
        XCTAssertEqual(ContentCategory.counts(labels: labels),
                       [.all: 5, .landscape: 2, .people: 1, .mixed: 1, .undetermined: 1])
        XCTAssertTrue(ContentCategory.undetermined.includes(nil))
        XCTAssertFalse(ContentCategory.people.includes(.mixed))
        XCTAssertEqual(StatusStrings(bundle: try! lprojBundle("zh-Hans")).categoryTitle(.undetermined), "未确定")
    }

    func testMarkBadgesForAllFourStates() {
        XCTAssertEqual([CullMark.keep, .alternate, .reject, nil].map(MarkTone.init), [.keep, .alternate, .reject, .undecided])
        XCTAssertEqual(MarkTone.undecided.symbolName, "circle")
        XCTAssertEqual(MarkTone.keep.symbolName, "checkmark.circle.fill")
        XCTAssertEqual(MarkTone.reject.symbolName, "xmark.circle.fill")
    }

    func testHeaderLinesAndStackCardTexts() throws {
        let zh = StatusStrings(bundle: try lprojBundle("zh-Hans"), timeZone: utc)
        let a = URL(fileURLWithPath: "/p/a.jpg"), b = URL(fileURLWithPath: "/p/b.jpg"), c = URL(fileURLWithPath: "/p/c.jpg")
        let marks: [String: CullMark] = [CullKey.of(a): .keep, CullKey.of(b): .reject]
        let photos = CullProgress(images: [a, b, c], marks: marks)
        XCTAssertEqual(zh.headerProgressLine(stacks: StackProgress(decidedStacks: 1, totalStacks: 2, ratedPhotos: 2, totalPhotos: 3),
                                             photos: photos), "已定 1/2 摞 · 已评 2/3 张")
        XCTAssertEqual(zh.headerProgressLine(stacks: nil, photos: photos), "已评 2/3 张")
        XCTAssertEqual(zh.fourStateLine(photos), "保留 1 · 备选 0 · 淘汰 1 · 未定 1")

        let stack = PhotoStack(id: "s", photos: [a, b, c], dayKeys: ["2026-10-26"], label: .people, earliest: verifiedAt)
        XCTAssertEqual(zh.stackCardTitle(stack), "人物 · 3 张")
        XCTAssertEqual(zh.stackCardTime(stack), "07:33")
        XCTAssertEqual(zh.stackCardStatus(stack, marks: marks), "已评 2/3")
        XCTAssertEqual(zh.stackCardStatus(stack, marks: marks.merging([CullKey.of(c): .alternate]) { $1 }), "已完成")
        let unknown = PhotoStack(id: "u", photos: [a], dayKeys: [], label: nil, earliest: .distantFuture)
        XCTAssertEqual(zh.stackCardTitle(unknown), "未确定 · 1 张")
        XCTAssertEqual(zh.stackCardTime(unknown), "")
    }

    func testRecentTaskPackagesAreExistingNewestFirstWithoutDuplicates() {
        func record(_ name: String, _ offset: TimeInterval) -> TaskFreezeRecord {
            TaskFreezeRecord(taskID: name, seriesID: name, revision: 1, packageName: name, taskRoot: "/Tasks/\(name)",
                             frozenAt: verifiedAt.addingTimeInterval(offset), scope: TaskScope(folderPath: "/p", day: nil), marks: [:])
        }
        let records = [record("Old", 0), record("New", 60), record("Gone", 120)]
        let extra = [RecentTaskPackage(root: URL(fileURLWithPath: "/Tasks/New", isDirectory: true), name: "New", createdAt: verifiedAt.addingTimeInterval(60)),
                     RecentTaskPackage(root: URL(fileURLWithPath: "/Elsewhere/Opened"), name: "Opened", createdAt: nil)]
        let list = RecentTaskPackage.list(records: records, extra: extra, isTask: { !$0.path.hasSuffix("Gone") })
        XCTAssertEqual(list.map(\.name), ["New", "Old", "Opened"], "moved-away task dropped, duplicate listed once")
        XCTAssertEqual(RecentTaskPackage.list(records: records, extra: [], isTask: { _ in true }, limit: 2).map(\.name), ["Gone", "New"])
    }
}

@MainActor
final class SelectionViewModelTests: XCTestCase {
    private struct LabelImporter: PhotoImporting {
        func importPhotos(_ urls: [URL]) -> ImportResult {
            let labels: [String: SceneLabel] = ["a.jpg": .landscape, "b.jpg": .people]
            let analyses = urls.map { url in
                PhotoAnalysis(url: url, capture: CaptureTime(date: verifiedAt, dayKey: "2026-10-26", source: .exifOriginal),
                              faceBoxes: [], label: labels[url.lastPathComponent], feature: nil)
            }
            return ImportResult(days: PhotoGrouping.build(analyses), analyses: Dictionary(uniqueKeysWithValues: analyses.map { ($0.url, $0) }))
        }
    }

    private var base: URL!
    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomSelection-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("Pictures"), withIntermediateDirectories: true)
        for name in ["a.jpg", "b.jpg", "c.jpg"] { try Data(name.utf8).write(to: base.appendingPathComponent("Pictures/\(name)")) }
    }
    override func tearDownWithError() throws { removeTree(base) }

    private func model() async throws -> DarkroomViewModel {
        let appRoot = base.appendingPathComponent("AppSupport")
        let vm = DarkroomViewModel(service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
                                   strings: StatusStrings(bundle: try lprojBundle("zh-Hans"), timeZone: utc),
                                   importer: LabelImporter(),
                                   packageBuilder: TaskPackageBuilder(layout: RoundTripLayout(root: appRoot), clock: { verifiedAt }, timeZone: utc),
                                   freezeStore: TaskFreezeStore(appRoot: appRoot, clock: { verifiedAt }))
        await vm.open(folder: base.appendingPathComponent("Pictures"))
        await vm.waitForImport()
        return vm
    }

    func testCategoryFilterNarrowsPhotosAndStacksButNotTheTaskScope() async throws {
        let vm = try await model()
        XCTAssertEqual(vm.categoryCounts[.all], 3)
        XCTAssertEqual(vm.categoryCounts[.undetermined], 1)
        vm.contentCategory = .people
        XCTAssertEqual(vm.visibleImages.map(\.lastPathComponent), ["b.jpg"])
        XCTAssertEqual(vm.visibleStacks.flatMap(\.photos).map(\.lastPathComponent), ["b.jpg"])
        XCTAssertEqual(vm.selection?.lastPathComponent, "b.jpg", "selection moves into the category")
        XCTAssertEqual(vm.scopeImages.count, 3, "a view filter, not the task scope")
        vm.contentCategory = .undetermined
        XCTAssertEqual(vm.visibleImages.map(\.lastPathComponent), ["c.jpg"])
    }

    func testBuildTaskWarningsAppearOnlyWhenAskingAndNoticesGoToTheStatusBar() async throws {
        let vm = try await model()
        XCTAssertNil(vm.errorMessage, "nothing about tasks while culling")
        XCTAssertFalse(vm.requestBuildTask())
        XCTAssertEqual(vm.errorMessage, "无法建任务：还有 3 张照片未决定，请先全部决定。没有保留的照片，至少保留一张。")
        vm.errorMessage = nil
        for (index, mark) in [CullMark.keep, .reject, .alternate].enumerated() {
            vm.selection = vm.images[index]
            vm.setMark(mark)
        }
        XCTAssertTrue(vm.requestBuildTask())
        XCTAssertNil(vm.errorMessage)

        vm.selection = vm.images[0]
        vm.copyFinalRequirement()
        XCTAssertNil(vm.statusLines.info, "no clipboard wired: nothing copied")
        vm.finishStackAndAdvance()
        vm.openStack(vm.stacks[0].id)
        vm.finishStackAndAdvance()
        XCTAssertEqual(vm.statusLines.info, "所有摞都已定。", "notices are shown in the status bar")
    }

    func testRecentPackagesIncludeABuiltTask() async throws {
        let vm = try await model()
        for (index, mark) in [CullMark.keep, .reject, .alternate].enumerated() {
            vm.selection = vm.images[index]
            vm.setMark(mark)
        }
        let tasks = base.appendingPathComponent("Tasks", isDirectory: true)
        try FileManager.default.createDirectory(at: tasks, withIntermediateDirectories: true)
        await vm.buildTaskPackages(in: tasks)
        let root = try XCTUnwrap(vm.lastPackage?.root)
        XCTAssertEqual(vm.recentTaskPackages.map { $0.root.standardizedFileURL.path }, [root.standardizedFileURL.path])
        XCTAssertFalse(vm.isShowingReviewLauncher)
        await vm.waitForPendingTaskStateSaves()
    }
}
