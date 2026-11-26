import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

// MARK: - Pure parts

final class TaskPackageModelTests: XCTestCase {
    func testEachEngineFollowsItsOwnFolderHabits() {
        let lightroom = TaskPackageLayout.layout(for: .lightroom)
        XCTAssertEqual(lightroom.allFolders, ["Export", "Import", "Notes"])
        XCTAssertEqual(lightroom.photoPath("DSC1.ARW"), "Import/DSC1.ARW")
        XCTAssertEqual(lightroom.sidecarPath("DSC1.ARW"), "Import/DSC1.xmp")
        XCTAssertTrue(lightroom.writesXMPSidecarsForRAW)

        let captureOne = TaskPackageLayout.layout(for: .captureOne)
        XCTAssertEqual(captureOne.allFolders, ["Capture", "Notes", "Output", "Selects", "Trash"])
        XCTAssertEqual(captureOne.photoPath("DSC1.ARW"), "Selects/DSC1.ARW")
        XCTAssertEqual(captureOne.notesPath("DSC1.ARW"), "Notes/DSC1_处理要求.txt")
        XCTAssertFalse(captureOne.writesXMPSidecarsForRAW)
        XCTAssertNotEqual(lightroom.photosFolder, captureOne.photosFolder)
        XCTAssertEqual(DarkroomEngine.allCases.map(\.folderName), ["Lightroom", "CaptureOne"])
    }

    func testNamesStayUniqueOnACaseInsensitiveVolume() {
        let urls = ["/a/IMG_1.jpg", "/b/img_1.JPG", "/c/IMG_1.ARW", "/d/x.png", "/e/IMG_1-2.jpg"].map { URL(fileURLWithPath: $0) }
        XCTAssertEqual(TaskPackageNaming.uniqueNames(for: urls),
                       ["IMG_1.jpg", "img_1-2.JPG", "IMG_1-3.ARW", "x.png", "IMG_1-2-2.jpg"])
        XCTAssertEqual(TaskPackageNaming.uniqueNames(for: []), [])
    }

    func testRequirementsSheetCarriesSelectionSceneAndSuggestions() {
        let item = TaskPackageItem(
            source: URL(fileURLWithPath: "/Pictures/2026_07_14/DSC0001.ARW"), mark: .keep, label: .mixed,
            suggestions: [.recoverHighlights(fraction: 0.031), .straighten(degrees: 2.46, direction: .clockwise)]
        )
        let text = TaskSheet.render(item: item, packagedName: "DSC0001.ARW", engine: .captureOne,
                                    packageName: "Darkroom_x", createdAt: verifiedAt, timeZone: utc)
        let lines = text.components(separatedBy: "\n")
        XCTAssertEqual(lines.first, "处理要求")
        for expected in ["软件：Capture One", "照片：DSC0001.ARW", "原图：/Pictures/2026_07_14/DSC0001.ARW", "选片：保留",
                         "场景：人景混合", "生成时间：2026-10-26 07:33:20 +00:00",
                         "• 压低高光，恢复溢出区域细节（约 3.1% 像素溢出）", "• 顺时针旋转 2.5° 校正水平",
                         "在 Capture One 会话中处理 Selects/；输出到 Output/。"] {
            XCTAssertTrue(lines.contains(expected), expected)
        }
        let bare = TaskSheet.render(item: TaskPackageItem(source: URL(fileURLWithPath: "/p/a.jpg"), mark: .alternate),
                                    packagedName: "a.jpg", engine: .lightroom, packageName: "p", createdAt: verifiedAt, timeZone: utc)
        XCTAssertTrue(bare.contains("选片：备选") && bare.contains("场景：未分析") && bare.contains("（无系统建议）"))
        XCTAssertTrue(bare.contains("在 Lightroom 中导入 Import/ 文件夹；导出到 Export/。"))
    }

