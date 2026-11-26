import Foundation
import RoundTripKit

/// Folder convention of a task. Everything is relative to the task root.
///
/// ```text
/// <task>/
/// ├── task.json              任务清单: schema, task ID, revision, frozen, final requirement per photo
/// ├── Selects/               精选 (locked after creation): original copies + the selected list
/// │   ├── selected-list.json
/// │   └── selected-list.csv
/// ├── Lightroom/             Lightroom's own work folder (Import/, Notes/, Export/v001/ …)
/// ├── CaptureOne/            Capture One's own work folder (Selects/, Output/v001/ …)
/// ├── Review/                two-engine review record
/// ├── Redo/<Engine>/         one text per redo request of a single output
/// ├── Share/                 share decisions and share packages
/// └── Logs/task-log.txt
/// ```
public enum TaskDirectory {
    public static let selects = "Selects"
    public static let listJSON = "selected-list.json"
    public static let listCSV = "selected-list.csv"
    public static let review = "Review"
    public static let redo = "Redo"
    public static let share = "Share"
    public static let logs = "Logs"
    public static let logFile = "task-log.txt"

    /// Folders every new task has, in creation order (engine folders are added by their layouts).
    public static let fixedFolders = [selects, review, redo, share, logs]
}

/// What the builder is asked to create.
public struct TaskBuildRequest: Sendable {
    public var items: [TaskPackageItem]
    public var packageName: String
    public var destination: URL
    /// Where the selection came from; recorded in `task.json`.
    public var scope: TaskScope?
    /// 1 for a new task; > 1 for a revision of `revisionOf`.
    public var revision: Int
    public var revisionOf: TaskFile.Link?
    /// Shared by every revision of the same task; `nil` = start a new series.
    public var seriesID: String?

    public init(items: [TaskPackageItem], packageName: String, destination: URL, scope: TaskScope? = nil,
                revision: Int = 1, revisionOf: TaskFile.Link? = nil, seriesID: String? = nil) {
        self.items = items
        self.packageName = packageName
        self.destination = destination
        self.scope = scope
        self.revision = max(revision, 1)
        self.revisionOf = revisionOf
        self.seriesID = seriesID
    }
}

/// `task.json`, the task's own manifest. Written first, before any copy.
public struct TaskFile: Codable, Equatable, Sendable {
    public static let fileName = "task.json"
    public static let currentSchemaVersion = 1

    /// The task a revision was made from.
    public struct Link: Codable, Equatable, Sendable {
        public let taskID: String
        public let revision: Int
        public let packageName: String

        public init(taskID: String, revision: Int, packageName: String) {
            self.taskID = taskID
            self.revision = revision
            self.packageName = packageName
        }
    }

    /// One engine's work folder. Unique to this task: a revision gets new ones.
    public struct Workspace: Codable, Equatable, Sendable {
        public let engine: DarkroomEngine
        public let folder: String
        public let workspaceID: String
        /// Versioned outputs: `<outputs>/v001`, `v002` …
        public let outputs: String
    }

    public struct Directories: Codable, Equatable, Sendable {
        public let selects: String
        public let selectedLists: [String]
        public let review: String
        public let redo: String
        public let share: String
        public let logs: String
    }

    /// One photo and its final requirement. The requirement may change after freezing
    /// (the photo list may not); `requirementUpdatedAt` says when it last did.
    public struct Photo: Codable, Equatable, Sendable {
        public let index: Int
        public let packagedName: String
        public let originalPath: String
        public let persistencePath: String
        public let size: Int64
        public let sha256: String
        /// Copy in `Selects/`.
        public let selectsCopy: String
        public let mark: CullMark
        public let scene: SceneLabel?
        public var style: LookStyle?
        public var styleIsDefault: Bool?
        /// Ticked suggestions, in order.
        public var suggestions: [String]
        public var note: String?
        /// Style + ticked suggestions + note, as one line.
        public var requirement: String
        public var requirementUpdatedAt: Date?

        public mutating func apply(_ final: FinalRequirement, at date: Date?) {
            style = final.style
            styleIsDefault = final.styleIsDefault
            suggestions = final.suggestions
            note = final.note
            requirement = final.line
            requirementUpdatedAt = date
        }

