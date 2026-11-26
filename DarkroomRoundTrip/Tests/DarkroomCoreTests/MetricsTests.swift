import Foundation
import RoundTripKit
import UniformTypeIdentifiers
import XCTest
@testable import DarkroomCore

// MARK: - Metric formulas (pure)

final class MetricsMathTests: XCTestCase {
    private func sample(width: Int, height: Int, luma: [Float]) -> PixelSample {
        PixelSample(width: width, height: height, luma: luma, clipped: Array(repeating: false, count: luma.count))
    }

    func testFlatImageHasZeroSharpness() {
        XCTAssertEqual(MetricsMath.sharpness(sample(width: 4, height: 4, luma: Array(repeating: 0.5, count: 16))), 0)
        XCTAssertEqual(MetricsMath.sharpness(sample(width: 2, height: 2, luma: [0, 1, 1, 0])), 0, "too small for interior pixels")
    }

    func testLaplacianVarianceOnAKnownPattern() {
        // 5×3, a single bright pixel in the middle: interior Laplacians are −1, 4, −1.
        var luma = [Float](repeating: 0, count: 15)
        luma[7] = 1
        XCTAssertEqual(MetricsMath.sharpness(sample(width: 5, height: 3, luma: luma)), 6 - 4.0 / 9, accuracy: 1e-9)
    }

    func testMoreEdgeContrastIsSharper() {
        var soft = [Float](repeating: 0, count: 15), hard = soft
        soft[7] = 0.2
        hard[7] = 1
        XCTAssertGreaterThan(MetricsMath.sharpness(sample(width: 5, height: 3, luma: hard)),
                             MetricsMath.sharpness(sample(width: 5, height: 3, luma: soft)))
    }

    func testClippingCountsPixelsWithAnyChannelAtThreshold() {
        let rgba: [UInt8] = [
            255, 0, 0, 255,     // red channel clipped
            249, 249, 249, 255, // just below
            250, 250, 250, 255, // at the threshold
            10, 20, 30, 255
        ]
        let pixels = PixelSample(width: 4, height: 1, rgba: rgba)
        XCTAssertEqual(pixels.clipped, [true, false, true, false])
        XCTAssertEqual(MetricsMath.highlightClipping(pixels), 0.5)
        XCTAssertEqual(pixels.luma[3], (0.2126 * 10 + 0.7152 * 20 + 0.0722 * 30) / 255, accuracy: 1e-6)
    }

    func testVisionAngleSignIsFlippedToRisesToTheRight() {
        XCTAssertEqual(MetricsMath.degrees(fromVisionAngle: -Double.pi / 36), 5, accuracy: 1e-9)
        XCTAssertEqual(MetricsMath.degrees(fromVisionAngle: Double.pi / 36), -5, accuracy: 1e-9)
    }
}

// MARK: - Suggestion rules (pure)

final class SuggestionRulesTests: XCTestCase {
    private let t = SuggestionThresholds.standard
    private func metrics(sharpness: Double = 0.02, clipping: Double = 0, tilt: Double? = nil) -> PhotoMetrics {
        PhotoMetrics(sharpness: sharpness, highlightClipping: clipping, horizonTilt: tilt)
    }

    func testCleanPhotoHasNoSuggestions() {
        XCTAssertEqual(SuggestionRules.suggestions(for: metrics()), [])
    }

    func testClippedHighlightsSuggestPullingHighlightsDown() {
        XCTAssertEqual(SuggestionRules.suggestions(for: metrics(clipping: t.highlightClipping)),
                       [.recoverHighlights(fraction: t.highlightClipping)], "threshold is inclusive")
        XCTAssertEqual(SuggestionRules.suggestions(for: metrics(clipping: 0.0199)), [])
        XCTAssertEqual(SuggestionRules.suggestions(for: metrics(clipping: 0.31)), [.recoverHighlights(fraction: 0.31)])
    }

