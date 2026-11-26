import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

private func freezeRecord(_ taskID: String, series: String, revision: Int = 1, at offset: TimeInterval = 0,
                    _ marks: [String: CullMark]) -> TaskFreezeRecord {
    TaskFreezeRecord(taskID: taskID, seriesID: series, revision: revision, packageName: "P_\(taskID)", taskRoot: "/Tasks/P_\(taskID)",
                     frozenAt: verifiedAt.addingTimeInterval(offset), scope: TaskScope(folderPath: "/Pictures", day: nil), marks: marks)
}

/// Deterministic task IDs: "ID0001", "ID0002" …
private final class IDSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> String { lock.withLock { value += 1; return String(format: "ID%04d", value) } }
}

private func fingerprintTree(_ root: URL) throws -> [String: String] {
    var result: [String: String] = [:]
    for case let relative as String in FileManager.default.enumerator(atPath: root.path) ?? NSEnumerator() {
        let url = root.appendingPathComponent(relative)
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        result[relative] = isDirectory.boolValue ? "dir" : try FileFingerprinter.fingerprint(of: url).sha256
    }
    return result
}

private func mode(_ url: URL) throws -> Int {
    try (FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

// MARK: - Pure rules

final class TaskFreezeRulesTests: XCTestCase {
    func testEveryUnmetConditionIsReported() {
        func check(_ keys: [String], _ marks: [String: CullMark], readable: Bool = true) -> TaskBuildCheck {
            TaskFreezeRules.check(scopeKeys: keys, marks: marks, records: [], revising: nil, recordsReadable: readable)
        }
        XCTAssertEqual(check([], [:]).blockers, [.emptyScope])
        let undecided = check(["a", "b", "c"], ["a": .reject])
        XCTAssertEqual(undecided.blockers, [.undecided(count: 2), .noKeep], "both missing rules, not just the first")
        XCTAssertEqual([undecided.scopeCount, undecided.keep, undecided.reject, undecided.undecided], [3, 0, 1, 2])
        XCTAssertEqual(check(["a", "b"], ["a": .reject, "b": .alternate]).blockers, [.noKeep])
        XCTAssertEqual(check(["a", "b"], ["a": .keep]).blockers, [.undecided(count: 1)])
        let ready = check(["a", "b", "c"], ["a": .keep, "b": .alternate, "c": .reject])
        XCTAssertTrue(ready.canBuild)
        XCTAssertEqual([ready.keep, ready.alternate, ready.reject, ready.undecided], [1, 1, 1, 0])
        XCTAssertEqual(check(["a"], ["a": .keep], readable: false).blockers, [.freezeRecordsUnreadable],
                       "unknown freeze state blocks too")
    }

    func testFrozenPhotosBlockAndARevisionUnlocksOnlyItsOwnTask() {
        let first = freezeRecord("A1", series: "A", ["a": .keep, "b": .reject])
        let second = freezeRecord("A2", series: "A", revision: 2, at: 60, ["a": .keep, "b": .keep])
        let other = freezeRecord("B1", series: "B", at: 30, ["c": .keep])
        let records = [first, second, other]
        let marks: [String: CullMark] = ["a": .keep, "b": .keep, "c": .keep]

        XCTAssertEqual(TaskFreezeRules.lock(for: "a", records: records, revising: nil), second, "the newest revision holds the photo")
        XCTAssertNil(TaskFreezeRules.lock(for: "a", records: records, revising: "A"))
        XCTAssertNil(TaskFreezeRules.lock(for: "d", records: records, revising: nil))
        XCTAssertEqual(TaskFreezeRules.check(scopeKeys: ["a", "b"], marks: marks, records: records, revising: nil).blockers,
                       [.frozen(packageName: "P_A2", count: 2)])
        XCTAssertEqual(TaskFreezeRules.check(scopeKeys: ["a", "b"], marks: marks, records: records, revising: "A").blockers, [])
        XCTAssertEqual(TaskFreezeRules.check(scopeKeys: ["a", "c"], marks: marks, records: records, revising: "A").blockers,
                       [.frozen(packageName: "P_B1", count: 1)], "revising A never unlocks B")
        XCTAssertEqual(TaskFreezeRules.latest(series: "A", records: records), second)
        XCTAssertEqual(TaskFreezeRules.nextRevision(series: "A", records: records), 3)
        XCTAssertEqual(TaskFreezeRules.nextRevision(series: "new", records: records), 1)
    }

    func testRevisionNamesAndTheFinalRequirementText() {
        XCTAssertEqual(TaskRevisionNaming.packageName(base: "Darkroom_x", revision: 1), "Darkroom_x")
        XCTAssertEqual(TaskRevisionNaming.packageName(base: "Darkroom_x", revision: 2), "Darkroom_x_r02")
        XCTAssertEqual(TaskRevisionNaming.base(of: "Darkroom_x_r03"), "Darkroom_x")
        XCTAssertEqual(TaskRevisionNaming.base(of: "Darkroom_r"), "Darkroom_r")

        let full = TaskPackageItem(source: URL(fileURLWithPath: "/p/a.jpg"), mark: .keep, label: .landscape,
                                   suggestions: [.straighten(degrees: 1.0, direction: .clockwise)], style: .leica, note: "  天空压暗一点 \n")
        XCTAssertEqual(full.note, "天空压暗一点")
        XCTAssertEqual(full.requirement.line, "风格：莱卡感；建议：顺时针旋转 1.0° 校正水平；我的想法：天空压暗一点")
        let bare = TaskPackageItem(source: URL(fileURLWithPath: "/p/b.jpg"), mark: .keep, note: "   ")
        XCTAssertNil(bare.note, "a blank note is no note")
        XCTAssertEqual(bare.requirement.line, "风格：蔡司感；建议：无；我的想法：无")
    }

    func testCSVListIsQuotedAndReadsBackLikeTheJSONList() throws {
        let rows = [
            TaskRequirementText.Row(index: 1, file: "a,b.jpg", original: "/照片/a,b.jpg", mark: .keep, scene: .people, style: .zeiss,
                                    note: "他说 \"再暖一点\"\n第二行", sha256: "aa"),
            TaskRequirementText.Row(index: 2, file: "c.jpg", original: "/p/c.jpg", mark: .keep, scene: nil, style: nil, note: nil, sha256: "bb"),
        ]
        let csv = TaskRequirementText.csv(rows)
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}index,file,original,mark,scene,style,note,requirement,sha256\r\n"))
        let parsed = TaskRequirementText.parseCSV(csv)
        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed[1], ["1", "a,b.jpg", "/照片/a,b.jpg", "keep", "people", "zeiss", "他说 \"再暖一点\"\n第二行", "", "aa"])
        XCTAssertEqual(parsed[2], ["2", "c.jpg", "/p/c.jpg", "keep", "", "", "", "", "bb"])
        XCTAssertEqual(try JSONDecoder().decode([TaskRequirementText.Row].self, from: TaskRequirementText.json(rows)), rows)
    }
}

