import Foundation
import RoundTripKit

/// Result of re-checking the original after a check-out.
public enum OriginalCheck: Equatable, Sendable {
    case untouched(verifiedAt: Date)
    case changed
    case missing
}

/// What the view model needs from RoundTripKit. Injected so tests never touch real apps.
public protocol CheckoutPerforming: Sendable {
    /// Create session → make working copy → open it with the editor.
    func checkOut(source: URL, editorID: String) async throws -> CreatedSession
    /// Create session → make working copy, without opening any editor (batch check-out).
    func createSession(source: URL, editorID: String) async throws -> CreatedSession
    func verifyOriginal(of manifest: SessionManifest) async -> OriginalCheck
    /// One fingerprint sample of the working copy (sampling only; no decision).
    func sample(workingCopy: URL, previous: FingerprintSample?, at date: Date) async -> FingerprintSample
    /// RoundTripKit's `ReclaimService`: re-evaluates, verifies the original, registers the revision.
    func reclaim(session: RoundTripSession, manifest: SessionManifest, samples: [FingerprintSample]) async throws -> ReclaimResult
    /// RoundTripKit's `ExportService` (guardrail + atomic copy + `处理要求.txt`).
    func export(session: RoundTripSession, manifest: SessionManifest, to destination: URL) async throws -> ExportResult
    /// Opens the existing working copy again with `editorID` (no new session). Used after "send back".
    func reopen(session: RoundTripSession, manifest: SessionManifest, editorID: String) async throws
}

extension CheckoutPerforming {
    public func reopen(session: RoundTripSession, manifest: SessionManifest, editorID: String) async throws {}
}

/// Production wiring of the full RoundTripKit chain. Disk work runs off the main actor.
public struct RoundTripCheckoutService: CheckoutPerforming {
    private let workingCopies: WorkingCopyService
    private let opener: EditorOpenService
    private let reclaimer: ReclaimService
    private let exporter: ExportService
    private let launcher: EditorLaunching
    private let resolveEditor: @Sendable (String) -> URL?
    private let clock: @Sendable () -> Date

    public init(
        layout: RoundTripLayout,
        launcher: EditorLaunching = WorkspaceEditorLauncher(),
        resolveEditor: @escaping @Sendable (String) -> URL? = { EditorApplicationResolver.resolve($0) },
        isDecodable: @escaping @Sendable (URL) -> Bool = ImageDecodability.check,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.workingCopies = WorkingCopyService(layout: layout, clock: clock)
        self.opener = EditorOpenService(launcher: launcher, resolve: resolveEditor)
        self.launcher = launcher
        self.resolveEditor = resolveEditor
        self.reclaimer = ReclaimService(clock: clock, isDecodable: isDecodable)
        self.exporter = ExportService(clock: clock)
        self.clock = clock
    }

    /// Hashes only when size, modification date or inode changed since the previous sample.
    public func sample(workingCopy: URL, previous: FingerprintSample?, at date: Date) async -> FingerprintSample {
        await Task.detached(priority: .utility) {
            guard let metadata = try? FileFingerprinter.metadata(of: workingCopy) else {
                return FingerprintSample(fingerprint: nil, takenAt: date)
            }
            if let last = previous?.fingerprint, last.metadata == metadata {
                return FingerprintSample(fingerprint: last, takenAt: date)
            }
            return FingerprintSample(fingerprint: try? FileFingerprinter.fingerprint(of: workingCopy), takenAt: date)
        }.value
    }

    public func reclaim(session: RoundTripSession, manifest: SessionManifest, samples: [FingerprintSample]) async throws -> ReclaimResult {
        let reclaimer = self.reclaimer
        return try await Task.detached(priority: .utility) {
            try reclaimer.reclaim(session: session, manifest: manifest, samples: samples)
        }.value
    }

    public func reopen(session: RoundTripSession, manifest: SessionManifest, editorID: String) async throws {
        try await reopenOpener(editorID).open(session: session, manifest: manifest)
    }

    /// `EditorOpenService` uses the manifest's editor; reopening honours the editor picked now.
    private func reopenOpener(_ editorID: String) -> EditorOpenService {
        let resolve = resolveEditor
        return EditorOpenService(launcher: launcher, resolve: { _ in resolve(editorID) })
    }

    public func export(session: RoundTripSession, manifest: SessionManifest, to destination: URL) async throws -> ExportResult {
        let exporter = self.exporter
        return try await Task.detached(priority: .userInitiated) {
            try exporter.export(session: session, manifest: manifest, to: destination)
        }.value
    }

    public func createSession(source: URL, editorID: String) async throws -> CreatedSession {
        let workingCopies = self.workingCopies
        return try await Task.detached(priority: .userInitiated) {
            try workingCopies.createSession(source: source, editorID: editorID)
        }.value
    }

    public func checkOut(source: URL, editorID: String) async throws -> CreatedSession {
        let created = try await createSession(source: source, editorID: editorID)
        // If the editor fails to launch, the published session stays (never deleted);
        // the error is reported and the user can retry with another editor.
        try await opener.open(session: created.session, manifest: created.manifest)
        return created
    }

    public func verifyOriginal(of manifest: SessionManifest) async -> OriginalCheck {
        let clock = self.clock
        return await Task.detached(priority: .utility) {
            let source = URL(fileURLWithPath: manifest.sourcePath)
            guard FileManager.default.fileExists(atPath: source.path),
                  let metadata = try? FileFingerprinter.metadata(of: source) else { return .missing }
            if metadata == manifest.sourceFingerprint.metadata { return .untouched(verifiedAt: clock()) }
            guard let current = try? FileFingerprinter.fingerprint(of: source) else { return .missing }
            return current.hasSameContent(as: manifest.sourceFingerprint) ? .untouched(verifiedAt: clock()) : .changed
        }.value
    }
}

/// Where the app keeps its round-trip sessions.
public enum AppPaths {
    public static let appFolderName = "DarkroomRoundTrip"
    public static let rootOverrideKey = "RoundTripRoot"

    /// `-RoundTripRoot <path>` (user-defaults argument domain) overrides the default
    /// `~/Library/Application Support/DarkroomRoundTrip`; the layout adds `RoundTrip/`.
    public static func roundTripRoot(defaults: UserDefaults = .standard) -> URL {
        if let override = defaults.string(forKey: rootOverrideKey), !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent(appFolderName, isDirectory: true)
    }
}

/// Lists the photos of one folder (first level, hidden files skipped), sorted by name.
public enum ImageFolder {
    public static func list(_ folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        .filter { WorkingCopyPlan.sourceKind(for: $0) != nil }
        .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        .map(\.standardizedFileURL)
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}
