import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

private func photo(_ name: String) -> URL { URL(fileURLWithPath: "/p/\(name)") }

private func analysis(_ name: String, sharpness: Double?, day: String = "2026-07-14", minute: Int = 0,
                      label: SceneLabel? = .landscape) -> PhotoAnalysis {
    PhotoAnalysis(url: photo(name),
                  capture: CaptureTime(date: verifiedAt.addingTimeInterval(Double(minute) * 60), dayKey: day, source: .exifOriginal),
                  faceBoxes: [], label: label, feature: nil,
                  metrics: sharpness.map { PhotoMetrics(sharpness: $0, highlightClipping: 0, horizonTilt: nil) })
}

private func index(_ list: [PhotoAnalysis]) -> [URL: PhotoAnalysis] {
    Dictionary(uniqueKeysWithValues: list.map { ($0.url, $0) })
}

// MARK: - StackSet (pure)

final class StackSetTests: XCTestCase {
    func testBuildsFromGroupsAndAddsMissingPhotosAsSingles() {
        let set = StackSet(groups: [[photo("a"), photo("b")], [photo("c")], [photo("a")]], allPhotos: [photo("d"), photo("b")])
        XCTAssertEqual(set.entries.map(\.id), ["stack-1", "stack-2", "stack-3"])
        XCTAssertEqual(set.entries.map(\.members), [[photo("a"), photo("b")], [photo("c")], [photo("d")]],
                       "a photo is in exactly one stack")
        XCTAssertEqual(set.stackID(containing: photo("d")), "stack-3")
    }

    func testSplitKeepsTheOldIDAndGivesTheNewStackANewOne() {
        var set = StackSet(groups: [[photo("a"), photo("b"), photo("c")]])
        XCTAssertEqual(set.split(photo("b")), "stack-2")
        XCTAssertEqual(set.entry("stack-1")?.members, [photo("a"), photo("c")])
        XCTAssertEqual(set.entry("stack-2")?.members, [photo("b")])
        XCTAssertNil(set.split(photo("b")), "a single photo is already its own stack")
        XCTAssertNil(set.split(photo("zz")))

        set.splitAll("stack-1")
        XCTAssertEqual(set.entries.map(\.members), [[photo("a")], [photo("b")], [photo("c")]])
    }

    func testMergeIntoTheFirstListedStack() {
        var set = StackSet(groups: [[photo("a")], [photo("b"), photo("c")], [photo("d")]])
        XCTAssertEqual(set.merge(["stack-2", "stack-1", "stack-3", "nope"]), "stack-2")
        XCTAssertEqual(set.entries.map(\.id), ["stack-2"])
        XCTAssertEqual(Set(set.entries[0].members), Set(["a", "b", "c", "d"].map(photo)))
        XCTAssertNil(set.merge(["stack-2"]), "merging needs two stacks")
        XCTAssertNil(set.merge(["stack-2", "gone"]))
    }
}

// MARK: - Ordering, picking, progress, filters (pure)

final class PhotoStackingTests: XCTestCase {
    func testSharpestFirstIsTheCoverAndUnmeasuredGoLast() {
        let analyses = index([analysis("a", sharpness: 0.01), analysis("b", sharpness: 0.03), analysis("c", sharpness: nil),
                              analysis("d", sharpness: 0.03)])
        let stacks = PhotoStacking.stacks(StackSet(groups: [["a", "b", "c", "d"].map(photo)]), analyses: analyses)
        XCTAssertEqual(stacks[0].photos.map(\.lastPathComponent), ["b", "d", "a", "c"], "ties by name, no metrics last")
        XCTAssertEqual(stacks[0].cover, photo("b"))
        XCTAssertEqual(stacks[0].count, 4)
    }

    func testStacksOrderedByTimeWithDaysAndMajorityLabel() {
        let analyses = index([
            analysis("late", sharpness: 0.1, minute: 30, label: .people),
            analysis("early1", sharpness: 0.1, minute: 1, label: .people),
            analysis("early2", sharpness: 0.2, day: "2026-07-15", minute: 2, label: .landscape),
            analysis("early3", sharpness: 0.3, minute: 3, label: .landscape)
        ])
        let stacks = PhotoStacking.stacks(StackSet(groups: [[photo("late")], ["early1", "early2", "early3"].map(photo)]), analyses: analyses)
        XCTAssertEqual(stacks.map(\.cover.lastPathComponent), ["early3", "late"])
        XCTAssertEqual(stacks[0].dayKeys, ["2026-07-14", "2026-07-15"])
        XCTAssertEqual(stacks[0].label, .landscape)
    }

