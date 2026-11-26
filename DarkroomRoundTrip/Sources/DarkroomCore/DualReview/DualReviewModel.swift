import Foundation

/// Status of one engine's result for one photo. Each engine has its own track.
public enum DualTrackStatus: String, Codable, Equatable, Sendable, CaseIterable {
    /// Version 1 has no sample yet.
    case pendingGeneration
    /// The current version has a sample and no decision.
    case pendingReview
    /// The current version was accepted.
    case satisfied
    /// A redo was requested; the new version's sample is not there yet.
    case needsRedo
    /// The requirement changed after this version's sample was made: look at it again.
    case needsRecheck
}

/// Status of the whole task (both packages).
public enum DualTaskStatus: String, Equatable, Sendable {
    /// No sample has been produced yet.
    case prepared
    /// Samples are being reviewed.
    case reviewing
    /// At least one redo is waiting for its new sample.
    case awaitingRedo
    /// Every photo is satisfied in both engines.
    case completed
}

public struct DualReviewEvent: Codable, Equatable, Sendable {
    public enum Verdict: String, Codable, Equatable, Sendable {
        case satisfied, needsRedo
        /// The photo's requirement changed; the current sample was made for the old one.
        case recheck
    }

    public let version: Int
    public let verdict: Verdict
    /// Required (non-empty) for `needsRedo`.
    public let note: String?
    /// The reviewed sample, relative to the package root. Old versions stay on disk as reference.
    public let samplePath: String?
    public let decidedAt: Date
}

/// One engine's history for one photo.
public struct DualReviewTrack: Codable, Equatable, Sendable {
    public var currentVersion: Int
    public var history: [DualReviewEvent]

    public init(currentVersion: Int = 1, history: [DualReviewEvent] = []) {
        self.currentVersion = max(currentVersion, 1)
        self.history = history
    }

    /// Decision on the current version, if any.
    public var currentDecision: DualReviewEvent? { history.last { $0.version == currentVersion } }

    /// Latest decision on an earlier version (the reason for this version).
    public var previousDecision: DualReviewEvent? { history.last { $0.version < currentVersion } }
}

public enum DualReviewError: LocalizedError, Equatable {
    /// "Needs redo" without a concrete note.
    case noteRequired
    /// There is no sample for this version, so there is nothing to judge.
    case sampleMissing(version: Int)
    case unknownPhoto(String)

    public var errorDescription: String? {
        switch self {
        case .noteRequired: "Describe what must be redone before requesting a new version."
        case let .sampleMissing(version): "There is no sample for \(DualReviewLogic.versionName(version)) yet."
        case let .unknownPhoto(name): "This task has no photo named \(name)."
        }
    }
}

public struct DualReviewProgress: Equatable, Sendable {
    public let photos: Int
    public let bothSatisfied: Int
    public let lightroomSatisfied: Int
    public let captureOneSatisfied: Int
}

/// Pure rules of the two-engine review.
public enum DualReviewLogic {
    public static let sampleExtensions: Set<String> = ["jpg", "jpeg", "tif", "tiff", "png", "heic"]
    /// File-name marker of downsized web copies, which are not full-size outputs.
    public static let excludedSizeMarker = "2048px"

    /// "v001", "v002" …
    public static func versionName(_ version: Int) -> String { String(format: "v%03d", max(version, 1)) }

    /// Where an engine's samples of a version live, relative to the package root:
    /// `Lightroom/Export/v001`, `CaptureOne/Output/v001`.
    public static func versionFolder(engine: DarkroomEngine, version: Int) -> String {
        let output = TaskPackageLayout.layout(for: engine).emptyFolders.first { $0 == "Export" || $0 == "Output" } ?? "Output"
        return "\(engine.folderName)/\(output)/\(versionName(version))"
    }

    /// Status from the track and whether the **current** version has a sample.
    /// An older version's sample never counts for the current version.
    public static func status(_ track: DualReviewTrack, hasCurrentSample: Bool) -> DualTrackStatus {
        if track.currentDecision?.verdict == .satisfied { return .satisfied }
        if hasCurrentSample { return track.currentDecision?.verdict == .recheck ? .needsRecheck : .pendingReview }
        return track.currentVersion > 1 ? .needsRedo : .pendingGeneration
    }

    /// Accepts the current version. Requires its sample.
    public static func approve(_ track: DualReviewTrack, samplePath: String?, at date: Date) throws -> DualReviewTrack {
        guard let samplePath else { throw DualReviewError.sampleMissing(version: track.currentVersion) }
        if track.currentDecision?.verdict == .satisfied { return track }
        var updated = track
        updated.history.append(DualReviewEvent(version: track.currentVersion, verdict: .satisfied, note: nil,
                                               samplePath: samplePath, decidedAt: date))
        return updated
    }

    /// Marks the current sample for another look because the requirement changed.
    /// No sample → nothing to look at again; already marked → unchanged.
    public static func markForRecheck(_ track: DualReviewTrack, samplePath: String?, note: String, at date: Date) -> DualReviewTrack {
        guard let samplePath, track.currentDecision?.verdict != .recheck else { return track }
        var updated = track
        updated.history.append(DualReviewEvent(version: track.currentVersion, verdict: .recheck, note: note,
                                               samplePath: samplePath, decidedAt: date))
        return updated
    }

    /// Rejects the current version with a concrete note and moves to the next version.
    /// Requires the current sample (there must be a result to reject).
    public static func requestRedo(_ track: DualReviewTrack, note: String, samplePath: String?, at date: Date) throws -> DualReviewTrack {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw DualReviewError.noteRequired }
        guard let samplePath else { throw DualReviewError.sampleMissing(version: track.currentVersion) }
        var updated = track
        updated.history.append(DualReviewEvent(version: track.currentVersion, verdict: .needsRedo, note: trimmed,
                                               samplePath: samplePath, decidedAt: date))
        updated.currentVersion = track.currentVersion + 1
        return updated
    }

    public static func taskStatus(_ statuses: [DualTrackStatus]) -> DualTaskStatus {
        guard !statuses.isEmpty else { return .prepared }
        if statuses.allSatisfy({ $0 == .satisfied }) { return .completed }
        if statuses.contains(.needsRedo) { return .awaitingRedo }
        if statuses.contains(where: { $0 == .pendingReview || $0 == .satisfied || $0 == .needsRecheck }) { return .reviewing }
        return .prepared
    }

    /// The sample for a packaged photo among the file names of a version folder:
    /// same stem (case-insensitive), or the stem followed by `_`, `-` or a space
    /// (exports often add a suffix). Exact stem wins, then the shortest name.
    /// Downsized `2048px` exports are never a sample (spec 12.3, acceptance A-19).
    public static func sampleMatch(packagedName: String, candidates: [String]) -> String? {
        let stem = (packagedName as NSString).deletingPathExtension.lowercased()
        let matches = candidates.filter { name in
            guard !name.hasPrefix("."), sampleExtensions.contains((name as NSString).pathExtension.lowercased()) else { return false }
            let candidate = (name as NSString).deletingPathExtension.lowercased()
            if candidate.contains(excludedSizeMarker) { return false }
            return candidate == stem || ["_", "-", " "].contains { candidate.hasPrefix(stem + $0) }
        }
        return matches.min { lhs, rhs in
            let l = (lhs as NSString).deletingPathExtension.lowercased() == stem
            let r = (rhs as NSString).deletingPathExtension.lowercased() == stem
            if l != r { return l }
            return lhs.count != rhs.count ? lhs.count < rhs.count : lhs < rhs
        }
    }
}