// MARK: - Building a task

final class TaskConventionTests: XCTestCase {
    private var base: URL!
    private var photos: URL!
    private var tasks: URL!
    private var layout: RoundTripLayout!
    private let ids = IDSequence()

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomFreeze-\(UUID().uuidString)", isDirectory: true)
        photos = base.appendingPathComponent("Pictures/2026-10-26", isDirectory: true)
        tasks = base.appendingPathComponent("Tasks", isDirectory: true)
        layout = RoundTripLayout(root: base.appendingPathComponent("AppSupport"))
        for folder in [photos!, tasks!] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for name in ["DSC0001.ARW", "DSC0002.jpg", "DSC0003.jpg"] {
            try Data("original \(name)".utf8).write(to: photos.appendingPathComponent(name))
        }
    }

    override func tearDownWithError() throws { removeTree(base) }

    private func items() -> [TaskPackageItem] {
        [
            TaskPackageItem(source: photos.appendingPathComponent("DSC0001.ARW"), mark: .keep, label: .people,
                            suggestions: [.recoverHighlights(fraction: 0.02)], style: .leica, note: "肤色自然"),
            TaskPackageItem(source: photos.appendingPathComponent("DSC0002.jpg"), mark: .keep, label: .landscape),
            TaskPackageItem(source: photos.appendingPathComponent("DSC0003.jpg"), mark: .keep, style: .zeiss),
        ]
    }

    private func builder(copier: TaskPackageBuilder.Copier? = nil) -> TaskPackageBuilder {
        let ids = ids
        return TaskPackageBuilder(layout: layout, copier: copier ?? { try FileManager.default.copyItem(at: $0, to: $1) },
                                  clock: { verifiedAt }, timeZone: utc, idGenerator: { ids.next() })
    }

    private func request(_ name: String = "Task", revisionOf parent: TaskFile? = nil) -> TaskBuildRequest {
        TaskBuildRequest(items: items(), packageName: name, destination: tasks,
                         scope: TaskScope(folderPath: photos.path, day: "2026-10-26"),
                         revision: (parent?.revision ?? 0) + 1, revisionOf: parent?.link, seriesID: parent?.seriesID)
    }

    func testANewTaskFollowsTheFolderConventionWithAVersionedNumberedManifest() throws {
        let result = try builder().build(request())
        let root = result.root
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(),
                       ["CaptureOne", "Lightroom", "Logs", "Redo", "Review", "Selects", "Share", "task.json"])
        for folder in ["Redo/Lightroom", "Redo/CaptureOne", "Lightroom/Export/v001", "CaptureOne/Output/v001"] {
            var isDirectory: ObjCBool = false
            XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(folder).path, isDirectory: &isDirectory)
                          && isDirectory.boolValue, folder)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Selects").path).sorted(),
                       ["DSC0001.ARW", "DSC0002.jpg", "DSC0003.jpg", "selected-list.csv", "selected-list.json"])

        let task = try TaskFile.read(in: root)
        XCTAssertEqual(task, result.task)
        XCTAssertEqual(task.schemaVersion, 1)
        XCTAssertEqual(task.taskID, "T20261026-073320-ID0001")
        XCTAssertEqual(task.seriesID, task.taskID)
        XCTAssertEqual(task.revision, 1)
        XCTAssertNil(task.revisionOf)
        XCTAssertTrue(task.frozen)
        XCTAssertEqual(task.scope, TaskScope(folderPath: photos.path, day: "2026-10-26"))
        XCTAssertEqual(task.photoCount, 3)
        XCTAssertEqual(task.directories.selectedLists, ["Selects/selected-list.json", "Selects/selected-list.csv"])
        XCTAssertEqual(task.workspaces.map(\.folder), ["Lightroom", "CaptureOne"])
        XCTAssertEqual(task.workspaces.map(\.outputs), ["Lightroom/Export", "CaptureOne/Output"])
        XCTAssertEqual(Set(task.workspaces.map(\.workspaceID)).count, 2)
        let first = task.photos[0]
        XCTAssertEqual(first.selectsCopy, "Selects/DSC0001.ARW")
        XCTAssertEqual(first.style, .leica)
        XCTAssertEqual(first.note, "肤色自然")
        XCTAssertEqual(first.suggestions, ["均匀肤色：统一脸部、颈部和手部的色调，去掉局部偏红偏黄，保持自然肤色", "轻度磨皮：只柔化瑕疵和细纹，保留毛孔与皮肤纹理，保持自然肤色，不要磨平", "压低高光，恢复溢出区域细节（约 2.0% 像素溢出）"])
        XCTAssertEqual(first.requirement,
                       "风格：莱卡感；建议：均匀肤色：统一脸部、颈部和手部的色调，去掉局部偏红偏黄，保持自然肤色；轻度磨皮：只柔化瑕疵和细纹，保留毛孔与皮肤纹理，保持自然肤色，不要磨平；压低高光，恢复溢出区域细节（约 2.0% 像素溢出）；我的想法：肤色自然")
        XCTAssertEqual(first.sha256, try FileFingerprinter.fingerprint(of: photos.appendingPathComponent("DSC0001.ARW")).sha256)
        XCTAssertEqual(task.photos.map(\.style), [.leica, .zeiss, .zeiss], "landscape → Zeiss by category")
        XCTAssertEqual(task.photos.map(\.styleIsDefault), [false, true, false])

        let notes = try String(contentsOf: root.appendingPathComponent("Lightroom/Notes/DSC0001_处理要求.txt"), encoding: .utf8)
        XCTAssertTrue(notes.contains("风格：莱卡感") && notes.contains("我的想法：肤色自然"))
        let log = try String(contentsOf: root.appendingPathComponent("Logs/task-log.txt"), encoding: .utf8)
        XCTAssertEqual(log, "2026-10-26T07:33:20Z 创建任务 T20261026-073320-ID0001 r01，3 张，已冻结\n")
    }

    func testTheTaskManifestIsWrittenBeforeAnyCopy() throws {
        let seen = Box<Bool?>(nil)
        _ = try builder { source, target in
            if seen.value == nil {
                let staging = target.deletingLastPathComponent().deletingLastPathComponent()
                seen.value = FileManager.default.fileExists(atPath: staging.appendingPathComponent("task.json").path)
            }
            try FileManager.default.copyItem(at: source, to: target)
        }.build(request())
        XCTAssertEqual(seen.value, true)
    }

    func testSelectsIsFrozenReadOnlyAndItsOriginalsCannotBeDeleted() throws {
        let root = try builder().build(request()).root
        let selects = root.appendingPathComponent("Selects")
        XCTAssertTrue(TaskSelectsLock.isLocked(selects))
        XCTAssertEqual(try mode(selects), 0o555)
        for name in ["DSC0001.ARW", "selected-list.json", "selected-list.csv"] {
            XCTAssertEqual(try mode(selects.appendingPathComponent(name)), 0o444, name)
        }
        XCTAssertThrowsError(try FileManager.default.removeItem(at: selects.appendingPathComponent("DSC0002.jpg")), "originals stay")
        XCTAssertThrowsError(try Data("x".utf8).write(to: selects.appendingPathComponent("selected-list.csv")), "the list is read-only")
        XCTAssertThrowsError(try Data("x".utf8).write(to: selects.appendingPathComponent("new.jpg")), "nothing can be added")
        XCTAssertEqual(try mode(root.appendingPathComponent("Lightroom/Import/DSC0002.jpg")), 0o644, "engine copies stay editable")
        XCTAssertTrue(try TaskCountCheck.check(root: root).isConsistent)
    }

    func testCountsAgreeAndExtraFilesAreNeverCountedAsPhotos() throws {
        let root = try builder().build(request()).root
        let selects = root.appendingPathComponent("Selects")
        var report = try TaskCountCheck.check(root: root)
        XCTAssertEqual([report.listed, report.selectsCopies, report.jsonRows, report.csvRows], [3, 3, 3, 3])
        XCTAssertEqual(report.engineEntries, [.lightroom: 3, .captureOne: 3])
        XCTAssertEqual(report.engineCopies, [.lightroom: 3, .captureOne: 3])
        XCTAssertEqual(report.extras, ["selected-list.csv", "selected-list.json"])
        XCTAssertTrue(report.isConsistent)

        TaskSelectsLock.unlock(selects)
        try Data().write(to: selects.appendingPathComponent(".DS_Store"))
        try Data("x".utf8).write(to: selects.appendingPathComponent("DSC0001.xmp"))
        report = try TaskCountCheck.check(root: root)
        XCTAssertEqual(report.selectsCopies, 3, "sidecars and system files are not photos")
        XCTAssertEqual(report.extras, [".DS_Store", "DSC0001.xmp", "selected-list.csv", "selected-list.json"])
        XCTAssertTrue(report.isConsistent)

        try Data("x".utf8).write(to: selects.appendingPathComponent("IMG_9.jpg"))
        try FileManager.default.removeItem(at: selects.appendingPathComponent("DSC0003.jpg"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("CaptureOne/Selects/DSC0002.jpg"))
        report = try TaskCountCheck.check(root: root)
        XCTAssertEqual(report.unlisted, ["IMG_9.jpg"])
        XCTAssertEqual(report.missing, ["DSC0003.jpg"])
        XCTAssertEqual(report.selectsCopies, 2)
        XCTAssertEqual(report.engineCopies[.captureOne], 2)
        XCTAssertFalse(report.isConsistent)
    }

    func testAFailureHalfwayLeavesNoHalfTaskAndTouchesNeitherOriginalsNorTheOldTask() throws {
        let old = try builder().build(request("Old")).root
        let oldTree = try fingerprintTree(old)
        let originals = try fingerprintTree(photos)
        let calls = Box(0)
        struct DiskFull: Error {}
        XCTAssertThrowsError(try builder { source, target in
            calls.value += 1
            if calls.value == 7 { throw DiskFull() } // Selects done, failing in Capture One
            try FileManager.default.copyItem(at: source, to: target)
        }.build(request("New")))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tasks.path), ["Old"], "no half task, no staging")

        // A change to an original after the copies (Selects already locked) is caught and undone too.
        let changed = photos.appendingPathComponent("DSC0002.jpg")
        let late = Box(0)
        XCTAssertThrowsError(try builder { source, target in
            try FileManager.default.copyItem(at: source, to: target)
            late.value += 1
            if late.value == 9 { try Data("edited elsewhere".utf8).write(to: changed) }
        }.build(request("New"))) {
            XCTAssertEqual($0 as? TaskPackageError, .sourceChanged(changed.standardizedFileURL.path))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tasks.path), ["Old"])
        XCTAssertEqual(try fingerprintTree(old), oldTree, "the old task is untouched")
        try Data("original DSC0002.jpg".utf8).write(to: changed)
        XCTAssertEqual(try fingerprintTree(photos), originals)
    }

    func testARevisionIsASeparateTaskThatRecordsWhereItCameFrom() throws {
        let first = try builder().build(request("Darkroom_x"))
        let oldTree = try fingerprintTree(first.root)
        let parent = try XCTUnwrap(first.task)
        let revision = try builder().build(request("Darkroom_x_r02", revisionOf: parent))

        XCTAssertNotEqual(revision.root, first.root)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tasks.path).sorted(), ["Darkroom_x", "Darkroom_x_r02"])
        let task = try XCTUnwrap(revision.task)
        XCTAssertEqual(task.revision, 2)
        XCTAssertEqual(task.revisionOf, TaskFile.Link(taskID: parent.taskID, revision: 1, packageName: "Darkroom_x"))
        XCTAssertEqual(task.seriesID, parent.seriesID)
        XCTAssertNotEqual(task.taskID, parent.taskID)
        XCTAssertTrue(Set(task.workspaces.map(\.workspaceID)).isDisjoint(with: parent.workspaces.map(\.workspaceID)),
                      "each task has its own engine work folders")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: revision.root.appendingPathComponent("Lightroom/Export/v001").path), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: DualReviewStore(packageRoot: revision.root).fileURL.path), "no review carried over")
        let log = try String(contentsOf: revision.root.appendingPathComponent("Logs/task-log.txt"), encoding: .utf8)
        XCTAssertTrue(log.contains("r02") && log.contains("修订自 \(parent.taskID) r01（Darkroom_x）"))
        XCTAssertEqual(try fingerprintTree(first.root), oldTree, "the old task is kept as it was")
    }

    func testRedoingOneOutputIsNotATaskRevision() throws {
        let result = try builder().build(request())
        let root = result.root
        let folder = root.appendingPathComponent(DualReviewLogic.versionFolder(engine: .lightroom, version: 1))
        try Data("lr".utf8).write(to: folder.appendingPathComponent("DSC0001.jpg"))
        _ = try DualReviewService(clock: { verifiedAt }).requestRedo(packageRoot: root, packagedName: "DSC0001.ARW",
                                                                     engine: .lightroom, note: "高光再压")
        let redo = root.appendingPathComponent("Redo/Lightroom/DSC0001_v001_重做要求.txt")
        let text = try String(contentsOf: redo, encoding: .utf8)
        for line in ["照片：DSC0001.ARW", "重做版本：v001 → v002", "原样片：Lightroom/Export/v001/DSC0001.jpg",
                     "新版本放到：Lightroom/Export/v002", "要求：高光再压"] {
            XCTAssertTrue(text.contains(line), line)
        }
        XCTAssertEqual(DualReviewStore(packageRoot: root).fileURL.path, root.appendingPathComponent("Review/dual-review.json").path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Review/dual-review.json").path))
        XCTAssertEqual(try TaskFile.read(in: root), result.task, "the task, its revision and its list do not change")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tasks.path), ["Task"], "no new task")
    }

    func testTasksFromBeforeTheConventionKeepTheirRootReviewFile() throws {
        let root = try builder().build(request()).root
        try FileManager.default.removeItem(at: root.appendingPathComponent("Review"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("Redo"))
        XCTAssertEqual(DualReviewStore(packageRoot: root).fileURL.path, root.appendingPathComponent("dual-review.json").path)
        let folder = root.appendingPathComponent(DualReviewLogic.versionFolder(engine: .lightroom, version: 1))
        try Data("lr".utf8).write(to: folder.appendingPathComponent("DSC0001.jpg"))
        _ = try DualReviewService(clock: { verifiedAt }).requestRedo(packageRoot: root, packagedName: "DSC0001.ARW",
                                                                     engine: .lightroom, note: "x")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("dual-review.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Redo").path), "old layout is not changed")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Review"), withIntermediateDirectories: true)
        XCTAssertEqual(DualReviewStore(packageRoot: root).fileURL.lastPathComponent, "dual-review.json")
        XCTAssertEqual(DualReviewStore(packageRoot: root).fileURL.deletingLastPathComponent().standardizedFileURL.path,
                       root.standardizedFileURL.path, "an existing root file wins, so no review is lost")
    }
}

