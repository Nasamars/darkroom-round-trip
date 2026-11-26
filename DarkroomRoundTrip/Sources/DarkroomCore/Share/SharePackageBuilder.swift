import Foundation
import ImageIO
import RoundTripKit

public enum SharePackageError: LocalizedError, Equatable {
    case emptySelection
    case packageExists(String)
    /// Every photo failed; nothing was published.
    case nothingExported([String])
    case cannotZip(String)

    public var errorDescription: String? {
        switch self {
        case .emptySelection: "No kept photos to export."
        case let .packageExists(path): "A package already exists at \(path)."
        case let .nothingExported(reasons): "No photo could be exported: \(reasons.joined(separator: "; "))"
        case let .cannotZip(reason): "Could not create the zip archive: \(reason)"
        }
    }
}

public struct ShareResult: Equatable, Sendable {
    /// `<destination>/<packageName>/`, organized by date.
    public let folder: URL
    /// `<destination>/<packageName>.zip`, the shareable archive of `folder`.
    public let archive: URL
    public let manifest: ShareManifest
}

public protocol SharePackageBuilding: Sendable {
    func build(candidates: [ShareCandidate], packageName: String, in destination: URL) throws -> ShareResult
}

/// Exports kept photos into date folders and zips the result for sharing.
///
/// 1. Guardrail: the package folder and every output path must pass `ExportDestinationPolicy`
///    (never inside a photo's folder or the app's storage); existing packages are not overwritten.
/// 2. Per photo: pick edited → working copy → original; read the capture day if unknown;
///    copy into a hidden `.building_<name>` folder; verify the copy's hash. A failing photo
///    is recorded with its reason and the others continue.
/// 3. `share-manifest.json` and `results.txt` list every photo; one move publishes the folder.
/// 4. The zip is written as a hidden partial file and renamed when complete.
/// Originals are only read and are re-verified at the end.
public struct SharePackageBuilder: SharePackageBuilding {
    public typealias Copier = @Sendable (URL, URL) throws -> Void

    private let layout: RoundTripLayout
    private let copier: Copier
    private let clock: @Sendable () -> Date
    private let timeZone: TimeZone

    public init(
        layout: RoundTripLayout,
        copier: @escaping Copier = { try FileManager.default.copyItem(at: $0, to: $1) },
        clock: @escaping @Sendable () -> Date = { Date() },
        timeZone: TimeZone = .current
    ) {
        self.layout = layout
        self.copier = copier
        self.clock = clock
        self.timeZone = timeZone
    }

