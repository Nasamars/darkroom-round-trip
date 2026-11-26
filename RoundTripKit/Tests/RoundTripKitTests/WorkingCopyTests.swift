import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import RoundTripKit

// MARK: - Helpers

private final class FakeRenderer: WorkingCopyRendering, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [RenderRequest] = []
    let failure: Error?

    init(failure: Error? = nil) { self.failure = failure }

    var requests: [RenderRequest] { lock.withLock { _requests } }

    func render(_ request: RenderRequest) throws {
        lock.withLock { _requests.append(request) }
        try Data("fake tiff \(request.bitsPerComponent)".utf8).write(to: request.destination)
        if let failure { throw failure }
    }
}

private final class SuffixSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String]
    init(_ values: [String]) { self.values = values }
    func next() -> String { lock.withLock { values.isEmpty ? "ffffffff" : values.removeFirst() } }
}

private struct WorkingCopyFixture {
    let base: URL
    let photoFolder: URL
    let layout: RoundTripLayout
    let createdAt = Date(timeIntervalSince1970: 1_793_000_000)

    init(base: URL) throws {
        self.base = base
        photoFolder = base.appendingPathComponent("Pictures/2026_11_02", isDirectory: true)
        try FileManager.default.createDirectory(at: photoFolder, withIntermediateDirectories: true)
        layout = RoundTripLayout(root: base.appendingPathComponent("AppSupport", isDirectory: true))
    }

    func original(_ name: String, bytes: String = "original bytes") throws -> URL {
        let url = photoFolder.appendingPathComponent(name)
        try Data(bytes.utf8).write(to: url)
        return url
    }

    func service(renderer: WorkingCopyRendering = FakeRenderer(),
                 copier: WorkingCopyService.Copier? = nil,
                 suffix: @escaping @Sendable () -> String = { "a1b2c3d4" }) -> WorkingCopyService {
        let time = createdAt
        if let copier {
            return WorkingCopyService(layout: layout, renderer: renderer, copier: copier, clock: { time }, suffix: suffix)
        }
        return WorkingCopyService(layout: layout, renderer: renderer, clock: { time }, suffix: suffix)
    }

    /// Every file and directory under the RoundTrip root, relative, hidden files included.
    func roundTripTree() -> [String] {
        let root = layout.roundTripDirectory
        guard let enumerator = FileManager.default.enumerator(atPath: root.path) else { return [] }
        return (enumerator.allObjects as? [String] ?? []).sorted()
    }

    func photoListing() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: photoFolder.path).sorted()
    }
}

// MARK: - Plan mapping

final class WorkingCopyPlanTests: XCTestCase {
    func testExtensionsMapToKindsAndPlans() {
        for ext in ["ARW", "cr3", "NEF", "dng", "raf", "orf", "rw2", "nrw", "cr2"] {
            let kind = WorkingCopyPlan.sourceKind(for: URL(fileURLWithPath: "/p/a.\(ext)"))
            XCTAssertEqual(kind, .raw, ext)
            XCTAssertEqual(WorkingCopyPlan.plan(for: .raw, sourceExtension: ext), .renderTIFF(bitsPerComponent: 16, compression: .lzw))
        }
        XCTAssertEqual(WorkingCopyPlan.sourceKind(for: URL(fileURLWithPath: "/p/a.HEIC")), .heic)
        XCTAssertEqual(WorkingCopyPlan.sourceKind(for: URL(fileURLWithPath: "/p/a.heif")), .heic)
        XCTAssertEqual(WorkingCopyPlan.plan(for: .heic, sourceExtension: "HEIC").workingExtension, "tif")
        for ext in ["jpg", "JPEG", "png", "tif", "TIFF"] {
            XCTAssertEqual(WorkingCopyPlan.sourceKind(for: URL(fileURLWithPath: "/p/a.\(ext)")), .editable, ext)
            XCTAssertEqual(WorkingCopyPlan.plan(for: .editable, sourceExtension: ext), .byteCopy(fileExtension: ext))
        }
        XCTAssertNil(WorkingCopyPlan.sourceKind(for: URL(fileURLWithPath: "/p/a.txt")))
    }
}

