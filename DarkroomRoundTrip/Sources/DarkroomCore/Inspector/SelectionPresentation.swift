import Foundation

/// Content categories of the left column. A view filter only: it never changes a mark or
/// the task scope.
public enum ContentCategory: String, CaseIterable, Equatable, Sendable {
    case all, landscape, people, mixed, undetermined

    /// Photos without a scene label (not analyzed yet, or unreadable) are "undetermined".
    public func includes(_ label: SceneLabel?) -> Bool {
        switch self {
        case .all: true
        case .landscape: label == .landscape
        case .people: label == .people
        case .mixed: label == .mixed
        case .undetermined: label == nil
        }
    }

    public static func counts(labels: [SceneLabel?]) -> [ContentCategory: Int] {
        Dictionary(uniqueKeysWithValues: allCases.map { category in (category, labels.filter(category.includes).count) })
    }
}

/// How a mark is shown on thumbnails and cards.
public enum MarkTone: String, Equatable, Sendable {
    case keep, alternate, reject, undecided

    public init(_ mark: CullMark?) {
        switch mark {
        case .keep: self = .keep
        case .alternate: self = .alternate
        case .reject: self = .reject
        case nil: self = .undecided
        }
    }

    /// Step 33: one set of rules for every place a state is shown (large-preview badge,
    /// thumbnail badge and border, state-coloured buttons). The views only apply them.

    /// Diameter of the solid thumbnail badge, in points.
    public static let thumbnailBadgeDiameter: Double = 18
    /// Border of a decided thumbnail, in points.
    public static let decidedBorderWidth: Double = 2.5

    /// Thumbnails show a solid badge only for decided photos; undecided photos get none.
    public var showsThumbnailBadge: Bool { self != .undecided }

    /// Thumbnail border width in the state colour; undecided photos have no state border.
    public var thumbnailBorderWidth: Double { self == .undecided ? 0 : Self.decidedBorderWidth }

    /// White symbol drawn on the solid badge; `nil` for undecided (no badge).
    public var badgeGlyph: String? {
        switch self {
        case .keep: "checkmark"
        case .alternate: "star.fill"
        case .reject: "xmark"
        case .undecided: nil
        }
    }

    /// The large preview always has a badge, undecided included.
    public var showsPreviewBadge: Bool { true }

    /// A mark button (keep / alternate / reject / undecided) is filled with its state colour
    /// exactly when the current photo has that state; the others stay secondary.
    public static func isHighlighted(button: CullMark?, current: CullMark?) -> Bool { button == current }

    /// Green ✓, orange star, red ✗, grey circle.
    public var symbolName: String {
        switch self {
        case .keep: "checkmark.circle.fill"
        case .alternate: "star.circle.fill"
        case .reject: "xmark.circle.fill"
        case .undecided: "circle"
        }
    }
}

/// Sharpness as a whole percentage for display. The measured value (variance of the
/// luminance Laplacian on the 512 px analysis image) and the reject threshold are unchanged.
///
/// Rule: the value is mapped on a log₁₀ scale from `floor` (0 %) to `ceiling` (100 %),
/// rounded to the nearest integer and clamped to 0…100. `floor` = 0.0001 is below a photo
/// blurred by σ = 2 px (≈ 0.00017); `ceiling` = 0.05 is above crisp detail (≈ 0.025).
/// Examples: 0.00017 → 9 %, the "looks soft" threshold 0.002 → 48 %, 0.025 → 89 %.
/// Zero, negative and non-finite values are 0 %.
public enum SharpnessScale {
    public static let floor = 0.0001
    public static let ceiling = 0.05

    public static func percent(_ sharpness: Double) -> Int {
        guard sharpness.isFinite, sharpness > 0 else { return 0 }
        let position = (log10(sharpness) - log10(floor)) / (log10(ceiling) - log10(floor))
        return Int((min(max(position, 0), 1) * 100).rounded())
    }
}

/// A task package the two-engine review can open, newest first.
public struct RecentTaskPackage: Equatable, Sendable, Identifiable {
    public let root: URL
    public let name: String
    public let createdAt: Date?
    public var id: String { root.standardizedFileURL.path }

    public init(root: URL, name: String, createdAt: Date?) {
        self.root = root
        self.name = name
        self.createdAt = createdAt
    }

    /// Tasks known to this app (freeze records, the open task, the last one built), only those
    /// still on disk, without duplicates, newest first.
    public static func list(records: [TaskFreezeRecord], extra: [RecentTaskPackage],
                            isTask: (URL) -> Bool = TaskLocator.isTaskRoot, limit: Int = 8) -> [RecentTaskPackage] {
        let fromRecords = records.map {
            RecentTaskPackage(root: URL(fileURLWithPath: $0.taskRoot, isDirectory: true), name: $0.packageName, createdAt: $0.frozenAt)
        }
        var seen = Set<String>()
        return (extra + fromRecords)
            .filter { isTask($0.root) && seen.insert($0.id).inserted }
            .sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
            .prefix(limit)
            .map { $0 }
    }
}
