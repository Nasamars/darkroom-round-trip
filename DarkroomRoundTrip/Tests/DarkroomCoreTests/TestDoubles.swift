import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

struct Failure: LocalizedError {
    let errorDescription: String?
}

/// Scriptable stand-in for the RoundTripKit wiring. Never touches disk or apps.
final class FakeCheckout: CheckoutPerforming, @unchecked Sendable {
    private let lock = NSLock()
    var result: Result<CreatedSession, Error>
    var original: OriginalCheck
    /// Returned by `sample`, one per call; when exhausted the last one repeats.
    var scriptedFingerprints: [FileFingerprint?] = []
    var reclaimResult: Result<ReclaimResult, Error>?
    var exportResult: Result<ExportResult, Error>?
    private var _calls: [(URL, String)] = []
    private var _reclaimCalls = 0
    private var _exportDestinations: [URL] = []
    private var sampleIndex = 0

    var calls: [(URL, String)] { lock.withLock { _calls } }
    var sampleCount: Int { lock.withLock { sampleIndex } }
    var reclaimCalls: Int { lock.withLock { _reclaimCalls } }
    var exportDestinations: [URL] { lock.withLock { _exportDestinations } }

    init(result: Result<CreatedSession, Error>, original: OriginalCheck = .untouched(verifiedAt: Date(timeIntervalSince1970: 0))) {
        self.result = result
        self.original = original
    }

    func checkOut(source: URL, editorID: String) async throws -> CreatedSession {
        lock.withLock { _calls.append((source, editorID)) }
        return try result.get()
    }

    /// Per file name results for `createSession`; photos not listed get a session made by
    /// `makeCreatedSession` with a unique ID.
    var createResults: [String: Result<CreatedSession, Error>] = [:]
    var reopenFailure: Error?
    private var _created: [URL] = []
    var created: [URL] { lock.withLock { _created } }

    func createSession(source: URL, editorID: String) async throws -> CreatedSession {
        try lock.withLock {
            _created.append(source)
            if let scripted = createResults[source.lastPathComponent] { return try scripted.get() }
            return makeCreatedSession(source: source, root: URL(fileURLWithPath: "/tmp/fake-root"),
                                      sessionID: "batch-\(source.lastPathComponent)")
        }
    }

    func verifyOriginal(of manifest: SessionManifest) async -> OriginalCheck { original }

    func sample(workingCopy: URL, previous: FingerprintSample?, at date: Date) async -> FingerprintSample {
        lock.withLock {
            guard !scriptedFingerprints.isEmpty else { return FingerprintSample(fingerprint: nil, takenAt: date) }
            let fingerprint = scriptedFingerprints[min(sampleIndex, scriptedFingerprints.count - 1)]
            sampleIndex += 1
            return FingerprintSample(fingerprint: fingerprint, takenAt: date)
        }
    }

    func reclaim(session: RoundTripSession, manifest: SessionManifest, samples: [FingerprintSample]) async throws -> ReclaimResult {
        lock.withLock { _reclaimCalls += 1 }
        guard let reclaimResult else { throw Failure(errorDescription: "reclaim not scripted") }
        return try reclaimResult.get()
    }

    private var _reopened: [(String, String)] = []
    /// (sessionID, editorID) of every reopen call.
    var reopened: [(String, String)] { lock.withLock { _reopened } }

    func reopen(session: RoundTripSession, manifest: SessionManifest, editorID: String) async throws {
        try lock.withLock {
            _reopened.append((session.sessionID, editorID))
            if let reopenFailure { throw reopenFailure }
        }
    }

    func export(session: RoundTripSession, manifest: SessionManifest, to destination: URL) async throws -> ExportResult {
        lock.withLock { _exportDestinations.append(destination) }
        guard let exportResult else { throw Failure(errorDescription: "export not scripted") }
        return try exportResult.get()
    }
}

final class RecordingLauncher: EditorLaunching, @unchecked Sendable {
    private let lock = NSLock()
    private var _opened: [URL] = []
    var opened: [URL] { lock.withLock { _opened } }
    func open(_ file: URL, withApplicationAt application: URL) async throws {
        lock.withLock { _opened.append(file) }
    }
}

func lprojBundle(_ language: String) throws -> Bundle {
    let path = try XCTUnwrap(Bundle.module.path(forResource: language, ofType: "lproj"),
                             "compiled String Catalog should contain \(language).lproj")
    return try XCTUnwrap(Bundle(path: path))
}

let utc = TimeZone(identifier: "UTC")!
/// 2026-10-26 07:33:20 UTC
let verifiedAt = Date(timeIntervalSince1970: 1_793_000_000)

func fingerprint(_ seed: String) -> FileFingerprint {
    FileFingerprint(size: Int64(seed.count), modifiedAt: verifiedAt, sha256: FileFingerprinter.sha256Hex(Data(seed.utf8)))
}

func makeCreatedSession(source: URL, root: URL, sessionID: String = "20261112-063005_a1b2c3d4") -> CreatedSession {
    let session = RoundTripSession(
        layout: RoundTripLayout(root: root), persistencePath: source.path,
        sourceURL: source, sessionID: sessionID
    )
    let baseline = fingerprint("baseline")
    let manifest = SessionManifest(
        sessionID: session.sessionID, persistencePath: source.path, sourcePath: source.path,
        sourceFingerprint: fingerprint("source"), workingCopyName: "DSC0001_edit.jpg", editorID: "gimp",
        createdAt: verifiedAt, baseline: baseline
    )
    return CreatedSession(session: session, manifest: manifest)
}

/// What `ReclaimService` would return for one accepted edit.
func reclaimed(_ created: CreatedSession, edited: FileFingerprint, at date: Date) -> ReclaimResult {
    var manifest = created.manifest
    let record = RevisionRecord(revision: 1, fingerprint: edited, reclaimedAt: date, sourceVerifiedAt: date)
    manifest.revisions = [record]
    manifest.editRevision = 1
    manifest.lastAccepted = edited
    manifest.lastChangeAt = date
    manifest.lastSourceCheckAt = date
    return ReclaimResult(manifest: manifest, record: record)
}

/// Removes a temporary folder that may contain frozen (read-only) task `Selects/` folders.
func removeTree(_ url: URL) {
    let fileManager = FileManager.default
    var folders = [url.path]
    if let enumerator = fileManager.enumerator(atPath: url.path) {
        for case let relative as String in enumerator {
            let path = url.appendingPathComponent(relative).path
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue { folders.append(path) }
        }
    }
    for path in folders { try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
    try? fileManager.removeItem(at: url)
}
