import AppKit
import Foundation

/// Opens a file with a specific application. Injectable so tests never launch real apps.
public protocol EditorLaunching: Sendable {
    func open(_ file: URL, withApplicationAt application: URL) async throws
}

/// Production launcher backed by `NSWorkspace`.
public struct WorkspaceEditorLauncher: EditorLaunching {
    public init() {}

    public func open(_ file: URL, withApplicationAt application: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.open([file], withApplicationAt: application, configuration: configuration) { _, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }
}

/// Maps an editor identifier from the manifest to an installed application.
public enum EditorApplicationResolver {
    public typealias BundleLookup = @Sendable (String) -> URL?

    /// Candidate bundle identifiers per editor, tried in order. Unverified IDs are
    /// placeholders until manual testing (A13) confirms them on the author's Mac.
    public static let candidateBundleIDs: [String: [String]] = [
        "preview": ["com.apple.Preview"],
        "gimp": ["org.gimp.gimp-3.0", "org.gimp.gimp-2.10", "org.gimp.gimp"],
        "affinityPhoto": ["com.seriflabs.affinityphoto2", "com.seriflabs.affinityphoto"],
        "pixelmatorPro": ["com.pixelmatorteam.pixelmator.x"],
        "photoshop": ["com.adobe.Photoshop"]
    ]

    public static let customPrefix = "custom:"
    public static let defaultEditorID = "preview"

    public static let workspaceLookup: BundleLookup = { bundleID in
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    /// `custom:<absolute .app path>` resolves to that path if it exists; known IDs try
    /// their candidate bundle IDs; anything else resolves to `nil`.
    public static func resolve(_ editorID: String, lookup: BundleLookup = workspaceLookup) -> URL? {
        if editorID.hasPrefix(customPrefix) {
            let path = String(editorID.dropFirst(customPrefix.count))
            return FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
        for bundleID in candidateBundleIDs[editorID] ?? [] {
            if let url = lookup(bundleID) { return url }
        }
        return nil
    }
}

public enum EditorOpenError: LocalizedError, Equatable {
    case workingCopyMissing(String)
    case editorNotInstalled(String)

    public var errorDescription: String? {
        switch self {
        case let .workingCopyMissing(path): "The working copy is missing: \(path)"
        case let .editorNotInstalled(id): "The editor \"\(id)\" is not installed."
        }
    }
}

/// Opens a session's working copy with the editor recorded in its manifest.
/// Only the working copy URL is ever handed to the external application.
public struct EditorOpenService: Sendable {
    private let launcher: EditorLaunching
    private let resolve: @Sendable (String) -> URL?

    public init(
        launcher: EditorLaunching = WorkspaceEditorLauncher(),
        resolve: @escaping @Sendable (String) -> URL? = { EditorApplicationResolver.resolve($0) }
    ) {
        self.launcher = launcher
        self.resolve = resolve
    }

    /// Returns the URL that was opened (always the working copy).
    @discardableResult
    public func open(session: RoundTripSession, manifest: SessionManifest) async throws -> URL {
        let workingCopy = session.workingCopyURL(named: manifest.workingCopyName)
        guard FileManager.default.fileExists(atPath: workingCopy.path) else {
            throw EditorOpenError.workingCopyMissing(workingCopy.path)
        }
        let editorID = manifest.editorID ?? EditorApplicationResolver.defaultEditorID
        guard let application = resolve(editorID) else {
            throw EditorOpenError.editorNotInstalled(editorID)
        }
        try await launcher.open(workingCopy, withApplicationAt: application)
        return workingCopy
    }
}
