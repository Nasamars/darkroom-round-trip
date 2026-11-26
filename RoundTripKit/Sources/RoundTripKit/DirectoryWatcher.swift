import CoreServices
import Foundation

/// Pure helpers to relate FSEvents paths to session directories.
///
/// FSEvents reports real paths (`/private/var/...`), while URLs from
/// `FileManager.temporaryDirectory` look like `/var/...`; both forms are accepted.
public enum ChangeSignal {
    /// True when `path` is `directory` itself or lies inside it (component-wise, so
    /// `/a/session2` does not match `/a/session`).
    public static func matches(_ path: String, directory: URL) -> Bool {
        let target = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
        return candidateComponents(directory).contains { folder in
            target.count >= folder.count && Array(target.prefix(folder.count)) == folder
        }
    }

    public static func anyMatches(_ paths: [String], directory: URL) -> Bool {
        paths.contains { matches($0, directory: directory) }
    }

    private static func candidateComponents(_ directory: URL) -> [[String]] {
        let standardized = directory.standardizedFileURL
        let resolved = standardized.resolvingSymlinksInPath().standardizedFileURL
        var forms = [standardized.pathComponents, resolved.pathComponents]
        // `/var`, `/tmp`, `/etc` are symlinks into `/private`; cover a directory that does not exist yet.
        if standardized.pathComponents.count > 1, ["var", "tmp", "etc"].contains(standardized.pathComponents[1]) {
            forms.append(["/", "private"] + standardized.pathComponents.dropFirst())
        }
        return forms
    }
}

public enum DirectoryWatcherError: LocalizedError, Equatable {
    case cannotCreateStream
    case cannotStartStream

    public var errorDescription: String? {
        switch self {
        case .cannotCreateStream: "Cannot create the file system event stream."
        case .cannotStartStream: "Cannot start the file system event stream."
        }
    }
}

/// File-level FSEvents over one or more directories. **Signal only**: it reports that
/// something under a directory changed, never whether an edit is finished. Callers
/// sample fingerprints and let `ReclaimEvaluator` decide.
///
/// One stream, scheduled on a private serial queue. The C callback only forwards the
/// changed paths into `events`. `stop()` (also called on deinit) invalidates the stream
/// and finishes `events`; no batches are delivered after it returns.
public final class DirectoryWatcher: @unchecked Sendable {
    public let directories: [URL]
    public let latency: TimeInterval
    /// Batches of changed paths (real paths, as reported by FSEvents).
    public let events: AsyncStream<[String]>

    private let continuation: AsyncStream<[String]>.Continuation
    private let queue = DispatchQueue(label: "RoundTripKit.DirectoryWatcher")
    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private var relay: Unmanaged<WatcherRelay>?

    public init(directories: [URL], latency: TimeInterval = 0.1) {
        self.directories = directories.map(\.standardizedFileURL)
        self.latency = latency
        (events, continuation) = AsyncStream.makeStream(of: [String].self, bufferingPolicy: .bufferingNewest(256))
    }

    deinit { stop() }

    public var isRunning: Bool { lock.withLock { stream != nil } }

    public func start() throws {
        try lock.withLock {
            guard stream == nil else { return }
            let relay = Unmanaged.passRetained(WatcherRelay(continuation: continuation))
            var context = FSEventStreamContext(
                version: 0, info: relay.toOpaque(), retain: nil, release: nil, copyDescription: nil
            )
            let flags = FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes
            )
            guard let created = FSEventStreamCreate(
                kCFAllocatorDefault, watcherCallback, &context,
                directories.map(\.path) as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags
            ) else {
                relay.release()
                throw DirectoryWatcherError.cannotCreateStream
            }
            FSEventStreamSetDispatchQueue(created, queue)
            guard FSEventStreamStart(created) else {
                FSEventStreamInvalidate(created)
                FSEventStreamRelease(created)
                relay.release()
                throw DirectoryWatcherError.cannotStartStream
            }
            stream = created
            self.relay = relay
        }
    }

    public func stop() {
        let (current, currentRelay) = lock.withLock { () -> (FSEventStreamRef?, Unmanaged<WatcherRelay>?) in
            defer { stream = nil; relay = nil }
            return (stream, relay)
        }
        if let current {
            FSEventStreamStop(current)
            FSEventStreamInvalidate(current)
            FSEventStreamRelease(current)
        }
        if let currentRelay {
            currentRelay.takeUnretainedValue().close()
            // Release after any callback already queued on the serial queue has run.
            queue.async { currentRelay.release() }
        }
        continuation.finish()
    }
}

/// Context object for the C callback; closing it drops late events.
private final class WatcherRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<[String]>.Continuation?

    init(continuation: AsyncStream<[String]>.Continuation) { self.continuation = continuation }

    func yield(_ paths: [String]) { lock.withLock { _ = continuation?.yield(paths) } }
    func close() { lock.withLock { continuation = nil } }
}

private let watcherCallback: FSEventStreamCallback = { _, info, _, paths, _, _ in
    guard let info else { return }
    let relay = Unmanaged<WatcherRelay>.fromOpaque(info).takeUnretainedValue()
    let changed = (Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String]) ?? []
    if !changed.isEmpty { relay.yield(changed) }
}