        /// The requirement as stored here.
        public var finalRequirement: FinalRequirement {
            FinalRequirement(style: style ?? RequirementSuggestionRules.defaultStyle(for: scene), styleIsDefault: styleIsDefault ?? false,
                             suggestions: suggestions, note: note)
        }
    }

    public let schemaVersion: Int
    public let taskID: String
    public let seriesID: String
    public let revision: Int
    public let revisionOf: Link?
    public let packageName: String
    public let createdAt: Date
    /// Always true: the selected list of a task never changes. Changing it means a new revision.
    public let frozen: Bool
    public let scope: TaskScope?
    public let photoCount: Int
    public let directories: Directories
    public let workspaces: [Workspace]
    public var photos: [Photo]

    public var link: Link { Link(taskID: taskID, revision: revision, packageName: packageName) }

    public static func read(in root: URL) throws -> TaskFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(TaskFile.self, from: Data(contentsOf: root.appendingPathComponent(fileName)))
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}

/// Text of the final requirement and the selected lists. Pure.
public enum TaskRequirementText {
    public static func markText(_ mark: CullMark) -> String {
        switch mark {
        case .keep: "保留"
        case .alternate: "备选"
        case .reject: "淘汰"
        }
    }

    public static func sceneText(_ label: SceneLabel?) -> String {
        switch label {
        case .people: "人物"
        case .landscape: "风景"
        case .mixed: "人景混合"
        case nil: "未分析"
        }
    }


    public struct Row: Codable, Equatable, Sendable {
        public let index: Int
        public let file: String
        public let original: String
        public let mark: CullMark
        public let scene: SceneLabel?
        public let style: LookStyle?
        public let note: String?
        /// Final requirement (style + ticked suggestions + note).
        public let requirement: String?
        public let sha256: String

        public init(index: Int, file: String, original: String, mark: CullMark, scene: SceneLabel?, style: LookStyle?,
                    note: String?, requirement: String? = nil, sha256: String) {
            self.index = index
            self.file = file
            self.original = original
            self.mark = mark
            self.scene = scene
            self.style = style
            self.note = note
            self.requirement = requirement
            self.sha256 = sha256
        }
    }

    public static let csvHeader = ["index", "file", "original", "mark", "scene", "style", "note", "requirement", "sha256"]

    public static func rows(_ photos: [TaskFile.Photo]) -> [Row] {
        photos.map {
            Row(index: $0.index, file: $0.packagedName, original: $0.originalPath, mark: $0.mark, scene: $0.scene,
                style: $0.style, note: $0.note, requirement: $0.requirement, sha256: $0.sha256)
        }
    }

    public static func json(_ rows: [Row]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(rows)
    }

    /// UTF-8 with a BOM so spreadsheet apps show Chinese correctly; RFC 4180 quoting.
    public static func csv(_ rows: [Row]) -> String {
        let lines = [csvHeader] + rows.map {
            ["\($0.index)", $0.file, $0.original, $0.mark.rawValue, $0.scene?.rawValue ?? "", $0.style?.rawValue ?? "",
             $0.note ?? "", $0.requirement ?? "", $0.sha256]
        }
        return "\u{FEFF}" + lines.map { $0.map(csvField).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    static func csvField(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Reads the CSV back (used to check counts). Handles quoted fields.
    public static func parseCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = "", quoted = false
        var chars = Array(text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text)
        chars.append("\n")
        var index = 0
        while index < chars.count {
            let char = chars[index]
            if quoted {
                if char == "\"" {
                    if index + 1 < chars.count, chars[index + 1] == "\"" { field.append("\""); index += 1 } else { quoted = false }
                } else {
                    field.append(char)
                }
            } else if char == "\"" {
                quoted = true
            } else if char == "," {
                row.append(field); field = ""
            } else if char == "\n" || char == "\r\n" || char == "\r" {
                row.append(field); field = ""
                if row != [""] { rows.append(row) }
                row = []
            } else {
                field.append(char)
            }
            index += 1
        }
        return rows
    }
}

/// Revision names: `<base>`, `<base>_r02`, `<base>_r03` … Pure.
public enum TaskRevisionNaming {
    public static func packageName(base: String, revision: Int) -> String {
        revision <= 1 ? base : "\(base)_r\(String(format: "%02d", revision))"
    }

    /// `X_r03` → `X`; anything else unchanged.
    public static func base(of name: String) -> String {
        guard let range = name.range(of: #"_r\d{2,}$"#, options: .regularExpression) else { return name }
        return String(name[..<range.lowerBound])
    }
}

/// The frozen `Selects/` folder: copies and lists are read-only and the folder refuses
/// deletions (0555), so originals cannot be removed from a task by accident.
public enum TaskSelectsLock {
    public static func lock(_ selects: URL) throws {
        let fileManager = FileManager.default
        for name in try fileManager.contentsOfDirectory(atPath: selects.path) {
            try fileManager.setAttributes([.posixPermissions: 0o444], ofItemAtPath: selects.appendingPathComponent(name).path)
        }
        try fileManager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: selects.path)
    }

    /// Only for removing a half-built staging folder (and test cleanup).
    public static func unlock(_ selects: URL) {
        let fileManager = FileManager.default
        try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: selects.path)
        for name in (try? fileManager.contentsOfDirectory(atPath: selects.path)) ?? [] {
            try? fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: selects.appendingPathComponent(name).path)
        }
    }

