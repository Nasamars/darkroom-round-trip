import Foundation

/// The photos a task is built from: the open folder, narrowed to one capture day when a
/// day is chosen. Scene and mark filters only change the view, not the scope.
public struct TaskScope: Codable, Hashable, Sendable {
    public let folderPath: String
    public let day: String?

    public init(folderPath: String, day: String?) {
        self.folderPath = folderPath
        self.day = day
    }
}

/// One unmet condition for creating a task. All unmet ones are reported together.
public enum TaskBuildBlocker: Equatable, Sendable {
    /// No photo in the scope.
    case emptyScope
    /// Photos without a decision (not keep, alternate or reject).
    case undecided(count: Int)
    /// Not one photo is kept.
    case noKeep
    /// Photos already in a frozen task. Changing them needs a revision of that task.
    case frozen(packageName: String, count: Int)
    /// The freeze records could not be read, so it is unknown what is frozen.
    case freezeRecordsUnreadable
}

/// What the user confirms before choosing where the task goes (design review item 4): the
/// scope is said out loud, because the day filter decides it.
public struct TaskBuildConfirmation: Equatable, Sendable {
    public let scope: TaskScope
    public let scopeCount: Int
    public let keepCount: Int
    /// Revision number when a revision is being created; `nil` for a new task.
    public let revision: Int?
}

public struct TaskBuildCheck: Equatable, Sendable {
    public let scopeCount: Int
    public let keep: Int
    public let alternate: Int
    public let reject: Int
    public let undecided: Int
    public let blockers: [TaskBuildBlocker]
    public var canBuild: Bool { blockers.isEmpty }
}

/// Written when a task is created; locks the marks of every photo in its scope.
public struct TaskFreezeRecord: Codable, Equatable, Sendable {
    public let taskID: String
    public let seriesID: String
    public let revision: Int
    public let packageName: String
    /// Where the task was created (informational; tasks can be moved).
    public let taskRoot: String
    public let frozenAt: Date
    public let scope: TaskScope
    /// Every photo of the scope with its decision at creation (`CullKey` → mark).
    public let marks: [String: CullMark]
    /// Style, ticks and notes of those photos (restored when a revision is cancelled);
    /// kept up to date when requirements are changed after freezing.
    public var requirements: [String: PhotoRequirement]

    public init(taskID: String, seriesID: String, revision: Int, packageName: String, taskRoot: String,
                frozenAt: Date, scope: TaskScope, marks: [String: CullMark], requirements: [String: PhotoRequirement] = [:]) {
        self.taskID = taskID
        self.seriesID = seriesID
        self.revision = revision
        self.packageName = packageName
        self.taskRoot = taskRoot
        self.frozenAt = frozenAt
        self.scope = scope
        self.marks = marks
        self.requirements = requirements
    }

    public var link: TaskFile.Link { TaskFile.Link(taskID: taskID, revision: revision, packageName: packageName) }
}

/// Freeze and build-condition rules. Pure.
public enum TaskFreezeRules {
    /// The newest record that froze `key`. Only kept photos are frozen (the task's list);
    /// alternates and rejects of the scope stay free, so rejects can go to the Trash without a
    /// revision. Records of the series being revised do not lock.
    public static func lock(for key: String, records: [TaskFreezeRecord], revising seriesID: String?) -> TaskFreezeRecord? {
        records.filter { $0.seriesID != seriesID && $0.marks[key] == .keep }
            .max { ($0.frozenAt, $0.revision) < ($1.frozenAt, $1.revision) }
    }

    /// The task folder is the truth: opening a frozen task (re)registers it here, so a lost or
    /// fresh app-data folder, another Mac, or a moved task gets its freeze back. A known task
    /// only has its location updated; its stored marks and requirements are kept.
    public static func registering(_ task: TaskFile, root: URL, into records: [TaskFreezeRecord]) -> [TaskFreezeRecord] {
        guard task.frozen else { return records }
        var updated = records
        if let index = updated.firstIndex(where: { $0.taskID == task.taskID }) {
            let old = updated[index]
            guard old.taskRoot != root.path else { return records }
            updated[index] = TaskFreezeRecord(taskID: old.taskID, seriesID: old.seriesID, revision: old.revision,
                                              packageName: old.packageName, taskRoot: root.path, frozenAt: old.frozenAt,
                                              scope: old.scope, marks: old.marks, requirements: old.requirements)
            return updated
        }
        let folder = task.photos.first.map { URL(fileURLWithPath: $0.originalPath).deletingLastPathComponent().path } ?? ""
        updated.append(TaskFreezeRecord(
            taskID: task.taskID, seriesID: task.seriesID, revision: task.revision, packageName: task.packageName,
            taskRoot: root.path, frozenAt: task.createdAt, scope: task.scope ?? TaskScope(folderPath: folder, day: nil),
            marks: Dictionary(task.photos.map { ($0.persistencePath, CullMark.keep) }) { first, _ in first }
        ))
        return updated
    }