    func testTiltSuggestsLevellingInTheRightDirection() {
        XCTAssertEqual(SuggestionRules.suggestions(for: metrics(tilt: 2.5)), [.straighten(degrees: 2.5, direction: .clockwise)],
                       "rises to the right → rotate clockwise")
        XCTAssertEqual(SuggestionRules.suggestions(for: metrics(tilt: -3)), [.straighten(degrees: 3, direction: .counterclockwise)])
        XCTAssertEqual(SuggestionRules.suggestions(for: metrics(tilt: 1.0)).count, 1, "minimum is inclusive")
        XCTAssertEqual(SuggestionRules.suggestions(for: metrics(tilt: 0.9)), [], "too small to matter")
        XCTAssertEqual(SuggestionRules.suggestions(for: metrics(tilt: 20)), [], "likely intentional or unreliable")
        XCTAssertEqual(SuggestionRules.suggestions(for: metrics(tilt: nil)), [])
        XCTAssertEqual(SuggestionRules.suggestions(for: metrics(tilt: .nan)), [])
    }

    func testSoftPhotoIsARejectCandidate() {
        XCTAssertEqual(SuggestionRules.suggestions(for: metrics(sharpness: 0.0001)), [.rejectCandidate(sharpness: 0.0001)])
        XCTAssertEqual(SuggestionRules.suggestions(for: metrics(sharpness: t.minimumSharpness)), [], "at the threshold is not soft")
    }

    func testAllThreeInFixedOrderAndCustomThresholds() {
        XCTAssertEqual(SuggestionRules.suggestions(for: metrics(sharpness: 0, clipping: 0.1, tilt: -4)), [
            .recoverHighlights(fraction: 0.1), .straighten(degrees: 4, direction: .counterclockwise), .rejectCandidate(sharpness: 0)
        ])
        var strict = t
        strict.minimumTilt = 5
        XCTAssertEqual(SuggestionRules.suggestions(for: metrics(tilt: 4), thresholds: strict), [])
    }

    func testSuggestionTextInEnglishAndChinese() throws {
        let en = StatusStrings(bundle: try lprojBundle("en"))
        let zh = StatusStrings(bundle: try lprojBundle("zh-Hans"))
        XCTAssertEqual(en.suggestionText(.recoverHighlights(fraction: 0.031)), "Pull highlights down: 3.1 % of pixels are clipped")
        XCTAssertEqual(en.suggestionText(.straighten(degrees: 2.46, direction: .clockwise)), "Level the horizon: rotate 2.5° clockwise")
        XCTAssertEqual(zh.suggestionText(.straighten(degrees: 3, direction: .counterclockwise)), "校正水平：逆时针旋转 3.0°")
        XCTAssertEqual(zh.suggestionText(.rejectCandidate(sharpness: 0.00012)), "画面偏软（锐度 0.0001）：可考虑淘汰")
        XCTAssertEqual(en.metricsLine(PhotoMetrics(sharpness: 0.0247, highlightClipping: 0.5, horizonTilt: -8.1)),
                       "Sharpness 0.0247 · highlights clipped 50.0 % · tilt -8.1°")
        XCTAssertEqual(zh.metricsLine(PhotoMetrics(sharpness: 0.01, highlightClipping: 0, horizonTilt: nil)),
                       "锐度 0.0100 · 高光溢出 0.0 % · 倾斜 未检测到地平线")
    }
}

// MARK: - Integration: real images through ImageIO + Vision

