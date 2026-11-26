# Design Document — RoundTripKit

## Overview

RoundTripKit implements the external-editor round trip as a host-independent Swift package. It is consumed by the standalone app shell of form B (working name *Darkroom Round-Trip*), which lives in the same repository but is specified separately. The design follows `KIRO_PLAN.md` with all corrections from `KIRO_REVIEW.md`, the stability review (manifest inside the session directory, disk is the source of truth, atomic export) and the two-pass review (export guardrails), adapted to form B:

- No dependency on the old photo-culling app; nothing is copied from it.
- No "task" concept, so task-related export rules are dropped.
- The session key is the source path plus a bookmark, so moved or trashed originals are recognized.
- The package owns the session index because the shell has no photo list of its own.

## Architecture

```text
┌──────────────────────── App shell (separate spec) ────────────────────────┐
│ window · drop zone · session sidebar · menu (⌘E) · notes field · icon     │
└───────────────▲───────────────────────────────▲───────────────────────────┘
                │ SwiftUI views                 │ @MainActor API
┌───────────────┴─────────── RoundTripKit (library target, UI) ─────────────┐
│ RoundTripCoordinator (ObservableObject)   ComparisonView + ComparisonGeometry│
│ SessionStatusLine                         ComparisonImageLoader            │
└───────────────▲───────────────────────────────────────────────────────────┘
                │ value types, async functions, no SwiftUI
┌───────────────┴─────────── RoundTripCore (library target, no UI) ─────────┐
│ Models · EditorCatalog · SessionStore · WorkingCopyRenderer · Fingerprinter│
│ ChangeEvaluator (pure) · DirectoryWatcher (FSEvents) · ExportService       │
│ ExportDestinationPolicy (pure) · Reconciler                                │
└───────────────────────────────────────────────────────────────────────────┘
        system frameworks only: Foundation, CoreServices, ImageIO,
        CoreImage, CryptoKit, UniformTypeIdentifiers, AppKit (UI target)
```

### Repository and package layout

```text
RoundTripKit/
├── Package.swift            // tools 6.x, platforms .macOS(.v14), defaultLocalization "en"
├── Sources/
│   ├── RoundTripCore/       // A1–A5, A10, B1 logic
│   ├── RoundTripKit/        // A6 coordinator, A8 views, Resources/Localizable.xcstrings
│   └── DarkroomRoundTrip/   // app shell executable (separate spec, not in this spec)
├── Tests/
│   ├── RoundTripCoreTests/
│   └── RoundTripKitTests/
├── scripts/                 // baseline.sh, build-app.sh, smoke-test.sh (added with the package)
└── .kiro/
```

**Language mode**: Swift 6 language mode (strict concurrency) for all new targets. Rationale: data-race checking catches FSEvents and actor mistakes at compile time, and the package has no legacy code. Fallback, if the C callback bridging cannot be made warning-free in time: set `swiftLanguageModes: [.v5]` for `RoundTripCore` only and record the decision in this document.

## Components and Interfaces

Signatures are indicative; names may be refined during implementation, but the boundaries are fixed.

### Models (A1, A2)

