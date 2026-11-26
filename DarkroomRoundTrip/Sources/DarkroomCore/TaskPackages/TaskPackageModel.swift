import Foundation
import RoundTripKit

/// The two RAW developers a task package is prepared for.
public enum DarkroomEngine: String, CaseIterable, Codable, Equatable, Sendable {
    case lightroom
    case captureOne

    public var folderName: String {
        switch self {
        case .lightroom: "Lightroom"
        case .captureOne: "CaptureOne"
        }
    }

    public var displayName: String {
        switch self {
        case .lightroom: "Lightroom"
        case .captureOne: "Capture One"
        }
    }
}

/// Folder layout of one engine's package, following each application's habits. Pure.
///
/// Lightroom (import-folder style):
/// ```text
/// Lightroom/
/// ├── task-manifest.json
/// ├── Import/       copies of the selected photos (+ .xmp sidecars for RAW)
/// ├── Notes/        <stem>_处理要求.txt
/// └── Export/       empty, for Lightroom's exports
/// ```
/// Capture One (session style):
/// ```text
/// CaptureOne/
/// ├── task-manifest.json
/// ├── Capture/      empty (Capture One's capture folder)
/// ├── Selects/      copies of the selected photos
/// ├── Output/       empty, for processed files
/// ├── Trash/        empty
/// └── Notes/        <stem>_处理要求.txt
/// ```
public struct TaskPackageLayout: Equatable, Sendable {
    public static let manifestName = "task-manifest.json"
    public static let notesFolder = "Notes"

    public let engine: DarkroomEngine
    /// Where the photo copies go, relative to the engine folder.
    public let photosFolder: String
    /// Folders created empty so the developer finds its usual structure.
    public let emptyFolders: [String]
    /// Lightroom reads `.xmp` sidecars for RAW files; Capture One keeps its own `.cos` data.
    public let writesXMPSidecarsForRAW: Bool

    public static func layout(for engine: DarkroomEngine) -> TaskPackageLayout {
        switch engine {
        case .lightroom:
            TaskPackageLayout(engine: .lightroom, photosFolder: "Import", emptyFolders: ["Export"], writesXMPSidecarsForRAW: true)
        case .captureOne:
            TaskPackageLayout(engine: .captureOne, photosFolder: "Selects", emptyFolders: ["Capture", "Output", "Trash"],
                              writesXMPSidecarsForRAW: false)
        }
    }

    /// Every folder of the package, sorted.
    public var allFolders: [String] { ([photosFolder, Self.notesFolder] + emptyFolders).sorted() }

    public func photoPath(_ fileName: String) -> String { "\(photosFolder)/\(fileName)" }
    public func notesPath(_ fileName: String) -> String {
        "\(Self.notesFolder)/\((fileName as NSString).deletingPathExtension)_处理要求.txt"
    }
    public func sidecarPath(_ fileName: String) -> String {
        "\(photosFolder)/\((fileName as NSString).deletingPathExtension).xmp"
    }
}

/// One selected photo going into the packages.
public struct TaskPackageItem: Equatable, Sendable {
    public let source: URL
    public let mark: CullMark
    public let label: SceneLabel?
    public let suggestions: [EditSuggestion]
    /// Style + ticked suggestions + note: what the developer is asked to do.
    public let requirement: FinalRequirement

    public var style: LookStyle { requirement.style }
    public var note: String? { requirement.note }

    /// Without an explicit `requirement`, the rules decide: style by category, every
    /// instruction from `suggestions` ticked, status notes left out.
    public init(source: URL, mark: CullMark, label: SceneLabel? = nil, suggestions: [EditSuggestion] = [],
                style: LookStyle? = nil, note: String? = nil, requirement: FinalRequirement? = nil) {
        self.source = source.standardizedFileURL
        self.mark = mark
        self.label = label
        self.suggestions = suggestions
        self.requirement = requirement ?? FinalRequirement.resolve(
            label: label, suggestions: RequirementSuggestionRules.suggestions(label: label, hasFaces: false, edits: suggestions),
            requirement: PhotoRequirement(style: style, note: note)
        )
    }

    public var isRAW: Bool { WorkingCopyPlan.sourceKind(for: source) == .raw }
}

