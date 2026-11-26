import CoreGraphics
import Foundation
import ImageIO
import RoundTripKit
import UniformTypeIdentifiers
import XCTest
@testable import DarkroomCore

/// Step 30: parallel import and the in-memory image cache. Analysis rules are unchanged; these
/// tests only check that the parallel path gives exactly the one-by-one result.
private final class SlowAnalyzer: PhotoAnalyzing, @unchecked Sendable {
    private let lock = NSLock()
    private var running = 0
    private(set) var peak = 0
    private(set) var calls = 0
    var onStart: (@Sendable (Int) -> Void)?

    func analyze(_ url: URL) -> PhotoAnalysis {
        let index = Int(url.deletingPathExtension().lastPathComponent.dropFirst(4)) ?? 0
        lock.withLock {
            running += 1
            calls += 1
            peak = max(peak, running)
        }
        onStart?(index)
        // Later photos finish first, so completion order differs from input order.
        usleep(useconds_t(2_000 + (12 - index % 12) * 1_500))
        lock.withLock { running -= 1 }
        let day = index < 8 ? "2026-10-26" : "2026-10-27"
        let feature: [Float]? = index % 5 == 4 ? nil : FeatureClustering.normalized([Float(index / 3), 1])
        return PhotoAnalysis(url: url, capture: CaptureTime(date: verifiedAt.addingTimeInterval(Double(index) * 60), dayKey: day,
                                                            source: .exifOriginal),
                             faceBoxes: index % 4 == 0 ? [CGRect(x: 0.4, y: 0.4, width: 0.1, height: 0.1)] : [],
                             label: index % 4 == 0 ? .people : .landscape, feature: feature,
                             metrics: PhotoMetrics(sharpness: Double(index) / 1000, highlightClipping: 0.01, horizonTilt: nil))
    }
}

private final class Progress: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var reports: [(Int, Int)] = []
    func add(_ done: Int, _ total: Int) { lock.withLock { reports.append((done, total)) } }
}

final class ParallelImportTests: XCTestCase {
    private let urls = (0..<20).map { URL(fileURLWithPath: String(format: "/drill/IMG_%04d.jpg", $0)) }

    func testParallelImportEqualsTheOneByOneImportAndReportsProgress() async throws {
        let serial = PhotoImporter(analyzer: SlowAnalyzer()).importPhotos(urls)
        let analyzer = SlowAnalyzer()
        let progress = Progress()
        let parallel = await PhotoImporter(analyzer: analyzer).importPhotos(urls, concurrency: 6, progress: { progress.add($0, $1) })
        XCTAssertEqual(parallel, serial, "same days, groups and analyses")
        XCTAssertEqual(parallel?.days.map(\.dayKey), ["2026-10-26", "2026-10-27"])
        XCTAssertEqual(analyzer.calls, 20)
        XCTAssertGreaterThan(analyzer.peak, 1, "really parallel")
        XCTAssertLessThanOrEqual(analyzer.peak, 6, "never more than the limit")
        XCTAssertEqual(progress.reports.map(\.0), Array(1...20))
        XCTAssertTrue(progress.reports.allSatisfy { $0.1 == 20 })

        let one = await PhotoImporter(analyzer: SlowAnalyzer()).importPhotos(urls, concurrency: 1)
        XCTAssertEqual(one, serial)
        let empty = await PhotoImporter(analyzer: SlowAnalyzer()).importPhotos([], concurrency: 6)
        XCTAssertEqual(empty, ImportResult(days: [], analyses: [:]))
        XCTAssertEqual(PhotoImporter.defaultConcurrency, min(ProcessInfo.processInfo.activeProcessorCount, 6))
    }

    func testParallelImportWithVisionEqualsTheOneByOneImport() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomParallel-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let plan: [(String, ImportFixtures.Scene, String?)] = [
            ("IMG_0001.jpg", .meadow(variant: 0), "2026:07:14 09:00:00"),
            ("IMG_0002.jpg", .meadow(variant: 1), "2026:07:14 09:00:04"),
            ("IMG_0003.jpg", .checkerboard(variant: 0), "2026:07:14 11:30:00"),
            ("IMG_0004.jpg", .checkerboard(variant: 1), "2026:07:14 11:30:02"),
            ("IMG_0005.jpg", .stripes, "2026:07:15 08:00:00"),
        ]
        for (name, scene, date) in plan { try ImportFixtures.write(scene, to: folder.appendingPathComponent(name), exifDate: date) }
        let files = try ImageFolder.list(folder)
        let importer = PhotoImporter(analyzer: VisionPhotoAnalyzer(timeZone: TimeZone(identifier: "Asia/Shanghai")!))
        let serial = importer.importPhotos(files)
        let parallel = await importer.importPhotos(files, concurrency: 4)
        XCTAssertEqual(parallel, serial)
    }

    func testACancelledImportProducesNothing() async throws {
        let analyzer = SlowAnalyzer()
        let urls = urls
        let task = Task.detached { await PhotoImporter(analyzer: analyzer).importPhotos(urls, concurrency: 2) }
        try await Task.sleep(nanoseconds: 15_000_000)
        task.cancel()
        let result = await task.value
        XCTAssertNil(result)
        XCTAssertLessThan(analyzer.calls, 20, "remaining photos are not analyzed")
    }
}