    func testXMPSidecarRatingAndEscaping() throws {
        XCTAssertEqual([CullMark.keep, .alternate].map(XMPSidecar.rating), [5, 3])
        let xmp = XMPSidecar.render(fileName: "a&b<\"1\">.ARW", mark: .keep)
        XCTAssertTrue(xmp.contains(#"xmp:Rating="5""#))
        XCTAssertTrue(xmp.contains("a&amp;b&lt;&quot;1&quot;&gt;.ARW"))
        XCTAssertTrue(XMLParser(data: Data(xmp.utf8)).parse(), "the sidecar is well-formed XML")
    }
}

// MARK: - Building real packages

final class TaskPackageBuilderTests: XCTestCase {
    private var base: URL!
    private var photos: URL!
    private var destination: URL!
    private var layout: RoundTripLayout!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomPackages-\(UUID().uuidString)", isDirectory: true)
        photos = base.appendingPathComponent("Pictures/2026_07_14", isDirectory: true)
        destination = base.appendingPathComponent("Tasks", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        layout = RoundTripLayout(root: base.appendingPathComponent("AppSupport", isDirectory: true))
    }

    override func tearDownWithError() throws {
        removeTree(base)
    }

    private func originals() throws -> [TaskPackageItem] {
        try ImportFixtures.write(.meadow(variant: 0), to: photos.appendingPathComponent("IMG_0001.jpg"), exifDate: "2026:07:14 09:00:00")
        try MetricsFixtures.write(.horizon(degrees: 5), to: photos.appendingPathComponent("IMG_0002.png"))
        let raw = photos.appendingPathComponent("DSC0003.ARW")
        try Data((0..<4096).map { UInt8($0 % 251) }).write(to: raw)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: raw.path)
        return [
            TaskPackageItem(source: photos.appendingPathComponent("IMG_0001.jpg"), mark: .keep, label: .landscape),
            TaskPackageItem(source: photos.appendingPathComponent("IMG_0002.png"), mark: .keep, label: .landscape,
                            suggestions: [.straighten(degrees: 5, direction: .clockwise)]),
            TaskPackageItem(source: raw, mark: .keep, label: nil)
        ]
    }

    private func builder(copier: TaskPackageBuilder.Copier? = nil) -> TaskPackageBuilder {
        if let copier { return TaskPackageBuilder(layout: layout, copier: copier, clock: { verifiedAt }, timeZone: utc) }
        return TaskPackageBuilder(layout: layout, clock: { verifiedAt }, timeZone: utc)
    }

    private func tree(_ root: URL) -> [String] {
        (FileManager.default.enumerator(atPath: root.path)?.allObjects as? [String] ?? []).sorted()
    }

    func testBuildsBothPackagesWithCopiesNotesAndCheckableManifests() throws {
        let items = try originals()
        let before = try items.map { try FileFingerprinter.fingerprint(of: $0.source) }

        let result = try builder().build(items: items, packageName: "Darkroom_2026_07_14", in: destination)

        XCTAssertEqual(result.root.lastPathComponent, "Darkroom_2026_07_14")
        XCTAssertEqual(tree(result.engineRoot(.lightroom)), [
            "Export", "Export/v001", "Import", "Import/DSC0003.ARW", "Import/DSC0003.xmp", "Import/IMG_0001.jpg", "Import/IMG_0002.png",
            "Notes", "Notes/DSC0003_处理要求.txt", "Notes/IMG_0001_处理要求.txt", "Notes/IMG_0002_处理要求.txt",
            "task-manifest.json"
        ])
        XCTAssertEqual(tree(result.engineRoot(.captureOne)), [
            "Capture", "Notes", "Notes/DSC0003_处理要求.txt", "Notes/IMG_0001_处理要求.txt", "Notes/IMG_0002_处理要求.txt",
            "Output", "Output/v001", "Selects", "Selects/DSC0003.ARW", "Selects/IMG_0001.jpg", "Selects/IMG_0002.png", "Trash",
            "task-manifest.json"
        ])

        for engine in DarkroomEngine.allCases {
            let root = result.engineRoot(engine)
            let manifest = try TaskPackageVerifier.readManifest(in: root)
            XCTAssertEqual(manifest, result.manifests[engine])
            XCTAssertEqual(manifest.engine, engine)
            XCTAssertEqual(manifest.entries.map(\.sourcePath), items.map(\.source.path))
            XCTAssertEqual(manifest.entries.map(\.persistencePath), items.map { CullKey.of($0.source) })
            XCTAssertEqual(manifest.entries.map(\.sha256), before.map(\.sha256), "copies are byte-identical to the originals")
            XCTAssertEqual(TaskPackageVerifier.verify(engineRoot: root), [], "\(engine): package matches its manifest")
            for entry in manifest.entries {
                XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(entry.copyPath)),
                               try Data(contentsOf: URL(fileURLWithPath: entry.sourcePath)))
                let mode = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(entry.copyPath).path)[.posixPermissions] as? NSNumber
                XCTAssertEqual(mode?.intValue, 0o644, "copies are editable even when the original is read-only")
            }
        }
        XCTAssertEqual(result.manifests[.lightroom]?.entries.compactMap(\.sidecarPath), ["Import/DSC0003.xmp"], "sidecars only for RAW")
        XCTAssertEqual(result.manifests[.captureOne]?.entries.compactMap(\.sidecarPath), [])
        let notes = try String(contentsOf: result.engineRoot(.lightroom).appendingPathComponent("Notes/IMG_0002_处理要求.txt"), encoding: .utf8)
        XCTAssertTrue(notes.contains("• 顺时针旋转 5.0° 校正水平"))

        XCTAssertEqual(try items.map { try FileFingerprinter.fingerprint(of: $0.source) }, before, "originals are only read")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: photos.path).sorted(),
                       ["DSC0003.ARW", "IMG_0001.jpg", "IMG_0002.png"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["Darkroom_2026_07_14"], "no staging left")
    }

    func testVerifierReportsTamperingMissingAndUnlistedFiles() throws {
        let result = try builder().build(items: try originals(), packageName: "P", in: destination)
        let root = result.engineRoot(.captureOne)
        try Data("tampered".utf8).write(to: root.appendingPathComponent("Selects/IMG_0001.jpg"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("Notes/IMG_0002_处理要求.txt"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("Trash"))
        try Data("x".utf8).write(to: root.appendingPathComponent("Selects/extra.jpg"))

        XCTAssertEqual(Set(TaskPackageVerifier.verify(engineRoot: root)), Set([
            .contentMismatch("Selects/IMG_0001.jpg"), .missingFile("Notes/IMG_0002_处理要求.txt"),
            .missingFolder("Trash"), .unlistedFile("Selects/extra.jpg")
        ]))
        XCTAssertEqual(TaskPackageVerifier.verify(engineRoot: result.engineRoot(.lightroom)), [], "the other package is untouched")
        XCTAssertEqual(TaskPackageVerifier.verify(engineRoot: destination), [.unreadableManifest])
    }

    func testGuardrailRefusesThePhotoFolderAndAppStorage() throws {
        let items = try originals()
        XCTAssertThrowsError(try builder().build(items: items, packageName: "P", in: photos)) {
            XCTAssertEqual($0 as? ExportError, .rejected(.insideOriginalFolder))
        }
        XCTAssertThrowsError(try builder().build(items: items, packageName: "P", in: layout.roundTripDirectory)) {
            XCTAssertEqual($0 as? ExportError, .rejected(.insideRoundTripStorage))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: photos.path).sorted(),
                       ["DSC0003.ARW", "IMG_0001.jpg", "IMG_0002.png"])
    }

    func testFailuresLeaveNothingAndExistingPackagesAreNotOverwritten() throws {
        let items = try originals()
        struct DiskFull: Error {}
        let calls = Counter()
        let failing = builder { source, target in
            if calls.increment() == 4 { throw DiskFull() } // fail during the Capture One package
            try FileManager.default.copyItem(at: source, to: target)
        }
        XCTAssertThrowsError(try failing.build(items: items, packageName: "P", in: destination))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), [], "no package and no staging folder")

        _ = try builder().build(items: items, packageName: "P", in: destination)
        let manifestBefore = try Data(contentsOf: destination.appendingPathComponent("P/Lightroom/task-manifest.json"))
        XCTAssertThrowsError(try builder().build(items: items, packageName: "P", in: destination)) {
            XCTAssertEqual($0 as? TaskPackageError, .packageExists(self.destination.appendingPathComponent("P").path))
        }
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("P/Lightroom/task-manifest.json")), manifestBefore)

        XCTAssertThrowsError(try builder().build(items: [], packageName: "Q", in: destination)) {
            XCTAssertEqual($0 as? TaskPackageError, .emptySelection)
        }
        let rejected = TaskPackageItem(source: items[0].source, mark: .reject)
        XCTAssertThrowsError(try builder().build(items: [rejected], packageName: "Q", in: destination)) {
            XCTAssertEqual($0 as? TaskPackageError, .rejectMarkedPhoto(rejected.source.path))
        }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() -> Int { lock.withLock { value += 1; return value } }
}

