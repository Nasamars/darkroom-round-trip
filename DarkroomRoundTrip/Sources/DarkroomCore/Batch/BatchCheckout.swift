import Foundation
import RoundTripKit

/// Outcome of one photo in a batch check-out.
public enum BatchOutcome: Equatable, Sendable {
    /// Session and working copy created, and the copy opened in the editor (first success only).
    case opened
    /// Session and working copy created; not opened (only the first photo is opened).
    case checkedOut
    /// Created, but opening the editor failed; the working copy is ready to reopen.
    case createdButNotOpened(reason: String)
    /// Nothing was created for this photo.
    case failed(reason: String)

    public var isCheckedOut: Bool {
        switch self {
        case .opened, .checkedOut, .createdButNotOpened: true
        case .failed: false
        }
    }
}

public struct BatchEntry: Equatable, Sendable {
    public let source: URL
    public let outcome: BatchOutcome
    /// The created session, when there is one.
    public let created: CreatedSession?
}

public struct BatchReport: Equatable, Sendable {
    /// In the order the photos were processed (filmstrip order).
    public let entries: [BatchEntry]
    public let editorID: String

    public var checkedOut: Int { entries.filter(\.outcome.isCheckedOut).count }
    public var failures: [BatchEntry] {
        entries.filter { if case .failed = $0.outcome { return true }; return false }
    }
    public var opened: BatchEntry? { entries.first { $0.outcome == .opened } }
}

/// Runs a batch check-out. The order of operations is the testable part; the closures do the work.
///
/// For each photo in order: create session + working copy. The first photo that succeeds
/// is opened in the editor; later ones are only checked out. A failure is recorded with
/// its reason and the batch continues. If opening the first success fails, that photo is
/// recorded as created-but-not-opened and the next success is not opened instead (one
/// editor window per batch, never a cascade of launches).
public enum BatchCheckout {
    public typealias Create = @Sendable (URL) async throws -> CreatedSession
    public typealias Open = @Sendable (CreatedSession) async throws -> Void

    public static func run(
        sources: [URL],
        editorID: String,
        create: Create,
        open: Open,
        progress: (Int, Int) async -> Void = { _, _ in }
    ) async -> BatchReport {
        var entries: [BatchEntry] = []
        var openAttempted = false
        for (index, source) in sources.enumerated() {
            if Task.isCancelled {
                entries.append(BatchEntry(source: source, outcome: .failed(reason: "Cancelled"), created: nil))
                continue
            }
            do {
                let created = try await create(source)
                if openAttempted {
                    entries.append(BatchEntry(source: source, outcome: .checkedOut, created: created))
                } else {
                    openAttempted = true
                    do {
                        try await open(created)
                        entries.append(BatchEntry(source: source, outcome: .opened, created: created))
                    } catch {
                        entries.append(BatchEntry(source: source, outcome: .createdButNotOpened(reason: error.localizedDescription),
                                                  created: created))
                    }
                }
            } catch {
                entries.append(BatchEntry(source: source, outcome: .failed(reason: error.localizedDescription), created: nil))
            }
            await progress(index + 1, sources.count)
        }
        return BatchReport(entries: entries, editorID: editorID)
    }
}