    func testPickKeepsItMakesUndecidedOthersAlternateAndNeverOverwritesMarks() {
        let stack = PhotoStacking.stacks(StackSet(groups: [["a", "b", "c", "d"].map(photo)]),
                                         analyses: index(["a", "b", "c", "d"].map { analysis($0, sharpness: 0.1) }))[0]
        let before: [String: CullMark] = [CullKey.of(photo("c")): .reject, CullKey.of(photo("d")): .keep,
                                          CullKey.of(photo("other")): .keep]
        let after = PhotoStacking.pick(photo("b"), in: stack, marks: before)

        XCTAssertEqual(after[CullKey.of(photo("b"))], .keep)
        XCTAssertEqual(after[CullKey.of(photo("a"))], .alternate)
        XCTAssertEqual(after[CullKey.of(photo("d"))], .keep, "step 28: an earlier keep in the same stack stays (several keepers)")
        XCTAssertEqual(after[CullKey.of(photo("c"))], .reject, "existing rejects are not lost")
        XCTAssertEqual(after[CullKey.of(photo("other"))], .keep, "other stacks are untouched")
        XCTAssertFalse(after.values.contains(.reject) && after.filter { $0.value == .reject }.count > 1)
        XCTAssertEqual(PhotoStacking.pick(photo("zz"), in: stack, marks: before), before)
    }

    func testProgressCountsStacksFirstAndPhotosSecond() {
        let analyses = index(["a", "b", "c", "d"].map { analysis($0, sharpness: 0.1) })
        let stacks = PhotoStacking.stacks(StackSet(groups: [[photo("a"), photo("b")], [photo("c")], [photo("d")]]), analyses: analyses)
        let marks: [String: CullMark] = [CullKey.of(photo("a")): .keep, CullKey.of(photo("b")): .alternate,
                                         CullKey.of(photo("d")): .reject]
        XCTAssertEqual(PhotoStacking.progress(stacks, marks: marks),
                       StackProgress(decidedStacks: 2, totalStacks: 3, ratedPhotos: 3, totalPhotos: 4))
        XCTAssertEqual(PhotoStacking.nextUndecided(after: nil, in: stacks, marks: marks)?.cover, photo("c"))
        XCTAssertNil(PhotoStacking.nextUndecided(after: nil, in: stacks,
                                                 marks: marks.merging([CullKey.of(photo("c")): .keep]) { $1 }))
        XCTAssertEqual(StatusStrings(bundle: try! lprojBundle("zh-Hans")).stackProgressLine(PhotoStacking.progress(stacks, marks: marks)),
                       "已定 2/3 摞 · 已评 3/4 张")
    }

    func testDaySceneAndCullAreFilters() {
        let analyses = index([analysis("a", sharpness: 0.1, label: .people), analysis("b", sharpness: 0.1, day: "2026-07-15"),
                              analysis("c", sharpness: 0.1)])
        let stacks = PhotoStacking.stacks(StackSet(groups: [[photo("a")], [photo("b")], [photo("c")]]), analyses: analyses)
        let marks: [String: CullMark] = [CullKey.of(photo("c")): .keep]
        func names(_ day: String?, _ scene: SceneLabel?, _ cull: CullFilter) -> [String] {
            PhotoStacking.visible(stacks, day: day, scene: scene, cull: cull, marks: marks).map(\.cover.lastPathComponent)
        }
        XCTAssertEqual(names(nil, nil, .all), ["a", "b", "c"])
        XCTAssertEqual(names("2026-07-14", nil, .all), ["a", "c"])
        XCTAssertEqual(names(nil, .people, .all), ["a"])
        XCTAssertEqual(names(nil, .landscape, .undecided), ["b"])
        XCTAssertEqual(names("2026-07-15", .people, .all), [])
    }
}