/// File names inside a package: the original name, with "-2", "-3" … appended when two
/// photos would collide on a case-insensitive volume (APFS default). Pure.
public enum TaskPackageNaming {
    public static func uniqueNames(for sources: [URL]) -> [String] {
        var used = Set<String>()
        return sources.map { url in
            let name = url.lastPathComponent
            let stem = (name as NSString).deletingPathExtension, ext = url.pathExtension
            var candidate = name, counter = 2
            while used.contains(candidate.lowercased()) || used.contains(stemKey(candidate)) {
                candidate = ext.isEmpty ? "\(stem)-\(counter)" : "\(stem)-\(counter).\(ext)"
                counter += 1
            }
            used.insert(candidate.lowercased())
            used.insert(stemKey(candidate))
            return candidate
        }
    }

    /// Notes and sidecars are named by stem, so `a.jpg` and `a.ARW` must not share one.
    private static func stemKey(_ name: String) -> String { "stem:" + (name as NSString).deletingPathExtension.lowercased() }
}

/// Text of a photo's `<stem>_处理要求.txt` inside a package. Pure.
public enum TaskSheet {
    public static func render(item: TaskPackageItem, packagedName: String, engine: DarkroomEngine,
                              packageName: String, createdAt: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss xxx"
        let mark: String = switch item.mark {
        case .keep: "保留"
        case .alternate: "备选"
        case .reject: "淘汰"
        }
        let label: String = switch item.label {
        case .people: "人物"
        case .landscape: "风景"
        case .mixed: "人景混合"
        case nil: "未分析"
        }
        let requirements = item.requirement.suggestions.isEmpty ? ["（无系统建议）"] : item.requirement.suggestions.map { "• " + $0 }
        let engineHint: String = switch engine {
        case .lightroom: "在 Lightroom 中导入 Import/ 文件夹；导出到 Export/。"
        case .captureOne: "在 Capture One 会话中处理 Selects/；输出到 Output/。"
        }
        return ([
            "处理要求",
            "任务包：\(packageName)",
            "软件：\(engine.displayName)",
            "照片：\(packagedName)",
            "原图：\(item.source.path)",
            "选片：\(mark)",
            "场景：\(label)",
            "风格：\(FinalRequirement.styleName(item.requirement.style))\(item.requirement.styleIsDefault ? "（按类别默认）" : "")",
            "我的想法：\(item.requirement.note ?? "无")",
            "生成时间：\(formatter.string(from: createdAt))",
            "",
            "要求："
        ] + requirements + ["", engineHint]).joined(separator: "\n") + "\n"
    }

    static func requirement(_ suggestion: EditSuggestion) -> String {
        let posix = Locale(identifier: "en_US_POSIX")
        switch suggestion {
        case let .recoverHighlights(fraction):
            return "压低高光，恢复溢出区域细节（约 \(String(format: "%.1f", locale: posix, fraction * 100))% 像素溢出）"
        case let .straighten(degrees, direction):
            return "\(direction == .clockwise ? "顺时针" : "逆时针")旋转 \(String(format: "%.1f", locale: posix, degrees))° 校正水平"
        case .rejectCandidate:
            return "画面偏软，处理前请再确认是否保留"
        }
    }
}

/// Minimal XMP sidecar carrying the culling decision as a star rating. Pure.
/// Keep → 5 stars, alternate → 3 stars (reject is never packaged).
public enum XMPSidecar {
    public static func rating(for mark: CullMark) -> Int {
        switch mark {
        case .keep: 5
        case .alternate: 3
        case .reject: -1
        }
    }

    public static func render(fileName: String, mark: CullMark) -> String {
        """
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/"
             xmp:Rating="\(rating(for: mark))">
           <dc:source>\(escape(fileName))</dc:source>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>

        """
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

/// `task-manifest.json`: everything needed to check a package later.
public struct TaskManifest: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public struct Entry: Codable, Equatable, Sendable {
        public let sourcePath: String
        /// Same key as culling marks and sessions (form B: the standardized source path).
        public let persistencePath: String
        public let mark: CullMark
        public let label: SceneLabel?
        public let copyPath: String
        public let size: Int64
        public let sha256: String
        public let notesPath: String
        public let sidecarPath: String?
    }

    public let schemaVersion: Int
    public let engine: DarkroomEngine
    public let packageName: String
    public let createdAt: Date
    public let folders: [String]
    public let entries: [Entry]
}