```swift
public struct ExternalEditor: Identifiable, Codable, Hashable, Sendable {
    public let id: String                    // "preview", "gimp", …, "custom:<path>"
    public let title: String
    public let bundleIdentifiers: [String]   // tried in order
    public let appNamePrefixes: [String]     // /Applications fallback
    public let saveHint: String              // localized key
}

public enum WorkingCopyPlan: Codable, Equatable, Sendable {
    case byteCopy(fileExtension: String)
    case renderTIFF(bitsPerChannel: Int)     // RAW → 16, HEIC → 8 or 16
}

public struct FileFingerprint: Codable, Equatable, Sendable {
    public let exists: Bool
    public let inode: UInt64?
    public let size: Int64?
    public let modifiedAt: Date?
    public var sha256: String?
}

public struct RoundTripSession: Codable, Identifiable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public let schemaVersion: Int
    public let id: String                    // "20261112-143005_a1b2c3d4"
    public let sessionKey: String            // standardized source path
    public let sourceBookmark: Data?
    public let sourceFingerprint: FileFingerprint
    public let plan: WorkingCopyPlan
    public let workingCopyName: String       // relative to session directory
    public let editorID: String
    public let createdAt: Date
    public var lastAccepted: FileFingerprint // includes lastAcceptedHash
    public var editRevision: Int
    public var lastChangeAt: Date?
    public var lastSourceCheckAt: Date?
    public var extraFiles: [String]
    public var pendingExport: String?        // absolute temp path
    public var historyRebuilt: Bool
    public var isClosed: Bool
}

public enum SessionStatus: Equatable, Sendable {
    case rendering(progress: Double)
    case awaitingSave
    case writing
    case modified(revision: Int)
    case savedAsOtherFile([String])
    case workingCopyMissing
    case readOnlyNewerSchema
}

public enum SourceStatus: Equatable, Sendable {
    case unchanged(checkedAt: Date)
    case changed                              // prominent alarm
    case movedToTrash
    case moved(to: URL, unchanged: Bool)
    case notFound
}
```

### EditorCatalog (A1)

```swift
public struct EditorCatalog: Sendable {
    public typealias Resolver = @Sendable (String) -> URL?      // bundle ID → app URL
    public init(resolver: Resolver = .workspace, applicationsDirectory: URL = …, defaults: UserDefaults = .standard)
    public func editors() -> [(editor: ExternalEditor, appURL: URL?)]
    public func setCustomEditor(_ appURL: URL)
    public var lastEditorID: String { get set }                 // default "preview"
}
```

Candidate bundle IDs are seeded from `KIRO_PLAN` §2.3 and confirmed during manual testing (A13). IDs not yet confirmed carry a "not verified" flag that the shell may show.

### SessionStore (A2, B1)

Owns the on-disk layout and is the only component that writes inside the RoundTrip root.

```swift
public struct SessionStore: Sendable {
    public init(root: URL, copier: Copier = .clone, renderer: WorkingCopyRenderer = .init(),
                clock: @Sendable () -> Date = Date.init, suffix: @Sendable () -> String = randomHex8)
    public func createSession(source: URL, editorID: String, notes: String?,
                              progress: @Sendable (Double) -> Void) async throws -> RoundTripSession
    public func sessionDirectory(for session: RoundTripSession) -> URL
    public func workingCopyURL(for session: RoundTripSession) -> URL
    public func save(_ session: RoundTripSession) throws                // atomic, refuses newer schema
    public func listSessions() async -> [SessionIndexEntry]
    public func sessions(forKey key: String) async -> [RoundTripSession]
}
```

On-disk layout (Requirement 2.1, 9.1):

```text
<root>/<stem>-<hash12>/
├── .building_<id>/                 // only while creating; swept at launch
└── <id>/
    ├── .roundtrip-session.json     // manifest, hidden, atomic writes
    ├── notes.txt                   // optional, written before baseline
    └── <stem>_edit.<ext>           // working copy
```

`Copier.clone` uses `FileManager.copyItem` (APFS clone), then sets permissions to `0644` and clears the immutable flag. It does not use `cp -p`, so permissions and flags are never inherited from the source.

### WorkingCopyRenderer (A3)

- `plan(for: URL) -> WorkingCopyPlan`: a pure function of the extension and, for HEIC, the source bit depth.
- `render(source:to:plan:progress:) async throws`: RAW via `CIRAWFilter` with default settings; HEIC via `CGImageSource` → `CIImage`. Both apply orientation to pixels, then write TIFF with `CGImageDestination` (LZW compression, ICC profile Display P3) to the staging directory.
- `estimatedBytes(for:) -> Int64` (width × height × channels × bytes) feeds the disk-space check (free space must be ≥ 2 × estimate).
- `renderOriginal(source:) async -> CGImage` is the same pipeline without writing, used by the comparison view.