// MARK: - View model

private struct FixedImporter: PhotoImporting {
    let result: ImportResult
    func importPhotos(_ urls: [URL]) -> ImportResult { result }
}

@MainActor
final class StackViewModelTests: XCTestCase {
    private var base: URL!
    private var folder: URL!
    private var store: CullStore!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomStacks-\(UUID().uuidString)", isDirectory: true)
        folder = base.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["a.jpg", "b.jpg", "c.jpg", "d.jpg", "e.jpg"] { try Data(name.utf8).write(to: folder.appendingPathComponent(name)) }
        store = CullStore(appRoot: base.appendingPathComponent("AppSupport", isDirectory: true))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    private func url(_ name: String) -> URL { folder.appendingPathComponent(name).standardizedFileURL }

    /// Burst a/b/c (b sharpest) at 09:00, d alone at 10:00 (people), e alone on the next day.
    private func importResult() -> ImportResult {
        func a(_ name: String, _ sharpness: Double, _ minute: Int, _ day: String = "2026-07-14", _ label: SceneLabel = .landscape) -> PhotoAnalysis {
            PhotoAnalysis(url: url(name), capture: CaptureTime(date: verifiedAt.addingTimeInterval(Double(minute) * 60), dayKey: day,
                                                                source: .exifOriginal),
                          faceBoxes: [], label: label, feature: nil,
                          metrics: PhotoMetrics(sharpness: sharpness, highlightClipping: 0, horizonTilt: nil))
        }
        let list = [a("a.jpg", 0.01, 0), a("b.jpg", 0.05, 1), a("c.jpg", 0.02, 2), a("d.jpg", 0.03, 60, "2026-07-14", .people),
                    a("e.jpg", 0.04, 24 * 60, "2026-07-15")]
        return ImportResult(days: [
            ImportedDay(dayKey: "2026-07-14", groups: [
                SimilarGroup(id: "2026-07-14#1", photos: [url("a.jpg"), url("b.jpg"), url("c.jpg")], label: .landscape),
                SimilarGroup(id: "2026-07-14#2", photos: [url("d.jpg")], label: .people)
            ]),
            ImportedDay(dayKey: "2026-07-15", groups: [SimilarGroup(id: "2026-07-15#1", photos: [url("e.jpg")], label: .landscape)])
        ], analyses: Dictionary(uniqueKeysWithValues: list.map { ($0.url, $0) }))
    }

    private func launch() async throws -> DarkroomViewModel {
        let vm = DarkroomViewModel(service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
                                   strings: StatusStrings(bundle: try lprojBundle("en"), timeZone: utc),
                                   recovery: SessionRecoveryService(layout: RoundTripLayout(root: base.appendingPathComponent("AppSupport"))),
                                   cullStore: store, importer: FixedImporter(result: importResult()))
        await vm.restoreSessions()
        await vm.open(folder: folder)
        await vm.waitForImport()
        return vm
    }

    func testStacksAreTheFirstScreenWithSharpestCovers() async throws {
        let vm = try await launch()
        XCTAssertEqual(vm.browseMode, .stacks)
        XCTAssertEqual(vm.stacks.map(\.cover.lastPathComponent), ["b.jpg", "d.jpg", "e.jpg"],
                       "ordered by capture time; the burst's cover is its sharpest photo")
        XCTAssertEqual(vm.stacks[0].photos.map(\.lastPathComponent), ["b.jpg", "c.jpg", "a.jpg"])
        XCTAssertEqual(vm.strings.stackProgressLine(vm.stackProgress), "Stacks decided 0/3 · photos rated 0/5")
        XCTAssertEqual(vm.availableDays, ["2026-07-14", "2026-07-15"])
    }

    // MARK: Step 28: several keepers, re-picking, no automatic jump

