import CoreGraphics
import Foundation
import ImageIO
import RoundTripKit
import UniformTypeIdentifiers
import XCTest
@testable import DarkroomCore

/// Acceptance cases of the original spec (轻选片 软件需求规格说明书 §17) that can run as unit
/// tests and were not already covered by a dedicated test. Each test is named after its case.
/// The mapping of every case (including those covered elsewhere or needing the GUI or the
/// external developers) is in `验收核对与总验证清单.md`.
final class AcceptanceTests: XCTestCase {
    private var base: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomAcceptance-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { removeTree(base) }

    private func folder(_ path: String) throws -> URL {
        let url = base.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func task(_ names: [String], labels: [SceneLabel?]? = nil, name: String = "Task", in tasks: String = "Tasks",
                      photos photosPath: String = "Pictures") throws -> URL {
        let photos = try folder(photosPath)
        for file in names { try Data("original \(file)".utf8).write(to: photos.appendingPathComponent(file)) }
        let items = names.enumerated().map { index, file in
            TaskPackageItem(source: photos.appendingPathComponent(file), mark: .keep, label: labels?[index] ?? nil)
        }
        return try TaskPackageBuilder(layout: RoundTripLayout(root: base.appendingPathComponent("AppSupport")), clock: { verifiedAt },
                                      timeZone: utc).build(items: items, packageName: name, in: try folder(tasks)).root
    }

    private func sample(_ root: URL, _ engine: DarkroomEngine, _ version: Int, _ name: String) throws {
        let folder = root.appendingPathComponent(DualReviewLogic.versionFolder(engine: engine, version: version), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("\(engine) v\(version) \(name)".utf8).write(to: folder.appendingPathComponent(name))
    }

    private func tree(_ root: URL) throws -> [String: String] {
        var result: [String: String] = [:]
        for case let relative as String in FileManager.default.enumerator(atPath: root.path) ?? NSEnumerator() {
            let url = root.appendingPathComponent(relative)
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            result[relative] = isDirectory.boolValue ? "dir" : try FileFingerprinter.fingerprint(of: url).sha256
        }
        return result
    }

    /// A-01: an EXIF-rotated photo is shown upright (portrait), not stretched.
    func testA01PreviewAppliesTheEXIFOrientation() throws {
        let url = base.appendingPathComponent("rotated.jpg")
        let context = try XCTUnwrap(CGContext(data: nil, width: 120, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 60))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 6] as CFDictionary) // stored landscape, shot portrait
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let preview = try XCTUnwrap(ImageThumbnailer.image(at: url, maxPixelSize: 240))
        XCTAssertEqual(preview.width, 60)
        XCTAssertEqual(preview.height, 120, "upright portrait, same aspect ratio")
    }

    /// A-02: similar photos group within a day; missing features or another day never merge.
    func testA02GroupsOnlySimilarPhotosOfTheSameDay() {
        func photo(_ name: String, _ day: String, _ feature: [Float]?) -> PhotoAnalysis {
            PhotoAnalysis(url: URL(fileURLWithPath: "/p/\(name)"), capture: CaptureTime(date: verifiedAt, dayKey: day, source: .exifOriginal),
                          faceBoxes: [], label: .landscape, feature: feature)
        }
        let days = PhotoGrouping.build([
            photo("a.jpg", "2026-10-26", [1, 0]), photo("b.jpg", "2026-10-26", [1, 0]),
            photo("c.jpg", "2026-10-26", nil), photo("d.jpg", "2026-10-26", nil),
            photo("e.jpg", "2026-10-27", [1, 0]), photo("f.jpg", "2026-10-26", [0, 1]),
        ])
        let groups = days.map { $0.groups.map { $0.photos.map(\.lastPathComponent) } }
        XCTAssertEqual(groups, [[["a.jpg", "b.jpg"], ["c.jpg"], ["d.jpg"], ["f.jpg"]], [["e.jpg"]]])
    }

    /// A-08: two separate tasks of the same date get separate work folders; the first is untouched.
    func testA08TwoTasksOfTheSameDateHaveTheirOwnWorkspaces() throws {
        let first = try task(["a.jpg"], name: "Darkroom_2026-10-26_A")
        let before = try tree(first)
        let second = try task(["b.jpg"], name: "Darkroom_2026-10-26_B", photos: "Pictures2")
        let one = try TaskFile.read(in: first), two = try TaskFile.read(in: second)
        XCTAssertNotEqual(one.taskID, two.taskID)
        XCTAssertNotEqual(one.seriesID, two.seriesID, "separate tasks, not revisions")
        XCTAssertTrue(Set(one.workspaces.map(\.workspaceID)).isDisjoint(with: two.workspaces.map(\.workspaceID)))
        for engine in DarkroomEngine.allCases {
            XCTAssertNotEqual(first.appendingPathComponent(engine.folderName).path, second.appendingPathComponent(engine.folderName).path)
        }
        XCTAssertEqual(try tree(first), before)
    }

