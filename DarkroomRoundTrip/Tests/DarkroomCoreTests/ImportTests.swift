import CoreGraphics
import Foundation
import ImageIO
import RoundTripKit
import XCTest
@testable import DarkroomCore

// MARK: - Capture date (pure)

final class CaptureDateTests: XCTestCase {
    private let shanghai = TimeZone(identifier: "Asia/Shanghai")!

    func testParsesExifWallClockDay() throws {
        let parsed = try XCTUnwrap(CaptureDateParser.parse("2026:07:14 23:50:05", fallbackTimeZone: shanghai))
        XCTAssertEqual(parsed.dayKey, "2026-07-14")
        XCTAssertEqual(parsed.source, .exifOriginal)
        XCTAssertEqual(parsed.date, Date(timeIntervalSince1970: 1_784_044_205)) // 2026-07-14 15:50:05 UTC
    }

    func testOffsetChangesInstantButNotTheDay() throws {
        let parsed = try XCTUnwrap(CaptureDateParser.parse("2026:07:14 23:50:05", offset: "-05:00", fallbackTimeZone: shanghai))
        XCTAssertEqual(parsed.dayKey, "2026-07-14", "the day is the camera's local day")
        XCTAssertEqual(parsed.date, Date(timeIntervalSince1970: 1_784_091_005)) // 2026-07-15 04:50:05 UTC
        XCTAssertEqual(CaptureDateParser.timeZone(fromOffset: "+08:00")?.secondsFromGMT(), 28_800)
        XCTAssertEqual(CaptureDateParser.timeZone(fromOffset: "Z")?.secondsFromGMT(), 0)
        XCTAssertNil(CaptureDateParser.timeZone(fromOffset: "0800"))
    }

    func testRejectsInvalidDates() {
        for bad in ["", "0000:00:00 00:00:00", "2026:02:30 10:00:00", "2026:13:01 10:00:00", "2026-07-14 10:00", "2026:07:14 25:00:00"] {
            XCTAssertNil(CaptureDateParser.parse(bad, fallbackTimeZone: shanghai), bad)
        }
    }

    func testReaderPrefersExifThenTiffThenFileDate() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("capture-\(UUID().uuidString).jpg")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let modified = Date(timeIntervalSince1970: 1_784_044_205)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)

        let exif: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:07:01 08:00:00"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFDateTime: "2026:07:02 08:00:00"]
        ]
        XCTAssertEqual(CaptureDateReader.read(properties: exif, fileURL: file, timeZone: shanghai).dayKey, "2026-07-01")
        let tiffOnly: [CFString: Any] = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFDateTime: "2026:07:02 08:00:00"]]
        let fromTIFF = CaptureDateReader.read(properties: tiffOnly, fileURL: file, timeZone: shanghai)
        XCTAssertEqual([fromTIFF.dayKey, fromTIFF.source.rawValue], ["2026-07-02", "tiffDateTime"])
        let fromFile = CaptureDateReader.read(properties: nil, fileURL: file, timeZone: shanghai)
        XCTAssertEqual(fromFile.source, .fileModification)
        XCTAssertEqual(fromFile.dayKey, "2026-07-14")
        XCTAssertEqual(fromFile.date, modified)
    }
}

// MARK: - Scene labels (pure)

final class SceneClassifierTests: XCTestCase {
    private func box(_ side: Double, x: Double = 0.1, y: Double = 0.1) -> CGRect {
        CGRect(x: x, y: y, width: side, height: side)
    }

    func testNoFaceIsLandscapeAndNoiseFacesAreIgnored() {
        XCTAssertEqual(SceneClassifier.classify(faceBoxes: []), .landscape)
        XCTAssertEqual(SceneClassifier.classify(faceBoxes: [box(0.03), box(0.04)]), .landscape, "faces < 0.2 % of the frame are noise")
    }