final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

// MARK: - Stores

final class TaskStateStoreTests: XCTestCase {
    func testFreezeAndRequirementStoresRoundTripAndBackUpDamagedFiles() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomFreezeStore-\(UUID().uuidString)", isDirectory: true)
        defer { removeTree(base) }
        let freezes = TaskFreezeStore(appRoot: base, clock: { verifiedAt })
        XCTAssertEqual(try freezes.load(), TaskFreezeState())
        let state = TaskFreezeState(records: [freezeRecord("A1", series: "A", ["/p/a.jpg": .keep])], revisingSeriesID: "A")
        try freezes.save(state)
        XCTAssertEqual(try freezes.load(), state)
        XCTAssertEqual(freezes.fileURL.path, base.appendingPathComponent("Culling/task-freezes.json").path)

        let requirements = PhotoRequirementStore(appRoot: base, clock: { verifiedAt })
        try requirements.save(["/p/a.jpg": PhotoRequirement(style: .zeiss, note: "暗部提亮")])
        XCTAssertEqual(try requirements.load(), ["/p/a.jpg": PhotoRequirement(style: .zeiss, note: "暗部提亮")])

        try Data("broken".utf8).write(to: freezes.fileURL)
        XCTAssertThrowsError(try freezes.load()) {
            guard case .damaged? = $0 as? TaskStateFileError else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(try Data(contentsOf: freezes.fileURL), Data("broken".utf8), "not overwritten")
        XCTAssertTrue(FileManager.default.fileExists(atPath: base.appendingPathComponent("Culling/task-freezes.corrupt-20261026-073320.json").path))
        try Data(#"{"schemaVersion": 7, "payload": []}"#.utf8).write(to: requirements.fileURL)
        XCTAssertThrowsError(try requirements.load()) { XCTAssertEqual($0 as? TaskStateFileError, .newerSchema(found: 7)) }
    }
}

// MARK: - View model

private struct DayImporter: PhotoImporting {
    let days: [String: String]
    func importPhotos(_ urls: [URL]) -> ImportResult {
        let analyses = urls.map { url in
            PhotoAnalysis(url: url, capture: CaptureTime(date: verifiedAt, dayKey: days[url.lastPathComponent] ?? "2026-10-26",
                                                         source: .exifOriginal),
                          faceBoxes: [], label: .landscape, feature: nil)
        }
        return ImportResult(days: PhotoGrouping.build(analyses), analyses: Dictionary(uniqueKeysWithValues: analyses.map { ($0.url, $0) }))
    }
}

@MainActor
final class TaskFreezeViewModelTests: XCTestCase {
    private var base: URL!
    private var photos: URL!
    private var tasks: URL!
    private let ids = IDSequence()
    private var models: [DarkroomViewModel] = []

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomFreezeVM-\(UUID().uuidString)", isDirectory: true)
        photos = base.appendingPathComponent("Pictures/Trip", isDirectory: true)
        tasks = base.appendingPathComponent("Tasks", isDirectory: true)
        for folder in [photos!, tasks!] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for name in ["a.jpg", "b.jpg", "c.jpg"] { try Data(name.utf8).write(to: photos.appendingPathComponent(name)) }
    }

