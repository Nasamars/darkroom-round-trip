import CoreGraphics
import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

private let skin = "均匀肤色：统一脸部、颈部和手部的色调，去掉局部偏红偏黄，保持自然肤色"
private let smoothing = "轻度磨皮：只柔化瑕疵和细纹，保留毛孔与皮肤纹理，保持自然肤色，不要磨平"

private func metrics(clip: Double = 0.001, tilt: Double? = 0.4, sharp: Double = 0.03) -> PhotoMetrics {
    PhotoMetrics(sharpness: sharp, highlightClipping: clip, horizonTilt: tilt)
}

private func kinds(_ suggestions: [RequirementSuggestion]) -> [RequirementSuggestionKind] { suggestions.map(\.kind) }

// MARK: - Rules

final class RequirementRulesTests: XCTestCase {
    func testInstructionsAreTickedByDefaultAndStatusNotesAreNot() {
        let fine = RequirementSuggestionRules.suggestions(label: .landscape, hasFaces: false, metrics: metrics())
        XCTAssertEqual(kinds(fine), [.highlightsFine, .horizonLevel])
        XCTAssertEqual(fine.map(\.text), ["高光基本正常（约 0.1% 像素溢出）", "水平基本正常（倾斜 0.4°）"])
        XCTAssertEqual(fine.map(\.isCheckedByDefault), [false, false], "\"horizon is fine\" is not an instruction")
        XCTAssertEqual(FinalRequirement.resolve(label: .landscape, suggestions: fine, requirement: PhotoRequirement()).suggestions, [])

        let work = RequirementSuggestionRules.suggestions(label: .people, hasFaces: true, metrics: metrics(clip: 0.05, tilt: 3, sharp: 0.001))
        XCTAssertEqual(kinds(work), [.evenSkinTone, .gentleSkinSmoothing, .recoverHighlights, .straighten, .looksSoft])
        XCTAssertEqual(work.map(\.isCheckedByDefault), [true, true, true, true, false])
        XCTAssertEqual(Set(RequirementSuggestionKind.allCases.filter(\.isInstruction)),
                       [.evenSkinTone, .gentleSkinSmoothing, .recoverHighlights, .straighten, .checkHorizonManually])
    }

    func testPortraitsGetEvenSkinToneAndGentleSmoothingThatKeepsTexture() {
        for (label, faces) in [(SceneLabel.people, false), (.mixed, false), (.landscape, true), (nil, true)] {
            let list = RequirementSuggestionRules.suggestions(label: label, hasFaces: faces, metrics: nil)
            XCTAssertEqual(list.map(\.text), [skin, smoothing], "\(String(describing: label)) faces=\(faces)")
        }
        XCTAssertEqual(RequirementSuggestionRules.suggestions(label: .landscape, hasFaces: false, metrics: nil), [])
        for phrase in ["保留毛孔与皮肤纹理", "保持自然肤色", "不要磨平"] { XCTAssertTrue(smoothing.contains(phrase), phrase) }
    }

    func testHighlightAndHorizonRulesAndAManualPromptWithoutAReliableHorizon() {
        func one(_ m: PhotoMetrics) -> [RequirementSuggestion] {
            RequirementSuggestionRules.suggestions(label: .landscape, hasFaces: false, metrics: m)
        }
        XCTAssertEqual(one(metrics(clip: 0.05)).first?.text, "压低高光，恢复溢出区域细节（约 5.0% 像素溢出）")
        XCTAssertEqual(one(metrics(tilt: 3)).last?.text, "顺时针旋转 3.0° 校正水平")
        XCTAssertEqual(one(metrics(tilt: -2.26)).last?.text, "逆时针旋转 2.3° 校正水平")
        for unreliable in [nil, 30.0, Double.nan] as [Double?] {
            let horizon = one(metrics(tilt: unreliable)).last
            XCTAssertEqual(horizon?.kind, .checkHorizonManually, "\(String(describing: unreliable))")
            XCTAssertEqual(horizon?.text, "没有可靠的水平线，请人工确认水平和方向")
            XCTAssertEqual(horizon?.isCheckedByDefault, true, "a person has to check it")
        }
        XCTAssertEqual(one(metrics(tilt: 0.9)).last?.kind, .horizonLevel)
        XCTAssertEqual(one(metrics(sharp: 0.0005)).last?.text, "画面偏软（锐度 0.0005），处理前请再确认是否保留")
        XCTAssertEqual(kinds(RequirementSuggestionRules.suggestions(label: nil, hasFaces: false,
                                                                    edits: [.straighten(degrees: 2, direction: .clockwise),
                                                                            .recoverHighlights(fraction: 0.03)])),
                       [.straighten, .recoverHighlights], "older items without metrics keep their own suggestions")
    }