// MARK: - View model

private final class RecordingPackageBuilder: TaskPackageBuilding, @unchecked Sendable {
    private let lock = NSLock()
    var failure: Error?
    private var _calls: [([TaskPackageItem], String, URL)] = []
    var calls: [([TaskPackageItem], String, URL)] { lock.withLock { _calls } }

    func build(items: [TaskPackageItem], packageName: String, in destination: URL) throws -> TaskPackageResult {
        lock.withLock { _calls.append((items, packageName, destination)) }
        if let failure { throw failure }
        return TaskPackageResult(root: destination.appendingPathComponent(packageName), manifests: [:])
    }
}

@MainActor
final class TaskPackageViewModelTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomPkgVM-\(UUID().uuidString)/2026_07_14", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["a.jpg", "b.jpg", "c.jpg", "d.jpg"] { try Data(name.utf8).write(to: folder.appendingPathComponent(name)) }
    }

    override func tearDownWithError() throws {
        removeTree(folder.deletingLastPathComponent())
    }

    private func model(_ builder: RecordingPackageBuilder, language: String = "en") async throws -> DarkroomViewModel {
        let vm = DarkroomViewModel(service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
                                   strings: StatusStrings(bundle: try lprojBundle(language), timeZone: utc),
                                   packageBuilder: builder, clock: { verifiedAt })
        await vm.open(folder: folder)
        return vm
    }

    func testOnlyKeptPhotosArePackagedAndNoticeIsShown() async throws {
        let builder = RecordingPackageBuilder()
        let vm = try await model(builder)
        XCTAssertFalse(vm.canBuildPackages, "nothing kept yet")

        for (index, mark) in [CullMark.keep, .alternate, .reject, .keep].enumerated() {
            vm.selection = vm.images[index]
            vm.setMark(mark)
        }
        XCTAssertEqual(vm.packageItems.map(\.source.lastPathComponent), ["a.jpg", "d.jpg"])
        XCTAssertTrue(vm.canBuildPackages)

        let target = URL(fileURLWithPath: "/tmp/Tasks", isDirectory: true)
        await vm.buildTaskPackages(in: target)

        XCTAssertEqual(builder.calls.count, 1)
        XCTAssertEqual(builder.calls.first?.0.map(\.mark), [.keep, .keep])
        XCTAssertEqual(builder.calls.first?.1, "Darkroom_2026_07_14_20261026-0733")
        XCTAssertEqual(vm.statusLines.primary,
                       "Created Lightroom and Capture One packages for 2 photos: Darkroom_2026_07_14_20261026-0733 in Tasks")
        XCTAssertNil(vm.errorMessage)
    }

    func testRefusedPackageShowsTheGuardrailReason() async throws {
        let builder = RecordingPackageBuilder()
        builder.failure = ExportError.rejected(.insideOriginalFolder)
        let vm = try await model(builder, language: "zh-Hans")
        for (index, mark) in [CullMark.keep, .reject, .reject, .alternate].enumerated() {
            vm.selection = vm.images[index]
            vm.setMark(mark)
        }

        await vm.buildTaskPackages(in: folder)

        XCTAssertEqual(vm.errorMessage, "导出被拒绝：这个文件夹里放着原图，请换一个文件夹，保持照片目录干净。")
        XCTAssertNil(vm.lastPackage)
        XCTAssertFalse(vm.isBuildingPackages)
    }
}
