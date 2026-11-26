import Foundation

/// Which photos belong together, with stable IDs. Pure value.
///
/// Starts from the similarity groups of import (`PhotoGrouping`, the step-12 feature-print
/// clustering at `FeatureClustering.defaultThreshold`, i.e. "medium" merging: bursts and
/// shots of the same scene with a similar composition). The user can then split and merge.
/// IDs never change for an existing stack: a split keeps the old ID for what remains and
/// gives the split-off photo a new one; a merge keeps the first stack's ID.
public struct StackSet: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let id: String
        public fileprivate(set) var members: [URL]
    }

    public private(set) var entries: [Entry] = []
    private var nextNumber = 1

    public init() {}

    /// One stack per group; photos missing from every group become single-photo stacks.
    public init(groups: [[URL]], allPhotos: [URL] = []) {
        var seen = Set<URL>()
        for group in groups {
            let members = group.filter { seen.insert($0).inserted }
            if !members.isEmpty { append(members) }
        }
        for photo in allPhotos where seen.insert(photo).inserted { append([photo]) }
    }

    public init(importResult: ImportResult, allPhotos: [URL]) {
        self.init(groups: importResult.days.flatMap { $0.groups.map(\.photos) }, allPhotos: allPhotos)
    }

    public func entry(_ id: String) -> Entry? { entries.first { $0.id == id } }

    public func stackID(containing photo: URL) -> String? {
        entries.first { $0.members.contains(photo) }?.id
    }

    /// Moves `photo` into its own new stack. Returns the new stack's ID; `nil` when the
    /// photo is unknown or already alone.
    @discardableResult
    public mutating func split(_ photo: URL) -> String? {
        guard let index = entries.firstIndex(where: { $0.members.contains(photo) }), entries[index].members.count > 1 else {
            return nil
        }
        entries[index].members.removeAll { $0 == photo }
        return append([photo])
    }

    /// Every photo of the stack becomes its own stack (the first keeps the ID).
    public mutating func splitAll(_ id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].members.count > 1 else { return }
        let rest = Array(entries[index].members.dropFirst())
        entries[index].members = [entries[index].members[0]]
        for photo in rest { append([photo]) }
    }

    /// Merges the given stacks into the first one listed. Returns the resulting ID;
    /// `nil` when fewer than two of the IDs exist.
    @discardableResult
    public mutating func merge(_ ids: [String]) -> String? {
        let existing = ids.filter { id in entries.contains { $0.id == id } }
        guard existing.count >= 2, let target = entries.firstIndex(where: { $0.id == existing[0] }) else { return nil }
        let others = Set(existing.dropFirst())
        let moved = entries.filter { others.contains($0.id) }.flatMap(\.members)
        entries[target].members += moved
        entries.removeAll { others.contains($0.id) }
        return existing[0]
    }

    /// Removes photos (moved to the Trash); empty stacks are dropped.
    mutating func removeMembers(_ photos: Set<URL>) {
        for index in entries.indices { entries[index].members.removeAll { photos.contains($0) } }
        entries.removeAll { $0.members.isEmpty }
    }

    @discardableResult
    private mutating func append(_ members: [URL]) -> String {
        let id = "stack-\(nextNumber)"
        nextNumber += 1
        entries.append(Entry(id: id, members: members))
        return id
    }
}

/// A stack as shown: members ordered sharpest first, the sharpest is the cover.
public struct PhotoStack: Equatable, Sendable, Identifiable {
    public let id: String
    /// Sharpness descending; photos without metrics last; ties by file name.
    public let photos: [URL]
    public let dayKeys: Set<String>
    /// Majority scene label of the members.
    public let label: SceneLabel?
    public let earliest: Date

    public var cover: URL { photos[0] }
    public var count: Int { photos.count }
}

public struct StackProgress: Equatable, Sendable {
    public let decidedStacks: Int
    public let totalStacks: Int
    public let ratedPhotos: Int
    public let totalPhotos: Int
}

/// Pure stack logic: ordering, picking, progress, filtering.
public enum PhotoStacking {
    /// Sharpest first; photos without metrics go last; ties by file name.
    public static func ordered(_ photos: [URL], analyses: [URL: PhotoAnalysis]) -> [URL] {
        photos.sorted { lhs, rhs in
            let l = analyses[lhs]?.metrics?.sharpness, r = analyses[rhs]?.metrics?.sharpness
            switch (l, r) {
            case let (l?, r?) where l != r: return l > r
            case (.some, nil): return true
            case (nil, .some): return false
            default: return lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
            }
        }
    }