    func testStyleIsAssignedByCategoryAndCanBeChangedPerPhoto() {
        XCTAssertEqual(RequirementSuggestionRules.defaultStyle(for: .people), .leica)
        XCTAssertEqual(RequirementSuggestionRules.defaultStyle(for: .mixed), .leica)
        XCTAssertEqual(RequirementSuggestionRules.defaultStyle(for: .landscape), .zeiss)
        XCTAssertEqual(RequirementSuggestionRules.defaultStyle(for: nil), .zeiss, "no category → Zeiss")
        let automatic = FinalRequirement.resolve(label: .people, suggestions: [], requirement: PhotoRequirement())
        XCTAssertEqual(automatic.style, .leica)
        XCTAssertTrue(automatic.styleIsDefault)
        let manual = FinalRequirement.resolve(label: .people, suggestions: [], requirement: PhotoRequirement(style: .zeiss))
        XCTAssertEqual(manual.style, .zeiss)
        XCTAssertFalse(manual.styleIsDefault)
    }

    func testFinalRequirementMergesStyleThenTickedSuggestionsThenNote() {
        let list = RequirementSuggestionRules.suggestions(label: .people, hasFaces: true, metrics: metrics(clip: 0.05, tilt: 0.3))
        XCTAssertEqual(kinds(list), [.evenSkinTone, .gentleSkinSmoothing, .recoverHighlights, .horizonLevel])
        let choice = PhotoRequirement(note: "  背景虚化保持 \n", checks: ["gentleSkinSmoothing": false, "horizonLevel": true])
        let final = FinalRequirement.resolve(label: .people, suggestions: list, requirement: choice)
        XCTAssertEqual(final.suggestions, [skin, "压低高光，恢复溢出区域细节（约 5.0% 像素溢出）", "水平基本正常（倾斜 0.3°）"],
                       "unticked left out, ticked status note kept, rule order unchanged")
        XCTAssertEqual(final.line, "风格：莱卡感；建议：\(skin)；压低高光，恢复溢出区域细节（约 5.0% 像素溢出）；水平基本正常（倾斜 0.3°）；我的想法：背景虚化保持")
        XCTAssertEqual(final.text, """
        风格：莱卡感（按类别默认）
        建议：
        1. \(skin)
        2. 压低高光，恢复溢出区域细节（约 5.0% 像素溢出）
        3. 水平基本正常（倾斜 0.3°）
        我的想法：背景虚化保持
        """)
        let empty = FinalRequirement.resolve(label: nil, suggestions: [], requirement: PhotoRequirement(style: .leica))
        XCTAssertEqual(empty.text, "风格：莱卡感\n建议：\n（无）\n我的想法：无")
    }