// MARK: - Service with fakes

final class WorkingCopyServiceTests: XCTestCase {
    private var folder: TemporaryFolder!
    private var fixture: WorkingCopyFixture!

    override func setUpWithError() throws {
        folder = try TemporaryFolder("WorkingCopy")
        fixture = try WorkingCopyFixture(base: folder.url)
    }

    override func tearDownWithError() throws {
        folder.remove()
        folder = nil
        fixture = nil
    }

    func testByteCopyIsRegisteredInManifestWithPathFingerprintAndKind() throws {
        let source = try fixture.original("DSC0001.jpg")
        let renderer = FakeRenderer()

        let created = try fixture.service(renderer: renderer).createSession(
            source: source, editorID: "preview", processingRequirements: "肤色再暖一点"
        )

        XCTAssertEqual(created.manifest.workingCopyName, "DSC0001_edit.jpg")
        XCTAssertEqual(created.workingCopyURL.deletingLastPathComponent(), created.session.directory)
        XCTAssertTrue(created.session.directory.path.hasPrefix(fixture.layout.roundTripDirectory.path + "/"))
        XCTAssertEqual(created.manifest.sourceKind, .editable)
        XCTAssertEqual(created.manifest.workingCopyPlan, .byteCopy(fileExtension: "jpg"))
        XCTAssertEqual(try Data(contentsOf: created.workingCopyURL), try Data(contentsOf: source))
        XCTAssertEqual(created.manifest.baseline, try FileFingerprinter.fingerprint(of: created.workingCopyURL))
        XCTAssertEqual(created.manifest.lastAccepted, created.manifest.baseline)
        XCTAssertEqual(created.manifest.sourcePath, source.path)
        XCTAssertEqual(created.manifest.processingRequirements, "肤色再暖一点")
        XCTAssertTrue(renderer.requests.isEmpty, "Editable formats must not be rendered")

        XCTAssertEqual(try SessionManifestStore.read(from: created.session.directory), created.manifest)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: created.session.directory.path).sorted(),
                       [".roundtrip-session.json", "DSC0001_edit.jpg"])
        XCTAssertFalse(fixture.roundTripTree().contains { $0.contains(".building_") || $0.contains(".rtk-partial") })
    }

    func testRawAndHeicAreRenderedTo16BitLZWTIFF() throws {
        let raw = try fixture.original("DSC0002.ARW")
        let heic = try fixture.original("IMG_0003.HEIC")
        let renderer = FakeRenderer()
        let service = fixture.service(renderer: renderer)

        let rawSession = try service.createSession(source: raw)
        let heicSession = try service.createSession(source: heic)

        XCTAssertEqual(renderer.requests.count, 2)
        for (request, kind) in zip(renderer.requests, [SourceKind.raw, .heic]) {
            XCTAssertEqual(request.sourceKind, kind)
            XCTAssertEqual(request.bitsPerComponent, 16)
            XCTAssertEqual(request.compression, .lzw)
            XCTAssertTrue(request.destination.lastPathComponent.hasSuffix(".tif.rtk-partial"))
            XCTAssertTrue(request.destination.path.contains("/.building_"))
            XCTAssertFalse(request.destination.path.hasPrefix(fixture.photoFolder.path))
        }
        XCTAssertEqual(renderer.requests.map(\.source), [raw, heic])
        XCTAssertEqual(rawSession.manifest.workingCopyName, "DSC0002_edit.tif")
        XCTAssertEqual(rawSession.manifest.sourceKind, .raw)
        XCTAssertEqual(heicSession.manifest.workingCopyPlan, .renderTIFF(bitsPerComponent: 16, compression: .lzw))
        XCTAssertEqual(try Data(contentsOf: heicSession.workingCopyURL), Data("fake tiff 16".utf8))
    }

    func testRenderFailureLeavesNoHalfFinishedFilesAndNoManifest() throws {
        struct RenderCrashed: Error {}
        let source = try fixture.original("DSC0004.NEF")

        XCTAssertThrowsError(try fixture.service(renderer: FakeRenderer(failure: RenderCrashed())).createSession(source: source))

        XCTAssertEqual(fixture.roundTripTree(), [], "No session, staging, partial file or empty photo folder may remain")
        XCTAssertEqual(try fixture.photoListing(), ["DSC0004.NEF"])
    }

    func testCopyFailureLeavesNoHalfFinishedFilesAndKeepsOtherSessions() throws {
        struct DiskFull: Error {}
        let source = try fixture.original("DSC0005.jpg")
        let existing = try fixture.service(suffix: { "11111111" }).createSession(source: source)
        let failing = fixture.service(copier: { _, partial in
            try Data("trunc".utf8).write(to: partial)
            throw DiskFull()
        }, suffix: { "22222222" })

        XCTAssertThrowsError(try failing.createSession(source: source))

        let tree = fixture.roundTripTree()
        XCTAssertFalse(tree.contains { $0.contains("22222222") })
        XCTAssertTrue(tree.contains { $0.hasSuffix(existing.session.sessionID) })
        XCTAssertEqual(try SessionManifestStore.read(from: existing.session.directory), existing.manifest)
    }

    func testOriginalIsNeverWrittenAndReadOnlySourceGivesWritableCopy() throws {
        let source = try fixture.original("DSC0006.jpg")
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: source.path)
        let before = try FileFingerprinter.fingerprint(of: source)
        let listingBefore = try fixture.photoListing()

        let created = try fixture.service().createSession(source: source)
        try Data("edited in an external app".utf8).write(to: created.workingCopyURL)

        XCTAssertEqual(try FileFingerprinter.fingerprint(of: source), before)
        XCTAssertEqual(created.manifest.sourceFingerprint, before)
        XCTAssertEqual(try fixture.photoListing(), listingBefore)
        let permissions = try FileManager.default.attributesOfItem(atPath: source.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o444)
        let copyPermissions = try FileManager.default.attributesOfItem(atPath: created.workingCopyURL.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(copyPermissions?.intValue, 0o644)
    }

    func testCollidingSessionNameRetriesWithNewSuffix() throws {
        let source = try fixture.original("DSC0007.png")
        let first = try fixture.service(suffix: { "aaaaaaaa" }).createSession(source: source)
        let sequence = SuffixSequence(["aaaaaaaa", "bbbbbbbb"])

        let second = try fixture.service(suffix: { sequence.next() }).createSession(source: source)

        XCTAssertNotEqual(first.session.directory, second.session.directory)
        XCTAssertTrue(second.session.sessionID.hasSuffix("_bbbbbbbb"))
        XCTAssertEqual(try SessionManifestStore.read(from: first.session.directory), first.manifest)
    }

    func testUnsupportedOrMissingSourceCreatesNothing() throws {
        let text = try fixture.original("notes.txt")
        XCTAssertThrowsError(try fixture.service().createSession(source: text)) {
            XCTAssertEqual($0 as? WorkingCopyError, .unsupportedFormat("txt"))
        }
        let missing = fixture.photoFolder.appendingPathComponent("gone.jpg")
        XCTAssertThrowsError(try fixture.service().createSession(source: missing)) {
            XCTAssertEqual($0 as? WorkingCopyError, .sourceMissing(missing.path))
        }
        XCTAssertEqual(fixture.roundTripTree(), [])
    }

    func testManifestWithoutPlanFieldsStillDecodes() throws {
        let created = try fixture.service().createSession(source: try fixture.original("DSC0008.jpg"))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(created.manifest)) as? [String: Any])
        object.removeValue(forKey: "sourceKind")
        object.removeValue(forKey: "workingCopyPlan")

        let decoded = try JSONDecoder().decode(SessionManifest.self, from: JSONSerialization.data(withJSONObject: object))

        XCTAssertNil(decoded.sourceKind)
        XCTAssertNil(decoded.workingCopyPlan)
    }
}