    func testSeveralPhotosOfOneStackCanBeKeptAndThePickStaysOnTheStack() async throws {
        let vm = try await launch()
        let burst = try XCTUnwrap(vm.stacks.first { $0.count == 3 })
        vm.openStack(burst.id)
        vm.pick(url("b.jpg"))
        XCTAssertEqual(vm.openStackID, burst.id, "no jump after the first pick")
        XCTAssertEqual(["a.jpg", "b.jpg", "c.jpg"].map { vm.mark(of: url($0)) }, [.alternate, .keep, .alternate])
        vm.pick(url("c.jpg"))
        XCTAssertEqual(vm.openStackID, burst.id, "no jump after the second pick")
        XCTAssertEqual(["a.jpg", "b.jpg", "c.jpg"].map { vm.mark(of: url($0)) }, [.alternate, .keep, .keep], "two keepers")
        XCTAssertEqual(vm.selection, url("c.jpg"))
    }

    func testRepickingChangesOnlyThePhotoThatWasClicked() async throws {
        let vm = try await launch()
        let burst = try XCTUnwrap(vm.stacks.first { $0.count == 3 })
        vm.openStack(burst.id)
        vm.pick(url("b.jpg"))
        vm.pick(url("c.jpg"))
        vm.markInStack(url("b.jpg"), .alternate)
        XCTAssertEqual(["a.jpg", "b.jpg", "c.jpg"].map { vm.mark(of: url($0)) }, [.alternate, .alternate, .keep])
        vm.markInStack(url("c.jpg"), nil)
        XCTAssertEqual(["a.jpg", "b.jpg", "c.jpg"].map { vm.mark(of: url($0)) }, [.alternate, .alternate, nil])
        XCTAssertEqual(vm.openStackID, burst.id, "re-picking never leaves the stack")
        vm.pick(url("a.jpg"))
        XCTAssertEqual(["a.jpg", "b.jpg", "c.jpg"].map { vm.mark(of: url($0)) }, [.keep, .alternate, nil],
                       "a photo set back to undecided by hand is not auto-filled")
        XCTAssertEqual(vm.openStackID, burst.id)
    }

    func testTheAutomaticAlternateNeverOverwritesHandMarks() async throws {
        let vm = try await launch()
        let burst = try XCTUnwrap(vm.stacks.first { $0.count == 3 })
        vm.openStack(burst.id)
        vm.markInStack(url("a.jpg"), .reject)
        vm.markInStack(url("c.jpg"), .keep)
        vm.pick(url("b.jpg"))
        XCTAssertEqual(["a.jpg", "b.jpg", "c.jpg"].map { vm.mark(of: url($0)) }, [.reject, .keep, .keep])

        let pure = PhotoStacking.pick(url("a.jpg"), in: burst, marks: [:], manual: [CullKey.of(url("c.jpg"))])
        XCTAssertEqual(pure[CullKey.of(url("b.jpg"))], .alternate, "untouched and undecided → alternate")
        XCTAssertNil(pure[CullKey.of(url("c.jpg"))], "touched by hand → left alone")
    }

    func testOnlyFinishStackAdvancesAndProgressStaysPerStack() async throws {
        let vm = try await launch()
        let order = vm.visibleStacks.map(\.id)
        let burst = try XCTUnwrap(vm.stacks.first { $0.count == 3 })
        XCTAssertEqual(order.first, burst.id)
        vm.openStack(burst.id)
        vm.pick(url("b.jpg"))
        XCTAssertFalse(vm.isDecided(try XCTUnwrap(vm.openStack)), "design review item 6: automatic alternates not looked at yet")
        XCTAssertEqual(vm.openStackID, burst.id, "decided, but still here until the user finishes")
        XCTAssertEqual(vm.strings.stackProgressLine(vm.stackProgress), "Stacks decided 0/3 · photos rated 3/5")

        vm.finishStackAndAdvance()
        XCTAssertTrue(vm.isDecided(try XCTUnwrap(vm.stacks.first { $0.id == burst.id })), "finishing counts as looking")
        XCTAssertEqual(vm.strings.stackProgressLine(vm.stackProgress), "Stacks decided 1/3 · photos rated 3/5")
        XCTAssertEqual(vm.openStackID, order[1], "next undecided stack")
        XCTAssertEqual(vm.selection, vm.openStack?.cover)
        vm.finishStackAndAdvance()
        XCTAssertEqual(vm.openStackID, order[2], "an undecided stack can be skipped by finishing it")
        vm.pick(try XCTUnwrap(vm.openStack?.cover))
        vm.finishStackAndAdvance()
        XCTAssertEqual(vm.openStackID, order[1], "wraps to the stack that is still undecided")
        vm.pick(try XCTUnwrap(vm.openStack?.cover))
        vm.finishStackAndAdvance()
        XCTAssertNil(vm.openStackID, "all decided: back to the overview")
        XCTAssertEqual(vm.stackNotice, "Every stack is decided.")
        XCTAssertEqual(vm.strings.stackProgressLine(vm.stackProgress), "Stacks decided 3/3 · photos rated 5/5")
        XCTAssertEqual(StatusStrings(bundle: try lprojBundle("zh-Hans")).text("Finish stack, next"), "本摞完成，下一摞")
    }

