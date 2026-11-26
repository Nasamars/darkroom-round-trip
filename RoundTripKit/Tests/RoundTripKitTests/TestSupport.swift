import Foundation
@testable import RoundTripKit

/// Creates and removes a unique temporary folder per test case.
final class TemporaryFolder {
    let url: URL

    init(_ name: String) throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("RoundTripKitTests-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

enum Fixtures {
    static func fingerprint(_ hashSeed: String, size: Int64 = 1024, seconds: TimeInterval = 1_793_000_000) -> FileFingerprint {
        FileFingerprint(
            size: size,
            modifiedAt: Date(timeIntervalSince1970: seconds),
            inode: 42,
            sha256: FileFingerprinter.sha256Hex(Data(hashSeed.utf8))
        )
    }

    static func manifest() -> SessionManifest {
        SessionManifest(
            sessionID: "20261112-063005_a1b2c3d4",
            persistencePath: "/Users/demo/Pictures/2026_11_02/DSC0001.ARW",
            sourcePath: "/Users/demo/Pictures/2026_11_02/DSC0001.ARW",
            sourceFingerprint: fingerprint("source", size: 25_000_000),
            workingCopyName: "DSC0001_edit.tif",
            editorID: "preview",
            createdAt: Date(timeIntervalSince1970: 1_793_000_123.25),
            baseline: fingerprint("baseline", size: 144_000_000)
        )
    }
}