    func testTicksAreStoredPerPhotoAndOlderFilesStillRead() throws {
        let old = try JSONDecoder().decode(PhotoRequirement.self, from: Data(#"{"style":"zeiss","note":"x"}"#.utf8))
        XCTAssertEqual(old, PhotoRequirement(style: .zeiss, note: "x"))
        let skinTone = RequirementSuggestion(kind: .evenSkinTone, text: skin)
        XCTAssertTrue(old.isChecked(skinTone))
        XCTAssertFalse(PhotoRequirement(checks: ["evenSkinTone": false]).isChecked(skinTone))
        let round = PhotoRequirement(style: nil, note: "n", checks: ["horizonLevel": true])
        XCTAssertEqual(try JSONDecoder().decode(PhotoRequirement.self, from: JSONEncoder().encode(round)), round)
    }
}

// MARK: - After freezing: write through to the task

final class TaskRequirementSyncTests: XCTestCase {
    private var base: URL!
    private var root: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomRequirement-\(UUID().uuidString)", isDirectory: true)
        let photos = base.appendingPathComponent("Pictures", isDirectory: true)
        let tasks = base.appendingPathComponent("Tasks", isDirectory: true)
        for folder in [photos, tasks] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for name in ["a.jpg", "b.jpg"] { try Data(name.utf8).write(to: photos.appendingPathComponent(name)) }
        let items = [
            TaskPackageItem(source: photos.appendingPathComponent("a.jpg"), mark: .keep, label: .people),
            TaskPackageItem(source: photos.appendingPathComponent("b.jpg"), mark: .keep, label: .landscape),
        ]
        root = try TaskPackageBuilder(layout: RoundTripLayout(root: base.appendingPathComponent("AppSupport")), clock: { verifiedAt },
                                      timeZone: utc).build(items: items, packageName: "Task", in: tasks).root
    }

    override func tearDownWithError() throws { removeTree(base) }

    private var key: String { CullKey.of(base.appendingPathComponent("Pictures/a.jpg")) }

    func testAChangedRequirementUpdatesTheTaskListsAndNotesAndOldOutputsNeedReReview() throws {
        let dual = DualReviewService(clock: { verifiedAt })
        let sample = root.appendingPathComponent("Lightroom/Export/v001/a.jpg")
        try Data("lr".utf8).write(to: sample)
        _ = try dual.approve(packageRoot: root, packagedName: "a.jpg", engine: .lightroom)
        XCTAssertEqual(try TaskShareService(clock: { verifiedAt }).load(packageRoot: root).items[0].source, .satisfied)
        let before = try TaskFile.read(in: root)

        let changed = FinalRequirement(style: .zeiss, styleIsDefault: false, suggestions: [skin], note: "眼神光保留")
        let sync = TaskRequirementSync(clock: { verifiedAt.addingTimeInterval(60) }, timeZone: utc)
        let result = try sync.update(taskRoot: root, persistencePath: key, requirement: changed)
        XCTAssertTrue(result.changed)
        XCTAssertEqual(result.recheck, [.lightroom], "only the engine that already has an output")

        let task = try TaskFile.read(in: root)
        XCTAssertEqual(task.photos.map(\.packagedName), before.photos.map(\.packagedName), "the photo list does not change")
        XCTAssertEqual(task.photoCount, before.photoCount)
        XCTAssertEqual(task.photos[0].style, .zeiss)
        XCTAssertEqual(task.photos[0].suggestions, [skin])
        XCTAssertEqual(task.photos[0].note, "眼神光保留")
        XCTAssertEqual(task.photos[0].requirement, "风格：蔡司感；建议：\(skin)；我的想法：眼神光保留")
        XCTAssertEqual(task.photos[0].requirementUpdatedAt?.timeIntervalSince1970 ?? 0,
                       verifiedAt.addingTimeInterval(60).timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(task.photos[1], before.photos[1], "other photos are untouched")

        let selects = root.appendingPathComponent("Selects")
        let rows = try JSONDecoder().decode([TaskRequirementText.Row].self, from: Data(contentsOf: selects.appendingPathComponent("selected-list.json")))
        XCTAssertEqual(rows[0].requirement, task.photos[0].requirement)
        let csv = TaskRequirementText.parseCSV(try String(contentsOf: selects.appendingPathComponent("selected-list.csv"), encoding: .utf8))
        XCTAssertEqual(csv[1][7], task.photos[0].requirement)
        XCTAssertTrue(TaskSelectsLock.isLocked(selects), "locked again after the write")
        XCTAssertTrue(try TaskCountCheck.check(root: root).isConsistent)
        for engine in DarkroomEngine.allCases {
            let notes = try String(contentsOf: root.appendingPathComponent("\(engine.folderName)/Notes/a_处理要求.txt"), encoding: .utf8)
            XCTAssertTrue(notes.contains("风格：蔡司感") && notes.contains("我的想法：眼神光保留") && notes.contains("• \(skin)"), "\(engine)")
            XCTAssertFalse(notes.contains(smoothing))
        }

        var review = try dual.load(packageRoot: root)
        XCTAssertEqual(review.items[0].lightroom.status, .needsRecheck)
        XCTAssertEqual(review.items[0].captureOne.status, .pendingGeneration)
        XCTAssertEqual(review.items[0].lightroom.track.history.last?.verdict, .recheck)
        XCTAssertNotEqual(try TaskShareService(clock: { verifiedAt }).load(packageRoot: root).items[0].source, .satisfied,
                          "a re-review output is no longer the satisfied version")

        let again = try sync.update(taskRoot: root, persistencePath: key, requirement: changed)
        XCTAssertFalse(again.changed)
        XCTAssertEqual(try dual.load(packageRoot: root).items[0].lightroom.track.history.count, 2, "no second mark")
        review = try dual.approve(packageRoot: root, packagedName: "a.jpg", engine: .lightroom)
        XCTAssertEqual(review.items[0].lightroom.status, .satisfied, "re-reviewed and accepted again")
    }

    func testMissingTaskOrPhotoIsReported() throws {
        let final = FinalRequirement(style: .zeiss, styleIsDefault: true, suggestions: [], note: nil)
        XCTAssertThrowsError(try TaskRequirementSync().update(taskRoot: base.appendingPathComponent("gone"), persistencePath: key,
                                                              requirement: final)) {
            XCTAssertEqual($0 as? TaskRequirementSyncError, .taskMissing(self.base.appendingPathComponent("gone").path))
        }
        XCTAssertThrowsError(try TaskRequirementSync().update(taskRoot: root, persistencePath: "/x.jpg", requirement: final)) {
            XCTAssertEqual($0 as? TaskRequirementSyncError, .photoNotInTask("/x.jpg"))
        }
    }
}

// MARK: - View model

private struct AnalysisImporter: PhotoImporting {
    /// name → (label, has faces, metrics)
    let photos: [String: (SceneLabel?, Bool, PhotoMetrics?)]
    func importPhotos(_ urls: [URL]) -> ImportResult {
        let analyses = urls.map { url in
            let info = photos[url.lastPathComponent] ?? (nil, false, nil)
            return PhotoAnalysis(url: url, capture: CaptureTime(date: verifiedAt, dayKey: "2026-10-26", source: .exifOriginal),
                                 faceBoxes: info.1 ? [CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)] : [], label: info.0,
                                 feature: nil, metrics: info.2)
        }
        return ImportResult(days: PhotoGrouping.build(analyses), analyses: Dictionary(uniqueKeysWithValues: analyses.map { ($0.url, $0) }))
    }
}

private final class RecordingClipboard: ClipboardWriting, @unchecked Sendable {
    var texts: [String] = []
    @MainActor func write(_ text: String) { texts.append(text) }
}

@MainActor
final class RequirementViewModelTests: XCTestCase {
    private var base: URL!
    private var photos: URL!
    private var tasks: URL!
    private var models: [DarkroomViewModel] = []
    private let clipboard = RecordingClipboard()

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomRequirementVM-\(UUID().uuidString)", isDirectory: true)
        photos = base.appendingPathComponent("Pictures", isDirectory: true)
        tasks = base.appendingPathComponent("Tasks", isDirectory: true)
        for folder in [photos!, tasks!] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for name in ["a.jpg", "b.jpg", "c.jpg"] { try Data(name.utf8).write(to: photos.appendingPathComponent(name)) }
    }