    /// A-13: originals deleted, the task opened from its `task.json`: copies, review and share come back.
    func testA13OpeningTaskJSONAfterTheSourceFolderIsGone() throws {
        let root = try task(["a.jpg", "b.jpg"], labels: [.people, .landscape])
        try sample(root, .lightroom, 1, "a.jpg")
        _ = try DualReviewService(clock: { verifiedAt }).approve(packageRoot: root, packagedName: "a.jpg", engine: .lightroom)
        _ = try TaskShareService(clock: { verifiedAt }).setScope(packageRoot: root, packagedName: "a.jpg", scope: .friends)
        try FileManager.default.removeItem(at: base.appendingPathComponent("Pictures"))

        let opened = try TaskOpener(clock: { verifiedAt }).open(root.appendingPathComponent(TaskFile.fileName))
        XCTAssertEqual(opened.root.standardizedFileURL.path, root.standardizedFileURL.path)
        XCTAssertEqual(opened.missingCopyCount, 0)
        XCTAssertEqual(opened.photos[0].lightroom?.status, .satisfied)
        XCTAssertEqual(opened.photos.map { $0.share?.scope }, [.friends, .sceneryStillLife])
        XCTAssertEqual(opened.taskFile?.photoCount, 2)
        XCTAssertTrue(opened.counts?.isConsistent == true)
    }

    /// A-17: only Lightroom satisfied → Lightroom by default; a manual Capture One choice survives a reopen.
    func testA17SatisfiedDefaultThenManualOverrideSurvivesAReopen() throws {
        let root = try task(["a.jpg"])
        try sample(root, .lightroom, 1, "a.jpg")
        try sample(root, .captureOne, 1, "a.jpg")
        _ = try DualReviewService(clock: { verifiedAt }).approve(packageRoot: root, packagedName: "a.jpg", engine: .lightroom)
        let service = TaskShareService(clock: { verifiedAt }, timeZone: utc)
        var item = try service.load(packageRoot: root).items[0]
        XCTAssertEqual(item.source, .satisfied)
        XCTAssertEqual(item.outputs.map(\.engine), [.lightroom])

        _ = try service.toggleOutput(packageRoot: root, packagedName: "a.jpg", relativePath: "CaptureOne/Output/v001/a.jpg")
        _ = try service.toggleOutput(packageRoot: root, packagedName: "a.jpg", relativePath: "Lightroom/Export/v001/a.jpg")
        item = try TaskShareService(clock: { verifiedAt }, timeZone: utc).load(packageRoot: root).items[0]
        XCTAssertEqual(item.source, .manual)
        XCTAssertEqual(item.outputs.map(\.engine), [.captureOne], "still the manual choice after reopening")
    }