    func testMarksFromAnEarlierRunAreKeptAndTheFileFormatIsUnchanged() async throws {
        try store.save([CullKey.of(url("a.jpg")): .keep, CullKey.of(url("c.jpg")): .reject])
        let vm = try await launch()
        let burst = try XCTUnwrap(vm.stacks.first { $0.count == 3 })
        vm.openStack(burst.id)
        vm.pick(url("b.jpg"))
        XCTAssertEqual(["a.jpg", "b.jpg", "c.jpg"].map { vm.mark(of: url($0)) }, [.keep, .keep, .reject], "saved marks are never overwritten")
        await vm.waitForPendingCullSaves()
        XCTAssertEqual(try store.load(), [CullKey.of(url("a.jpg")): .keep, CullKey.of(url("b.jpg")): .keep,
                                          CullKey.of(url("c.jpg")): .reject])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [String: Any])
        XCTAssertEqual(object.keys.sorted(), ["marks", "schemaVersion"])
        XCTAssertEqual(object["schemaVersion"] as? Int, 2)
    }

    func testPickingInAStackWritesFourStateMarksAndStays() async throws {
        let vm = try await launch()
        let burst = try XCTUnwrap(vm.stacks.first { $0.count == 3 })
        vm.openStack(burst.id)
        XCTAssertEqual(vm.selection, url("b.jpg"), "opening shows the cover")

        vm.pick(url("c.jpg"))

        XCTAssertEqual(["a.jpg", "b.jpg", "c.jpg"].map { vm.mark(of: url($0)) }, [.alternate, .alternate, .keep])
        XCTAssertFalse(vm.marks.values.contains(.reject), "picking never rejects")
        XCTAssertEqual(vm.openStackID, burst.id, "step 28: picking stays on the stack")
        XCTAssertEqual(vm.strings.stackProgressLine(vm.stackProgress), "Stacks decided 0/3 · photos rated 3/5", "design review item 6: automatic alternates wait for a look")
        XCTAssertEqual(vm.strings.progressLine(vm.cullProgress),
                       "Rated 3/5 · keep 1 · alternate 2 · reject 0 · undecided 2", "photo counts as the second measure")

        await vm.waitForPendingCullSaves()
        XCTAssertEqual(try store.load(), [CullKey.of(url("a.jpg")): .alternate, CullKey.of(url("b.jpg")): .alternate,
                                          CullKey.of(url("c.jpg")): .keep])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [String: Any])
        XCTAssertEqual(object.keys.sorted(), ["marks", "schemaVersion"], "file format unchanged")
        XCTAssertEqual(object["schemaVersion"] as? Int, 2)
    }

    func testExistingMarksAreKeptAndShowAsDecidedStacks() async throws {
        try store.save([CullKey.of(url("d.jpg")): .reject, CullKey.of(url("a.jpg")): .keep])
        let vm = try await launch()
        XCTAssertEqual(vm.mark(of: url("d.jpg")), .reject)
        XCTAssertEqual(vm.mark(of: url("a.jpg")), .keep)
        XCTAssertEqual(vm.stackProgress, StackProgress(decidedStacks: 1, totalStacks: 3, ratedPhotos: 2, totalPhotos: 5),
                       "d's stack is decided; the burst is not (b, c undecided)")
    }

    func testSplitAndMerge() async throws {
        let vm = try await launch()
        let burst = try XCTUnwrap(vm.stacks.first { $0.count == 3 })
        vm.openStack(burst.id)
        vm.selection = url("a.jpg")
        vm.splitSelectedOut()
        XCTAssertEqual(vm.openStack?.photos.map(\.lastPathComponent), ["b.jpg", "c.jpg"])
        XCTAssertEqual(vm.selection, url("b.jpg"))
        XCTAssertEqual(vm.stacks.count, 4, "the split photo is its own stack")

        vm.closeStack()
        let single = try XCTUnwrap(vm.stacks.first { $0.cover == url("a.jpg") }).id
        let people = try XCTUnwrap(vm.stacks.first { $0.cover == url("d.jpg") }).id
        vm.toggleStackSelection(single)
        vm.toggleStackSelection(people)
        vm.mergeSelectedStacks()
        XCTAssertEqual(vm.stacks.count, 3)
        XCTAssertEqual(vm.stacks.first { $0.photos.contains(url("a.jpg")) }?.photos.map(\.lastPathComponent), ["d.jpg", "a.jpg"],
                       "merged stack re-sorts by sharpness")
        XCTAssertTrue(vm.selectedStackIDs.isEmpty)

        let merged = try XCTUnwrap(vm.stacks.first { $0.count == 2 && $0.photos.contains(url("d.jpg")) })
        vm.openStack(merged.id)
        vm.splitOpenStack()
        XCTAssertEqual(vm.stacks.count, 4)
        XCTAssertNil(vm.openStackID)
    }

    func testDayAndSceneFilterTheStacks() async throws {
        let vm = try await launch()
        vm.dayFilter = "2026-07-15"
        XCTAssertEqual(vm.visibleStacks.map(\.cover.lastPathComponent), ["e.jpg"])
        vm.dayFilter = nil
        vm.sceneFilter = .people
        XCTAssertEqual(vm.visibleStacks.map(\.cover.lastPathComponent), ["d.jpg"])
        XCTAssertEqual(vm.strings.sceneFilterTitle(nil), "All scenes")
    }
}

