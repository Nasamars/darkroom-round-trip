import Foundation
import XCTest
@testable import RoundTripKit

final class RoundTripSessionTests: XCTestCase {
    private let root = URL(fileURLWithPath: "/tmp/rtk-root", isDirectory: true)

    func testSessionDirectoriesLiveUnderInjectedRootRoundTripFolder() {
        let layout = RoundTripLayout(root: root)
        let source = URL(fileURLWithPath: "/Users/demo/Pictures/2026_11_02/DSC0001.ARW")
        let session = RoundTripSession(
            layout: layout,
            persistencePath: source.path,
            sourceURL: source,
            sessionID: "20261112-063005_a1b2c3d4"
        )

        let expectedPhotoFolder = "/tmp/rtk-root/RoundTrip/DSC0001-\(RoundTripLayout.keyHash(source.path))"
        XCTAssertEqual(session.photoDirectory.path, expectedPhotoFolder)
        XCTAssertEqual(session.directory.path, expectedPhotoFolder + "/20261112-063005_a1b2c3d4")
        XCTAssertEqual(session.stagingDirectory.path, expectedPhotoFolder + "/.building_20261112-063005_a1b2c3d4")
        XCTAssertEqual(session.manifestURL.lastPathComponent, ".roundtrip-session.json")
        XCTAssertEqual(session.manifestURL.deletingLastPathComponent(), session.directory)
        XCTAssertFalse(session.directory.path.hasPrefix(source.deletingLastPathComponent().path))
    }

    func testSameFilenameInDifferentFoldersGetsDifferentPhotoDirectories() {
        let layout = RoundTripLayout(root: root)
        let first = layout.photoDirectory(persistencePath: "/a/DSC0001.ARW", sourceFilename: "DSC0001.ARW")
        let second = layout.photoDirectory(persistencePath: "/b/DSC0001.ARW", sourceFilename: "DSC0001.ARW")

        XCTAssertNotEqual(first, second)
        XCTAssertEqual(RoundTripLayout.keyHash("/a/DSC0001.ARW").count, 12)
    }

    func testStemSanitisingRemovesUnsafeCharactersAndTruncates() {
        XCTAssertEqual(RoundTripLayout.sanitizedStem("海边 日落:01.HEIC"), "海边 日落01")
        XCTAssertEqual(RoundTripLayout.sanitizedStem("a\u{0007}b.jpg"), "ab")
        XCTAssertEqual(RoundTripLayout.sanitizedStem(String(repeating: "x", count: 80) + ".tif").count, 60)
        XCTAssertEqual(RoundTripLayout.sanitizedStem(":.jpg"), "photo")
    }

    func testWorkingCopyNameUsesWorkingExtension() {
        let session = RoundTripSession(
            layout: RoundTripLayout(root: root),
            persistencePath: "/p/IMG_0001.HEIC",
            sourceURL: URL(fileURLWithPath: "/p/IMG_0001.HEIC"),
            sessionID: "s"
        )

        XCTAssertEqual(session.workingCopyName(fileExtension: "tif"), "IMG_0001_edit.tif")
        XCTAssertEqual(session.workingCopyURL(named: "IMG_0001_edit.tif").deletingLastPathComponent(), session.directory)
    }

    func testSessionIDFormatIsUTCTimestampPlusSuffix() {
        let date = Date(timeIntervalSince1970: 1_793_000_000) // 2026-10-26 07:33:20 UTC (date -u -r)
        XCTAssertEqual(RoundTripLayout.makeSessionID(date: date, suffix: "a1b2c3d4"), "20261026-073320_a1b2c3d4")
        let suffix = RoundTripLayout.randomSuffix()
        XCTAssertEqual(suffix.count, 8)
        XCTAssertTrue(suffix.allSatisfy { $0.isHexDigit && !$0.isUppercase })
    }

    func testComputingAddressesTouchesNoFiles() {
        let isolatedRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("rtk-untouched-\(UUID().uuidString)", isDirectory: true)
        let session = RoundTripSession(
            layout: RoundTripLayout(root: isolatedRoot),
            persistencePath: "/x/y.jpg",
            sourceURL: URL(fileURLWithPath: "/x/y.jpg"),
            sessionID: "s"
        )

        _ = (session.directory, session.stagingDirectory, session.manifestURL)

        XCTAssertFalse(FileManager.default.fileExists(atPath: isolatedRoot.path))
    }
}
