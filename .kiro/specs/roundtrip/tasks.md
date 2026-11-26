# Implementation Plan — RoundTripKit

Order follows `FINAL_PLAN.md` §3 (must-do scope, form B). Every task begins with **Baseline first**: run `scripts/baseline.sh` (or, before it exists, `swift test -Xswiftc -warnings-as-errors`); if it is not green, stop and fix the baseline before doing anything else. Every task ends by running the full baseline again.

Cut markers refer to the cut order in `FINAL_PLAN.md` §3. Apply cuts only in that order and only after the T2 checkpoint (11/25) shows they are needed. **✂︎6 requires the author's consent.** Items marked 🔒 are never cut.

## Day 0 (done or author-only)

- [x] 0.1 Decide submission form → **B** (author decision)
- [x] 0.2 Repository scaffold: `.gitignore` (does not ignore `.kiro`), MIT `LICENSE`, `README.md`
- [x] 0.3 Spec, steering and hook definition in `/.kiro`
- [x] 0.4 Host-app copy baseline recorded in `BASELINE.md` (66 Swift + 23 Python, all green)
- [ ] 0.5 **Author only**: verify Kiro credits on the account page (4000 redeemed, not Free 50); apply before 12/01 12:00 PT if not done
- [ ] 0.6 **Author only**: `git init`, create the public GitHub repository, first push
- [ ] 0.7 **Author only, outside the contest**: fix the photo-states decoding defect in the original app (baseline 66 + 23 first)

## Package tasks

- [ ] 1. Package skeleton and baseline
  - Baseline first (the empty repository counts as green)
  - `Package.swift`: `RoundTripCore`, `RoundTripKit` (with `defaultLocalization: "en"` and `Localizable.xcstrings`), two test targets, Swift 6 language mode, macOS 14
  - One placeholder test per target; add `scripts/baseline.sh`
  - `swift build -Xswiftc -warnings-as-errors` and the baseline pass
  - _Requirements: 11.2, 11.3, 11.4_

- [ ] 2. Models and editor catalog (A1)
  - Baseline first
  - 2.1 `ExternalEditor`, `WorkingCopyPlan`, `FileFingerprint`, `RoundTripSession` (with `schemaVersion`), `SessionStatus`, `SourceStatus`; Codable round-trip tests, including decoding a manifest with missing optional fields
  - 2.2 `EditorCatalog` with injectable resolver, ordered candidate IDs, `/Applications` prefix fallback, custom editor, `lastEditorID` defaulting to Preview; about 3 tests
  - _Requirements: 1.1–1.6, 9.1_

- [ ] 3. Fingerprinter and SessionStore core (A2) 🔒
  - Baseline first
  - 3.1 `Fingerprinter` (lstat + streaming SHA-256, off the main actor)
  - 3.2 Layout, stem sanitising, `<hash12>` directory, session ID with injected clock and suffix
  - 3.3 Staging → copy (`copyItem`, then `0644` and clear immutable) → `notes.txt` → baseline fingerprint → manifest → single-move publish; retry the suffix up to 3 times; `defer` removes only the staging directory
  - 3.4 Bookmark of the source stored in the session
  - 3.5 Tests: path is under the root; source directory listing unchanged; source bytes, hash, mtime and permissions unchanged after editing the copy; a read-only source still gives a writable copy; no overwrite on collision; a failing copier leaves no `.building_*`; stem with spaces, Chinese and `:`; plan mapping for every extension
  - _Requirements: 2.1–2.8, 3.1–3.3_

- [ ] 4. Change evaluator (A4) 🔒
  - Baseline first
  - 4.1 `DirectorySample`, `EvaluatorState`, `EvaluatorAction`, `IgnoreRules` (hidden files, `~`, `.tmp`, `.sb-`, manifest, `notes.txt`)
  - 4.2 `ChangeEvaluator.evaluate` decision table
  - 4.3 Table tests: identical → none; in-place write → accept after a stable sample; atomic replace → accept; size still changing → writing; mtime only → none; short disappearance → no missing; past the grace period → missing; `.psd` appears → extra file; temporary files ignored; two saves → revisions 1 and 2
  - 4.4 Property-based tests with seeded SplitMix64: revision count is monotonic, increments only on a new decodable stable hash, replay is deterministic
  - _Requirements: 5.2–5.8, 9.2, 10.4_

- [ ] 5. Session status and source integrity (A2, A6)
  - Baseline first
  - 5.1 Source check: path → fingerprint; missing → resolve the bookmark → Trash, moved or not found
  - 5.2 Tests for unchanged, changed, moved to Trash, moved elsewhere, not found
  - _Requirements: 6.1–6.6_

