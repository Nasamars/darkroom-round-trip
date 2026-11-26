import Foundation

/// Why a photo may not go to the Trash.
public enum TrashBlocker: Equatable, Sendable {
    /// Only photos marked reject can be moved; a reject mark alone never deletes anything.
    case notRejected
    /// The photo is in a frozen task; its list cannot change (not even for rejects).
    case frozen(packageName: String)
    /// A working copy of this photo is checked out; finish or drop that session first.
    case checkedOut
}

/// Files of one photo that go to the Trash together: the photo and its same-stem XMP sidecars.
public struct TrashItem: Equatable, Sendable {
    public let photo: URL
    /// `DSC0001.xmp` / `DSC0001.XMP` next to `DSC0001.ARW`; empty when there is none.
    public let sidecars: [URL]
    public var files: [URL] { [photo] + sidecars }
}

public struct TrashPlan: Equatable, Sendable {
    /// Rejected photos that can be moved, in the order given.
    public let items: [TrashItem]
    public let blocked: [(photo: URL, reason: TrashBlocker)]

    public var photoCount: Int { items.count }
    public var fileCount: Int { items.reduce(0) { $0 + $1.files.count } }
    public var frozenCount: Int { blocked.filter { if case .frozen = $0.reason { true } else { false } }.count }

    public static func == (lhs: TrashPlan, rhs: TrashPlan) -> Bool {
        lhs.items == rhs.items && lhs.blocked.map(\.photo) == rhs.blocked.map(\.photo)
            && lhs.blocked.map(\.reason) == rhs.blocked.map(\.reason)
    }
}

/// Pure rules for "move rejects to the Trash".
public enum RejectTrashRules {
    /// - Parameters:
    ///   - photos: the photos the user asked to move.
    ///   - marks: culling marks by `CullKey`.
    ///   - frozenBy: the frozen task holding a photo, if any.
    ///   - checkedOut: photos with a live working-copy session.
    ///   - folderListing: file names in a photo's folder (to find sidecars).
    public static func plan(photos: [URL], marks: [String: CullMark], frozenBy: (URL) -> TaskFreezeRecord?,
                            checkedOut: Set<URL>, folderListing: (URL) -> [String]) -> TrashPlan {
        var items: [TrashItem] = [], blocked: [(URL, TrashBlocker)] = []
        for photo in photos {
            if let holder = frozenBy(photo) {
                blocked.append((photo, .frozen(packageName: holder.packageName)))
            } else if marks[CullKey.of(photo)] != .reject {
                blocked.append((photo, .notRejected))
            } else if checkedOut.contains(photo) {
                blocked.append((photo, .checkedOut))
            } else {
                let folder = photo.deletingLastPathComponent()
                let sidecars = sidecarNames(for: photo.lastPathComponent, in: folderListing(folder)).map { folder.appendingPathComponent($0) }
                items.append(TrashItem(photo: photo, sidecars: sidecars))
            }
        }
        return TrashPlan(items: items, blocked: blocked)
    }

    /// Same stem, extension `xmp` in any case. `DSC0001.ARW.xmp` (some tools) counts too.
    public static func sidecarNames(for photoName: String, in names: [String]) -> [String] {
        let stem = (photoName as NSString).deletingPathExtension.lowercased()
        let full = photoName.lowercased()
        return names.filter { name in
            guard (name as NSString).pathExtension.lowercased() == "xmp" else { return false }
            let base = (name as NSString).deletingPathExtension.lowercased()
            return base == stem || base == full
        }.sorted()
    }
}

/// Moves one file to the system Trash and returns where it ended up.
public protocol Trashing: Sendable {
    func trash(_ url: URL) throws -> URL
}

/// `FileManager.trashItem`: recoverable from the Trash (Finder's "Put Back" knows the origin).
public struct SystemTrash: Trashing {
    public init() {}
    public func trash(_ url: URL) throws -> URL {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return (resulting as URL?) ?? url
    }
}

public struct TrashedFile: Codable, Equatable, Sendable {
    public let original: URL
    public let trashed: URL
}

public struct TrashReport: Equatable, Sendable {
    /// Photos whose files are all in the Trash now.
    public let movedPhotos: [URL]
    public let files: [TrashedFile]
    /// Photos left in place because a file could not be moved (their moved files were put back).
    public let failed: [(photo: URL, message: String)]

    public static func == (lhs: TrashReport, rhs: TrashReport) -> Bool {
        lhs.movedPhotos == rhs.movedPhotos && lhs.files == rhs.files
            && lhs.failed.map(\.photo) == rhs.failed.map(\.photo) && lhs.failed.map(\.message) == rhs.failed.map(\.message)
    }
}

public protocol RejectTrashing: Sendable {
    func execute(_ plan: TrashPlan) -> TrashReport
    /// Moves trashed files back where they were. Never overwrites a file that is there now.
    func restore(_ files: [TrashedFile]) -> [TrashedFile]
}

/// Executes a confirmed plan. Per photo all-or-nothing: if a sidecar cannot be moved, the
/// photo's files already in the Trash are moved back.
public struct RejectTrashService: RejectTrashing {
    private let trasher: Trashing

    public init(trasher: Trashing = SystemTrash()) {
        self.trasher = trasher
    }

    public func execute(_ plan: TrashPlan) -> TrashReport {
        var moved: [URL] = [], files: [TrashedFile] = [], failed: [(URL, String)] = []
        for item in plan.items {
            var done: [TrashedFile] = []
            do {
                for file in item.files where FileManager.default.fileExists(atPath: file.path) || file == item.photo {
                    done.append(TrashedFile(original: file, trashed: try trasher.trash(file)))
                }
                moved.append(item.photo)
                files += done
            } catch {
                _ = restore(done)
                failed.append((item.photo, error.localizedDescription))
            }
        }
        return TrashReport(movedPhotos: moved, files: files, failed: failed)
    }

    public func restore(_ files: [TrashedFile]) -> [TrashedFile] {
        let fileManager = FileManager.default
        return files.filter { file in
            guard !fileManager.fileExists(atPath: file.original.path), fileManager.fileExists(atPath: file.trashed.path) else { return false }
            return (try? fileManager.moveItem(at: file.trashed, to: file.original)) != nil
        }
    }
}

extension StackSet {
    /// Drops photos from their stacks; stacks left empty disappear.
    public func removing(_ photos: Set<URL>) -> StackSet {
        var copy = self
        copy.removeMembers(photos)
        return copy
    }
}

extension ImportResult {
    /// The same result without `photos` (days and groups left empty disappear).
    public func removing(_ photos: Set<URL>) -> ImportResult {
        let days = days.compactMap { day -> ImportedDay? in
            let groups = day.groups.compactMap { group -> SimilarGroup? in
                let kept = group.photos.filter { !photos.contains($0) }
                return kept.isEmpty ? nil : SimilarGroup(id: group.id, photos: kept, label: group.label)
            }
            return groups.isEmpty ? nil : ImportedDay(dayKey: day.dayKey, groups: groups)
        }
        return ImportResult(days: days, analyses: analyses.filter { !photos.contains($0.key) })
    }
}
