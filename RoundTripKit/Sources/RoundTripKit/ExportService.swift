import Foundation

/// Text of the `处理要求.txt` companion file written next to an export. Pure function.
///
/// Layout: a header block (photo identity, session, export time, revision), then the
/// requirements, one `• ` bullet per non-empty line.
public enum ProcessingRequirementsSheet {
    public static let fileSuffix = "_处理要求.txt"
    public static let emptyRequirements = "（未填写处理要求）"

    /// `<exported stem>_处理要求.txt`, so several exports in one folder never collide.
    public static func fileName(forExportedFile name: String) -> String {
        (name as NSString).deletingPathExtension + fileSuffix
    }

    public static func render(
        manifest: SessionManifest,
        exportedFileName: String,
        exportedAt: Date,
        timeZone: TimeZone = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss xxx"
        let lines = (manifest.processingRequirements ?? "")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let body = lines.isEmpty ? [emptyRequirements] : lines.map { "• \($0)" }
        let header = [
            "处理要求",
            "照片：\(URL(fileURLWithPath: manifest.sourcePath).lastPathComponent)",
            "照片标识：\(manifest.persistencePath)",
            "会话：\(manifest.sessionID)",
            "编辑版：\(exportedFileName)",
            "修改次数：\(manifest.editRevision)",
            "编辑器：\(manifest.editorID ?? "未知")",
            "导出时间：\(formatter.string(from: exportedAt))",
            "",
            "要求："
        ]
        return (header + body).joined(separator: "\n") + "\n"
    }
}

public enum ExportError: LocalizedError, Equatable {
    case rejected(ExportRejection)
    case workingCopyMissing(String)
    case destinationExists(String)
    case contentMismatch

    public var errorDescription: String? {
        switch self {
        case let .rejected(rejection): "Export refused: \(rejection.reason)"
        case let .workingCopyMissing(path): "The working copy is missing: \(path)"
        case let .destinationExists(path): "A file already exists at \(path)."
        case .contentMismatch: "The exported file does not match the working copy; nothing was exported."
        }
    }
}

public struct ExportResult: Equatable, Sendable {
    public let manifest: SessionManifest
    public let record: ExportRecord

    /// Public so host apps can build test doubles.
    public init(manifest: SessionManifest, record: ExportRecord) {
        self.manifest = manifest
        self.record = record
    }
}

/// Minimal guarded export of a session's working copy. Blocking: call off the main thread.
///
/// Steps: guardrail → record `pendingExport` in the manifest → copy to a hidden
/// `.<name>.rtk-partial` in the destination folder → verify SHA-256 against the working
/// copy → rename to the final name → write `<stem>_处理要求.txt` atomically → append an
/// `ExportRecord` and clear `pendingExport`. Any failure removes the partial file and
/// anything this export created, so no half-finished output is left behind.
public struct ExportService: Sendable {
    public typealias Copier = @Sendable (URL, URL) throws -> Void
    public static let partialSuffix = ".rtk-partial"

    private let copier: Copier
    private let clock: @Sendable () -> Date
    private let timeZone: TimeZone

    public init(
        copier: @escaping Copier = { try FileManager.default.copyItem(at: $0, to: $1) },
        clock: @escaping @Sendable () -> Date = { Date() },
        timeZone: TimeZone = .current
    ) {
        self.copier = copier
        self.clock = clock
        self.timeZone = timeZone
    }

    public static func partialURL(for destination: URL) -> URL {
        destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent)\(partialSuffix)")
    }

    public func export(
        session: RoundTripSession,
        manifest: SessionManifest,
        to destination: URL,
        taskRoot: URL? = nil,
        replaceExisting: Bool = false
    ) throws -> ExportResult {
        let fileManager = FileManager.default
        let destination = destination.standardizedFileURL
        if case let .failure(rejection) = ExportDestinationPolicy.validate(
            destination: destination,
            context: ExportContext(manifest: manifest, session: session, taskRoot: taskRoot)
        ) {
            throw ExportError.rejected(rejection)
        }
        let workingCopy = session.workingCopyURL(named: manifest.workingCopyName)
        guard fileManager.fileExists(atPath: workingCopy.path) else {
            throw ExportError.workingCopyMissing(workingCopy.path)
        }
        let requirementsURL = destination.deletingLastPathComponent()
            .appendingPathComponent(ProcessingRequirementsSheet.fileName(forExportedFile: destination.lastPathComponent))
        let destinationExisted = fileManager.fileExists(atPath: destination.path)
        let requirementsExisted = fileManager.fileExists(atPath: requirementsURL.path)
        if !replaceExisting {
            if destinationExisted { throw ExportError.destinationExists(destination.path) }
            if requirementsExisted { throw ExportError.destinationExists(requirementsURL.path) }
        }

        let partial = Self.partialURL(for: destination)
        if fileManager.fileExists(atPath: partial.path) {
            try fileManager.removeItem(at: partial) // our own leftover from an interrupted export
        }
        var updated = manifest
        updated.pendingExport = partial.path
        try SessionManifestStore.write(updated, to: session.directory)

        var movedImage = false
        do {
            try copier(workingCopy, partial)
            let expected = try FileFingerprinter.fingerprint(of: workingCopy)
            let copied = try FileFingerprinter.fingerprint(of: partial)
            guard copied.hasSameContent(as: expected) else { throw ExportError.contentMismatch }

            if destinationExisted {
                _ = try fileManager.replaceItemAt(destination, withItemAt: partial)
            } else {
                try fileManager.moveItem(at: partial, to: destination)
            }
            movedImage = true

            let exportedAt = clock()
            let sheet = ProcessingRequirementsSheet.render(
                manifest: updated,
                exportedFileName: destination.lastPathComponent,
                exportedAt: exportedAt,
                timeZone: timeZone
            )
            try Data(sheet.utf8).write(to: requirementsURL, options: .atomic)

            let record = ExportRecord(
                exportedAt: exportedAt,
                destinationPath: destination.path,
                fingerprint: try FileFingerprinter.fingerprint(of: destination),
                requirementsPath: requirementsURL.path,
                revision: updated.editRevision
            )
            updated.exports.append(record)
            updated.exportDestination = destination.path
            updated.pendingExport = nil
            try SessionManifestStore.write(updated, to: session.directory)
            return ExportResult(manifest: updated, record: record)
        } catch {
            try? fileManager.removeItem(at: partial)
            if movedImage && !destinationExisted {
                try? fileManager.removeItem(at: destination)
                if !requirementsExisted { try? fileManager.removeItem(at: requirementsURL) }
            }
            var restored = manifest
            restored.pendingExport = nil
            try? SessionManifestStore.write(restored, to: session.directory)
            throw error
        }
    }
}
