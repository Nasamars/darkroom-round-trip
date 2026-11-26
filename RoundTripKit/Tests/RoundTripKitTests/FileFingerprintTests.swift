import Foundation
import XCTest
@testable import RoundTripKit

final class FileFingerprintTests: XCTestCase {
    private var folder: TemporaryFolder!

    override func setUpWithError() throws {
        folder = try TemporaryFolder("Fingerprint")
    }

    override func tearDownWithError() throws {
        folder.remove()
        folder = nil
    }

    func testSHA256MatchesKnownVector() {
        XCTAssertEqual(
            FileFingerprinter.sha256Hex(Data("abc".utf8)),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }

    func testFingerprintRecordsSizeHashAndModificationDate() throws {
        let file = folder.url.appendingPathComponent("a.tif")
        let bytes = Data(repeating: 7, count: 3 * FileFingerprinter.chunkSize + 17)
        try bytes.write(to: file)

        let fingerprint = try FileFingerprinter.fingerprint(of: file)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)

        XCTAssertEqual(fingerprint.size, Int64(bytes.count))
        XCTAssertEqual(fingerprint.sha256, FileFingerprinter.sha256Hex(bytes))
        XCTAssertEqual(fingerprint.modifiedAt, attributes[.modificationDate] as? Date)
        XCTAssertNotNil(fingerprint.inode)
    }

    func testSameSizeContentChangeChangesHash() throws {
        let file = folder.url.appendingPathComponent("b.jpg")
        try Data("AAAAAAAA".utf8).write(to: file)
        let first = try FileFingerprinter.fingerprint(of: file)

        try Data("AAAAAAAB".utf8).write(to: file)
        let second = try FileFingerprinter.fingerprint(of: file)

        XCTAssertEqual(first.size, second.size)
        XCTAssertNotEqual(first.sha256, second.sha256)
        XCTAssertFalse(first.hasSameContent(as: second))
    }

    func testTimestampOnlyChangeKeepsSameContent() throws {
        let file = folder.url.appendingPathComponent("c.png")
        try Data("same bytes".utf8).write(to: file)
        let first = try FileFingerprinter.fingerprint(of: file)

        try FileManager.default.setAttributes(
            [.modificationDate: first.modifiedAt.addingTimeInterval(120)],
            ofItemAtPath: file.path
        )
        let second = try FileFingerprinter.fingerprint(of: file)

        XCTAssertNotEqual(first.modifiedAt, second.modifiedAt)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(first.hasSameContent(as: second))
    }

    func testAtomicReplaceChangesInode() throws {
        let file = folder.url.appendingPathComponent("d.tif")
        try Data("version 1".utf8).write(to: file)
        let first = try FileFingerprinter.metadata(of: file)

        try Data("version 2".utf8).write(to: file, options: .atomic)
        let second = try FileFingerprinter.metadata(of: file)

        XCTAssertNotEqual(first.inode, second.inode)
    }

    func testMissingFileThrows() {
        XCTAssertThrowsError(try FileFingerprinter.fingerprint(of: folder.url.appendingPathComponent("none")))
    }

    func testFingerprintCodableRoundTrip() throws {
        let fingerprint = Fixtures.fingerprint("x")
        let decoded = try JSONDecoder().decode(
            FileFingerprint.self,
            from: JSONEncoder().encode(fingerprint)
        )
        XCTAssertEqual(decoded, fingerprint)
    }
}

final class StabilityWindowTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_793_000_000)
    private let a = FileMetadata(size: 100, modifiedAt: Date(timeIntervalSince1970: 1_793_000_000), inode: 1)
    private let b = FileMetadata(size: 200, modifiedAt: Date(timeIntervalSince1970: 1_793_000_001), inode: 1)

    private func sample(_ metadata: FileMetadata?, at offset: TimeInterval) -> FileSample {
        FileSample(metadata: metadata, takenAt: t0.addingTimeInterval(offset))
    }

    func testNoOrSingleSampleNeedsMore() {
        XCTAssertEqual(StabilityWindow.evaluate([]), .needsMoreSamples)
        XCTAssertEqual(StabilityWindow.evaluate([sample(a, at: 0)]), .needsMoreSamples)
    }

    func testIdenticalSamplesAtLeastWindowApartAreStable() {
        XCTAssertEqual(StabilityWindow.evaluate([sample(a, at: 0), sample(a, at: 0.5)]), .stable(a))
        XCTAssertEqual(StabilityWindow.evaluate([sample(b, at: 0), sample(a, at: 1), sample(a, at: 2)]), .stable(a))
    }

    func testIdenticalSamplesCloserThanWindowNeedMore() {
        XCTAssertEqual(StabilityWindow.evaluate([sample(a, at: 0), sample(a, at: 0.2)]), .needsMoreSamples)
    }

    func testDifferingLatestSamplesAreChanging() {
        XCTAssertEqual(StabilityWindow.evaluate([sample(a, at: 0), sample(b, at: 1)]), .changing)
        XCTAssertEqual(StabilityWindow.evaluate([sample(a, at: 0), sample(a, at: 1), sample(b, at: 2)]), .changing)
    }

    func testMissingLatestSampleIsMissing() {
        XCTAssertEqual(StabilityWindow.evaluate([sample(a, at: 0), sample(nil, at: 1)]), .missing)
        XCTAssertEqual(StabilityWindow.evaluate([sample(nil, at: 0)]), .missing)
    }

    func testReappearingFileAfterMissingIsNotStableYet() {
        XCTAssertEqual(StabilityWindow.evaluate([sample(nil, at: 0), sample(a, at: 1)]), .changing)
    }

    func testCustomWindowIsRespected() {
        let samples = [sample(a, at: 0), sample(a, at: 1)]
        XCTAssertEqual(StabilityWindow.evaluate(samples, window: 2), .needsMoreSamples)
        XCTAssertEqual(StabilityWindow.evaluate(samples, window: 1), .stable(a))
    }
}
