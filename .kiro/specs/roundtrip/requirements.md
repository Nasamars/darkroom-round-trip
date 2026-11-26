# Requirements Document — RoundTripKit

## Introduction

RoundTripKit is a Swift package for macOS 14+ that lets a photographer send a photo to a locally installed image editor, edit an **isolated working copy**, have the save detected automatically, and compare the original against the edited result. The original file is always read-only.

**Submission form: B** (decided by the author). RoundTripKit is created from scratch during the Kiroween 2026 Submission Period with Kiro and is consumed by a new standalone macOS app (working name *Darkroom Round-Trip*, final name pending). No code is reused from the author's earlier photo-culling app; system frameworks are allowed.

Scope source: `KIRO_PLAN.md` + `KIRO_REVIEW.md` (final scope), bounded by `FINAL_PLAN.md` §2–§3. The package covers items **A1–A6, A8, A10, B1, B2**:

| ID | Package capability |
|---|---|
| A1 | Models + editor catalog (incl. custom editor) |
| A2 | Working-copy service: paths, naming, staging, copy, permissions, fingerprints, manifest, session index |
| A3 | Rendering RAW/HEIC → TIFF (orientation, ICC, LZW, progress, disk check) |
| A4 | Change evaluator (pure function) |
| A5 | FSEvents directory watcher |
| A6 | Coordinator core (launch editor, route events, re-check on app activation, last editor) |
| A8 | Comparison view (side by side, slider, hold-to-see-original) |
| A10 | Guarded atomic export |
| B1 | Startup reconciliation, corrupt/newer manifest handling, idempotent revisions |
| B2 | Injectable root (`-RoundTripRoot`) + recovery unit tests |

**Outside the package** (specified separately for the app shell, listed here only as integration contracts): app entry, window, drop zone and open panel, session sidebar, empty state, menu commands incl. ⌘E (A7, A11), session note field (A9 content), app icon and `Info.plist`, manual editor testing (A13), recovery drills (B3), documentation and submission (D1–D6).

### Glossary

- **Host**: the app shell that embeds RoundTripKit.
- **Source**: the original photo file. Read-only for RoundTripKit and for external editors.
- **Session**: one round trip for one source: a session directory, a working copy and a manifest.
- **Session key**: the standardized absolute path of the source at session creation. A security-scoped-free bookmark is stored alongside so that a moved source can be found again.
- **Working copy**: the file inside the session directory that the editor opens.
- **Revision**: one accepted, distinct save of the working copy.
- **RoundTrip root**: the app-private directory holding all sessions. Default `~/Library/Application Support/<AppFolder>/RoundTrip/`, where `<AppFolder>` is supplied by the host; overridable.
- **Baseline**: the existing test suites that must be green before any step starts (steering `test-discipline.md`).

---

## Requirements

### Requirement 1 — Editor catalog (A1)

**User Story:** As a photographer, I want to choose from the image editors installed on my Mac, so that I can edit a copy in the tool I already use.

#### Acceptance Criteria

1. WHEN the catalog is queried THEN RoundTripKit SHALL report Preview, GIMP, Affinity Photo, Pixelmator Pro and Photoshop, each with an `isInstalled` flag.
2. WHEN an editor has several candidate bundle identifiers THEN RoundTripKit SHALL try them in order and use the first that resolves, falling back to an app-name prefix match in `/Applications`.
3. WHEN the user picks a custom `.app` THEN RoundTripKit SHALL store its path and offer it in the catalog; IF that path no longer exists THEN the custom editor SHALL be reported as not installed.
4. WHEN a round trip is started THEN RoundTripKit SHALL remember the editor as the last used editor; IF none was ever used THEN the last used editor SHALL default to Preview.
5. Each editor SHALL expose a save hint (for example "GIMP: use File → Overwrite").
6. Application resolution SHALL be injectable so that the catalog can be unit-tested without real apps.

### Requirement 2 — Isolated working copy and session index (A2)

**User Story:** As a photographer, I want the editor to work on a copy stored away from my photo folders, and I want to see all my round trips in one list, so that my originals are never touched and I can resume any edit.

#### Acceptance Criteria

1. WHEN a session is created THEN the working copy SHALL be placed under the RoundTrip root in `<stem>-<sha256(sessionKey) first 12 hex>/<yyyyMMdd-HHmmss>_<8 hex>/<stem>_edit.<ext>`.
2. The session directory SHALL be built in a hidden `.building_<sessionID>` directory and published with a single move; IF any step fails THEN only the staging directory SHALL be removed and no published session SHALL exist.
3. IF the session directory name already exists THEN RoundTripKit SHALL retry with a new suffix up to 3 times and SHALL never overwrite an existing file.
4. WHEN a copy is created THEN its POSIX permissions SHALL be `0644` and its immutable flag cleared, even if the source is read-only.
5. WHEN a session is created THEN RoundTripKit SHALL record the source fingerprint (inode, size, modification date, SHA-256) and a bookmark of the source.
6. The listing of the source's directory SHALL be identical before and after session creation.
7. IF the host supplies note text THEN RoundTripKit SHALL write it to `notes.txt` in the session directory before the baseline fingerprint is taken and SHALL exclude it from change detection.
8. Stem sanitising SHALL remove `/`, `:` and control characters and truncate to 60 characters.
9. WHEN the session index is requested THEN RoundTripKit SHALL list every published session under the RoundTrip root with source name, editor, revision count, last change time and closed flag, without blocking the main thread.

