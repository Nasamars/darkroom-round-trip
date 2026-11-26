import Foundation

/// When the left column is shown. Pure rules, kept in one place:
/// - nothing to show (step 31: no sessions; step 32: no folder loaded and no sessions) → hidden;
///   content appears → shown; it goes away → hidden again;
/// - a manual toggle wins until "has content" changes again; then the automatic rule applies.
public struct SidebarVisibility: Equatable, Sendable {
    public private(set) var isVisible: Bool
    /// True after the user toggled the column, until the next empty ↔ non-empty change.
    public private(set) var isManual = false
    private var hasSessions: Bool

    /// Starts as if the app just opened with no sessions: hidden.
    public init(hasSessions: Bool = false) {
        self.hasSessions = hasSessions
        isVisible = hasSessions
    }

    /// Step 31 name, kept for its tests: sessions were the only content then.
    public mutating func sessionsChanged(hasSessions now: Bool) { contentChanged(hasContent: now) }

    /// Called whenever photos or sessions change. Only an empty ↔ non-empty change does anything.
    public mutating func contentChanged(hasContent now: Bool) {
        guard now != hasSessions else { return }
        hasSessions = now
        isVisible = now
        isManual = false
    }

    /// The toolbar button (or the system's own collapse gesture).
    public mutating func setManually(_ visible: Bool) {
        isVisible = visible
        isManual = true
    }

    public mutating func toggle() { setManually(!isVisible) }
}