    public func build(candidates: [ShareCandidate], packageName: String, in destination: URL) throws -> ShareResult {
        let fileManager = FileManager.default
        guard !candidates.isEmpty else { throw SharePackageError.emptySelection }
        let name = RoundTripLayout.sanitizedStem(packageName + ".pkg")
        let folder = destination.standardizedFileURL.appendingPathComponent(name, isDirectory: true)
        let archive = destination.standardizedFileURL.appendingPathComponent("\(name).zip")
        let context = ExportContext(
            sourcePaths: candidates.map(\.original.path),
            sessionDirectory: layout.roundTripDirectory.appendingPathComponent(".no-session", isDirectory: true).path,
            roundTripDirectory: layout.roundTripDirectory.path
        )
        for target in [folder, archive] {
            if case let .failure(rejection) = ExportDestinationPolicy.validate(destination: target, context: context) {
                throw ExportError.rejected(rejection)
            }
        }
        for target in [folder, archive] where fileManager.fileExists(atPath: target.path) {
            throw SharePackageError.packageExists(target.path)
        }

        // Originals that exist, fingerprinted up front.
        var originalsBefore: [URL: FileFingerprint] = [:]
        for candidate in candidates where fileManager.fileExists(atPath: candidate.original.path) {
            originalsBefore[candidate.original] = try FileFingerprinter.fingerprint(of: candidate.original)
        }

        let resolved = candidates.map { candidate -> (candidate: ShareCandidate, kind: ShareSourceKind, input: URL, dayKey: String?) in
            let choice = ShareSourceSelector.choose(candidate) { fileManager.fileExists(atPath: $0.path) }
            return (candidate, choice.kind, choice.file, candidate.dayKey ?? captureDay(candidate.original))
        }
        let planned = SharePlan.plan(resolved)

        let staging = destination.standardizedFileURL.appendingPathComponent(".building_\(name)", isDirectory: true)
        try? fileManager.removeItem(at: staging) // our own leftover from an interrupted run
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        var published = false
        defer { if !published { try? fileManager.removeItem(at: staging) } }

        var results: [ShareManifest.Result] = []
        for file in planned {
            do {
                let finalPath = folder.appendingPathComponent(file.relativePath)
                if case let .failure(rejection) = ExportDestinationPolicy.validate(destination: finalPath, context: context) {
                    throw ExportError.rejected(rejection)
                }
                guard fileManager.fileExists(atPath: file.input.path) else {
                    throw WorkingCopyError.sourceMissing(file.input.path)
                }
                let expected = try FileFingerprinter.fingerprint(of: file.input)
                let target = staging.appendingPathComponent(file.relativePath)
                try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try copier(file.input, target)
                let copied = try FileFingerprinter.fingerprint(of: target)
                guard copied.hasSameContent(as: expected) else {
                    try? fileManager.removeItem(at: target)
                    throw ExportError.contentMismatch
                }
                try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
                results.append(.init(originalPath: file.candidate.original.path, status: .exported, kind: file.kind,
                                     revision: file.kind == .edited ? file.candidate.revision : 0, dayFolder: file.dayFolder,
                                     outputPath: file.relativePath, size: copied.size, sha256: copied.sha256, reason: nil))
            } catch {
                results.append(.init(originalPath: file.candidate.original.path, status: .failed, kind: nil, revision: 0,
                                     dayFolder: nil, outputPath: nil, size: nil, sha256: nil, reason: error.localizedDescription))
            }
        }
        guard results.contains(where: { $0.status == .exported }) else {
            throw SharePackageError.nothingExported(results.compactMap(\.reason))
        }

        let manifest = ShareManifest(schemaVersion: ShareManifest.currentSchemaVersion, packageName: name,
                                     createdAt: clock(), results: results)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: staging.appendingPathComponent("share-manifest.json"), options: .atomic)
        try Data(ShareResultsText.render(manifest).utf8).write(to: staging.appendingPathComponent("results.txt"), options: .atomic)

        for (url, before) in originalsBefore where (try? FileFingerprinter.fingerprint(of: url)) != before {
            throw WorkingCopyError.sourceChangedDuringCopy(url.path)
        }
        try fileManager.moveItem(at: staging, to: folder)
        published = true

        try writeArchive(of: folder, to: archive)
        return ShareResult(folder: folder, archive: archive, manifest: manifest)
    }

    /// Zips `folder` with `NSFileCoordinator`'s for-uploading option (no external tools),
    /// via a hidden partial file renamed on success.
    private func writeArchive(of folder: URL, to archive: URL) throws {
        let fileManager = FileManager.default
        let partial = ExportService.partialURL(for: archive)
        try? fileManager.removeItem(at: partial)
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: [.forUploading], error: &coordinationError) { zipped in
            do { try fileManager.copyItem(at: zipped, to: partial) } catch { copyError = error }
        }
        if let failure = coordinationError ?? (copyError as NSError?) {
            try? fileManager.removeItem(at: partial)
            throw SharePackageError.cannotZip(failure.localizedDescription)
        }
        try fileManager.moveItem(at: partial, to: archive)
    }

    /// Capture day from the original's metadata; `nil` when it cannot be read.
    private func captureDay(_ url: URL) -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let properties = CGImageSourceCreateWithURL(url as CFURL, nil)
            .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
        return CaptureDateReader.read(properties: properties, fileURL: url, timeZone: timeZone).dayKey
    }
}