### Requirement 3 — Rendering plan (A3)

**User Story:** As a photographer shooting RAW and HEIC, I want a working copy every editor can save back, so that my edits are not lost to unsupported formats.

#### Acceptance Criteria

1. WHEN the source extension (case-insensitive) is jpg, jpeg, png, tif or tiff THEN the plan SHALL be a byte copy.
2. WHEN the source is a RAW format (arw, cr2, cr3, nef, nrw, dng, raf, orf, rw2) THEN the plan SHALL be a 16-bit LZW TIFF rendered with `CIRAWFilter` default settings.
3. WHEN the source is HEIC THEN the plan SHALL be a TIFF with 8 bits per channel for sources of 8 bits or fewer, otherwise 16 bits.
4. Rendered copies SHALL bake orientation into pixels (orientation tag = 1) and SHALL embed an ICC profile (default Display P3).
5. Rendering SHALL run off the main thread and SHALL report progress; WHILE rendering THEN starting another round trip for the same source SHALL be disabled.
6. IF free disk space is less than twice the estimated output size THEN RoundTripKit SHALL refuse to render and report the required space.
7. The "original" side of a comparison for a rendered source SHALL use the same render function with no adjustments.

### Requirement 4 — Open in editor (A6)

**User Story:** As a photographer, I want the copy to open in my chosen editor with one action, so that I can start editing immediately.

#### Acceptance Criteria

1. WHEN a round trip is started THEN RoundTripKit SHALL open **only the working copy URL** with the chosen editor; the source URL SHALL never be passed to any external app.
2. IF the source already has an open session THEN the primary action SHALL reopen the existing working copy; creating a new session SHALL be a separate explicit action.
3. The session status SHALL be "awaiting save" after launch and SHALL NOT time out.
4. WHEN the user closes a round trip THEN monitoring SHALL stop and the session SHALL be marked closed; no file SHALL be deleted.

### Requirement 5 — Change detection (A4, A5)

**User Story:** As a photographer, I want my save in the editor to be noticed automatically, so that I do not have to tell the app I am done.

#### Acceptance Criteria

1. RoundTripKit SHALL use one FSEvents stream with file-level events over the RoundTrip root only as a trigger; decisions SHALL be made by the evaluator.
2. WHEN inode, size or modification date differ from the last accepted state THEN the status SHALL be "writing" until two consecutive samples 0.5 s apart are identical.
3. WHEN the file is stable AND its SHA-256 differs from the last accepted hash AND ImageIO can decode it THEN the revision count SHALL increase by exactly 1.
4. WHEN only the modification date changed and the hash is unchanged THEN no revision SHALL be recorded.
5. WHEN the working copy is replaced atomically (new inode, same name) THEN the change SHALL be detected like an in-place write.
6. IF the working copy is missing THEN RoundTripKit SHALL wait a 2 s grace period before reporting "working copy missing".
7. WHEN a new non-temporary file appears in the session directory THEN it SHALL be listed as an extra file; an "export to this folder" hint SHALL be shown for files ImageIO cannot read. (Using readable extra files as comparison candidates is optional and not in scope.)
8. Hidden files, files ending in `~`, `.tmp` files, `.sb-` prefixed files, the manifest and `notes.txt` SHALL be ignored.
9. WHEN the host app becomes active, WHEN a session is first shown, or WHEN the user asks to re-check THEN RoundTripKit SHALL sample the session.
10. WHEN the editor writes the file THEN the detection SHALL be visible within 2 s of the write completing (local APFS volume).

### Requirement 6 — Source integrity status (A2, A6)

**User Story:** As a photographer, I want to see that my original is untouched, so that I can trust the round trip.

#### Acceptance Criteria

1. WHEN the source fingerprint matches the recorded one THEN the status line SHALL read "Original unchanged · checked at HH:mm".
2. IF the source fingerprint differs THEN the status SHALL be `sourceChanged` and SHALL be shown prominently.
3. IF the source no longer exists at the session key path AND its bookmark resolves to a path inside a Trash folder THEN the status SHALL be "Original moved to Trash" without alarm.
4. IF the source no longer exists at the session key path AND its bookmark resolves elsewhere THEN RoundTripKit SHALL check the fingerprint at the new location and show "Original moved · <new path>" plus the result of the check.
5. IF neither the path nor the bookmark resolves THEN the status SHALL be "Original not found, not checked" without alarm; comparison SHALL fall back to the source fingerprint recorded at creation and export SHALL remain available.
6. Fingerprint checks SHALL compare inode, size and modification date first and compute SHA-256 only if they differ.