    /// The newest record of a series (the one a revision starts from).
    public static func latest(series seriesID: String, records: [TaskFreezeRecord]) -> TaskFreezeRecord? {
        records.filter { $0.seriesID == seriesID }.max { $0.revision < $1.revision }
    }

    public static func nextRevision(series seriesID: String, records: [TaskFreezeRecord]) -> Int {
        (records.filter { $0.seriesID == seriesID }.map(\.revision).max() ?? 0) + 1
    }

    /// Conditions for creating a task from `scopeKeys`.
    public static func check(scopeKeys: [String], marks: [String: CullMark], records: [TaskFreezeRecord],
                             revising seriesID: String?, recordsReadable: Bool = true) -> TaskBuildCheck {
        let decided = scopeKeys.map { marks[$0] }
        let keep = decided.filter { $0 == .keep }.count
        let alternate = decided.filter { $0 == .alternate }.count
        let reject = decided.filter { $0 == .reject }.count
        let undecided = decided.filter { $0 == nil }.count
        var blockers: [TaskBuildBlocker] = []
        if !recordsReadable { blockers.append(.freezeRecordsUnreadable) }
        if scopeKeys.isEmpty {
            blockers.append(.emptyScope)
        } else {
            if undecided > 0 { blockers.append(.undecided(count: undecided)) }
            if keep == 0 { blockers.append(.noKeep) }
        }
        let holders = scopeKeys.compactMap { lock(for: $0, records: records, revising: seriesID) }
        for record in Dictionary(grouping: holders, by: \.taskID).values.compactMap(\.first).sorted(by: { $0.frozenAt < $1.frozenAt }) {
            blockers.append(.frozen(packageName: record.packageName, count: holders.filter { $0.taskID == record.taskID }.count))
        }
        return TaskBuildCheck(scopeCount: scopeKeys.count, keep: keep, alternate: alternate, reject: reject,
                              undecided: undecided, blockers: blockers)
    }
}

// MARK: - Stores in the app's storage

public enum TaskStateFileError: LocalizedError, Equatable {
    case damaged(backupPath: String)
    case newerSchema(found: Int)

    public var errorDescription: String? {
        switch self {
        case let .damaged(backupPath): "The file is damaged; a copy was saved as \(backupPath). It is not overwritten."
        case let .newerSchema(found): "The file was written by a newer version (schema \(found))."
        }
    }
}

private struct TaskStateSchemaProbe: Decodable { let schemaVersion: Int }

/// A small versioned JSON file: atomic writes; a damaged file is copied aside and refused.
struct TaskStateFile<Payload: Codable>: Sendable where Payload: Sendable {
    private struct File: Codable { var schemaVersion: Int; var payload: Payload }
    let fileURL: URL
    let schemaVersion: Int
    let clock: @Sendable () -> Date

    func load() throws -> Payload? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let version = try decoder.decode(TaskStateSchemaProbe.self, from: data).schemaVersion
            guard version <= schemaVersion else { throw TaskStateFileError.newerSchema(found: version) }
            return try decoder.decode(File.self, from: data).payload
        } catch let error as TaskStateFileError {
            throw error
        } catch {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let stem = fileURL.deletingPathExtension().lastPathComponent
            var backup = fileURL.deletingLastPathComponent().appendingPathComponent("\(stem).corrupt-\(formatter.string(from: clock())).json")
            var counter = 2
            while FileManager.default.fileExists(atPath: backup.path) {
                backup = fileURL.deletingLastPathComponent().appendingPathComponent("\(stem).corrupt-\(formatter.string(from: clock()))-\(counter).json")
                counter += 1
            }
            try FileManager.default.copyItem(at: fileURL, to: backup)
            throw TaskStateFileError.damaged(backupPath: backup.path)
        }
    }

    func save(_ payload: Payload) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(File(schemaVersion: schemaVersion, payload: payload)).write(to: fileURL, options: .atomic)
    }
}

