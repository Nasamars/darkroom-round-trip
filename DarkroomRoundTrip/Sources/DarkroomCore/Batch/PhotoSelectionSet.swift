import Foundation

/// Multi-selection over the filmstrip, Finder-style. Pure value.
///
/// - Plain click: only the clicked photo; it becomes the anchor.
/// - ⌘-click: toggles the photo; it becomes the anchor.
/// - ⇧-click: selects the contiguous range from the anchor to the photo (in visible
///   order), replacing the set; the anchor stays. Without an anchor it acts like a plain click.
public struct PhotoSelectionSet: Equatable, Sendable {
    public enum Modifier: Equatable, Sendable {
        case none, command, shift
    }

    public private(set) var members: Set<URL> = []
    public private(set) var anchor: URL?
    /// The photo shown in the preview: the last clicked one that is still selected.
    public private(set) var primary: URL?

    public init() {}

    public init(single url: URL?) {
        if let url {
            members = [url]
            anchor = url
            primary = url
        }
    }

    public var count: Int { members.count }
    public func contains(_ url: URL) -> Bool { members.contains(url) }

    /// Members in the order of `visible`; members not visible are left out.
    public func ordered(in visible: [URL]) -> [URL] { visible.filter(members.contains) }

    /// Applies a click on `url` with the given modifier. Photos not in `visible` are ignored.
    public mutating func click(_ url: URL, modifier: Modifier, visible: [URL]) {
        guard visible.contains(url) else { return }
        switch modifier {
        case .none:
            self = PhotoSelectionSet(single: url)
        case .command:
            if members.contains(url) {
                members.remove(url)
                primary = primary == url ? ordered(in: visible).last : primary
            } else {
                members.insert(url)
                primary = url
            }
            anchor = url
        case .shift:
            guard let anchor, let from = visible.firstIndex(of: anchor), let to = visible.firstIndex(of: url) else {
                self = PhotoSelectionSet(single: url)
                return
            }
            members = Set(visible[min(from, to)...max(from, to)])
            primary = url
        }
    }

    /// Drops members that are no longer visible (for example after filtering).
    public mutating func restrict(to visible: [URL]) {
        members = members.filter(visible.contains)
        if let primary, !members.contains(primary) { self.primary = ordered(in: visible).first }
        if let anchor, !visible.contains(anchor) { self.anchor = self.primary }
    }
}
