import Foundation

/// Who a task photo may be shared with. Only `friends` and `sceneryStillLife` go into a package.
public enum ShareScope: String, Codable, CaseIterable, Equatable, Sendable {
    /// Not decided yet. Never shared.
    case pending
    /// Friends, group photos.
    case friends
    /// Scenery, still life.
    case sceneryStillLife
    /// For me only. Never shared.
    case privateOnly

    public var isShareable: Bool { self == .friends || self == .sceneryStillLife }

    /// Automatic scope: scenery is shareable by default, anything with people waits for a decision.
    public static func automatic(for label: SceneLabel?) -> ShareScope {
        label == .landscape ? .sceneryStillLife : .pending
    }
}

/// One engine output available for a photo: an engine, a version, a sample file.
public struct ShareOutputCandidate: Codable, Hashable, Sendable {
    public let engine: DarkroomEngine
    public let version: Int
    /// Relative to the task package root, e.g. `Lightroom/Export/v002/DSC0001.jpg`.
    public let relativePath: String

    public init(engine: DarkroomEngine, version: Int, relativePath: String) {
        self.engine = engine
        self.version = version
        self.relativePath = relativePath
    }
}

/// What the user decided for a photo. `nil` fields mean "automatic".
public struct ShareRecord: Codable, Equatable, Sendable {
    /// Manual scope; `nil` = automatic (see `ShareScope.automatic`).
    public var manualScope: ShareScope?
    /// Manual output choice (relative paths); `nil` = automatic. `[]` is a manual "none".
    public var manualOutputs: [String]?

    public init(manualScope: ShareScope? = nil, manualOutputs: [String]? = nil) {
        self.manualScope = manualScope
        self.manualOutputs = manualOutputs
    }
}

/// Why these outputs were chosen.
public enum ShareOutputSource: String, Codable, Equatable, Sendable {
    /// 1. The user picked them (possibly none).
    case manual
    /// 2. The versions marked satisfied in the two-engine review.
    case satisfied
    /// 3. Default: one available version from each engine.
    case defaultBoth
    /// 3'. Default when only one engine has a version.
    case defaultSingle
    /// No version available at all.
    case none
}

/// Pure priority rules for the output selection.
public enum ShareSelectionRules {
    /// - Parameters:
    ///   - candidates: every available sample (all versions, both engines).
    ///   - satisfied: the samples of versions approved in the two-engine review.
    /// - Returns: chosen outputs in engine order (Lightroom, Capture One) and the reason.
    public static func resolve(record: ShareRecord?, candidates: [ShareOutputCandidate],
                               satisfied: [ShareOutputCandidate]) -> (outputs: [ShareOutputCandidate], source: ShareOutputSource) {
        if let manual = record?.manualOutputs {
            let chosen = Set(manual)
            return (sorted(candidates.filter { chosen.contains($0.relativePath) }), .manual)
        }
        let approved = satisfied.filter(candidates.contains)
        if !approved.isEmpty { return (sorted(approved), .satisfied) }
        let perEngine = DarkroomEngine.allCases.compactMap { engine in
            candidates.filter { $0.engine == engine }.max { $0.version < $1.version }
        }
        switch perEngine.count {
        case 0: return ([], .none)
        case 1: return (perEngine, .defaultSingle)
        default: return (perEngine, .defaultBoth)
        }
    }

    /// Toggling an output always turns the choice manual, starting from what is shown now.
    public static func toggled(_ path: String, current: [ShareOutputCandidate]) -> [String] {
        var paths = current.map(\.relativePath)
        if let index = paths.firstIndex(of: path) { paths.remove(at: index) } else { paths.append(path) }
        return paths
    }

    static func sorted(_ outputs: [ShareOutputCandidate]) -> [ShareOutputCandidate] {
        outputs.sorted {
            let l = DarkroomEngine.allCases.firstIndex(of: $0.engine)!, r = DarkroomEngine.allCases.firstIndex(of: $1.engine)!
            return l != r ? l < r : ($0.version != $1.version ? $0.version < $1.version : $0.relativePath < $1.relativePath)
        }
    }
}

/// One photo on the share page.
public struct TaskShareItem: Equatable, Sendable, Identifiable {
    public let packagedName: String
    public let originalPath: String
    public let scope: ShareScope
    public let scopeIsManual: Bool
    public let candidates: [ShareOutputCandidate]
    public let outputs: [ShareOutputCandidate]
    public let source: ShareOutputSource
    public var id: String { packagedName }

    /// Goes into the package: shareable scope and at least one chosen output.
    public var isIncluded: Bool { scope.isShareable && !outputs.isEmpty }
}

/// Counts shown before generating, reported separately: photos and output files.
public struct TaskShareSummary: Equatable, Sendable {
    public let photos: Int
    public let files: Int
    public let pending: Int
    public let privateOnly: Int
    /// Shareable scope but no chosen output.
    public let missingOutputs: Int
    /// Included only because the scene label said "landscape" (nobody chose the scope). Faces
    /// can be missed, so these are named before the package is made (design review item 7).
    public let automaticScenery: Int

    public init(items: [TaskShareItem]) {
        photos = items.filter(\.isIncluded).count
        files = items.filter(\.isIncluded).reduce(0) { $0 + $1.outputs.count }
        pending = items.filter { $0.scope == .pending }.count
        privateOnly = items.filter { $0.scope == .privateOnly }.count
        missingOutputs = items.filter { $0.scope.isShareable && $0.outputs.isEmpty }.count
        automaticScenery = items.filter { $0.isIncluded && !$0.scopeIsManual }.count
    }

    /// Why nothing can be generated; `nil` when there is at least one file.
    public var emptyReason: EmptyReason? {
        guard files == 0 else { return nil }
        return missingOutputs > 0 ? .noOutputs : .noShareablePhotos
    }

    public enum EmptyReason: Equatable, Sendable {
        /// No photo is marked friends or scenery/still life.
        case noShareablePhotos
        /// Shareable photos exist, but none has a chosen output.
        case noOutputs
    }
}