    public static func isLocked(_ selects: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: selects.path)
        return ((attributes?[.posixPermissions] as? NSNumber)?.intValue ?? 0o777) & 0o222 == 0
    }
}

/// Counts that must agree: photos in `task.json` = copies in `Selects/` = rows in both lists =
/// entries and copies of each engine. Extra files (lists, sidecars, notes, `.DS_Store`) are
/// reported but never counted as photos.
public struct TaskCountReport: Equatable, Sendable {
    public let listed: Int
    public let selectsCopies: Int
    public let jsonRows: Int
    public let csvRows: Int
    public let engineEntries: [DarkroomEngine: Int]
    public let engineCopies: [DarkroomEngine: Int]
    /// Listed but not in `Selects/`.
    public let missing: [String]
    /// Photos in `Selects/` that the list does not have.
    public let unlisted: [String]
    /// Non-photo files in `Selects/`.
    public let extras: [String]

    public var isConsistent: Bool {
        missing.isEmpty && unlisted.isEmpty && selectsCopies == listed && jsonRows == listed && csvRows == listed
            && DarkroomEngine.allCases.allSatisfy { engineEntries[$0] == listed && engineCopies[$0] == listed }
    }
}

public enum TaskCountCheck {
    public static func check(root: URL) throws -> TaskCountReport {
        let task = try TaskFile.read(in: root)
        let fileManager = FileManager.default
        let selects = root.appendingPathComponent(task.directories.selects, isDirectory: true)
        let present = ((try? fileManager.contentsOfDirectory(atPath: selects.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        let listedNames = Set(task.photos.map { URL(fileURLWithPath: $0.selectsCopy).lastPathComponent })
        let photoFiles = present.filter { WorkingCopyPlan.sourceKind(for: URL(fileURLWithPath: $0)) != nil }
        let extras = ((try? fileManager.contentsOfDirectory(atPath: selects.path)) ?? []).sorted().filter {
            !listedNames.contains($0) && !photoFiles.contains($0)
        }
        let jsonRows = (try? JSONDecoder().decode([TaskRequirementText.Row].self,
                                                  from: Data(contentsOf: selects.appendingPathComponent(TaskDirectory.listJSON))))?.count ?? 0
        let csvText = (try? String(contentsOf: selects.appendingPathComponent(TaskDirectory.listCSV), encoding: .utf8)) ?? ""
        let csvRows = max(TaskRequirementText.parseCSV(csvText).count - 1, 0)
        var entries: [DarkroomEngine: Int] = [:], copies: [DarkroomEngine: Int] = [:]
        for engine in DarkroomEngine.allCases {
            let engineRoot = root.appendingPathComponent(engine.folderName, isDirectory: true)
            let manifest = try? TaskPackageVerifier.readManifest(in: engineRoot)
            entries[engine] = manifest?.entries.count ?? 0
            copies[engine] = manifest?.entries.filter {
                fileManager.fileExists(atPath: engineRoot.appendingPathComponent($0.copyPath).path)
            }.count ?? 0
        }
        return TaskCountReport(
            listed: task.photoCount,
            selectsCopies: photoFiles.filter(listedNames.contains).count,
            jsonRows: jsonRows, csvRows: csvRows, engineEntries: entries, engineCopies: copies,
            missing: listedNames.subtracting(present).sorted(),
            unlisted: photoFiles.filter { !listedNames.contains($0) },
            extras: extras
        )
    }
}