    override func tearDown() async throws {
        for vm in models { await vm.waitForPendingTaskStateSaves() }
        removeTree(base)
    }

    private func model() async throws -> DarkroomViewModel {
        let appRoot = base.appendingPathComponent("AppSupport", isDirectory: true)
        let vm = DarkroomViewModel(
            service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
            strings: StatusStrings(bundle: try lprojBundle("zh-Hans"), timeZone: utc),
            importer: AnalysisImporter(photos: [
                "a.jpg": (.people, true, metrics(clip: 0.05, tilt: nil)),
                "b.jpg": (.landscape, false, metrics(tilt: 2)),
                "c.jpg": (nil, false, nil),
            ]),
            packageBuilder: TaskPackageBuilder(layout: RoundTripLayout(root: appRoot), clock: { verifiedAt }, timeZone: utc),
            dualReviewer: DualReviewService(clock: { verifiedAt }),
            freezeStore: TaskFreezeStore(appRoot: appRoot, clock: { verifiedAt }),
            requirementStore: PhotoRequirementStore(appRoot: appRoot, clock: { verifiedAt }),
            requirementSync: TaskRequirementSync(clock: { verifiedAt }, timeZone: utc),
            clipboard: clipboard,
            clock: { verifiedAt }
        )
        models.append(vm)
        await vm.restoreSessions()
        await vm.open(folder: photos)
        await vm.waitForImport()
        return vm
    }