    func testLargeFaceOrGroupIsPeople() {
        XCTAssertEqual(SceneClassifier.classify(faceBoxes: [box(0.25)]), .people, "6.25 % of the frame")
        XCTAssertEqual(SceneClassifier.classify(faceBoxes: [box(0.2)]), .people, "exactly 4 %")
        XCTAssertEqual(SceneClassifier.classify(faceBoxes: Array(repeating: box(0.06), count: 4)), .people, "group of four")
    }

    func testSmallFacesInASceneAreMixed() {
        XCTAssertEqual(SceneClassifier.classify(faceBoxes: [box(0.1)]), .mixed, "1 % of the frame")
        XCTAssertEqual(SceneClassifier.classify(faceBoxes: Array(repeating: box(0.06), count: 3)), .mixed)
    }

    func testBoxesAreClippedToTheFrame() {
        XCTAssertEqual(SceneClassifier.area(CGRect(x: 0.9, y: 0.9, width: 0.4, height: 0.4)), 0.01, accuracy: 1e-9)
        XCTAssertEqual(SceneClassifier.area(CGRect(x: 2, y: 2, width: 1, height: 1)), 0)
        XCTAssertEqual(SceneClassifier.classify(faceBoxes: [CGRect(x: 0.95, y: 0.95, width: 0.5, height: 0.5)]), .mixed)
    }

    func testGroupMajorityAndTies() {
        XCTAssertEqual(SceneClassifier.majority([.landscape, .landscape, .people]), .landscape)
        XCTAssertEqual(SceneClassifier.majority([.landscape, .mixed]), .mixed, "tie prefers mixed over landscape")
        XCTAssertEqual(SceneClassifier.majority([.people, .mixed, nil]), .people, "tie prefers people")
        XCTAssertNil(SceneClassifier.majority([nil, nil]))
        XCTAssertNil(SceneClassifier.majority([]))
    }
}

// MARK: - Clustering and grouping (pure)

final class FeatureClusteringTests: XCTestCase {
    private func unit(_ values: Float...) -> [Float] { FeatureClustering.normalized(values)! }

    func testNormalizeAndDistance() {
        XCTAssertEqual(FeatureClustering.normalized([3, 4]), [0.6, 0.8])
        XCTAssertNil(FeatureClustering.normalized([0, 0]))
        XCTAssertEqual(FeatureClustering.distance([1, 0], [0, 1])!, Float(2).squareRoot(), accuracy: 1e-6)
        XCTAssertNil(FeatureClustering.distance([1], [1, 0]))
    }

    func testThresholdIsInclusiveAndLinkageIsTransitive() {
        let a = unit(1, 0), b = unit(0.95, 0.31), c = unit(0.81, 0.59), far = unit(-1, 0)
        let ab = FeatureClustering.distance(a, b)!
        XCTAssertEqual(FeatureClustering.cluster([a, b], threshold: ab), [[0, 1]], "distance == threshold links")
        XCTAssertEqual(FeatureClustering.cluster([a, b], threshold: ab - 0.001), [[0], [1]])
        // a–b and b–c are close, a–c is not: single linkage still joins all three.
        let threshold: Float = 0.35
        XCTAssertGreaterThan(FeatureClustering.distance(a, c)!, threshold)
        XCTAssertEqual(FeatureClustering.cluster([c, far, a, b], threshold: threshold), [[0, 2, 3], [1]])
    }

    func testMissingVectorsStayAloneAndOrderIsDeterministic() {
        let a = unit(1, 0)
        XCTAssertEqual(FeatureClustering.cluster([nil, a, nil, a]), [[0], [1, 3], [2]])
        XCTAssertEqual(FeatureClustering.cluster([]), [])
    }