    /// A-18: 10 shareable photos with both engines → 10 photos and 20 files, also in the package.
    func testA18TenPhotosWithBothEnginesAreTwentyFiles() throws {
        let names = (1...10).map { String(format: "IMG_%04d.jpg", $0) }
        let root = try task(names, labels: Array(repeating: .landscape, count: 10))
        for name in names {
            try sample(root, .lightroom, 1, name)
            try sample(root, .captureOne, 1, name)
        }
        let service = TaskShareService(clock: { verifiedAt }, timeZone: utc)
        let summary = try service.load(packageRoot: root).summary
        XCTAssertEqual(summary.photos, 10)
        XCTAssertEqual(summary.files, 20)
        let result = try service.build(packageRoot: root)
        XCTAssertEqual(result.manifest.photoCount, 10)
        XCTAssertEqual(result.manifest.fileCount, 20)
        for engine in ["Lightroom", "CaptureOne"] {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: result.folder.appendingPathComponent("Photos/\(engine)/v001").path).count, 10)
        }
    }

    /// A-19: an unticked version, a chosen file that went missing, a 2048px copy and an "only me"
    /// photo all stay out of the package.
    func testA19UnselectedMissing2048pxAndPrivateStayOut() throws {
        let root = try task(["a.jpg", "b.jpg", "c.jpg", "d.jpg"], labels: Array(repeating: .landscape, count: 4))
        let service = TaskShareService(clock: { verifiedAt }, timeZone: utc)
        // a: both engines, Capture One unticked.
        try sample(root, .lightroom, 1, "a.jpg")
        try sample(root, .captureOne, 1, "a.jpg")
        _ = try service.toggleOutput(packageRoot: root, packagedName: "a.jpg", relativePath: "CaptureOne/Output/v001/a.jpg")
        // b: chosen Lightroom output deleted afterwards.
        try sample(root, .lightroom, 1, "b.jpg")
        _ = try service.toggleOutput(packageRoot: root, packagedName: "b.jpg", relativePath: "CaptureOne/Output/v001/b.jpg")
        try FileManager.default.removeItem(at: root.appendingPathComponent("Lightroom/Export/v001/b.jpg"))
        // c: only a 2048px web copy.
        try sample(root, .lightroom, 1, "c_2048px.jpg")
        XCTAssertNil(DualReviewLogic.sampleMatch(packagedName: "c.jpg", candidates: ["c_2048px.jpg", "C-2048PX.JPG"]))
        // d: has an output but is "only me".
        try sample(root, .lightroom, 1, "d.jpg")
        _ = try service.setScope(packageRoot: root, packagedName: "d.jpg", scope: .privateOnly)

        let items = try service.load(packageRoot: root).items
        XCTAssertEqual(items.map { $0.outputs.map(\.relativePath) }, [["Lightroom/Export/v001/a.jpg"], [], [], ["Lightroom/Export/v001/d.jpg"]])
        let result = try service.build(packageRoot: root)
        XCTAssertEqual(result.manifest.files.map(\.copiedPath), ["Photos/Lightroom/v001/a.jpg"])
        XCTAssertEqual(result.manifest.excludedPrivate, 1)
        XCTAssertEqual(result.manifest.excludedMissingOutputs, 2)
    }

    /// A-21 / spec §16: a damaged task.json is reported, kept as it was, and the task still opens.
    func testA21DamagedTaskJSONIsReportedAndKept() throws {
        let root = try task(["a.jpg"])
        let damaged = Data("{ not json".utf8)
        try damaged.write(to: root.appendingPathComponent(TaskFile.fileName))
        let opened = try TaskOpener(clock: { verifiedAt }).open(root)
        XCTAssertNil(opened.taskFile)
        XCTAssertNotNil(opened.taskFileError, "not silently treated as an old task")
        XCTAssertEqual(opened.photos.count, 1, "photos still come from the engine manifests")
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(TaskFile.fileName)), damaged)
        XCTAssertThrowsError(try TaskRequirementSync().update(
            taskRoot: root, persistencePath: CullKey.of(base.appendingPathComponent("Pictures/a.jpg")),
            requirement: FinalRequirement(style: .zeiss, styleIsDefault: true, suggestions: [], note: nil)))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(TaskFile.fileName)), damaged, "never overwritten")
        XCTAssertNil(try TaskOpener(clock: { verifiedAt }).open(try self.task(["b.jpg"], name: "Fine", photos: "P2")).taskFileError)
    }
}

/// A-03: marks set, some photos undecided, relaunch: marks come back and culling continues
/// with the first stack that is not finished.
@MainActor
final class AcceptanceViewModelTests: XCTestCase {
    private struct PairImporter: PhotoImporting {
        func importPhotos(_ urls: [URL]) -> ImportResult {
            let analyses = urls.map { url in
                PhotoAnalysis(url: url, capture: CaptureTime(date: verifiedAt, dayKey: "2026-10-26", source: .exifOriginal),
                              faceBoxes: [], label: .landscape, feature: ["a.jpg", "b.jpg"].contains(url.lastPathComponent) ? [1, 0] : [0, 1])
            }
            return ImportResult(days: PhotoGrouping.build(analyses), analyses: Dictionary(uniqueKeysWithValues: analyses.map { ($0.url, $0) }))
        }
    }

    func testA03MarksSurviveARelaunchAndCullingContinuesAtTheUnfinishedStack() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomAcceptanceVM-\(UUID().uuidString)", isDirectory: true)
        defer { removeTree(base) }
        let photos = base.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        for name in ["a.jpg", "b.jpg", "c.jpg", "d.jpg"] { try Data(name.utf8).write(to: photos.appendingPathComponent(name)) }
        let store = CullStore(appRoot: base.appendingPathComponent("AppSupport"))
        func launch() async throws -> DarkroomViewModel {
            let vm = DarkroomViewModel(service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
                                       strings: StatusStrings(bundle: try lprojBundle("en"), timeZone: utc),
                                       cullStore: store, importer: PairImporter())
            await vm.restoreSessions()
            await vm.open(folder: photos)
            await vm.waitForImport()
            return vm
        }
        var vm = try await launch()
        for (name, mark) in [("a.jpg", CullMark.keep), ("b.jpg", .reject), ("c.jpg", .keep)] {
            vm.selection = vm.images.first { $0.lastPathComponent == name }
            vm.setMark(mark)
        }
        await vm.waitForPendingCullSaves()

        vm = try await launch()
        XCTAssertEqual(vm.images.map { vm.mark(of: $0) }, [.keep, .reject, .keep, nil])
        let next = try XCTUnwrap(PhotoStacking.nextUndecided(after: nil, in: vm.visibleStacks, marks: vm.marks))
        XCTAssertEqual(Set(next.photos.map(\.lastPathComponent)), ["c.jpg", "d.jpg"])
    }
}
