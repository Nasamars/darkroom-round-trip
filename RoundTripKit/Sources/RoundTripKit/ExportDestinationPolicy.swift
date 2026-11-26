import Foundation

/// Everything the export guardrail needs to know about one session. Built from the
/// manifest and the layout; pure data so the policy can be unit-tested without disk.
public struct ExportContext: Equatable, Sendable {
    /// Original photo path(s): the recorded source path and, if known, its current location.
    public let sourcePaths: [String]
    /// The session's own working directory (contains the working copy and manifest).
    public let sessionDirectory: String
    /// `<root>/RoundTrip`, which holds every session.
    public let roundTripDirectory: String
    /// Root of a post-processing task, if the host has one (form A only). `nil` in form B.
    public let taskRoot: String?

    public init(sourcePaths: [String], sessionDirectory: String, roundTripDirectory: String, taskRoot: String? = nil) {
        self.sourcePaths = sourcePaths
        self.sessionDirectory = sessionDirectory
        self.roundTripDirectory = roundTripDirectory
        self.taskRoot = taskRoot
    }

    public init(manifest: SessionManifest, session: RoundTripSession, taskRoot: URL? = nil) {
        var sources = [manifest.sourcePath]
        if session.sourceURL.path != manifest.sourcePath { sources.append(session.sourceURL.path) }
        self.init(
            sourcePaths: sources,
            sessionDirectory: session.directory.path,
            roundTripDirectory: session.layout.roundTripDirectory.path,
            taskRoot: taskRoot?.path
        )
    }
}

public enum ExportRejection: Error, Equatable, Sendable {
    /// Destination is the original photo itself.
    case isOriginal
    /// Destination lies in the original's folder (would pollute the photo folder).
    case insideOriginalFolder
    /// Destination is the session's own working directory.
    case insideSessionDirectory
    /// Destination lies elsewhere inside app-private round-trip storage.
    case insideRoundTripStorage
    /// Destination is under the task's `Output/` (would appear as an unreviewed output).
    case insideTaskOutput
    /// Destination is under the task's `Selection/RAW/` (would be scanned as an original).
    case insideTaskSelection

    public var reason: String {
        switch self {
        case .isOriginal: "The destination is the original photo."
        case .insideOriginalFolder: "The destination is inside the original photo's folder."
        case .insideSessionDirectory: "The destination is the session's working folder."
        case .insideRoundTripStorage: "The destination is inside the app's round-trip storage."
        case .insideTaskOutput: "The destination is inside the task's Output folder."
        case .insideTaskSelection: "The destination is inside the task's Selection/RAW folder."
        }
    }
}

/// Pure export guardrail. All other destinations are allowed.
///
/// Paths are compared component by component after standardizing and resolving
/// symlinks, so `/a/Output2` is not "inside" `/a/Output` and `/tmp` equals `/private/tmp`.
public enum ExportDestinationPolicy {
    public static func validate(destination: URL, context: ExportContext) -> Result<Void, ExportRejection> {
        let target = canonicalComponents(destination)
        let sources = context.sourcePaths.map { canonicalComponents(URL(fileURLWithPath: $0)) }

        if sources.contains(target) { return .failure(.isOriginal) }
        let session = canonicalComponents(URL(fileURLWithPath: context.sessionDirectory, isDirectory: true))
        if isSameOrInside(target, session) { return .failure(.insideSessionDirectory) }
        let storage = canonicalComponents(URL(fileURLWithPath: context.roundTripDirectory, isDirectory: true))
        if isSameOrInside(target, storage) { return .failure(.insideRoundTripStorage) }
        if let taskRoot = context.taskRoot {
            let root = canonicalComponents(URL(fileURLWithPath: taskRoot, isDirectory: true))
            if isSameOrInside(target, root + ["Output"]) { return .failure(.insideTaskOutput) }
            if isSameOrInside(target, root + ["Selection", "RAW"]) { return .failure(.insideTaskSelection) }
        }
        for source in sources where isSameOrInside(target, Array(source.dropLast())) {
            return .failure(.insideOriginalFolder)
        }
        return .success(())
    }

    /// Standardized path components; symlinks resolved on the deepest existing ancestor,
    /// so destinations that do not exist yet are still compared correctly.
    static func canonicalComponents(_ url: URL) -> [String] {
        var existing = url.standardizedFileURL
        var trailing: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.pathComponents.count > 1 {
            trailing.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        return existing.resolvingSymlinksInPath().standardizedFileURL.pathComponents + trailing
    }

    private static func isSameOrInside(_ path: [String], _ folder: [String]) -> Bool {
        path.count >= folder.count && Array(path.prefix(folder.count)) == folder
    }
}