    func testBuildGroupsByDayThenSimilarityInTimeOrder() {
        func photo(_ name: String, _ day: String, _ minute: Int, _ vector: [Float]?, _ label: SceneLabel?) -> PhotoAnalysis {
            let date = CaptureDateParser.parse("\(day.replacingOccurrences(of: "-", with: ":")) 10:\(String(format: "%02d", minute)):00",
                                               fallbackTimeZone: TimeZone(identifier: "UTC")!)!.date
            return PhotoAnalysis(url: URL(fileURLWithPath: "/p/\(name)"),
                                 capture: CaptureTime(date: date, dayKey: day, source: .exifOriginal),
                                 faceBoxes: [], label: label, feature: vector)
        }
        let sky = unit(1, 0), city = unit(0, 1)
        let days = PhotoGrouping.build([
            photo("d.jpg", "2026-07-15", 0, sky, .landscape),
            photo("c.jpg", "2026-07-14", 30, city, .people),
            photo("b.jpg", "2026-07-14", 10, sky, .landscape),
            photo("a.jpg", "2026-07-14", 5, sky, .mixed),
            photo("e.jpg", "2026-07-14", 20, nil, nil)
        ])

        XCTAssertEqual(days.map(\.dayKey), ["2026-07-14", "2026-07-15"])
        XCTAssertEqual(days[0].groups.map { $0.photos.map(\.lastPathComponent) }, [["a.jpg", "b.jpg"], ["e.jpg"], ["c.jpg"]])
        XCTAssertEqual(days[0].groups.map(\.id), ["2026-07-14#1", "2026-07-14#2", "2026-07-14#3"])
        XCTAssertEqual(days[0].groups.map(\.label), [.mixed, nil, .people])
        XCTAssertEqual(days[0].photoCount, 4)
        XCTAssertEqual(days[1].groups.map(\.photos), [[URL(fileURLWithPath: "/p/d.jpg")]], "same look, other day: separate group")
    }
}

// MARK: - Vision integration (real fixture images)

final class ImportIntegrationTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DarkroomImport-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testVisionGroupsSimilarScenesPerDayAndLeavesOriginalsUntouched() throws {
        let plan: [(String, ImportFixtures.Scene, String?)] = [
            ("IMG_0001.jpg", .meadow(variant: 0), "2026:07:14 09:00:00"),
            ("IMG_0002.jpg", .meadow(variant: 1), "2026:07:14 09:00:04"),
            ("IMG_0003.jpg", .meadow(variant: 2), "2026:07:14 09:00:09"),
            ("IMG_0004.jpg", .checkerboard(variant: 0), "2026:07:14 11:30:00"),
            ("IMG_0005.jpg", .checkerboard(variant: 1), "2026:07:14 11:30:02"),
            ("IMG_0006.jpg", .stripes, "2026:07:15 08:00:00")
        ]
        for (name, scene, date) in plan {
            try ImportFixtures.write(scene, to: folder.appendingPathComponent(name), exifDate: date)
        }
        let urls = try ImageFolder.list(folder)
        let before = try urls.map { try FileFingerprinter.fingerprint(of: $0) }

        let result = PhotoImporter(analyzer: VisionPhotoAnalyzer(timeZone: TimeZone(identifier: "Asia/Shanghai")!)).importPhotos(urls)

        XCTAssertEqual(result.days.map(\.dayKey), ["2026-07-14", "2026-07-15"])
        XCTAssertEqual(result.days[0].groups.map { $0.photos.map(\.lastPathComponent) },
                       [["IMG_0001.jpg", "IMG_0002.jpg", "IMG_0003.jpg"], ["IMG_0004.jpg", "IMG_0005.jpg"]])
        XCTAssertEqual(result.days[1].groups.map { $0.photos.map(\.lastPathComponent) }, [["IMG_0006.jpg"]])
        for analysis in result.analyses.values {
            XCTAssertEqual(analysis.capture.source, .exifOriginal)
            XCTAssertEqual(analysis.label, .landscape, "no faces in the fixtures")
            XCTAssertEqual(analysis.feature.map { FeatureClustering.distance($0, $0) }, 0)
        }
        // Calibration margin: same-scene distances well below, other scenes well above the threshold.
        let feature = { (name: String) in result.analyses[self.folder.appendingPathComponent(name).standardizedFileURL]!.feature! }
        XCTAssertLessThan(FeatureClustering.distance(feature("IMG_0001.jpg"), feature("IMG_0003.jpg"))!, FeatureClustering.defaultThreshold * 0.6)
        XCTAssertGreaterThan(FeatureClustering.distance(feature("IMG_0001.jpg"), feature("IMG_0004.jpg"))!, FeatureClustering.defaultThreshold * 1.5)