    /// Stacks ordered by their earliest capture time, then by cover name.
    public static func stacks(_ set: StackSet, analyses: [URL: PhotoAnalysis]) -> [PhotoStack] {
        set.entries.filter { !$0.members.isEmpty }.map { entry in
            let photos = ordered(entry.members, analyses: analyses)
            let captures = photos.compactMap { analyses[$0]?.capture }
            return PhotoStack(
                id: entry.id,
                photos: photos,
                dayKeys: Set(captures.map(\.dayKey)),
                label: SceneClassifier.majority(photos.map { analyses[$0]?.label }),
                earliest: captures.map(\.date).min() ?? .distantFuture
            )
        }
        .sorted { $0.earliest != $1.earliest ? $0.earliest < $1.earliest
                  : $0.cover.lastPathComponent.localizedStandardCompare($1.cover.lastPathComponent) == .orderedAscending }
    }

    /// Picking `photo` in `stack`: it becomes keep. Other members that are still undecided and
    /// were not set by hand become alternate. Any existing mark (keep, alternate, reject) is
    /// never overwritten, so a stack can keep several photos; `manual` also protects photos
    /// the user set back to undecided. Marks of photos outside the stack are untouched.
    public static func pick(_ photo: URL, in stack: PhotoStack, marks: [String: CullMark],
                            manual: Set<String> = []) -> [String: CullMark] {
        guard stack.photos.contains(photo) else { return marks }
        var updated = marks
        for member in stack.photos {
            let key = CullKey.of(member)
            if member == photo {
                updated[key] = .keep
            } else if updated[key] == nil, !manual.contains(key) {
                updated[key] = .alternate
            }
        }
        return updated
    }

    /// A stack is decided when none of its photos is undecided, and no photo carries an
    /// alternate that was filled in automatically and not looked at yet (`unreviewed`).
    public static func isDecided(_ stack: PhotoStack, marks: [String: CullMark], unreviewed: Set<String> = []) -> Bool {
        stack.photos.allSatisfy { marks[CullKey.of($0)] != nil && !unreviewed.contains(CullKey.of($0)) }
    }

    /// Keys that `pick` filled in automatically (undecided before, alternate after).
    public static func autoFilled(before: [String: CullMark], after: [String: CullMark], in stack: PhotoStack) -> Set<String> {
        Set(stack.photos.map(CullKey.of).filter { before[$0] == nil && after[$0] == .alternate })
    }

    /// Stacks first; photos as the second measure.
    public static func progress(_ stacks: [PhotoStack], marks: [String: CullMark], unreviewed: Set<String> = []) -> StackProgress {
        let photos = stacks.flatMap(\.photos)
        return StackProgress(
            decidedStacks: stacks.filter { isDecided($0, marks: marks, unreviewed: unreviewed) }.count,
            totalStacks: stacks.count,
            ratedPhotos: photos.filter { marks[CullKey.of($0)] != nil }.count,
            totalPhotos: photos.count
        )
    }

    /// Day and scene are filters, not the organization. A stack passes when it has a photo
    /// on `day`, its majority label equals `scene`, and a member passes the culling filter.
    public static func visible(_ stacks: [PhotoStack], day: String?, scene: SceneLabel?,
                               cull: CullFilter, marks: [String: CullMark]) -> [PhotoStack] {
        stacks.filter { stack in
            (day.map(stack.dayKeys.contains) ?? true)
                && (scene.map { stack.label == $0 } ?? true)
                && stack.photos.contains { cull.includes(marks[CullKey.of($0)]) }
        }
    }

    /// The first undecided stack after `current` (wrapping); `nil` when all are decided.
    /// With `skippingCurrent`, `current` itself is never returned ("finish this stack, next").
    public static func nextUndecided(after current: String?, in stacks: [PhotoStack], marks: [String: CullMark],
                                     unreviewed: Set<String> = [], skippingCurrent: Bool = false) -> PhotoStack? {
        guard !stacks.isEmpty else { return nil }
        let start = current.flatMap { id in stacks.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
        for offset in 0..<stacks.count {
            let stack = stacks[(start + offset) % stacks.count]
            if skippingCurrent, stack.id == current { continue }
            if !isDecided(stack, marks: marks, unreviewed: unreviewed) { return stack }
        }
        return nil
    }
}