/// Freeze records plus the revision being edited, so a relaunch keeps the draft open.
public struct TaskFreezeState: Codable, Equatable, Sendable {
    public var records: [TaskFreezeRecord]
    public var revisingSeriesID: String?

    public init(records: [TaskFreezeRecord] = [], revisingSeriesID: String? = nil) {
        self.records = records
        self.revisingSeriesID = revisingSeriesID
    }
}

public protocol TaskFreezeStoring: Sendable {
    func load() throws -> TaskFreezeState
    func save(_ state: TaskFreezeState) throws
}

/// `<app root>/Culling/task-freezes.json`
public struct TaskFreezeStore: TaskFreezeStoring {
    public static let fileName = "task-freezes.json"
    public let fileURL: URL
    private let clock: @Sendable () -> Date

    public init(appRoot: URL, clock: @escaping @Sendable () -> Date = { Date() }) {
        fileURL = appRoot.appendingPathComponent(CullStore.folderName, isDirectory: true).appendingPathComponent(Self.fileName)
        self.clock = clock
    }

    private var file: TaskStateFile<TaskFreezeState> { TaskStateFile(fileURL: fileURL, schemaVersion: 1, clock: clock) }
    public func load() throws -> TaskFreezeState { try file.load() ?? TaskFreezeState() }
    public func save(_ state: TaskFreezeState) throws { try file.save(state) }
}

public protocol AutoAlternateStoring: Sendable {
    func load() throws -> Set<String>
    func save(_ keys: Set<String>) throws
}

/// `<app root>/Culling/auto-alternates.json`: alternates set automatically in a stack and not
/// looked at yet (design review item 6). `marks.json` is unchanged; this is a side list.
public struct AutoAlternateStore: AutoAlternateStoring {
    public static let fileName = "auto-alternates.json"
    public let fileURL: URL
    private let clock: @Sendable () -> Date

    public init(appRoot: URL, clock: @escaping @Sendable () -> Date = { Date() }) {
        fileURL = appRoot.appendingPathComponent(CullStore.folderName, isDirectory: true).appendingPathComponent(Self.fileName)
        self.clock = clock
    }

    private var file: TaskStateFile<[String]> { TaskStateFile(fileURL: fileURL, schemaVersion: 1, clock: clock) }
    public func load() throws -> Set<String> { Set(try file.load() ?? []) }
    public func save(_ keys: Set<String>) throws { try file.save(keys.sorted()) }
}

/// The user's choices for one photo's requirement. Everything left `nil` follows the rules.
public struct PhotoRequirement: Codable, Equatable, Sendable {
    /// Manual style; `nil` = by category (`RequirementSuggestionRules.defaultStyle`).
    public var style: LookStyle?
    public var note: String?
    /// Ticks the user changed, by suggestion kind; absent kinds use their default.
    public var checks: [String: Bool]

    public init(style: LookStyle? = nil, note: String? = nil, checks: [String: Bool] = [:]) {
        self.style = style
        self.note = note
        self.checks = checks
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        style = try container.decodeIfPresent(LookStyle.self, forKey: .style)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        checks = try container.decodeIfPresent([String: Bool].self, forKey: .checks) ?? [:]
    }

    public func isChecked(_ suggestion: RequirementSuggestion) -> Bool {
        checks[suggestion.id] ?? suggestion.isCheckedByDefault
    }

    public var isEmpty: Bool { style == nil && (note ?? "").isEmpty && checks.isEmpty }
}

public protocol PhotoRequirementStoring: Sendable {
    func load() throws -> [String: PhotoRequirement]
    func save(_ requirements: [String: PhotoRequirement]) throws
}

/// `<app root>/Culling/requirements.json`, keyed like the marks (`CullKey`).
public struct PhotoRequirementStore: PhotoRequirementStoring {
    public static let fileName = "requirements.json"
    public let fileURL: URL
    private let clock: @Sendable () -> Date

    public init(appRoot: URL, clock: @escaping @Sendable () -> Date = { Date() }) {
        fileURL = appRoot.appendingPathComponent(CullStore.folderName, isDirectory: true).appendingPathComponent(Self.fileName)
        self.clock = clock
    }

    private var file: TaskStateFile<[String: PhotoRequirement]> { TaskStateFile(fileURL: fileURL, schemaVersion: 1, clock: clock) }
    public func load() throws -> [String: PhotoRequirement] { try file.load() ?? [:] }
    public func save(_ requirements: [String: PhotoRequirement]) throws { try file.save(requirements) }
}