// MARK: - Integration with real ImageIO / Core Image

final class WorkingCopyImageIOIntegrationTests: XCTestCase {
    private var folder: TemporaryFolder!
    private var fixture: WorkingCopyFixture!

    override func setUpWithError() throws {
        folder = try TemporaryFolder("ImageIO")
        fixture = try WorkingCopyFixture(base: folder.url)
    }

    override func tearDownWithError() throws {
        folder.remove()
        folder = nil
        fixture = nil
    }

    /// 4×2 RGB gradient written with ImageIO; `orientation` goes into the file's metadata.
    private func writeImage(_ url: URL, type: UTType, orientation: Int = 1) throws {
        let width = 4, height = 2
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) { pixels[i * 4] = UInt8(i * 30); pixels[i * 4 + 1] = UInt8(255 - i * 30) }
        let image = try XCTUnwrap(pixels.withUnsafeMutableBytes { buffer -> CGImage? in
            CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        })
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            return XCTFail("ImageIO cannot create a \(type.identifier) encoder on this Mac")
        }
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination), "ImageIO failed to encode \(type.identifier)")
    }

    private func properties(_ url: URL) throws -> (type: String, props: [CFString: Any]) {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let type = try XCTUnwrap(CGImageSourceGetType(source)) as String
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return (type, props)
    }

    func testRealHEICIsRenderedTo16BitLZWTIFFWithOrientationBaked() throws {
        let heic = fixture.photoFolder.appendingPathComponent("IMG_0100.HEIC")
        try writeImage(heic, type: .heic, orientation: 6) // stored 4×2, displayed 2×4
        let before = try FileFingerprinter.fingerprint(of: heic)

        let created = try WorkingCopyService(layout: fixture.layout).createSession(source: heic)

        let (type, props) = try properties(created.workingCopyURL)
        XCTAssertEqual(type, UTType.tiff.identifier)
        XCTAssertEqual((props[kCGImagePropertyDepth] as? NSNumber)?.intValue, 16)
        let tiff = try XCTUnwrap(props[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
        XCTAssertEqual((tiff[kCGImagePropertyTIFFCompression] as? NSNumber)?.intValue, 5, "LZW")
        XCTAssertEqual((props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1, 1)
        XCTAssertEqual((props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue, 2)
        XCTAssertEqual((props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, 4)
        XCTAssertNotNil(props[kCGImagePropertyProfileName], "an ICC profile should be embedded")
        XCTAssertEqual(created.manifest.workingCopyName, "IMG_0100_edit.tif")
        XCTAssertEqual(try FileFingerprinter.fingerprint(of: heic), before)
    }

    func testRealJPEGIsByteCopied() throws {
        let jpeg = fixture.photoFolder.appendingPathComponent("DSC0101.jpg")
        try writeImage(jpeg, type: .jpeg)

        let created = try WorkingCopyService(layout: fixture.layout).createSession(source: jpeg)

        XCTAssertEqual(try Data(contentsOf: created.workingCopyURL), try Data(contentsOf: jpeg))
        XCTAssertEqual(try properties(created.workingCopyURL).type, UTType.jpeg.identifier)
        XCTAssertTrue(ImageDecodability.check(created.workingCopyURL))
    }

    func testUndecodableRAWFailsCleanly() throws {
        let fakeRAW = try fixture.original("DSC0102.ARW", bytes: "not a raw file")

        XCTAssertThrowsError(try WorkingCopyService(layout: fixture.layout).createSession(source: fakeRAW)) {
            XCTAssertEqual($0 as? RenderError, .cannotDecode(fakeRAW.path))
        }
        XCTAssertEqual(fixture.roundTripTree(), [])
    }
}