- [ ] 6. Recovery and reconciliation (B1, B2) 🔒
  - Baseline first
  - 6.1 `SessionStore.save` is atomic and refuses to write a newer schema
  - 6.2 `Reconciler`: sweep `.building_*`; corrupt manifest → rename to `.corrupt-<ts>` and rebuild; newer schema → read-only; clean `pendingExport` leftovers
  - 6.3 `-RoundTripRoot` override and injectable root
  - 6.4 About 7 tests: staging sweep leaves published sessions intact; publish includes the manifest; corrupt manifest is renamed and the copy's bytes stay unchanged; newer schema is not rewritten; idempotent revision after a simulated crash; interrupted export leaves only a hidden partial file that is removed on the next launch; export hash mismatch does not rename
  - _Requirements: 9.1–9.6, 10.1–10.3_

- [ ] 7. Directory watcher (A5)
  - Baseline first
  - 7.1 FSEvents wrapper: single stream, private queue, `AsyncStream` of session IDs, clean stop and deinit, no Swift 6 concurrency warnings (fallback per design: Swift 5 mode for Core only, documented)
  - 7.2 Integration tests: atomic replace, in-place append, no callbacks after stop. ✂︎3 Can be skipped with `RTK_SKIP_FSEVENTS=1`
  - _Requirements: 5.1, 5.5, 5.10_

- [ ] 8. Rendering (A3)
  - Baseline first
  - 8.1 RAW → 16-bit LZW TIFF via `CIRAWFilter`; orientation baked; Display P3 ICC
  - 8.2 HEIC → TIFF with 8 or 16 bits by source depth. ✂︎5 If cut: HEIC falls back to a byte copy, and the UI shows the hint "GIMP may not save HEIC"
  - 8.3 Disk-space check (≥ 2 × estimate), progress callback, `renderOriginal` for the comparison view
  - 8.4 Tests with small generated fixtures: plan selection, orientation tag = 1, bit depth, refusal when the disk-space check fails (injected free-space provider)
  - _Requirements: 3.2–3.7_

- [ ] 9. Session index (A2)
  - Baseline first
  - `listSessions()` and `sessions(forKey:)` off the main thread; tests with several sources, a corrupt session and a closed session
  - _Requirements: 2.9_

- [ ] 10. Coordinator core (A6)
  - Baseline first
  - 10.1 `@MainActor` coordinator: reconcile on init, start the watcher, event pipeline with per-session debounce, background sampling, publish to `@Published sessions`
  - 10.2 `startRoundTrip` (reuse or new session, open only the working copy), `recheck`, `recheckAll` on app activation, `close` (no deletion), last editor
  - 10.3 Tests with injected store, watcher stream and launcher: opens only the copy URL; reuses the open session; activation triggers a re-check; close deletes nothing
  - _Requirements: 4.1–4.4, 5.9, 11.1_

- [ ] 11. Guarded atomic export (A10) 🔒
  - Baseline first
  - 11.1 `ExportDestinationPolicy` (pure) with `ProtectedLocations` built from the session key, the bookmark-resolved path, their parent directories and the root
  - 11.2 `ExportService`: record `pendingExport` → partial file → hash check → move or replace → clear
  - 11.3 About 6 tests: rejects the source path; rejects the source directory; rejects the RoundTrip root; rejects the resolved moved-source directory; allows an ordinary folder; symlinked destinations are resolved before checking
  - _Requirements: 8.1–8.6_

- [ ] 12. Comparison view (A8)
  - Baseline first
  - 12.1 `ComparisonGeometry` (pure) + about 3 tests + property tests for the clamping of `fraction`
  - 12.2 `ComparisonImageLoader` (off the main thread, same decode function for both sides, reload on revision change)
  - 12.3 `ComparisonView`: side by side, slider, focus handling, Space to show the original, size-changed hint, dimensions and file size, placeholder when the source is not found. ✂︎4 If cut: remove the "hold to see original" button and the ←/→ slider steps; Space remains
  - 12.4 Localization: all strings in `Localizable.xcstrings`, English + zh-Hans
  - _Requirements: 7.1–7.8, 11.4_

- [ ] 13. Package checkpoint
  - Full baseline green; `-warnings-as-errors` clean; about 45 package tests
  - Hand over to the app-shell spec (window, drop zone, session sidebar, ⌘E, notes field, build and smoke scripts)

## Outside this spec (tracked for order only)

- [ ] S. App-shell spec and implementation (separate `.kiro/specs/app-shell/`)
- [ ] M. Manual editor testing (A13). ✂︎1 If cut: test Preview + GIMP + one more installed editor; mark the others "not verified"
- [ ] R. Recovery drills R1–R7 recorded in `RECOVERY_DRILL.md` (B3). ✂︎2 If cut: run R1–R4 and R6; write code-audit notes for R5 and R7
- [ ] D. Docs, English materials, demo video (by 12/03), release zip with Gatekeeper notes, smoke test, submission (D1–D6) 🔒
- ✂︎6 Custom editor (part of task 2.2): cut **only with the author's consent**