        XCTAssertEqual(try urls.map { try FileFingerprinter.fingerprint(of: $0) }, before, "originals are only read")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), plan.map(\.0))
    }

    func testUnreadableFileIsKeptWithoutLabelOrVector() throws {
        let broken = folder.appendingPathComponent("broken.jpg")
        try Data("not an image".utf8).write(to: broken)

        let analysis = VisionPhotoAnalyzer().analyze(broken)

        XCTAssertNil(analysis.label)
        XCTAssertNil(analysis.feature)
        XCTAssertEqual(analysis.capture.source, .fileModification)
        XCTAssertEqual(PhotoGrouping.build([analysis]).first?.groups.map(\.photos), [[broken]])
    }
}

// MARK: - View model wiring

private struct FakeImporter: PhotoImporting {
    let result: ImportResult
    func importPhotos(_ urls: [URL]) -> ImportResult { result }
}

@MainActor
final class GroupedViewModelTests: XCTestCase {
    func testImportRunsAfterOpeningAndGroupsRespectTheCullFilter() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomGroupsVM-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let names = ["a.jpg", "b.jpg", "c.jpg"]
        for name in names { try Data(name.utf8).write(to: folder.appendingPathComponent(name)) }
        let url = { (name: String) in folder.appendingPathComponent(name).standardizedFileURL }
        let capture = CaptureTime(date: verifiedAt, dayKey: "2026-07-14", source: .exifOriginal)
        let result = ImportResult(
            days: [ImportedDay(dayKey: "2026-07-14", groups: [
                SimilarGroup(id: "2026-07-14#1", photos: [url("a.jpg"), url("b.jpg")], label: .landscape),
                SimilarGroup(id: "2026-07-14#2", photos: [url("c.jpg")], label: .people)
            ])],
            analyses: Dictionary(uniqueKeysWithValues: names.map { name in
                (url(name), PhotoAnalysis(url: url(name), capture: capture, faceBoxes: [],
                                          label: name == "c.jpg" ? .people : .landscape, feature: nil))
            })
        )
        let vm = DarkroomViewModel(
            service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
            strings: StatusStrings(bundle: try lprojBundle("en"), timeZone: utc),
            importer: FakeImporter(result: result)
        )

        await vm.open(folder: folder)
        await vm.waitForImport()

        XCTAssertEqual(vm.importResult, result)
        XCTAssertFalse(vm.isImporting)
        XCTAssertEqual(vm.label(of: url("c.jpg")), .people)
        XCTAssertEqual(vm.displayDays.map { $0.groups.map(\.photos.count) }, [[2, 1]])

        vm.selection = url("a.jpg"); vm.setMark(.reject)
        vm.filter = .reject
        XCTAssertEqual(vm.displayDays.map { $0.groups.map(\.photos) }, [[[url("a.jpg")]]], "empty groups disappear under a filter")
        vm.filter = .keep
        XCTAssertEqual(vm.displayDays, [], "days without matching photos disappear")

        let en = vm.strings
        XCTAssertEqual(en.sceneTitle(.mixed), "People & scenery")
        XCTAssertEqual(en.dayHeader(vm.importResult!.days[0]), "2026-07-14 · 3 photos")
        XCTAssertEqual(StatusStrings(bundle: try lprojBundle("zh-Hans")).sceneTitle(.landscape), "风景")
    }

    func testNoImporterMeansNoGroups() async throws {
        let vm = DarkroomViewModel(service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))))
        await vm.waitForImport()
        XCTAssertNil(vm.importResult)
        XCTAssertEqual(vm.displayDays, [])
    }
}