    private func photo(_ vm: DarkroomViewModel, _ name: String) -> URL { vm.images.first { $0.lastPathComponent == name }! }

    func testDefaultsTicksStyleAndNotesArePerPhotoAndSurviveARelaunch() async throws {
        var vm = try await model()
        let a = photo(vm, "a.jpg"), b = photo(vm, "b.jpg"), c = photo(vm, "c.jpg")
        XCTAssertEqual(kinds(vm.requirementSuggestions(of: a)), [.evenSkinTone, .gentleSkinSmoothing, .recoverHighlights, .checkHorizonManually])
        XCTAssertEqual(kinds(vm.requirementSuggestions(of: b)), [.highlightsFine, .straighten])
        XCTAssertEqual(vm.requirementSuggestions(of: c), [], "not analyzed: no suggestions")
        XCTAssertEqual([a, b, c].map { vm.finalRequirement(of: $0).style }, [.leica, .zeiss, .zeiss])

        vm.selection = a
        let smoothingItem = try XCTUnwrap(vm.requirementSuggestions(of: a).first { $0.kind == .gentleSkinSmoothing })
        vm.toggleSuggestion(smoothingItem)
        XCTAssertFalse(vm.isChecked(smoothingItem, of: a))
        for typed in ["发", "发丝", "发丝保留细节"] { vm.setNote(typed) }
        vm.selection = b
        vm.setFinalStyle(.leica)
        XCTAssertTrue(vm.isChecked(try XCTUnwrap(vm.requirementSuggestions(of: b).last), of: b), "b keeps its own ticks")
        XCTAssertEqual(vm.finalRequirement(of: a).suggestions,
                       [skin, "压低高光，恢复溢出区域细节（约 5.0% 像素溢出）", "没有可靠的水平线，请人工确认水平和方向"])
        await vm.waitForPendingTaskStateSaves()
        let stored = try PhotoRequirementStore(appRoot: base.appendingPathComponent("AppSupport")).load()
        XCTAssertEqual(stored[CullKey.of(a)]?.note, "发丝保留细节", "saved as typed")

        vm = try await model()
        XCTAssertFalse(vm.isChecked(smoothingItem, of: a), "ticks survive a relaunch")
        XCTAssertEqual(vm.requirement(of: a).note, "发丝保留细节")
        XCTAssertEqual(vm.finalRequirement(of: b).style, .leica)
        XCTAssertFalse(vm.finalRequirement(of: b).styleIsDefault)
        vm.selection = b
        vm.setFinalStyle(nil)
        XCTAssertTrue(vm.finalRequirement(of: b).styleIsDefault)
        vm.selection = a
        vm.toggleSuggestion(smoothingItem)
        XCTAssertEqual(vm.requirement(of: a).checks, [:], "back on the default → nothing stored")
    }