final class MetricsIntegrationTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DarkroomMetrics-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func analyze(_ scene: MetricsFixtures.Scene, _ name: String, type: UTType = .png) throws -> (PhotoAnalysis, FileFingerprint, URL) {
        let url = folder.appendingPathComponent(name)
        try MetricsFixtures.write(scene, to: url, type: type)
        let before = try FileFingerprinter.fingerprint(of: url)
        return (VisionPhotoAnalyzer().analyze(url), before, url)
    }

    func testSharpnessSeparatesSharpFromBlurredAroundTheThreshold() throws {
        let (sharp, _, _) = try analyze(.sharpDetail, "sharp.png")
        let (blurred, _, _) = try analyze(.blurredDetail(radius: 2), "blurred.png")
        let (sharpJPEG, _, _) = try analyze(.sharpDetail, "sharp.jpg", type: .jpeg)
        let threshold = SuggestionThresholds.standard.minimumSharpness
        let s = try XCTUnwrap(sharp.metrics?.sharpness), b = try XCTUnwrap(blurred.metrics?.sharpness)

        XCTAssertGreaterThan(s, threshold * 5, "sharp detail clears the threshold by a wide margin")
        XCTAssertLessThan(b, threshold / 5, "σ = 2 px blur falls well below it")
        XCTAssertGreaterThan(try XCTUnwrap(sharpJPEG.metrics?.sharpness), threshold * 5, "JPEG gives the same verdict")
        XCTAssertFalse(sharp.suggestions.contains(.rejectCandidate(sharpness: s)))
        XCTAssertEqual(blurred.suggestions.last, .rejectCandidate(sharpness: b))
    }

    func testHighlightClippingIsMeasuredAndSuggested() throws {
        let (half, _, _) = try analyze(.halfWhite, "half.png")
        let (mid, _, _) = try analyze(.midtones, "mid.png")
        let clipping = try XCTUnwrap(half.metrics?.highlightClipping)

        XCTAssertEqual(clipping, 0.5, accuracy: 0.01)
        XCTAssertEqual(half.suggestions.first, .recoverHighlights(fraction: clipping))
        XCTAssertEqual(mid.metrics?.highlightClipping, 0)
        XCTAssertFalse(mid.suggestions.contains { if case .recoverHighlights = $0 { return true }; return false })
    }

    func testHorizonTiltIsMeasuredWithSignAndSuggested() throws {
        let (rising, _, _) = try analyze(.horizon(degrees: 5), "rising.png")
        let (falling, _, _) = try analyze(.horizon(degrees: -8), "falling.png")
        let (level, _, _) = try analyze(.horizon(degrees: 0), "level.png")

        XCTAssertEqual(try XCTUnwrap(rising.metrics?.horizonTilt), 5, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(falling.metrics?.horizonTilt), -8, accuracy: 0.5)
        XCTAssertTrue(rising.suggestions.contains { if case let .straighten(d, .clockwise) = $0 { return abs(d - 5) < 0.5 }; return false })
        XCTAssertTrue(falling.suggestions.contains { if case let .straighten(d, .counterclockwise) = $0 { return abs(d - 8) < 0.5 }; return false })
        XCTAssertFalse(level.suggestions.contains { if case .straighten = $0 { return true }; return false },
                       "a level horizon needs no correction (Vision reports none or ≈ 0°)")
    }

    func testAnalysisNeverWritesTheOriginal() throws {
        for (scene, name) in [(MetricsFixtures.Scene.sharpDetail, "a.png"), (.halfWhite, "b.png"), (.horizon(degrees: 5), "c.png")] {
            let (_, before, url) = try analyze(scene, name)
            XCTAssertEqual(try FileFingerprinter.fingerprint(of: url), before)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["a.png", "b.png", "c.png"])
    }
}

// MARK: - View model

private struct StubImporter: PhotoImporting {
    let result: ImportResult
    func importPhotos(_ urls: [URL]) -> ImportResult { result }
}

@MainActor
final class MetricsViewModelTests: XCTestCase {
    func testSelectedPhotoExposesMetricsAndSuggestionsWithoutChangingMarks() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomMetricsVM-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("a".utf8).write(to: folder.appendingPathComponent("a.jpg"))
        try Data("b".utf8).write(to: folder.appendingPathComponent("b.jpg"))
        let a = folder.appendingPathComponent("a.jpg").standardizedFileURL
        let b = folder.appendingPathComponent("b.jpg").standardizedFileURL
        let capture = CaptureTime(date: verifiedAt, dayKey: "2026-07-14", source: .exifOriginal)
        let soft = PhotoMetrics(sharpness: 0.0001, highlightClipping: 0.05, horizonTilt: 3)
        let result = ImportResult(days: [], analyses: [
            a: PhotoAnalysis(url: a, capture: capture, faceBoxes: [], label: .landscape, feature: nil, metrics: soft),
            b: PhotoAnalysis(url: b, capture: capture, faceBoxes: [], label: .landscape, feature: nil, metrics: nil)
        ])
        let vm = DarkroomViewModel(service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
                                   strings: StatusStrings(bundle: try lprojBundle("en")),
                                   importer: StubImporter(result: result))

        await vm.open(folder: folder)
        await vm.waitForImport()

        XCTAssertEqual(vm.metrics(of: a), soft)
        XCTAssertEqual(vm.suggestions(of: a), [
            .recoverHighlights(fraction: 0.05), .straighten(degrees: 3, direction: .clockwise), .rejectCandidate(sharpness: 0.0001)
        ])
        XCTAssertNil(vm.metrics(of: b))
        XCTAssertEqual(vm.suggestions(of: b), [])
        XCTAssertNil(vm.mark(of: a), "a reject candidate is a hint, never an automatic mark")
        XCTAssertTrue(vm.marks.isEmpty)
    }
}