### Requirement 7 — Comparison view (A8)

**User Story:** As a photographer, I want to compare original and edited images side by side and with a slider, so that I can judge the edit.

#### Acceptance Criteria

1. The comparison view SHALL offer "side by side" and "slider" modes.
2. In slider mode the original SHALL be drawn over the edited image and masked to the slider fraction; the fraction SHALL be clamped to 0…1; ← and → SHALL move it by 5 %.
3. WHILE Space is held, or WHILE the "hold to see original" button is pressed, THEN the original SHALL be shown in full, in both modes; the comparison canvas SHALL have default focus so that Space does not activate a button.
4. IF the aspect ratios differ by more than 1 % THEN the default mode SHALL be side by side and a "size changed" hint SHALL be shown.
5. Both images SHALL be decoded off the main thread with the same function (max 2560 px, transform applied).
6. WHEN the revision changes while the view is open THEN the edited side SHALL reload.
7. The view SHALL show pixel dimensions and file size of both sides.
8. IF the source cannot be found (Requirement 6.5) THEN the original side SHALL show a placeholder explaining why.

### Requirement 8 — Guarded atomic export (A10)

**User Story:** As a photographer, I want to export the edited version to a folder I choose, so that it can leave the app, without any risk to my originals.

#### Acceptance Criteria

1. The export SHALL copy the current working copy in its own format without transcoding; the default name SHALL be `<stem>_edit.<ext>`.
2. The destination SHALL be rejected IF it equals the source path (current or resolved via bookmark) OR lies inside the source's directory OR lies inside the RoundTrip root.
3. The export SHALL write to a hidden `.<name>.rtk-partial` in the destination directory, verify SHA-256 against the working copy, and only then move to the final name (using replace semantics only after the user confirmed replacement in the save panel).
4. IF the hash does not match THEN the file SHALL NOT be renamed and an error SHALL be reported.
5. WHEN an export starts THEN its temporary path SHALL be recorded in the manifest as `pendingExport`; WHEN the app next launches THEN recorded leftovers SHALL be removed and the field cleared; no other user directory SHALL be scanned.
6. The policy SHALL be a pure function `ExportDestinationPolicy.validate(destination:protected:)`.

### Requirement 9 — Persistence and recovery (B1)

**User Story:** As a photographer whose app may be force-quit, I want every round trip to resume correctly after relaunch, so that I never lose or double-count an edit.

#### Acceptance Criteria

1. The manifest SHALL be the hidden file `.roundtrip-session.json` inside the session directory, published together with the working copy, written atomically, and SHALL carry `schemaVersion`.
2. Revision state SHALL be derived from disk: a revision SHALL be counted only when the stable file hash differs from `lastAcceptedHash`, so that re-running reconciliation after a crash SHALL NOT increase the count twice.
3. WHEN the app launches THEN all `.building_*` directories under the RoundTrip root SHALL be deleted; together with Requirement 8.5 this SHALL be the only deletion RoundTripKit performs.
4. IF a manifest cannot be decoded THEN it SHALL be renamed to `.roundtrip-session.json.corrupt-<timestamp>`, a minimal session SHALL be rebuilt from the directory (working copy found by the `<stem>_edit.*` rule, history marked as rebuilt), and the working copy SHALL be left untouched.
5. IF a manifest has a newer `schemaVersion` than supported THEN the session SHALL be shown read-only and the manifest SHALL NOT be rewritten.
6. Published session directories and working copies SHALL never be deleted by RoundTripKit.

### Requirement 10 — Isolation and testability (B2)

**User Story:** As the developer, I want to point RoundTripKit at a throwaway root, so that tests and kill-the-process drills never touch real data.

#### Acceptance Criteria

1. The RoundTrip root SHALL be injectable in code and SHALL be overridable at launch with `-RoundTripRoot <path>` (user-defaults argument domain).
2. Copier, renderer, application resolver, clock and random suffix SHALL be injectable.
3. Recovery behaviour (Requirement 9) SHALL be covered by unit tests that simulate staging leftovers, corrupt manifests, newer schemas, a crash between detection and manifest write, and an interrupted export.
4. The change evaluator SHALL additionally be covered by property-based tests (in-house seeded generator, no third-party dependency): for any sequence of samples, the revision count SHALL never decrease, SHALL increase only on a new stable decodable hash, and replaying the same sequence SHALL yield the same count.

### Requirement 11 — Non-functional

**User Story:** As the photographer and developer, I want the module to stay responsive, localized and within the project's quality gates, so that it does not add hangs or regressions.

#### Acceptance Criteria

1. RoundTripKit SHALL perform no disk I/O, hashing or image decoding on the main thread; views SHALL read only in-memory state.
2. The package SHALL build with `-warnings-as-errors` and SHALL have no third-party dependencies.
3. The package SHALL NOT import or reference any type from the app shell.
4. User-facing strings SHALL be English by default with a Simplified Chinese localization in a String Catalog.
5. Every task SHALL start with a green baseline (steering `test-discipline.md`).
