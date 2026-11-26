import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import RoundTripKit
import UniformTypeIdentifiers
import XCTest
@testable import DarkroomCore

// MARK: - Parameters and pipeline (pure)

final class LookParameterTests: XCTestCase {
    func testBothLooksAreValidAndDifferent() {
        XCTAssertTrue(LookParameters.identity.isValid)
        for style in LookStyle.allCases { XCTAssertTrue(LookParameters.base(style).isValid, style.rawValue) }
        XCTAssertNotEqual(LookParameters.base(.leica), LookParameters.base(.zeiss))
        XCTAssertNotEqual(LookPipeline.steps(for: .leica), LookPipeline.steps(for: .zeiss))
    }

    func testCharacterOfEachLook() {
        let leica = LookParameters.base(.leica), zeiss = LookParameters.base(.zeiss)
        let neutral = LookParameters.neutralKelvin
        XCTAssertGreaterThan(leica.temperature, neutral, "Leica warms")
        XCTAssertLessThan(zeiss.temperature, neutral, "Zeiss cools slightly")
        XCTAssertLessThan(leica.saturation, 1, "Leica mutes colour a little")
        XCTAssertGreaterThan(zeiss.contrast, leica.contrast, "Zeiss is crisper")
        XCTAssertGreaterThan(zeiss.sharpenIntensity, leica.sharpenIntensity)
        XCTAssertGreaterThan(leica.vignetteIntensity, zeiss.vignetteIntensity, "Leica has the stronger vignette")
        XCTAssertLessThan(leica.curve.last!, 1, "Leica rolls highlights off below white")
        XCTAssertEqual(zeiss.curve.last, 1)
    }

    func testStrengthBlendsFromIdentityAndIsClamped() {
        XCTAssertEqual(LookParameters.blended(.leica, strength: 0), .identity)
        XCTAssertEqual(LookParameters.blended(.zeiss, strength: 1), .base(.zeiss))
        XCTAssertEqual(LookParameters.blended(.leica, strength: 7), .base(.leica))
        XCTAssertEqual(LookParameters.blended(.leica, strength: -1), .identity)
        XCTAssertEqual(LookParameters.blended(.leica, strength: .nan), .identity)
        let half = LookParameters.blended(.leica, strength: 0.5)
        XCTAssertEqual(half.temperature, (LookParameters.neutralKelvin + LookParameters.base(.leica).temperature) / 2, accuracy: 1e-9)
        XCTAssertTrue(half.isValid)
    }

    func testIdentityHasNoStepsAndOrderIsFixed() {
        XCTAssertEqual(LookPipeline.steps(for: .leica, strength: 0), [])
        func kind(_ step: FilterStep) -> String {
            switch step {
            case .exposure: "exposure"
            case .temperature: "temperature"
            case .colorControls: "colorControls"
            case .vibrance: "vibrance"
            case .toneCurve: "toneCurve"
            case .sharpen: "sharpen"
            case .vignette: "vignette"
            }
        }
        XCTAssertEqual(LookPipeline.steps(for: .leica).map(kind),
                       ["exposure", "temperature", "colorControls", "vibrance", "toneCurve", "sharpen", "vignette"])
        XCTAssertEqual(LookPipeline.steps(for: .zeiss).map(kind),
                       ["temperature", "colorControls", "vibrance", "toneCurve", "sharpen", "vignette"], "zero exposure is omitted")
    }

    func testStepsCarryTheParameterValues() {
        let steps = LookPipeline.steps(for: .zeiss)
        let zeiss = LookParameters.base(.zeiss)
        XCTAssertTrue(steps.contains(.temperature(kelvin: zeiss.temperature)))
        XCTAssertTrue(steps.contains(.colorControls(saturation: zeiss.saturation, contrast: zeiss.contrast, brightness: 0)))
        XCTAssertTrue(steps.contains(.sharpen(radius: zeiss.sharpenRadius, intensity: zeiss.sharpenIntensity)))
        XCTAssertTrue(steps.contains(.toneCurve(zip(LookParameters.curveInputs, zeiss.curve).map { CGPoint(x: $0, y: $1) })))
    }

    func testInvalidParametersAreDetected() {
        var bad = LookParameters.base(.leica)
        bad.curve = [0, 0.5, 0.4, 0.8, 1]
        XCTAssertFalse(bad.isValid, "curve must not decrease")
        bad = .identity
        bad.temperature = 20_000
        XCTAssertFalse(bad.isValid)
        bad = .identity
        bad.curve = [0, 0.25]
        XCTAssertFalse(bad.isValid)
    }
}

// MARK: - Rendering integration (real Core Image on fixture images)

final class LookRenderingIntegrationTests: XCTestCase {
    private var base: URL!
    private var photos: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomLooks-\(UUID().uuidString)", isDirectory: true)
        photos = base.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    private struct Stats { let width: Int; let height: Int; let mean: [Double]; let pixels: [UInt8] }

