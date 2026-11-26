import CoreGraphics
import Foundation
import ImageIO
import RoundTripKit
import UniformTypeIdentifiers
import XCTest
@testable import DarkroomCore

/// End-to-end smoke test on real files with real ImageIO / Core Image / SHA-256.
/// Only the editor launch is faked (no GUI app is started).
///
/// create session → working copy → simulated external edit (ImageIO re-encode) →
/// real fingerprint samples → `ReclaimEvaluator` → `ReclaimService` → `ExportService`.
final class EndToEndSmokeTests: XCTestCase {
    private var base: URL!
    private var photos: URL!
    private var exports: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("DarkroomE2E-\(UUID().uuidString)", isDirectory: true)
        photos = base.appendingPathComponent("Pictures/2026_11_02", isDirectory: true)
        exports = base.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    func testRealJPEGRoundTrip() async throws {
        let source = photos.appendingPathComponent("DSC0001.jpg")
        try Self.writeImage(to: source, type: .jpeg, seed: 1)
        let created = try await runRoundTrip(source: source)

        XCTAssertEqual(created.manifest.sourceKind, .editable)
        XCTAssertEqual(created.manifest.workingCopyName, "DSC0001_edit.jpg")
    }

    func testRealHEICRoundTripUses16BitTIFFWorkingCopy() async throws {
        let source = photos.appendingPathComponent("IMG_0002.HEIC")
        try Self.writeImage(to: source, type: .heic, seed: 2)
        let created = try await runRoundTrip(source: source, checkWorkingCopy: { url in
            let image = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            XCTAssertEqual(CGImageSourceGetType(image) as String?, UTType.tiff.identifier)
            let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any])
            XCTAssertEqual((props[kCGImagePropertyDepth] as? NSNumber)?.intValue, 16)
        })

        XCTAssertEqual(created.manifest.sourceKind, .heic)
        XCTAssertEqual(created.manifest.workingCopyPlan, .renderTIFF(bitsPerComponent: 16, compression: .lzw))
    }

    // MARK: - The chain

    @discardableResult
    private func runRoundTrip(
        source: URL,
        checkWorkingCopy: (URL) throws -> Void = { _ in }
    ) async throws -> CreatedSession {
        let originalAtStart = try FileFingerprinter.fingerprint(of: source)
        func assertOriginalUnchanged(_ step: String) throws {
            XCTAssertEqual(try FileFingerprinter.fingerprint(of: source), originalAtStart, "original changed at: \(step)")
        }
        let launcher = RecordingLauncher()
        let start = Date()
        let service = RoundTripCheckoutService(
            layout: RoundTripLayout(root: base.appendingPathComponent("AppSupport", isDirectory: true)),
            launcher: launcher,
            resolveEditor: { _ in URL(fileURLWithPath: "/Applications/Preview.app") }
        )

        // 1. Session + working copy, opened (faked) in the editor.
        let created = try await service.checkOut(source: source, editorID: "preview")
        let copy = created.workingCopyURL
        try checkWorkingCopy(copy)
        let baseline = try FileFingerprinter.fingerprint(of: copy)
        XCTAssertEqual(launcher.opened, [copy])
        XCTAssertEqual(created.manifest.baseline, baseline)
        XCTAssertEqual(created.manifest.sourceFingerprint, originalAtStart)
        try assertOriginalUnchanged("session created")

        // 2. Simulated external edit: decode the working copy, change pixels, re-encode in place.
        try Self.reencodeEdited(copy)
        let edited = try FileFingerprinter.fingerprint(of: copy)
        XCTAssertFalse(edited.hasSameContent(as: baseline), "the simulated edit must change the content")
        XCTAssertTrue(ImageDecodability.check(copy))
        try assertOriginalUnchanged("after external edit")

        // 3. Real samples → ReclaimEvaluator decides.
        let first = await service.sample(workingCopy: copy, previous: nil, at: start)
        let tooSoon = await service.sample(workingCopy: copy, previous: first, at: start.addingTimeInterval(0.1))
        XCTAssertEqual(ReclaimEvaluator.evaluate([first, tooSoon], reference: created.manifest.lastAccepted),
                       .awaitingStability(remaining: StabilityWindow.defaultWindow - tooSoon.takenAt.timeIntervalSince(first.takenAt)))
        let stable = await service.sample(workingCopy: copy, previous: tooSoon,
                                          at: start.addingTimeInterval(StabilityWindow.defaultWindow))
        let samples = [first, tooSoon, stable]
        XCTAssertEqual(ReclaimEvaluator.evaluate(samples, reference: created.manifest.lastAccepted), .reclaimable(edited))

        // 4. Register the revision (real ImageIO decodability check, real source verification).
        let reclaimed = try await service.reclaim(session: created.session, manifest: created.manifest, samples: samples)
        XCTAssertEqual(reclaimed.record.revision, 1)
        XCTAssertEqual(reclaimed.record.fingerprint, edited)
        XCTAssertEqual(reclaimed.record.size, edited.size)
        try assertOriginalUnchanged("after reclaim")

        // 5. Export with processing notes.
        let destination = exports.appendingPathComponent(created.manifest.workingCopyName)
        let exported = try await service.export(session: created.session, manifest: reclaimed.manifest, to: destination)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(try Data(contentsOf: destination), try Data(contentsOf: copy))
        let notes = URL(fileURLWithPath: exported.record.requirementsPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: notes.path))
        XCTAssertTrue(notes.lastPathComponent.hasSuffix("_处理要求.txt"))
        XCTAssertTrue(try String(contentsOf: notes, encoding: .utf8).contains("照片：\(source.lastPathComponent)"))
        try assertOriginalUnchanged("after export")

        // 6. Manifest on disk agrees with every step's fingerprint.
        let manifest = try SessionManifestStore.read(from: created.session.directory)
        XCTAssertEqual(manifest.sourceFingerprint, originalAtStart)
        XCTAssertEqual(manifest.baseline, baseline)
        XCTAssertEqual(manifest.lastAccepted, edited)
        XCTAssertEqual(manifest.editRevision, 1)
        XCTAssertEqual(manifest.revisions.map(\.fingerprint), [edited])
        XCTAssertEqual(manifest.exports.count, 1)
        XCTAssertEqual(manifest.exports.first?.fingerprint, try FileFingerprinter.fingerprint(of: destination))
        XCTAssertTrue(manifest.exports.first?.fingerprint.hasSameContent(as: edited) == true)
        XCTAssertEqual(manifest.exportDestination, destination.path)
        XCTAssertNil(manifest.pendingExport)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: photos.path), [source.lastPathComponent])
        return created
    }

    // MARK: - Real image fixtures

    /// 64×48 RGB gradient encoded with ImageIO.
    static func writeImage(to url: URL, type: UTType, seed: UInt8) throws {
        let width = 64, height = 48
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                pixels[i] = UInt8(truncatingIfNeeded: x * 4 &+ Int(seed))
                pixels[i + 1] = UInt8(truncatingIfNeeded: y * 5)
                pixels[i + 2] = UInt8(truncatingIfNeeded: (x + y) * 2)
            }
        }
        let image = try XCTUnwrap(makeImage(&pixels, width: width, height: height))
        try encode(image, to: url, type: type)
    }

    /// Decodes the working copy, inverts a band of pixels, and re-encodes it in the same
    /// format via a temporary file + atomic replace (as many editors save).
    static func reencodeEdited(_ url: URL) throws {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let typeID = try XCTUnwrap(CGImageSourceGetType(source)) as String
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let width = decoded.width, height = decoded.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let redrawn: CGImage? = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return nil }
            context.draw(decoded, in: CGRect(x: 0, y: 0, width: width, height: height))
            context.setBlendMode(.difference)
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
            return context.makeImage()
        }
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".editor-save-\(UUID().uuidString)")
        try encode(try XCTUnwrap(redrawn), to: temporary, type: UTType(typeID) ?? .tiff)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
    }

    private static func makeImage(_ pixels: inout [UInt8], width: Int, height: Int) -> CGImage? {
        pixels.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        }
    }

    private static func encode(_ image: CGImage, to url: URL, type: UTType) throws {
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil),
            "ImageIO has no \(type.identifier) encoder on this Mac"
        )
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination), "ImageIO failed to encode \(type.identifier)")
    }
}