// MARK: - Real Vision import → stacks

final class StackIntegrationTests: XCTestCase {
    func testRealImportStacksBurstsAndUsesTheSharpestAsCover() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomStacksReal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let plan: [(String, ImportFixtures.Scene, String)] = [
            ("IMG_0001.jpg", .meadow(variant: 0), "2026:07:14 09:00:00"),
            ("IMG_0002.jpg", .meadow(variant: 1), "2026:07:14 09:00:04"),
            ("IMG_0003.jpg", .meadow(variant: 2), "2026:07:14 09:00:09"),
            ("IMG_0004.jpg", .checkerboard(variant: 0), "2026:07:14 11:30:00"),
            ("IMG_0005.jpg", .checkerboard(variant: 1), "2026:07:14 11:30:02"),
            ("IMG_0006.jpg", .stripes, "2026:07:15 08:00:00")
        ]
        for (name, scene, date) in plan { try ImportFixtures.write(scene, to: folder.appendingPathComponent(name), exifDate: date) }
        let urls = try ImageFolder.list(folder)

        let result = PhotoImporter(analyzer: VisionPhotoAnalyzer(timeZone: TimeZone(identifier: "Asia/Shanghai")!)).importPhotos(urls)
        let stacks = PhotoStacking.stacks(StackSet(importResult: result, allPhotos: urls), analyses: result.analyses)

        XCTAssertEqual(stacks.map { Set($0.photos.map(\.lastPathComponent)) },
                       [["IMG_0001.jpg", "IMG_0002.jpg", "IMG_0003.jpg"], ["IMG_0004.jpg", "IMG_0005.jpg"], ["IMG_0006.jpg"]],
                       "same scene merges into one stack; a different scene and another day stay apart")
        for stack in stacks {
            let sharpness = stack.photos.map { result.analyses[$0]?.metrics?.sharpness ?? -1 }
            XCTAssertEqual(sharpness, sharpness.sorted(by: >), "members sharpest first")
            XCTAssertEqual(stack.cover, stack.photos.max { (result.analyses[$0]?.metrics?.sharpness ?? -1) < (result.analyses[$1]?.metrics?.sharpness ?? -1) })
        }
    }
}