    override func tearDown() async throws {
        for vm in models { await vm.waitForPendingTaskStateSaves() }
        removeTree(base)
    }

    private func model(_ language: String = "en", days: [String: String] = [:]) async throws -> DarkroomViewModel {
        let appRoot = base.appendingPathComponent("AppSupport", isDirectory: true)
        let ids = ids
        let vm = DarkroomViewModel(
            service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
            strings: StatusStrings(bundle: try lprojBundle(language), timeZone: utc),
            importer: DayImporter(days: days),
            packageBuilder: TaskPackageBuilder(layout: RoundTripLayout(root: appRoot), clock: { verifiedAt }, timeZone: utc,
                                               idGenerator: { ids.next() }),
            freezeStore: TaskFreezeStore(appRoot: appRoot, clock: { verifiedAt }),
            requirementStore: PhotoRequirementStore(appRoot: appRoot, clock: { verifiedAt }),
            clock: { verifiedAt }
        )
        models.append(vm)
        await vm.restoreSessions()
        await vm.open(folder: photos)
        await vm.waitForImport()
        return vm
    }

    private func mark(_ vm: DarkroomViewModel, _ marks: [CullMark?]) {
        for (index, mark) in marks.enumerated() {
            vm.selection = vm.images[index]
            vm.setMark(mark)
        }
    }

