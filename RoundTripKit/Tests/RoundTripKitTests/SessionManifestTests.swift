import Foundation
import XCTest
@testable import RoundTripKit

final class SessionManifestTests: XCTestCase {
    private var folder: TemporaryFolder!

    override func setUpWithError() throws {
        folder = try TemporaryFolder("Manifest")
    }

    override func tearDownWithError() throws {
        folder.remove()
        folder = nil
    }

    func testNewManifestStartsAtBaselineWithNoRevisions() {
        let manifest = Fixtures.manifest()

        XCTAssertEqual(manifest.schemaVersion, SessionManifest.currentSchemaVersion)
        XCTAssertEqual(manifest.lastAccepted, manifest.baseline)
        XCTAssertEqual(manifest.editRevision, 0)
        XCTAssertNil(manifest.pendingExport)
        XCTAssertFalse(manifest.isClosed)
    }

    func testEncodeDecodeRoundTripPreservesEveryField() throws {
        var manifest = Fixtures.manifest()
        manifest.lastAccepted = Fixtures.fingerprint("edited")
        manifest.editRevision = 3
        manifest.lastChangeAt = Date(timeIntervalSince1970: 1_793_000_999.5)
        manifest.lastSourceCheckAt = Date(timeIntervalSince1970: 1_793_001_000)
        manifest.exportDestination = "/Users/demo/Pictures/Export/DSC0001_edit.tif"
        manifest.pendingExport = "/Users/demo/Pictures/Export/.DSC0001_edit.tif.rtk-partial"
        manifest.isClosed = true

        let data = try JSONEncoder().encode(manifest)
        let decoded = try JSONDecoder().decode(SessionManifest.self, from: data)

        XCTAssertEqual(decoded, manifest)
    }

    func testAtomicWriteCanBeReadBackAndLeavesNoTemporaryFiles() throws {
        var manifest = Fixtures.manifest()
        try SessionManifestStore.write(manifest, to: folder.url)
        XCTAssertEqual(try SessionManifestStore.read(from: folder.url), manifest)

        manifest.editRevision = 1
        manifest.lastAccepted = Fixtures.fingerprint("first save")
        try SessionManifestStore.write(manifest, to: folder.url)

        XCTAssertEqual(try SessionManifestStore.read(from: folder.url), manifest)
        let contents = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
        XCTAssertEqual(contents, [SessionManifest.fileName])
    }

    func testWrittenFileCarriesEveryReconciliationKeyIncludingNulls() throws {
        try SessionManifestStore.write(Fixtures.manifest(), to: folder.url)
        let data = try Data(contentsOf: SessionManifestStore.url(in: folder.url))

        XCTAssertEqual(try SessionManifestStore.missingReconciliationKeys(in: data), [])
        for key in ["persistencePath", "sourcePath", "sourceFingerprint", "exportDestination",
                    "pendingExport", "baseline", "lastAccepted", "schemaVersion"] {
            XCTAssertTrue(SessionManifest.reconciliationKeys.contains(key), key)
        }
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue(object["pendingExport"] is NSNull)
        XCTAssertTrue(object["exportDestination"] is NSNull)
    }

    func testMissingReconciliationKeysAreReported() throws {
        let data = Data(#"{"schemaVersion":1,"sessionID":"x","persistencePath":"/a"}"#.utf8)

        let missing = try SessionManifestStore.missingReconciliationKeys(in: data)

        XCTAssertTrue(missing.contains("sourcePath"))
        XCTAssertTrue(missing.contains("sourceFingerprint"))
        XCTAssertTrue(missing.contains("pendingExport"))
        XCTAssertFalse(missing.contains("persistencePath"))
    }

    func testNewerSchemaIsRejectedOnReadAndWrite() throws {
        var future = Fixtures.manifest()
        future.schemaVersion = SessionManifest.currentSchemaVersion + 1
        let encoder = JSONEncoder()
        try encoder.encode(future).write(to: SessionManifestStore.url(in: folder.url))
        let before = try Data(contentsOf: SessionManifestStore.url(in: folder.url))

        XCTAssertThrowsError(try SessionManifestStore.read(from: folder.url)) { error in
            XCTAssertEqual(
                error as? SessionManifestError,
                .newerSchema(found: future.schemaVersion, supported: SessionManifest.currentSchemaVersion)
            )
        }
        XCTAssertThrowsError(try SessionManifestStore.write(future, to: folder.url))
        XCTAssertEqual(try Data(contentsOf: SessionManifestStore.url(in: folder.url)), before)
    }

    func testDamagedManifestThrowsAndIsLeftInPlace() throws {
        let damaged = Data(#"{"schemaVersion":1,"sessionID":"#.utf8)
        try damaged.write(to: SessionManifestStore.url(in: folder.url))

        XCTAssertThrowsError(try SessionManifestStore.read(from: folder.url))
        XCTAssertEqual(try Data(contentsOf: SessionManifestStore.url(in: folder.url)), damaged)
    }
}
