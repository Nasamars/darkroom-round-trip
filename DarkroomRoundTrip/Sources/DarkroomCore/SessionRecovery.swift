import Foundation
import RoundTripKit

/// Where a session is in its round trip, derived from its manifest only.
public enum SessionStage: Equatable, Sendable {
    case checkedOut
    case reclaimed(revision: Int)
    case exported(count: Int, revision: Int)

    public init(manifest: SessionManifest) {
        if !manifest.exports.isEmpty {
            self = .exported(count: manifest.exports.count, revision: manifest.editRevision)
        } else if manifest.editRevision > 0 {
            self = .reclaimed(revision: manifest.editRevision)
        } else {
            self = .checkedOut
        }
    }
}

/// A session rebuilt from its `.roundtrip-session.json` at launch.
public struct RecoveredSession: Equatable, Sendable {
    public let session: RoundTripSession
    public let manifest: SessionManifest
    public let stage: SessionStage
    /// `.missing` when the original no longer exists; the session is kept, not dropped.
    public let original: OriginalCheck
    public let workingCopyPresent: Bool

    public var sourceURL: URL { session.sourceURL }
}

/// A session folder that could not be restored. Its files are left exactly as found.
public struct RecoveryIssue: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The manifest exists but cannot be decoded.
        case damagedManifest(reason: String)
        /// Written by a newer version of the app; not touched by this one.
        case newerSchema(found: Int)
        /// A published session folder without a manifest.
        case missingManifest
        /// The manifest's key/source would address a different folder than where it was found.
        case locationMismatch(expected: String)
    }

    public let directory: URL
    public let kind: Kind
}

public struct RecoveryReport: Equatable, Sendable {
    /// Every restored session, sorted by source path, then creation time, then session ID.
    public let sessions: [RecoveredSession]
    /// Sorted by folder path.
    public let issues: [RecoveryIssue]

    public static let empty = RecoveryReport(sessions: [], issues: [])

    /// The newest session per source (a photo may have been checked out more than once).
    public var latestPerSource: [URL: RecoveredSession] {
        var latest: [URL: RecoveredSession] = [:]
        for recovered in sessions {
            if let current = latest[recovered.sourceURL], !SessionRecoveryService.isNewer(recovered.manifest, than: current.manifest) {
                continue
            }
            latest[recovered.sourceURL] = recovered
        }
        return latest
    }
}

public protocol SessionRecovering: Sendable {
    /// Blocking disk scan; call off the main actor.
    func recover() -> RecoveryReport
}

/// Startup reconciliation from disk: scans `<root>/RoundTrip/<photo>/<session>/` and
/// rebuilds sessions from their manifests.
///
/// Strictly read-only. It never renames, rewrites, or deletes anything, so running it
/// again gives the same result. Hidden folders (`.building_*` staging) are ignored, never
/// reported as sessions. Damaged manifests are reported, not repaired, and never zeroed.
public struct SessionRecoveryService: SessionRecovering {
    private let layout: RoundTripLayout
    private let clock: @Sendable () -> Date

    public init(layout: RoundTripLayout, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.layout = layout
        self.clock = clock
    }

    public func recover() -> RecoveryReport {
        let fileManager = FileManager.default
        var sessions: [RecoveredSession] = []
        var issues: [RecoveryIssue] = []

        for photoDirectory in Self.visibleSubdirectories(of: layout.roundTripDirectory) {
            for sessionDirectory in Self.visibleSubdirectories(of: photoDirectory) {
                let manifestURL = SessionManifestStore.url(in: sessionDirectory)
                guard fileManager.fileExists(atPath: manifestURL.path) else {
                    issues.append(RecoveryIssue(directory: sessionDirectory, kind: .missingManifest))
                    continue
                }
                let manifest: SessionManifest
                do {
                    manifest = try SessionManifestStore.read(from: sessionDirectory)
                } catch let SessionManifestError.newerSchema(found, _) {
                    issues.append(RecoveryIssue(directory: sessionDirectory, kind: .newerSchema(found: found)))
                    continue
                } catch {
                    issues.append(RecoveryIssue(directory: sessionDirectory, kind: .damagedManifest(reason: Self.describe(error))))
                    continue
                }

                let session = RoundTripSession(
                    layout: layout,
                    persistencePath: manifest.persistencePath,
                    sourceURL: URL(fileURLWithPath: manifest.sourcePath),
                    sessionID: manifest.sessionID
                )
                guard Self.samePath(session.directory, sessionDirectory) else {
                    issues.append(RecoveryIssue(directory: sessionDirectory, kind: .locationMismatch(expected: session.directory.path)))
                    continue
                }
                let workingCopy = session.workingCopyURL(named: manifest.workingCopyName)
                sessions.append(RecoveredSession(
                    session: session,
                    manifest: manifest,
                    stage: SessionStage(manifest: manifest),
                    original: verifyOriginal(manifest),
                    workingCopyPresent: fileManager.fileExists(atPath: workingCopy.path)
                ))
            }
        }

        sessions.sort {
            if $0.manifest.sourcePath != $1.manifest.sourcePath { return $0.manifest.sourcePath < $1.manifest.sourcePath }
            if $0.manifest.createdAt != $1.manifest.createdAt { return $0.manifest.createdAt < $1.manifest.createdAt }
            return $0.manifest.sessionID < $1.manifest.sessionID
        }
        issues.sort { $0.directory.path < $1.directory.path }
        return RecoveryReport(sessions: sessions, issues: issues)
    }

    /// Metadata first, hash only when metadata differs (same rule as everywhere else).
    private func verifyOriginal(_ manifest: SessionManifest) -> OriginalCheck {
        let source = URL(fileURLWithPath: manifest.sourcePath)
        guard FileManager.default.fileExists(atPath: source.path),
              let metadata = try? FileFingerprinter.metadata(of: source) else { return .missing }
        if metadata == manifest.sourceFingerprint.metadata { return .untouched(verifiedAt: clock()) }
        guard let current = try? FileFingerprinter.fingerprint(of: source) else { return .missing }
        return current.hasSameContent(as: manifest.sourceFingerprint) ? .untouched(verifiedAt: clock()) : .changed
    }

    static func isNewer(_ lhs: SessionManifest, than rhs: SessionManifest) -> Bool {
        lhs.createdAt != rhs.createdAt ? lhs.createdAt > rhs.createdAt : lhs.sessionID > rhs.sessionID
    }

    private static func visibleSubdirectories(of directory: URL) -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        return contents
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func samePath(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.standardizedFileURL.resolvingSymlinksInPath().path == rhs.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case let DecodingError.dataCorrupted(context): return context.debugDescription
        case let DecodingError.keyNotFound(key, _): return "missing field \(key.stringValue)"
        case let DecodingError.typeMismatch(_, context): return context.debugDescription
        case let DecodingError.valueNotFound(_, context): return context.debugDescription
        default: return error.localizedDescription
        }
    }
}