    func testCreatingIsBlockedUntilEveryPhotoIsDecidedAndOneIsKept() async throws {
        let vm = try await model()
        XCTAssertEqual(vm.taskBuildCheck.blockers, [.undecided(count: 3), .noKeep])
        XCTAssertFalse(vm.canBuildPackages)
        await vm.buildTaskPackages(in: tasks)
        XCTAssertEqual(vm.errorMessage,
                       "Cannot create the task: 3 photos are still undecided; decide every photo first. No photo is kept; keep at least one.")
        XCTAssertEqual(vm.strings.taskConditionsLine(vm.taskBuildCheck),
                       "Scope 3 photos · kept 0 · alternates 0 · rejected 0 · undecided 3")
        vm.errorMessage = nil
        mark(vm, [.reject, .alternate, .reject])
        XCTAssertEqual(vm.taskBuildCheck.blockers, [.noKeep])
        mark(vm, [.keep, .alternate, nil])
        XCTAssertEqual(vm.taskBuildCheck.blockers, [.undecided(count: 1)])
        await vm.buildTaskPackages(in: tasks)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tasks.path), [], "nothing is created while blocked")
        mark(vm, [.keep, .alternate, .reject])
        XCTAssertTrue(vm.canBuildPackages)
    }

    func testTheScopeIsTheChosenDay() async throws {
        let vm = try await model(days: ["c.jpg": "2026-10-27"])
        mark(vm, [.keep, .alternate, nil])
        XCTAssertEqual(vm.taskBuildCheck.blockers, [.undecided(count: 1)])
        vm.dayFilter = "2026-10-26"
        XCTAssertEqual(vm.scopeImages.map(\.lastPathComponent), ["a.jpg", "b.jpg"])
        XCTAssertTrue(vm.taskBuildCheck.canBuild, "the other day's undecided photo is outside the scope")
        await vm.buildTaskPackages(in: tasks)
        let task = try TaskFile.read(in: try XCTUnwrap(vm.lastPackage?.root))
        XCTAssertEqual(task.scope?.day, "2026-10-26")
        XCTAssertEqual(task.photos.map(\.packagedName), ["a.jpg"])
        XCTAssertEqual(vm.freezeRecords.first?.marks.count, 2, "only the scope is frozen")
        XCTAssertFalse(vm.isFrozen(vm.images[2]))
    }

    func testAfterCreationTheListIsFrozenAndCannotBeChangedOrRebuilt() async throws {
        let vm = try await model()
        mark(vm, [.keep, .alternate, .reject])
        vm.selection = vm.images[0]
        vm.setFinalStyle(.leica)
        vm.setNote("保留现场的蓝调")
        await vm.buildTaskPackages(in: tasks)
        let root = try XCTUnwrap(vm.lastPackage?.root)
        let task = try TaskFile.read(in: root)
        XCTAssertEqual(task.photos.first?.style, .leica)
        XCTAssertEqual(task.photos.first?.note, "保留现场的蓝调")
        XCTAssertEqual(vm.freezeRecords.count, 1)
        XCTAssertEqual(vm.freezeRecords.first?.taskID, task.taskID)

        vm.selection = vm.images[0]
        vm.setMark(.alternate)
        XCTAssertEqual(vm.mark(of: vm.images[0]), .keep, "the frozen list (the kept photos) does not change")
        XCTAssertEqual(vm.freezeNotice, "Locked: this photo is in frozen task \(root.lastPathComponent). Start a new revision to change the list.")
        vm.setNote("changed")
        XCTAssertEqual(vm.requirement(of: vm.images[0]).note, "changed", "requirements stay editable after freezing (step 25)")
        vm.selection = vm.images[2]
        vm.setMark(.alternate)
        XCTAssertEqual(vm.mark(of: vm.images[2]), .alternate, "design review item 5: only kept photos are frozen")
        XCTAssertEqual(vm.taskBuildCheck.blockers, [.frozen(packageName: root.lastPathComponent, count: 1)])
        await vm.buildTaskPackages(in: tasks)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tasks.path), [root.lastPathComponent], "no second task")
        XCTAssertEqual(vm.revisableTask?.taskID, task.taskID)
    }

    func testARevisionChangesTheListInANewTaskAndCancellingRestoresTheFrozenList() async throws {
        let vm = try await model()
        mark(vm, [.keep, .alternate, .reject])
        await vm.buildTaskPackages(in: tasks)
        let old = try XCTUnwrap(vm.lastPackage?.root)
        let oldTree = try fingerprintTree(old)

        vm.startRevision()
        XCTAssertEqual(vm.nextRevisionNumber, 2)
        XCTAssertEqual(vm.revisionDefaultFolder?.standardizedFileURL.path, tasks.standardizedFileURL.path)
        mark(vm, [.keep, .keep, .reject])
        vm.selection = vm.images[1]
        vm.setNote("加进来")
        XCTAssertEqual(vm.mark(of: vm.images[1]), .keep, "editable while revising")
        vm.cancelRevision()
        XCTAssertNil(vm.revisionDraft)
        XCTAssertEqual(vm.mark(of: vm.images[1]), .alternate, "cancelling puts the frozen decision back")
        XCTAssertNil(vm.requirement(of: vm.images[1]).note)

        vm.startRevision()
        mark(vm, [.keep, .keep, .reject])
        XCTAssertTrue(vm.canBuildPackages)
        await vm.buildTaskPackages(in: tasks)
        let revision = try XCTUnwrap(vm.lastPackage?.root)
        XCTAssertEqual(revision.lastPathComponent, old.lastPathComponent + "_r02")
        let file = try TaskFile.read(in: revision)
        XCTAssertEqual(file.revisionOf?.packageName, old.lastPathComponent)
        XCTAssertEqual(file.photos.map(\.packagedName), ["a.jpg", "b.jpg"])
        XCTAssertEqual(try fingerprintTree(old), oldTree, "the old task is kept untouched")
        XCTAssertNil(vm.revisionDraft)
        XCTAssertEqual(vm.freezeRecords.map(\.revision), [1, 2])
        XCTAssertEqual(vm.freezeHolder(of: vm.images[1])?.revision, 2, "the revision now holds the list")
        XCTAssertEqual(vm.statusLines.primary, "Created revision r02 of \(old.lastPathComponent): \(revision.lastPathComponent)")
    }

    func testFreezeStateAndAnOpenRevisionSurviveARelaunch() async throws {
        var vm = try await model()
        mark(vm, [.keep, .alternate, .reject])
        await vm.buildTaskPackages(in: tasks)
        vm.startRevision()
        await vm.waitForPendingTaskStateSaves()

        vm = try await model()
        XCTAssertEqual(vm.freezeRecords.count, 1)
        XCTAssertEqual(vm.revisionDraft?.revision, 1, "the revision is still open")
        vm.cancelRevision()
        await vm.waitForPendingTaskStateSaves()
        vm = try await model()
        XCTAssertNil(vm.revisionDraft)
        XCTAssertTrue(vm.isFrozen(vm.images[0]))

        try Data("broken".utf8).write(to: TaskFreezeStore(appRoot: base.appendingPathComponent("AppSupport")).fileURL)
        vm = try await model()
        XCTAssertFalse(vm.freezeRecordsReadable)
        XCTAssertTrue(vm.taskBuildCheck.blockers.contains(.freezeRecordsUnreadable))
    }

    func testChineseTexts() throws {
        let zh = StatusStrings(bundle: try lprojBundle("zh-Hans"), timeZone: utc)
        let check = TaskFreezeRules.check(scopeKeys: ["a", "b"], marks: [:], records: [], revising: nil)
        XCTAssertEqual(zh.taskBuildBlocked(check), "无法建任务：还有 2 张照片未决定，请先全部决定。没有保留的照片，至少保留一张。")
        XCTAssertEqual(zh.blockerText(.frozen(packageName: "T", count: 3)), "3 张照片已在冻结的任务 T 中，要改名单请新建修订版。")
        XCTAssertEqual(zh.blockerText(.emptyScope), "当前范围里没有照片。")
        let parent = freezeRecord("A1", series: "A", ["a": .keep])
        XCTAssertEqual(zh.frozenBanner(parent), "名单已由任务 P_A1（r01）冻结。")
        XCTAssertEqual(zh.revisionBanner(parent, next: 2), "正在编辑 P_A1 的修订版 r02，旧任务保持不变。")
        XCTAssertEqual(zh.frozenPhotoNotice(parent), "已锁定：这张照片在冻结的任务 P_A1 中。要改名单请新建修订版。")
        XCTAssertEqual(zh.text("New Revision…"), "新建修订版…")
    }
}