### Fingerprinter

`fingerprint(url:, includeHash: Bool) async -> FileFingerprint` uses `lstat` and, when requested, streams the file through SHA-256 from CryptoKit in 1 MB chunks. It always runs off the main actor.

### ChangeEvaluator (A4, pure)

```swift
public struct DirectorySample: Equatable, Sendable { let workingCopy: FileFingerprint; let files: Set<String>; let takenAt: Date }
public struct EvaluatorState: Equatable, Sendable { var lastAccepted: FileFingerprint; var pending: DirectorySample?; var missingSince: Date?; var revision: Int; var extraFiles: [String] }
public enum EvaluatorAction: Equatable, Sendable { case none, resampleAfter(TimeInterval), needsHash, accept(revision: Int), reportMissing, reportExtraFiles([String]) }

public enum ChangeEvaluator {
    public static func evaluate(_ sample: DirectorySample, hash: String?, decodable: Bool?,
                                state: EvaluatorState, rules: IgnoreRules) -> (EvaluatorState, EvaluatorAction)
}
```

The decision table follows `KIRO_PLAN` §4.2 and Requirement 5:

- metadata unchanged → `none`;
- metadata changed with no pending sample → store it as pending, `resampleAfter(0.5)`;
- pending equals current → `needsHash`;
- hash equal to `lastAccepted.sha256` → `none`, and adopt the new metadata;
- hash new and decodable → `accept(revision + 1)`;
- missing → start the 2 s grace period, then `reportMissing`.

Idempotency comes from comparing against `lastAccepted.sha256`, which is persisted in the manifest (Requirement 9.2).

### DirectoryWatcher (A5)

- A single `FSEventStream` over the root with `kFSEventStreamCreateFlagFileEvents | NoDefer | UseCFTypes` and 0.3 s latency, scheduled on a private serial `DispatchQueue`.
- The callback only maps event paths to session IDs (by path prefix) and yields them into an `AsyncStream<Set<String>>`. It passes context through `Unmanaged` and keeps mutable state confined to the private queue. The class is `final` and marked `@unchecked Sendable`, with a comment explaining why the confinement makes this safe.
- `start()`, `stop()`, and `deinit` invalidate and release the stream.

### RoundTripCoordinator (A6, `@MainActor ObservableObject`)

- `@Published private(set) var sessions: [String: SessionViewState]`, keyed by session ID. A session's view state holds `RoundTripSession`, `SessionStatus`, `SourceStatus` and an `isBusy` flag.
- `startRoundTrip(source:editor:notes:newSession:)` either reuses the open session or creates a new one through `SessionStore`, then calls `NSWorkspace.open([workingCopy], withApplicationAt:configuration:)`.
- `recheck(sessionID:)`, `recheckAll()` and `close(sessionID:)` cover manual re-checks and closing (closing never deletes files).
- Event pipeline: watcher stream → per-session debounce → background `Task` (sample, `ChangeEvaluator`, hash, decode check, source check) → write the manifest through `SessionStore.save` → `await MainActor.run` to publish.
- Observes `NSApplication.didBecomeActiveNotification` and calls `recheckAll()`.
- Reads `-RoundTripRoot` from `UserDefaults.standard` (argument domain) at init; otherwise uses `Application Support/<appFolder>/RoundTrip`.
- On init it runs `Reconciler` before starting the watcher.

### ComparisonView (A8)

- `ComparisonView(session:coordinator:)` provides a segmented picker for side by side / slider, a "hold to see original" button (`onLongPressGesture(minimumDuration: 0, pressing:)`), `.focusable()` with `.defaultFocus`, `.onKeyPress(.space, phases: [.down, .up])`, and ←/→ steps.
- `ComparisonGeometry` (pure): `fittedRect(imageSize:in:)`, `fraction(at:in:)` (clamped), `aspectMismatch(_:_:tolerance:)` (default tolerance 0.01).
- `ComparisonImageLoader` decodes both sides off the main thread with `CGImageSourceCreateThumbnailAtIndex` (`FromImageAlways`, `WithTransform`, max 2560 px); rendered sources use `renderOriginal`. It reloads the edited side when `editRevision` changes.

