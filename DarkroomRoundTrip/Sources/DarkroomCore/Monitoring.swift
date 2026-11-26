import Foundation
import RoundTripKit

/// A source of "something changed under these paths" signals. Signals only wake the
/// sampler; whether an edit can be reclaimed is always `ReclaimEvaluator`'s decision.
public protocol ChangeSignalSource: AnyObject, Sendable {
    var events: AsyncStream<[String]> { get }
    func start() throws
    func stop()
}

extension DirectoryWatcher: ChangeSignalSource {}

/// How long the monitor waits before the next sampling round. Pure.
public enum MonitorSchedule {
    /// Low-frequency fallback poll when no signal arrives (missed events, unwatched volume).
    public static let fallbackInterval: TimeInterval = 5

    /// - Parameters:
    ///   - needsFollowUp: some session's latest verdict is `changing`, `awaitingStability`
    ///     or `missing`, so a second sample one stability window later is needed.
    ///   - signalPending: a change signal arrived while the last round was running.
    public static func nextDelay(
        needsFollowUp: Bool,
        signalPending: Bool,
        window: TimeInterval = StabilityWindow.defaultWindow,
        fallback: TimeInterval = fallbackInterval
    ) -> TimeInterval {
        if signalPending { return 0 }
        if needsFollowUp { return window }
        return fallback
    }

    /// Verdicts after which the file may still settle and must be sampled again soon.
    public static func needsFollowUp(_ verdict: ReclaimVerdict) -> Bool {
        switch verdict {
        case .changing, .awaitingStability, .missing: true
        case .unchanged, .reclaimable: false
        }
    }
}