    private func stats(_ image: CGImage) throws -> Stats {
        let sample = try XCTUnwrap(PixelSample(image: image))
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                      bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        var sums = [0.0, 0.0, 0.0]
        for i in 0..<(image.width * image.height) { for c in 0..<3 { sums[c] += Double(bytes[i * 4 + c]) } }
        let n = Double(image.width * image.height)
        _ = sample
        return Stats(width: image.width, height: image.height, mean: sums.map { $0 / n }, pixels: bytes)
    }

    private func meanAbsoluteDifference(_ a: Stats, _ b: Stats) -> Double {
        precondition(a.pixels.count == b.pixels.count)
        var total = 0.0
        for i in stride(from: 0, to: a.pixels.count, by: 4) {
            for c in 0..<3 { total += abs(Double(a.pixels[i + c]) - Double(b.pixels[i + c])) }
        }
        return total / Double(a.pixels.count / 4 * 3)
    }

    func testBothLooksRenderNonEmptyDifferentImagesAndLeaveTheOriginalUntouched() throws {
        let source = photos.appendingPathComponent("IMG_0001.jpg")
        try ImportFixtures.write(.meadow(variant: 0), to: source, exifDate: "2026:07:14 09:00:00")
        let before = try FileFingerprinter.fingerprint(of: source)
        let renderer = LookRenderer()

        let original = try stats(XCTUnwrap(renderer.renderPreview(source, style: nil)))
        let leica = try stats(XCTUnwrap(renderer.renderPreview(source, style: .leica)))
        let zeiss = try stats(XCTUnwrap(renderer.renderPreview(source, style: .zeiss)))
        let full = try XCTUnwrap(renderer.renderFull(source, style: .zeiss))

        for rendered in [leica, zeiss] {
            XCTAssertEqual([rendered.width, rendered.height], [original.width, original.height])
            XCTAssertGreaterThan(meanAbsoluteDifference(rendered, original), 2, "a look must visibly change the image")
        }
        XCTAssertGreaterThan(meanAbsoluteDifference(leica, zeiss), 1, "the two looks differ")
        XCTAssertEqual([full.width, full.height], [320, 320])
        XCTAssertEqual(try stats(XCTUnwrap(renderer.renderPreview(source, style: .leica, strength: 0))).pixels.count,
                       original.pixels.count)
        XCTAssertEqual(try FileFingerprinter.fingerprint(of: source), before, "rendering only reads the original")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: photos.path), ["IMG_0001.jpg"])
    }

    func testLeicaWarmsAndZeissDoesNotOnNeutralGrey() throws {
        let source = photos.appendingPathComponent("grey.png")
        try MetricsFixtures.write(.midtones, to: source)
        let renderer = LookRenderer()

        let original = try stats(XCTUnwrap(renderer.renderPreview(source, style: nil)))
        let leica = try stats(XCTUnwrap(renderer.renderPreview(source, style: .leica)))
        let zeiss = try stats(XCTUnwrap(renderer.renderPreview(source, style: .zeiss)))
        let warmth = { (s: Stats) in s.mean[0] - s.mean[2] } // red minus blue

        XCTAssertLessThan(abs(warmth(original)), 1, "the fixture is neutral")
        XCTAssertGreaterThan(warmth(leica), warmth(original) + 2, "Leica shifts towards warm")
        XCTAssertLessThan(warmth(zeiss), warmth(leica), "Zeiss stays cooler than Leica")
    }

    func testStrengthZeroIsVisuallyTheOriginal() throws {
        let source = photos.appendingPathComponent("a.png")
        try MetricsFixtures.write(.sharpDetail, to: source)
        let renderer = LookRenderer()
        let original = try stats(XCTUnwrap(renderer.renderPreview(source, style: nil)))
        let none = try stats(XCTUnwrap(renderer.renderPreview(source, style: .zeiss, strength: 0)))
        XCTAssertLessThan(meanAbsoluteDifference(none, original), 0.5)
    }
}

// MARK: - Rendered export behind the guardrail