### ExportService and ExportDestinationPolicy (A10)

```swift
public struct ProtectedLocations: Sendable { public let paths: Set<String>; public let directories: Set<String> }
public enum ExportRejection: Error, Equatable { case isSource, insideSourceDirectory, insideRoundTripRoot }
public enum ExportDestinationPolicy {
    public static func validate(destination: URL, protected: ProtectedLocations) -> Result<Void, ExportRejection>
}
```

`ProtectedLocations` for a session is built from: the session key path, the bookmark-resolved path (if any), the parent directories of both, and the RoundTrip root. All paths are standardized with symlinks resolved before comparison.

The export flow: record `pendingExport` → copy to `.<name>.rtk-partial` → hash both → `moveItem`, or `replaceItemAt` after the user confirmed replacement → clear `pendingExport`. Any failure removes the partial file and keeps the manifest consistent.

### Reconciler (B1)

Runs once at coordinator init, off the main thread:

1. Delete every `.building_*` directory under the root.
2. For each session directory, decode the manifest:
   - corrupt → rename it to `.corrupt-<ts>` and rebuild a minimal session (`historyRebuilt = true`);
   - newer schema → mark the session read-only.
3. Remove the recorded `pendingExport` files and clear the field.
4. Sample each open session once through the normal pipeline. This catches saves made while the app was closed, without double counting.

## Data Models

- The manifest is JSON written with `.prettyPrinted, .sortedKeys` and `Data.write(options: .atomic)`. Unknown future fields are ignored on decode; a newer `schemaVersion` blocks writes.
- `UserDefaults` keys under the package's domain: `RoundTrip.lastEditorID`, `RoundTrip.customEditorPath`. No other persistent state.

## Error Handling

| Situation | Behaviour |
|---|---|
| Copy or render fails | Staging directory removed; error surfaced; no session published |
| Disk space insufficient | Refuse before rendering; show the required size |
| Editor cannot be launched | Session stays published; status "awaiting save"; error shown; user can pick another editor |
| Manifest write fails | Keep the in-memory state; retry on the next event; the state can be rebuilt from disk anyway |
| Source changed | `SourceStatus.changed`, prominent; no automatic action |
| Export rejected | Explain which rule applies; nothing is written |
| Export hash mismatch | Partial file removed; error shown; nothing renamed |

## Testing Strategy

- **Baseline first** for every task (steering). Day-1 baseline: the empty package with one placeholder test per target, built with `-warnings-as-errors`.
- **Unit tests**, all in temporary roots, with an injected clock, suffix, copier, renderer and resolver:
  - Catalog: about 3 tests.
  - SessionStore: paths, staging, no overwrite, permissions, source directory unchanged, stem sanitising, plan mapping, index; about 11 tests.
  - ChangeEvaluator: table-driven, about 9 tests.
  - ExportDestinationPolicy and ExportService: about 6 tests.
  - Reconciler and recovery: about 7 tests.
  - ComparisonGeometry: about 3 tests.
  - SourceStatus: unchanged, changed, trash, moved, not found; about 5 tests.
- **Property-based tests** for `ChangeEvaluator` and `ComparisonGeometry.fraction`. They use an in-house SplitMix64 generator with a fixed seed list, about 200 cases each, and print the seed on failure.
- **Integration tests** for the watcher (atomic replace, in-place write, stop). They have generous timeouts and can be skipped with `RTK_SKIP_FSEVENTS=1` (cut step 3).
- **Manual tests and drills** (A13, B3) are recorded outside this spec, in `RECOVERY_DRILL.md` and the shell's acceptance notes.
- Target: about 45 package tests, plus the shell's own tests.
