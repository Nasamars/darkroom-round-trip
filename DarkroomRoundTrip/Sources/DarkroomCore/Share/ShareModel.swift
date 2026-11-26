import Foundation

/// Which file a kept photo is exported from.
public enum ShareSourceKind: String, Codable, Equatable, Sendable {
    /// The working copy after at least one reclaimed edit.
    case edited
    /// The working copy as checked out, not edited yet.
    case workingCopy
    /// A copy of the original (no session, or its working copy is gone).
    case original
}

/// A kept photo and what is known about its round trip.
public struct ShareCandidate: Equatable, Sendable {
    public let original: URL
    public let workingCopy: URL?
    /// Reclaimed edits of the working copy; 0 = checked out only.
    public let revision: Int
    /// "yyyy-MM-dd" from import; `nil` = read from the original's metadata at export.
    public let dayKey: String?

    public init(original: URL, workingCopy: URL? = nil, revision: Int = 0, dayKey: String? = nil) {
        self.original = original.standardizedFileURL
        self.workingCopy = workingCopy?.standardizedFileURL
        self.revision = max(revision, 0)
        self.dayKey = dayKey
    }
}

/// Pure choice of the exported file: edited version, else working copy, else the original.
public enum ShareSourceSelector {
    public static func choose(_ candidate: ShareCandidate, exists: (URL) -> Bool) -> (kind: ShareSourceKind, file: URL) {
        if let copy = candidate.workingCopy, exists(copy) {
            return (candidate.revision > 0 ? .edited : .workingCopy, copy)
        }
        return (.original, candidate.original)
    }
}

/// One planned output file inside the package.
public struct PlannedShareFile: Equatable, Sendable {
    public let candidate: ShareCandidate
    public let kind: ShareSourceKind
    public let input: URL
    public let dayFolder: String
    public let fileName: String
    public var relativePath: String { "\(dayFolder)/\(fileName)" }
}

/// Pure layout: one folder per capture day, collision-free names inside each day.
public enum SharePlan {
    public static let undatedFolder = "Undated"

    /// `<stem>_edited.<ext>` for edits (the extension of the edited file, e.g. `.tif` for RAW),
    /// `<stem>.<ext>` for an unedited working copy, the original name for an original copy.
    public static func fileName(original: URL, input: URL, kind: ShareSourceKind) -> String {
        let stem = original.deletingPathExtension().lastPathComponent
        let ext = input.pathExtension
        switch kind {
        case .edited: return ext.isEmpty ? "\(stem)_edited" : "\(stem)_edited.\(ext)"
        case .workingCopy: return ext.isEmpty ? stem : "\(stem).\(ext)"
        case .original: return original.lastPathComponent
        }
    }

    /// Valid "yyyy-MM-dd" keys are used as folder names; anything else goes to "Undated".
    public static func dayFolder(_ dayKey: String?) -> String {
        guard let dayKey, dayKey.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
              dayKey != "0000-00-00" else { return undatedFolder }
        return dayKey
    }

    /// Keeps the input order; days are only folders, not a re-ordering.
    public static func plan(_ resolved: [(candidate: ShareCandidate, kind: ShareSourceKind, input: URL, dayKey: String?)]) -> [PlannedShareFile] {
        let folders = resolved.map { dayFolder($0.dayKey) }
        var names = [String](repeating: "", count: resolved.count)
        for folder in Set(folders) {
            let indices = folders.indices.filter { folders[$0] == folder }
            let wanted = indices.map { URL(fileURLWithPath: fileName(original: resolved[$0].candidate.original,
                                                                    input: resolved[$0].input, kind: resolved[$0].kind)) }
            for (index, name) in zip(indices, TaskPackageNaming.uniqueNames(for: wanted)) { names[index] = name }
        }
        return resolved.indices.map { i in
            PlannedShareFile(candidate: resolved[i].candidate, kind: resolved[i].kind, input: resolved[i].input,
                             dayFolder: folders[i], fileName: names[i])
        }
    }
}

/// `share-manifest.json`: one result per kept photo.
public struct ShareManifest: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public struct Result: Codable, Equatable, Sendable {
        public enum Status: String, Codable, Equatable, Sendable { case exported, failed }
        public let originalPath: String
        public let status: Status
        public let kind: ShareSourceKind?
        public let revision: Int
        public let dayFolder: String?
        public let outputPath: String?
        public let size: Int64?
        public let sha256: String?
        public let reason: String?
    }

    public let schemaVersion: Int
    public let packageName: String
    public let createdAt: Date
    public let results: [Result]

    public var exported: [Result] { results.filter { $0.status == .exported } }
    public var failed: [Result] { results.filter { $0.status == .failed } }
}

/// Human-readable `results.txt`, one line per photo. Pure.
public enum ShareResultsText {
    public static func render(_ manifest: ShareManifest) -> String {
        let header = [
            "整理包：\(manifest.packageName)",
            "已导出 \(manifest.exported.count) 张，失败 \(manifest.failed.count) 张",
            ""
        ]
        let lines = manifest.results.map { result -> String in
            let name = URL(fileURLWithPath: result.originalPath).lastPathComponent
            switch result.status {
            case .exported:
                let kind: String = switch result.kind {
                case .edited: "编辑版 #\(result.revision)"
                case .workingCopy: "工作副本"
                case .original, nil: "原件副本"
                }
                return "✓ \(result.outputPath ?? "") ← \(kind) · \(name)"
            case .failed:
                return "✗ \(name)：\(result.reason ?? "未知错误")"
            }
        }
        return (header + lines).joined(separator: "\n") + "\n"
    }
}