@MainActor
final class ImportProgressViewModelTests: XCTestCase {
    private struct GatedImporter: PhotoImporting {
        let analyzer: SlowAnalyzer
        func importPhotos(_ urls: [URL]) -> ImportResult { PhotoImporter(analyzer: analyzer).importPhotos(urls) }
        func importPhotos(_ urls: [URL], progress: @escaping @Sendable (Int, Int) -> Void) async -> ImportResult? {
            await PhotoImporter(analyzer: analyzer).importPhotos(urls, concurrency: 3, progress: progress)
        }
    }

    func testProgressIsShownWhileImportingAndANewFolderCancelsTheOldImport() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomImportVM-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let first = base.appendingPathComponent("A", isDirectory: true), second = base.appendingPathComponent("B", isDirectory: true)
        for folder in [first, second] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for index in 0..<6 { try Data("x".utf8).write(to: folder.appendingPathComponent(String(format: "IMG_%04d.jpg", index))) }
        }
        let vm = DarkroomViewModel(service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
                                   strings: StatusStrings(bundle: try lprojBundle("zh-Hans"), timeZone: utc),
                                   importer: GatedImporter(analyzer: SlowAnalyzer()))
        await vm.open(folder: first)
        XCTAssertTrue(vm.isImporting)
        XCTAssertEqual(vm.importProgress, ImportProgress(done: 0, total: 6))
        XCTAssertEqual(vm.strings.importProgressLine(vm.importProgress, count: 6), "已分析 0 / 6 张…")
        await vm.open(folder: second)
        await vm.waitForImport()
        XCTAssertFalse(vm.isImporting)
        XCTAssertNil(vm.importProgress)
        XCTAssertEqual(Set(vm.importResult?.analyses.keys.map { $0.deletingLastPathComponent().lastPathComponent } ?? []), ["B"],
                       "the cancelled first import never shows up")
        XCTAssertEqual(vm.importResult?.analyses.count, 6)
        XCTAssertEqual(vm.strings.importProgressLine(ImportProgress(done: 12, total: 140), count: 140), "已分析 12 / 140 张…")
    }
}

final class ImageCacheTests: XCTestCase {
    private func writeJPEG(_ url: URL, width: Int, height: Int, red: CGFloat) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: red, green: 0.3, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    func testTheSameURLAndSizeHitsTheCacheTheSecondTime() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cache-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeJPEG(url, width: 400, height: 300, red: 0.8)
        let cache = ImageCache()
        XCTAssertEqual(cache.costLimit, 256 * 1024 * 1024)
        XCTAssertNil(ImageThumbnailer.cachedImage(at: url, maxPixelSize: 200, cache: cache))

        // NSCache may drop an entry at any moment under system memory pressure (that is its job),
        // so allow a few tries; at least one immediate second lookup must be a hit.
        var first = try XCTUnwrap(ImageThumbnailer.image(at: url, maxPixelSize: 200, cache: cache))
        var hit = false
        for _ in 0..<5 where !hit {
            let second = try XCTUnwrap(ImageThumbnailer.image(at: url, maxPixelSize: 200, cache: cache))
            hit = first === second
            first = second
        }
        XCTAssertTrue(hit, "a second call returns the cached image, not a new decode")
        XCTAssertGreaterThanOrEqual(cache.statistics.hits, 1)
        XCTAssertEqual(max(first.width, first.height), 200)

        let larger = try XCTUnwrap(ImageThumbnailer.image(at: url, maxPixelSize: 320, cache: cache))
        XCTAssertFalse(larger === first, "another size is another entry")
        XCTAssertEqual(ImageCache.cost(of: first), first.bytesPerRow * first.height)
    }

    func testARewrittenFileIsDecodedAgainAndUnreadableFilesAreNotCached() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cache-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeJPEG(url, width: 400, height: 300, red: 0.8)
        let cache = ImageCache()
        let before = try XCTUnwrap(ImageThumbnailer.image(at: url, maxPixelSize: 200, cache: cache))
        try writeJPEG(url, width: 300, height: 400, red: 0.2) // a working copy saved again
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
        let after = try XCTUnwrap(ImageThumbnailer.image(at: url, maxPixelSize: 200, cache: cache))
        XCTAssertFalse(after === before)
        XCTAssertGreaterThan(after.height, after.width, "the new content, not the stale picture")
        XCTAssertNil(ImageThumbnailer.image(at: URL(fileURLWithPath: "/nope.jpg"), maxPixelSize: 200, cache: cache))
        XCTAssertNil(ImageCache.key(for: URL(fileURLWithPath: "/nope.jpg"), maxPixelSize: 200))
    }
}
