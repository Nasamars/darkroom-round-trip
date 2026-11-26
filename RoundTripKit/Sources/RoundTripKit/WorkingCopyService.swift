import Foundation

public enum WorkingCopyError: LocalizedError, Equatable {
    case sourceMissing(String)
    case unsupportedFormat(String)
    case sessionIDCollision
    /// The original changed while its working copy was being made; nothing was published.
    case sourceChangedDuringCopy(String)

    public var errorDescription: String? {
        switch self {
        case let .sourceMissing(path): "The original photo does not exist: \(path)"
        case let .unsupportedFormat(ext): "Unsupported photo format: .\(ext)"
        case .sessionIDCollision: "Could not find a free session name after 3 attempts."
        case let .sourceChangedDuringCopy(path): "The original changed while it was being copied: \(path)"
        }
    }
}

public struct CreatedSession: Equatable, Sendable {
    public let session: RoundTripSession
    public let manifest: SessionManifest

    /// Public so host apps can build test doubles of services that return sessions.
    public init(session: RoundTripSession, manifest: SessionManifest) {
        self.session = session
        self.manifest = manifest
    }
    public var workingCopyURL: URL { session.workingCopyURL(named: manifest.workingCopyName) }
}

/// Creates a session and its working copy. The original is only ever read.
///
/// Steps: plan from extension → fingerprint original → create `.building_<id>` →
/// produce the working copy as a hidden `.rtk-partial` (byte copy or render) → rename
/// inside staging, set `0644`, clear the immutable flag → fingerprint baseline →
/// re-verify the original → write the manifest → publish staging with one move.
/// On any failure only the staging directory (and an empty photo folder this call
/// created) is removed, so no session and no manifest record appear.
/// Blocking: call off the main thread.
public struct WorkingCopyService: Sendable {
    public typealias Copier = @Sendable (URL, URL) throws -> Void
    public static let maxAttempts = 3

    private let layout: RoundTripLayout
    private let renderer: WorkingCopyRendering
    private let copier: Copier
    private let clock: @Sendable () -> Date
    private let suffix: @Sendable () -> String

    public init(
        layout: RoundTripLayout,
        renderer: WorkingCopyRendering = ImageIOWorkingCopyRenderer(),
        copier: @escaping Copier = { try FileManager.default.copyItem(at: $0, to: $1) },
        clock: @escaping @Sendable () -> Date = { Date() },
        suffix: @escaping @Sendable () -> String = { RoundTripLayout.randomSuffix() }
    ) {
        self.layout = layout
        self.renderer = renderer
        self.copier = copier
        self.clock = clock
        self.suffix = suffix
    }

    public func createSession(
        source: URL,
        persistencePath: String? = nil,
        editorID: String? = nil,
        processingRequirements: String? = nil
    ) throws -> CreatedSession {
        let fileManager = FileManager.default
        let source = source.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw WorkingCopyError.sourceMissing(source.path)
        }
        guard let kind = WorkingCopyPlan.sourceKind(for: source) else {
            throw WorkingCopyError.unsupportedFormat(source.pathExtension)
        }
        let plan = WorkingCopyPlan.plan(for: kind, sourceExtension: source.pathExtension)
        let key = persistencePath ?? source.path
        let sourceBefore = try FileFingerprinter.fingerprint(of: source)
        let createdAt = clock()

        let photoDirectory = layout.photoDirectory(persistencePath: key, sourceFilename: source.lastPathComponent)
        let createdPhotoDirectory = !fileManager.fileExists(atPath: photoDirectory.path)
        try fileManager.createDirectory(at: photoDirectory, withIntermediateDirectories: true)

        var session: RoundTripSession?
        for _ in 0..<Self.maxAttempts {
            let candidate = RoundTripSession(
                layout: layout,
                persistencePath: key,
                sourceURL: source,
                sessionID: RoundTripLayout.makeSessionID(date: createdAt, suffix: suffix())
            )
            if !fileManager.fileExists(atPath: candidate.directory.path),
               (try? fileManager.createDirectory(at: candidate.stagingDirectory, withIntermediateDirectories: false)) != nil {
                session = candidate
                break
            }
        }
        guard let session else {
            Self.removeIfEmpty(photoDirectory, created: createdPhotoDirectory)
            throw WorkingCopyError.sessionIDCollision
        }

        var published = false
        defer {
            if !published {
                try? fileManager.removeItem(at: session.stagingDirectory)
                Self.removeIfEmpty(photoDirectory, created: createdPhotoDirectory)
            }
        }

        let name = session.workingCopyName(fileExtension: plan.workingExtension)
        let partial = session.stagingDirectory.appendingPathComponent(".\(name).rtk-partial")
        let staged = session.stagingDirectory.appendingPathComponent(name)
        switch plan {
        case .byteCopy:
            try copier(source, partial)
        case let .renderTIFF(bits, compression):
            try renderer.render(RenderRequest(
                source: source, sourceKind: kind, destination: partial,
                bitsPerComponent: bits, compression: compression
            ))
        }
        try fileManager.moveItem(at: partial, to: staged)
        try fileManager.setAttributes([.posixPermissions: 0o644, .immutable: false], ofItemAtPath: staged.path)
        let baseline = try FileFingerprinter.fingerprint(of: staged)

        let sourceAfter = try FileFingerprinter.fingerprint(of: source)
        guard sourceAfter == sourceBefore else { throw WorkingCopyError.sourceChangedDuringCopy(source.path) }

        let manifest = SessionManifest(
            sessionID: session.sessionID,
            persistencePath: key,
            sourcePath: source.path,
            sourceFingerprint: sourceBefore,
            workingCopyName: name,
            editorID: editorID,
            createdAt: createdAt,
            baseline: baseline,
            processingRequirements: processingRequirements,
            sourceKind: kind,
            workingCopyPlan: plan
        )
        try SessionManifestStore.write(manifest, to: session.stagingDirectory)
        try fileManager.moveItem(at: session.stagingDirectory, to: session.directory)
        published = true
        return CreatedSession(session: session, manifest: manifest)
    }

    private static func removeIfEmpty(_ directory: URL, created: Bool) {
        guard created,
              let contents = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
              contents.isEmpty else { return }
        try? FileManager.default.removeItem(at: directory)
    }
}