    func testTheFinalRequirementCanBeCopiedInOneClick() async throws {
        let vm = try await model()
        vm.selection = photo(vm, "c.jpg")
        vm.setNote("保持胶片颗粒")
        vm.copyFinalRequirement()
        XCTAssertEqual(clipboard.texts, ["风格：蔡司感（按类别默认）\n建议：\n（无）\n我的想法：保持胶片颗粒"])
        XCTAssertEqual(vm.requirementNotice, "最终要求已复制。")
    }

    func testAfterFreezingRequirementsStillChangeAndGoIntoTheTask() async throws {
        let vm = try await model()
        let a = photo(vm, "a.jpg"), b = photo(vm, "b.jpg"), c = photo(vm, "c.jpg")
        let originals = try [a, b, c].map { try Data(contentsOf: $0) }
        for (url, mark) in [(a, CullMark.keep), (b, .keep), (c, .reject)] {
            vm.selection = url
            vm.setMark(mark)
        }
        await vm.buildTaskPackages(in: tasks)
        let root = try XCTUnwrap(vm.lastPackage?.root)
        XCTAssertEqual(try TaskFile.read(in: root).photos[0].requirement, vm.finalRequirement(of: a).line, "built with the final requirement")
        try Data("lr".utf8).write(to: root.appendingPathComponent("Lightroom/Export/v001/a.jpg"))
        _ = try DualReviewService(clock: { verifiedAt }).approve(packageRoot: root, packagedName: "a.jpg", engine: .lightroom)

        vm.selection = a
        vm.setMark(.reject)
        XCTAssertEqual(vm.mark(of: a), .keep, "the list stays frozen")
        vm.setNote("背景压暗")
        vm.setFinalStyle(.zeiss)
        await vm.waitForPendingTaskStateSaves()
        let photoInTask = try TaskFile.read(in: root).photos[0]
        XCTAssertEqual(photoInTask.note, "背景压暗")
        XCTAssertEqual(photoInTask.style, .zeiss)
        XCTAssertEqual(photoInTask.requirement, vm.finalRequirement(of: a).line)
        XCTAssertEqual(try DualReviewService(clock: { verifiedAt }).load(packageRoot: root).items[0].lightroom.status, .needsRecheck)
        XCTAssertEqual(vm.requirementNotice, "已同步到任务 \(root.lastPathComponent) 的清单和精选名单。旧成片标为需重审：Lightroom",
                       "note and style are written together after the pause (design review item 8)")
        XCTAssertEqual(vm.freezeRecords.first?.requirements[CullKey.of(a)]?.note, "背景压暗", "a cancelled revision keeps it")
        XCTAssertNil(vm.freezeError)

        let before = try TaskFile.read(in: root)
        vm.selection = c
        vm.setNote("rejected photo")
        await vm.waitForPendingTaskStateSaves()
        XCTAssertEqual(try TaskFile.read(in: root), before, "a photo outside the task changes nothing in it")
        XCTAssertEqual(try [a, b, c].map { try Data(contentsOf: $0) }, originals, "suggestions are text; no image is edited")
    }

    func testChineseTexts() throws {
        let zh = StatusStrings(bundle: try lprojBundle("zh-Hans"))
        XCTAssertEqual(zh.requirementSyncedLine(packageName: "T", recheck: [.lightroom, .captureOne]),
                       "已同步到任务 T 的清单和精选名单。旧成片标为需重审：Lightroom, Capture One")
        XCTAssertEqual(zh.styleChoiceTitle(nil, defaultStyle: .leica), "按类别：莱卡感")
        XCTAssertEqual(zh.styleChoiceTitle(.zeiss, defaultStyle: .leica), "蔡司感")
        XCTAssertEqual(zh.dualStatusTitle(.needsRecheck), "需重审")
        XCTAssertEqual(zh.text("Final processing requirement"), "最终处理要求", "step 29: shown inline, no \"status only\" label")
    }
}
