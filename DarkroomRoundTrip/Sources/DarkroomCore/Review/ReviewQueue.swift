import Foundation

/// One reviewed version: a session's edit at a specific revision.
public struct ReviewKey: Hashable, Codable, Sendable, Comparable {
    public let sessionID: String
    public let revision: Int

    public init(sessionID: String, revision: Int) {
        self.sessionID = sessionID
        self.revision = revision
    }

    /// "<sessionID>#<revision>", the key in the decisions file.
    public var storageKey: String { "\(sessionID)#\(revision)" }

    public init?(storageKey: String) {
        guard let hash = storageKey.lastIndex(of: "#"), let revision = Int(storageKey[storageKey.index(after: hash)...]),
              revision > 0, hash > storageKey.startIndex else { return nil }
        self.init(sessionID: String(storageKey[..<hash]), revision: revision)
    }

    public static func < (lhs: ReviewKey, rhs: ReviewKey) -> Bool {
        lhs.sessionID != rhs.sessionID ? lhs.sessionID < rhs.sessionID : lhs.revision < rhs.revision
    }
}

public struct ReviewDecision: Codable, Equatable, Sendable {
    public enum Verdict: String, Codable, Equatable, Sendable {
        /// The edit is accepted.
        case approved
        /// Sent back for more work in the editor.
        case sentBack
    }

    public let verdict: Verdict
    public let note: String?
    public let decidedAt: Date

    public init(verdict: Verdict, note: String? = nil, decidedAt: Date) {
        self.verdict = verdict
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.note = (trimmed?.isEmpty ?? true) ? nil : trimmed
        self.decidedAt = decidedAt
    }
}

/// A reclaimed edit that can be reviewed (original vs. edited).
public struct ReviewCandidate: Equatable, Sendable {
    public let source: URL
    public let key: ReviewKey

    public init(source: URL, sessionID: String, revision: Int) {
        self.source = source
        self.key = ReviewKey(sessionID: sessionID, revision: revision)
    }
}

public struct ReviewItem: Equatable, Sendable, Identifiable {
    public enum Status: Equatable, Sendable {
        case pending
        case approved
        case sentBack
    }

    public let source: URL
    public let key: ReviewKey
    public let status: Status
    /// The decision on this exact revision, if any.
    public let decision: ReviewDecision?
    /// The latest decision on an earlier revision of the same session (context for re-reviews).
    public let previousDecision: ReviewDecision?

    public var id: String { key.storageKey }
}

public struct ReviewProgress: Equatable, Sendable {
    public let total: Int
    public let approved: Int
    public let sentBack: Int
    public var pending: Int { total - approved - sentBack }
    public var reviewed: Int { approved + sentBack }
    public var isComplete: Bool { total > 0 && pending == 0 }
}

/// Pure queue logic. Only the current revision of each session is queued; decisions on
/// older revisions are kept as history, never applied to a newer edit.
public enum ReviewQueue {
    /// Items ordered by file name, then path.
    public static func items(candidates: [ReviewCandidate], decisions: [ReviewKey: ReviewDecision]) -> [ReviewItem] {
        candidates
            .filter { $0.key.revision > 0 }
            .sorted {
                let l = $0.source.lastPathComponent, r = $1.source.lastPathComponent
                return l == r ? $0.source.path < $1.source.path : l.localizedStandardCompare(r) == .orderedAscending
            }
            .map { candidate in
                let decision = decisions[candidate.key]
                let previous = decisions
                    .filter { $0.key.sessionID == candidate.key.sessionID && $0.key.revision < candidate.key.revision }
                    .max { $0.key.revision < $1.key.revision }?.value
                let status: ReviewItem.Status = switch decision?.verdict {
                case .approved: .approved
                case .sentBack: .sentBack
                case nil: .pending
                }
                return ReviewItem(source: candidate.source, key: candidate.key, status: status,
                                  decision: decision, previousDecision: previous)
            }
    }

    public static func progress(_ items: [ReviewItem]) -> ReviewProgress {
        ReviewProgress(total: items.count,
                       approved: items.filter { $0.status == .approved }.count,
                       sentBack: items.filter { $0.status == .sentBack }.count)
    }

    /// The first pending item after `current` in queue order, wrapping around; `nil` when none is pending.
    public static func nextPending(after current: URL?, in items: [ReviewItem]) -> ReviewItem? {
        guard !items.isEmpty else { return nil }
        let start = current.flatMap { url in items.firstIndex { $0.source == url } }.map { $0 + 1 } ?? 0
        for offset in 0..<items.count {
            let item = items[(start + offset) % items.count]
            if item.status == .pending { return item }
        }
        return nil
    }
}