final class RenderedExportTests: XCTestCase {
    private var base: URL!
    private var photos: URL!
    private var exports: URL!
    private var source: URL!
    private var service: RenderedExportService!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomLookExport-\(UUID().uuidString)", isDirectory: true)
        photos = base.appendingPathComponent("Pictures", isDirectory: true)
        exports = base.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        source = photos.appendingPathComponent("IMG_0002.jpg")
        try ImportFixtures.write(.meadow(variant: 1), to: source, exifDate: nil)
        service = RenderedExportService(layout: RoundTripLayout(root: base.appendingPathComponent("AppSupport", isDirectory: true)))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    func testExportWritesARenderedJPEGAndNeverTouchesTheOriginal() throws {
        let before = try FileFingerprinter.fingerprint(of: source)

        let leica = try service.export(source: source, style: .leica, to: exports)
        let zeiss = try service.export(source: source, style: .zeiss, to: exports)

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: exports.path).sorted(),
                       ["IMG_0002_leica.jpg", "IMG_0002_zeiss.jpg"], "no partial files remain")
        for url in [leica, zeiss] {
            XCTAssertTrue(ImageDecodability.check(url))
            XCTAssertEqual(CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(CGImageSourceGetType) as String?, UTType.jpeg.identifier)
            XCTAssertNotEqual(try Data(contentsOf: url), try Data(contentsOf: source))
        }
        XCTAssertNotEqual(try Data(contentsOf: leica), try Data(contentsOf: zeiss))
        XCTAssertEqual(try FileFingerprinter.fingerprint(of: source), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: photos.path), ["IMG_0002.jpg"])
    }

    func testGuardrailRefusesTheOriginalsFolderAndWritesNothing() throws {
        XCTAssertThrowsError(try service.export(source: source, style: .leica, to: photos)) {
            XCTAssertEqual($0 as? ExportError, .rejected(.insideOriginalFolder))
        }
        let storage = base.appendingPathComponent("AppSupport/RoundTrip", isDirectory: true)
        XCTAssertThrowsError(try service.export(source: source, style: .leica, to: storage)) {
            XCTAssertEqual($0 as? ExportError, .rejected(.insideRoundTripStorage))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: photos.path), ["IMG_0002.jpg"])
    }

    func testExistingFileIsNotOverwrittenAndUnreadableSourceLeavesNothing() throws {
        let existing = exports.appendingPathComponent("IMG_0002_zeiss.jpg")
        try Data("keep me".utf8).write(to: existing)
        XCTAssertThrowsError(try service.export(source: source, style: .zeiss, to: exports)) {
            XCTAssertEqual($0 as? ExportError, .destinationExists(existing.path))
        }
        XCTAssertEqual(try Data(contentsOf: existing), Data("keep me".utf8))

        let broken = photos.appendingPathComponent("broken.jpg")
        try Data("not an image".utf8).write(to: broken)
        XCTAssertThrowsError(try service.export(source: broken, style: .leica, to: exports))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: exports.path), ["IMG_0002_zeiss.jpg"])
    }
}

// MARK: - View model

private final class RecordingRenderedExporter: RenderedExporting, @unchecked Sendable {
    private let lock = NSLock()
    var failure: Error?
    private var _calls: [(URL, LookStyle, URL)] = []
    var calls: [(URL, LookStyle, URL)] { lock.withLock { _calls } }

    func export(source: URL, style: LookStyle, to folder: URL) throws -> URL {
        lock.withLock { _calls.append((source, style, folder)) }
        if let failure { throw failure }
        return folder.appendingPathComponent(RenderedExportService.fileName(for: source, style: style))
    }
}

@MainActor
final class LookViewModelTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomLookVM-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["a.jpg", "b.jpg"] { try Data(name.utf8).write(to: folder.appendingPathComponent(name)) }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func model(_ exporter: RecordingRenderedExporter, language: String = "en") async throws -> DarkroomViewModel {
        let vm = DarkroomViewModel(service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
                                   strings: StatusStrings(bundle: try lprojBundle(language)),
                                   renderedExporter: exporter)
        await vm.open(folder: folder)
        return vm
    }

    func testPreviewLookResetsOnSelectionAndExportNeedsALook() async throws {
        let exporter = RecordingRenderedExporter()
        let vm = try await model(exporter)
        XCTAssertNil(vm.previewLook)
        XCTAssertFalse(vm.canExportLook, "as shot has nothing to render")

        vm.previewLook = .leica
        XCTAssertTrue(vm.canExportLook)
        vm.selection = vm.images[1]
        XCTAssertNil(vm.previewLook, "a new photo starts as shot")
        await vm.exportLook(to: folder)
        XCTAssertTrue(exporter.calls.isEmpty)
    }

    func testSuccessfulLookExportShowsNotice() async throws {
        let exporter = RecordingRenderedExporter()
        let vm = try await model(exporter)
        vm.previewLook = .zeiss
        let target = URL(fileURLWithPath: "/tmp/Exports", isDirectory: true)

        await vm.exportLook(to: target)

        XCTAssertEqual(exporter.calls.map(\.1), [.zeiss])
        XCTAssertEqual(exporter.calls.first?.0, vm.images[0])
        XCTAssertNil(vm.errorMessage)
        XCTAssertEqual(vm.statusLines.primary, "Exported a_zeiss.jpg (Zeiss look) to Exports")
        XCTAssertFalse(vm.isExportingLook)
    }

    func testRefusedLookExportShowsTheGuardrailReasonInChinese() async throws {
        let exporter = RecordingRenderedExporter()
        exporter.failure = ExportError.rejected(.insideOriginalFolder)
        let vm = try await model(exporter, language: "zh-Hans")
        vm.previewLook = .leica

        await vm.exportLook(to: folder)

        XCTAssertEqual(vm.errorMessage, "导出被拒绝：这个文件夹里放着原图，请换一个文件夹，保持照片目录干净。")
        XCTAssertNotEqual(vm.statusLines.primary, "", "status keeps working after a refusal")
        XCTAssertEqual(vm.strings.lookTitle(.leica), "莱卡感")
        XCTAssertEqual(vm.strings.lookTitle(.zeiss), "蔡司感")
    }
}
