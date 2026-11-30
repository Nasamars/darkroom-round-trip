# Darkroom Round-Trip (working name)

Standalone macOS app for the [Kiroween 2026](https://kiroween.devpost.com/) entry (form B, Frankenstein category). It depends only on the local package [`../RoundTripKit`](../RoundTripKit). All code was written for this project; no code from the author's earlier app 轻选片 (PhotoTriageMac) is reused. That app's requirements document (`PhotoTriageMac/软件需求规格说明书.md`, version 1.0, 2026-11-17) is used only as the list of requirements, and this README follows its numbering.

## Status at step 36

- **Tests:** 304 app tests in 88 suites, all passing, plus 79 RoundTripKit tests in 14 suites. Total 383, 0 failures. Builds and tests use `-warnings-as-errors`.
- **Packaging:** `zsh scripts/build-app.sh` produces `dist/DarkroomRoundTrip.app` (ad-hoc signed, not notarized).
- **Hand-verified in the GUI:** a drill recorded on 2026-11-13 covered the features of steps 1–18 (import, culling, check-out to Preview, edit, automatic reclaim, comparison, review approval, export by date, restart recovery), with a real DNG. The originals were verified untouched by SHA-256 before and after.
- **Not run in the GUI:** everything from step 20 on (stacks, two-engine review, share page, opening existing tasks, freeze and revisions, the requirement panel, moving rejects to the Trash). These features are covered by unit and integration tests only. The hand checks still needed are listed in [验收核对与总验证清单.md](验收核对与总验证清单.md).
- A Chinese user manual is in [使用说明书.md](使用说明书.md), with an English translation in [UserManual_EN.md](UserManual_EN.md); the acceptance checklist [验收核对与总验证清单.md](验收核对与总验证清单.md) is translated as [AcceptanceChecklist_EN.md](AcceptanceChecklist_EN.md). They describe only behavior that has been verified, and say how.

## How to build, test and package

Requires macOS 14+ and Xcode (its `xcstringstool` compiles the String Catalog). `../RoundTripKit` must sit next to this folder.

```sh
swift build -Xswiftc -warnings-as-errors   # build (debug)
zsh scripts/baseline.sh                    # RoundTripKit tests (at least 79) + app build + app tests
zsh scripts/build-app.sh                   # release build → dist/DarkroomRoundTrip.app (ad-hoc signed)
zsh scripts/make-drill-photos.sh           # throwaway drill photos in ./drill/ (git-ignored)
```

- `scripts/baseline.sh` fails if fewer than `RTK_MIN_TESTS` (default 79) RoundTripKit tests run. `RTK_SKIP_FSEVENTS=1` skips the FSEvents integration tests. It prints `[baseline] green` on success.
- `scripts/build-app.sh` assembles the bundle (bundle id `com.canghai.darkroomroundtrip`, version 0.1.0, macOS 14+), builds the icon from `AppIcon/icon-master.png`, ad-hoc signs, verifies the bundle and signature, and never launches the app.
- `scripts/make-drill-photos.sh` writes five small PNGs, two of them with a same-name `.xmp`. Use them, never a real photo library, to try "Move to Trash" by hand.
- Run with `open dist/DarkroomRoundTrip.app` or `swift run DarkroomRoundTrip`. Add `-RoundTripRoot /tmp/drill` to keep all app data in a throwaway folder.

## How to read the tables

| Status | Meaning |
|---|---|
| **Done** | Implemented in `Sources/DarkroomCore` and covered by the listed tests. |
| **Done, hand-verified** | As above, and exercised in the 2026-11-13 GUI drill. |
| **Partial** | Part of the requirement is implemented; the missing part is stated. |
| **Not implemented** | Nothing in this app does it. |
| **Roadmap** | Not implemented; planned as a later step. |
| **External** | Done by Lightroom or Capture One; the app cannot do or check it. |

"Step" is the development step in which the feature was added. Test counts are the number of test methods in the named suites.

## Features by step

| Step | Feature | Core source (`Sources/DarkroomCore/`) | Test suites (count) |
|---|---|---|---|
| 5–7 | App shell, edit a copy (⌘E), end-to-end smoke | `CheckoutService.swift`, `StatusStrings.swift` | `DarkroomViewModelTests` (6), `RoundTripCheckoutServiceTests` (2), `EndToEndSmokeTests` (2), `StatusStringsTests` (2) = 12 |
| 6 | Comparison, reclaim, guarded export | `Comparison.swift` | `ComparisonStateTests` (4), `ComparisonViewModelTests` (7), `ReclaimExportWiringTests` (1) = 12 |
| 8 | Save detection (FSEvents + fallback polling) | `Monitoring.swift` | `MonitorScheduleTests` (2), `SignalDrivenMonitoringTests` (4), `RealSignalEndToEndTests` (1) = 7 |
| 10 | Session recovery at launch | `SessionRecovery.swift` | `SessionRecoveryTests` (8), `SessionStageTests` (2) = 10 |
| 11 | Four-state culling P / A / X / U | `Culling.swift` | `CullModelTests` (3), `CullStoreTests` (3), `CullingViewModelTests` (6), `FourStateModelTests` (3), `FourStateStoreTests` (2), `FourStateViewModelTests` (3) = 20 |
| 12 | Import by day, scene labels, similarity groups | `Import/` | `CaptureDateTests` (4), `SceneClassifierTests` (5), `FeatureClusteringTests` (4), `ImportIntegrationTests` (2), `GroupedViewModelTests` (2) = 17 |
| 13 | Metrics (sharpness, clipping, tilt) and hints | `Metrics/` | `MetricsMathTests` (5), `SuggestionRulesTests` (6), `MetricsIntegrationTests` (4), `MetricsViewModelTests` (1) = 16 |
| 14 | Leica / Zeiss look preview and rendered export | `Looks/` | `LookParameterTests` (6), `LookRenderingIntegrationTests` (3), `RenderedExportTests` (3), `LookViewModelTests` (3) = 15 |
| 15 | Lightroom + Capture One task packages | `TaskPackages/` | `TaskPackageModelTests` (4), `TaskPackageBuilderTests` (4), `TaskPackageViewModelTests` (2) = 10 |
| 16 | Review queue (original vs. edit) | `Review/` | `ReviewQueueTests` (5), `ReviewStoreTests` (2), `ReviewViewModelTests` (4), `ReopenWiringTests` (1) = 12 |
| 17 | Batch check-out, ⌘/⇧ selection | `Batch/` | `PhotoSelectionSetTests` (5), `BatchCheckoutRunnerTests` (5), `BatchViewModelTests` (4), `BatchWiringTests` (1) = 15 |
| 18 | Export by date + share zip | `Share/` | `ShareModelTests` (4), `SharePackageBuilderTests` (4), `ShareViewModelTests` (2) = 10 |
| 20, 28 | Stacks: merge similar photos, pick inside a stack (step 28: several keepers, re-picking, no automatic jump, "Finish stack, next") | `Stacks/` | `StackSetTests` (3), `PhotoStackingTests` (5), `StackViewModelTests` (10), `StackIntegrationTests` (1) = 19 |
| 21 | Two-engine review and redo versions | `DualReview/` | `DualReviewLogicTests` (5), `DualReviewServiceTests` (4), `DualReviewViewModelTests` (2) = 11 |
| 22 | Share page of a task | `TaskShare/` | `TaskShareRulesTests` (4), `TaskShareServiceTests` (9), `TaskShareViewModelTests` (2) = 15 |
| 23 | Open an existing task | `OpenTask/` | `TaskLocatorTests` (4), `TaskOpenerTests` (4), `OpenTaskViewModelTests` (2) = 10 |
| 24 | Build conditions, freeze, revisions, task folder convention | `TaskFreeze/` | `TaskFreezeRulesTests` (4), `TaskConventionTests` (8), `TaskStateStoreTests` (1), `TaskFreezeViewModelTests` (6) = 19 |
| 25 | Suggestion checkboxes, notes, final requirement, styles by category | `Requirements/` | `RequirementRulesTests` (6), `TaskRequirementSyncTests` (2), `RequirementViewModelTests` (4) = 12 |
| 26 | Move rejects to the Trash | `RejectTrash/` | `RejectTrashRulesTests` (3), `RejectTrashServiceTests` (3), `RejectTrashViewModelTests` (6) = 12 |
| 27 | Acceptance cases of spec §17 | (tests only; two small fixes below) | `AcceptanceTests` (8), `AcceptanceViewModelTests` (1) = 9 |
| 29 | Right-hand inspector (layout only; requirement rules unchanged from step 25) | `Inspector/InspectorPresentation.swift`, `StatusStrings.swift` | `InspectorPresentationTests` (3), `InspectorViewModelTests` (1) = 4 |
| 30 | Loading speed: parallel analysis (≤ 6 at once, same result as one by one), import progress, in-memory preview cache (≈ 256 MB) | `Import/PhotoImport.swift`, `ImageThumbnailer.swift` | `ParallelImportTests` (3), `ImportProgressViewModelTests` (1), `ImageCacheTests` (2) = 6 |
| 31 | Sessions column hidden while there are no sessions, toolbar toggle, one-line status bar under the main area | `Sidebar/SidebarVisibility.swift` | `SidebarVisibilityTests` (2), `SidebarViewModelTests` (1) = 3 |
| 32 | Design review against 轻选片 v0.3–v0.7: left column = content categories + progress + sessions; two-line header; task warnings only when creating a task; stack cards with scene · count, time, done state; four-state badges; sharpness as 0–100 %; status text only in the status bar; review launcher with recent task packages; keep / alternate / reject buttons in the inspector; one card style | `Inspector/SelectionPresentation.swift`, `StatusStrings.swift` | `SelectionPresentationTests` (5), `SelectionViewModelTests` (3) = 8 |
| 33 | Mark visibility: state badge on the large preview, state-coloured mark buttons (header and stack), solid ≥ 16 pt thumbnail badges and 2.5 pt state borders shared by filmstrip and stack view | `Inspector/SelectionPresentation.swift` (`MarkTone`), `StatusStrings.swift` | `MarkVisibilityTests` (4) = 4 |
| 34 | Design-review fixes without rule or format changes: frozen-task requirement written once after a 0.8 s pause, temporary status notices clear after 6 s, remaining English-only toolbar texts translated | `DarkroomViewModel.swift`, `Localizable.xcstrings` | `ReviewFixesTests` (4) = 4 |
| 35 | Design-review decisions: only kept photos are frozen (rejects can be trashed without a revision); opening a frozen task re-registers its freeze from `task.json` and its current location; the task scope is confirmed before the folder is chosen; automatic "scenery" photos are named before sharing; toolbar reduced to the task workflow plus a "More" menu | `TaskFreeze/TaskBuildRules.swift`, `TaskShare/TaskShareRules.swift`, `DarkroomViewModel.swift` | `DesignDecisionRuleTests` (3), `DesignDecisionViewModelTests` (3) = 6 |
| 36 | Automatic alternates of a stack count as decided only after a look ("Finish stack, next" or a hand mark), kept in `Culling/auto-alternates.json`; photos of a moved or renamed folder are recognized by content (`Culling/photo-index.json`, 64 KB head + tail) and their marks, notes and freeze carried over, frozen tasks matched by SHA-256; view model on Observation (per-property updates), SwiftUI shell split into five files. `marks.json` unchanged | `Identity/PhotoIdentity.swift`, `Stacks/PhotoStacks.swift`, `DarkroomViewModel.swift`, `Sources/DarkroomRoundTrip/Views/` | `AutoAlternateRuleTests` (2), `AutoAlternateViewModelTests` (1), `PhotoIdentityTests` (2), `PhotoRelinkViewModelTests` (1) = 6 |

Total: 304 tests. Steps 1–4 and 8 built RoundTripKit (79 tests, see its README); step 9 and 19 were documentation. The SwiftUI layer (`Sources/DarkroomRoundTrip`) is a thin shell and is not unit-tested.

Step 27 added no feature. It fixed two places where the code did not match the spec:
- Files named with `2048px` are no longer taken as an engine's sample (spec §12.3, acceptance A-19).
- A damaged `task.json` is now reported when a task is opened, instead of being silently ignored; the file is left untouched (spec §16, A-21).

## Requirements traceability

### §4 Business rules

| ID | Requirement (short) | Status | Where / tests |
|---|---|---|---|
| B-01 | Real orientation before composition | Partial | Previews and analysis apply EXIF orientation (step 12; `AcceptanceTests` A-01). Straighten hints from the horizon (step 25). Composition and crop are judged by a person. |
| B-02 | Bad expression or blur excluded by a person | Done, hand-verified | Manual marks (step 11). Metrics are hints only. Automatic expression detection: **Roadmap**. |
| B-03 | No fixed number of keepers | Done | No quota anywhere. A travel coverage report (S-07) is not implemented. |
| B-04 | Only keepers enter a task; undecided photos block it | Done | Step 24, `TaskFreezeRulesTests`, `TaskFreezeViewModelTests`. |
| B-05 | One Lightroom catalog and one Capture One session per task | Partial | Each task has its own `Lightroom/` and `CaptureOne/` work folders with unique workspace IDs (step 24). No `.lrcat` or `.cosessiondb` is created. |
| B-06 | `.cos` files are per-photo, not sessions | Not implemented | The app neither writes nor reads `.cos` files. |
| B-07 | Never reuse another task's session | Done (app side) | New work folders per task and per revision (step 24, `TaskConventionTests`, A-08). Native sessions are **External**. |
| B-08 | Old outputs never pass as results of the current requirement | Done (app side) | Only the current version folder counts (step 21). A changed requirement marks existing outputs "needs re-review" (step 25). Whether the developer followed the text is **External**. |
| B-09 | Outputs kept; redo and revision have own paths | Done | `vNNN` folders, `Redo/<Engine>/`, revisions as new tasks (steps 21, 24). |
| B-10 | Lightroom and Capture One states separate | Done | Step 21, `DualReviewServiceTests`. |
| B-11 | Deleting the source folder does not break a task | Done | Step 23, `TaskOpenerTests`, A-13. Hand check in the checklist. |
| B-12 | Friends / with friends / scenery shared; only us not | Done | Step 22. Scopes are set by the user; no identity recognition. |
| B-13 | "To confirm" never shared | Done | Step 22, `TaskShareServiceTests`. |
| B-14 | Both engines by default, explicit choices respected | Done | Step 22, A-16, A-17. |
| B-15 | Direct scope buttons, saved on click | Done | Step 22. The highlight in the GUI is not verified. |

### §5 Import, analysis, preview

| ID | Status | Where / tests |
|---|---|---|
| I-01 | Done, hand-verified | Folder open, analysis only reads (step 12). |
| I-02 | Done | `jpg jpeg png tif tiff heic heif arw cr2 cr3 nef nrw dng raf orf rw2` (RoundTripKit `WorkingCopyPlan`). Only DNG was tried with a real file. |
| I-03 | Done | EXIF orientation in previews (A-01). |
| I-04 | Done | Since step 29 the inspector shows file name, capture time, orientation, face count, sharpness, clipping and tilt. Not hand-verified. |
| I-05 | Partial | Large preview up to 2048 px in the main area. No zoom. |
| I-06 | Done | People / landscape / mixed labels and a scene filter (steps 12, 20). "Undetermined" is a photo without a label (not analyzed). |
| I-07 | Partial | Same day + Vision feature distance 0.45 (step 12, A-02). No time window, no action semantics. |
| I-08 | Done, no dedicated test | An import that finishes after the folder changed is dropped (`startImport` guard). |
| I-09 | Not implemented | No message for an empty folder or per-file unreadable report. |

### §6 Culling and progress

| ID | Status | Where / tests |
|---|---|---|
| S-01, S-02 | Done, hand-verified | Step 11. |
| S-03 | Done | Per-mark counts and filter counts (step 11), stack progress (step 20). |
| S-04 | Partial | A stack is decided or not; there is no separate "in progress" state. Since step 28 the user leaves a stack only with "Finish stack, next" or by choosing another stack. |
| S-05 | Partial | Marks come back after a relaunch and the next unfinished stack is computed (A-03). The app does not jump there by itself at launch. |
| S-06 | Partial | Manual checking only. Automatic expression / closed-eye detection: **Roadmap**. |
| S-07 | Not implemented | No travel coverage report. |
| S-08 | Done | X only marks (step 11; `RejectTrashViewModelTests`). |
| S-09 | Done (unit) | Step 26: confirmed move to the macOS Trash with same-name XMP, restorable. Tests use a fake Trash; the real Trash is in the checklist. |
| S-10 | Done | Frozen list cannot change or be trashed; a revision unlocks it (steps 24, 26). |

### §7 Suggestions, notes, styles

| ID | Status | Where / tests |
|---|---|---|
| E-01, E-02 | Done | Step 25, `RequirementRulesTests`. |
| E-03 | Done | Saved on every change, survives a relaunch (`RequirementViewModelTests`). |
| E-04 | Done | Style → ticked suggestions → note; view and copy (A-04 = `RequirementRulesTests`). |
| E-05 | Done | Written through to `task.json`, both selected lists and the notes; existing outputs marked "needs re-review" (`TaskRequirementSyncTests`). |
| E-06 | Partial | Saved and written into the task. Execution by the developers is **External** and not tracked. |
| §7.2 intents | Partial | Generated: straighten or manual horizon check, highlight recovery, even skin tone, gentle smoothing that keeps texture. Not generated (left to the user's note): crop, shadow lift / HDR, expression, realism warnings. |
| §7.3 styles | Done | Leica look for people and mixed, Zeiss look for landscape and unlabelled; changeable per photo (step 25). Preview filters from step 14 are approximations. |

### §8 Frozen tasks and paths

| Item | Status | Where / tests |
|---|---|---|
| §8.1 conditions, freeze, staging, rollback, revisions | Done | Step 24. A revision records `revisionOf` (task ID, revision, name). |
| §8.2 folder convention | Done, own layout | `task.json`, `Selects/` (copies + `selected-list.json` + `.csv`), `Lightroom/`, `CaptureOne/`, `Review/`, `Redo/`, `Share/`, `Logs/`. Names differ from 轻选片 (`Selects/` instead of `Selection/RAW/`). No native catalog or session files. |
| §8.3 path rules | Done | Unique task IDs, relative paths, APFS clone via `copyItem`, count check where extra files are not photos (`TaskConventionTests`). Outputs are matched by file stem. |

### §9 Lightroom / Capture One

| ID | Status | Notes |
|---|---|---|
| P-01 | Partial | Work folders yes; native catalog / session **External**. |
| P-02 | Done | Both engines get byte copies of the same photos. Importing is **External**. |
| P-03 | Partial | Requirements in `Notes/` and `task.json`; whether they were applied is **External**. |
| P-04 | Not implemented | No batch-range control. |
| P-05 | Not implemented | No agent scheduling or token accounting. |
| P-06 | Done | `Lightroom/Export/vNNN`, `CaptureOne/Output/vNNN`. Exporting is **External**. |
| P-07 | Not implemented | No "open workspace" button. |
| P-08 | Partial | Versions kept and redo texts in `Redo/`; the task log only records creation. |

### §10 Sample comparison and redo (two-engine review)

| ID | Status | Notes |
|---|---|---|
| R-01 | Partial | The review list shows file names; scene, style and requirement are in the main window's requirement panel, not in the review list. |
| R-02 | Partial | Side by side; no separate full-size view. |
| R-03 | Done | Waiting / to review / satisfied / needs redo, plus "needs re-review" after a requirement change. |
| R-04, R-05, R-06 | Done | Step 21; redo note required; `Redo/<Engine>/<stem>_vNNN_重做要求.txt` (step 24). |
| R-07 | Done | History stored and shown per engine. |
| R-08, R-09 | Done | Current version decided by the review record, never by file dates; old samples never stand in (A-11, A-12 = `DualReviewServiceTests`). |
| R-10 | Done | Task status completed only when both engines are satisfied for every photo. |

### §11 Open existing task, moved folders

| ID | Status | Notes |
|---|---|---|
| O-01 | Done | Toolbar "Open Task…" (step 23). |
| O-02 | Done | Selects root, task folder, any folder or file inside (up to 6 levels), `task-manifest.json` or `task.json`. |
| O-03 | Done | Newest by manifest date; "Other tasks" menu lists the rest. |
| O-04 – O-07 | Done | Restored from the task folder only; a moved task is resolved and refreshed from its new root (`TaskOpenerTests`, A-13, A-14). |
| O-08 | Done | "N of M photos are missing their copy", placeholders in the list. |

### §12 Share

| Item | Status | Notes |
|---|---|---|
| §12.1 scopes | Partial | Four direct buttons, saved on click (step 22). The share page has no photo thumbnails. |
| §12.2 version priority | Done | Manual (incl. none) → satisfied → one per engine (highest version) → the only engine; "Restore default". |
| §12.3 package | Done, one gap | `Share/Packages/分享包_<time>/Photos/<Engine>/<vNNN>/`, `share-manifest.json`, confirm first, no empty package, old packages kept, failures rolled back, `2048px` excluded. No "open package folder" button. EXIF/GPS is not removed. |
| §12.4 several tasks / days | **Roadmap** | One task per share package today (A-22). |

### §13 Data and persistence

| Record | Location |
|---|---|
| Culling marks | `<app data>/Culling/marks.json` |
| Style, ticks and notes per photo | `<app data>/Culling/requirements.json` |
| Freeze records and an open revision | `<app data>/Culling/task-freezes.json` |
| Review of original vs. edit | `<app data>/Review/review-decisions.json` |
| Round-trip sessions | `<app data>/RoundTrip/<photo>-<hash>/<session>/` |
| Task manifest, final requirements | `<task>/task.json`, `<task>/<Engine>/task-manifest.json` |
| Selected lists | `<task>/Selects/selected-list.json`, `.csv` |
| Two-engine review | `<task>/Review/dual-review.json` (older tasks: `<task>/dual-review.json`) |
| Share decisions / packages | `<task>/Share/share-review.json`, `<task>/Share/Packages/…/share-manifest.json` |

`<app data>` is `~/Library/Application Support/DarkroomRoundTrip/` or the `-RoundTripRoot` folder. Every store writes atomically. A damaged file is copied to `*.corrupt-<time>.json` and never overwritten; a file from a newer schema is refused. Per-photo notes and ticks live in app data; the task itself only holds the merged requirement, so moving a task to another Mac restores the requirement text but not the editing controls.

### §15 Non-functional

| ID | Status | Notes |
|---|---|---|
| N-01, N-02, N-03 | Done | SwiftPM, SwiftUI, AppKit, Foundation, ImageIO, Vision, Core Image; macOS 14; offline. |
| N-04 | Partial | Since step 30 analysis runs up to 6 photos at once with a progress count, and decoded previews are cached in memory. Not measured on a real library; analysis results are not cached between folder opens and clustering is O(n²). |
| N-05 | Not applicable | No agent workflow in this app. |
| N-06 | Done | Reopening, refreshing and sharing keep manual decisions (share, review, freeze and requirement tests). |
| N-07 | Done | Trash only after confirmation; packages are separate copies. |
| N-08 | Partial | Errors name the file or folder; not every case offers a recovery action. |
| N-09 | Done | Round trip in RoundTripKit, logic in `DarkroomCore`, thin UI. |
| N-10 | Done | 383 tests; the UI is not unit-tested. |

### §17 Acceptance cases

All 22 cases are checked one by one in [验收核对与总验证清单.md](验收核对与总验证清单.md), with the test that covers each and the hand checks that remain. Short form: A-01 to A-21 have unit or integration tests for their logic (9 of them added in step 27). 18 of those still need a hand check for the GUI, the real Trash, Finder moves, real photos or the two developers. A-22 (multi-task share) is not implemented.

## Not implemented and roadmap

- **Roadmap:** sharing several tasks or days in one package (§12.4, A-22).
- **Roadmap:** automatic expression / closed-eye / action quality detection (S-06, §18.2 item 3).
- Not implemented: travel coverage report (S-07), batch ranges and agent scheduling (P-04, P-05), "open workspace" (P-07), "open share package folder" (§12.3), thumbnails on the share page (§12.1), empty-folder and unreadable-file report (I-09), native `.lrcat` / `.cosessiondb` (B-05, P-01), stripping EXIF/GPS from shared files.
- Not verified: every GUI path from step 20 on; real RAW formats other than DNG; the real macOS Trash and Finder's "Put Back"; a task moved between volumes; thresholds on real photos (similarity 0.45, sharpness 0.002, tilt 1°–15°, clipping 2%); faces (generated test images contain none).

## Keyboard

| Key | Action |
|---|---|
| P / A / X / U | Keep / alternate / reject / undecided |
| ⌘E | Edit a copy; with several photos selected, batch check-out |
| Space (hold) | Show the original in the comparison |
| ⌘↩ / ⌘⌫ | Approve / send back while reviewing |
| ⌘-click / ⇧-click | Toggle / range selection |

## Layout

```text
Sources/DarkroomCore/          all logic, by feature folder (see the table above)
Sources/DarkroomCore/Resources/Localizable.xcstrings   English + zh-Hans strings
Sources/DarkroomRoundTrip/     SwiftUI shell
Tests/DarkroomCoreTests/       unit and integration tests (generated fixtures only)
scripts/                       baseline.sh, build-app.sh, make-drill-photos.sh
```

This folder has no `LICENSE` or `/.kiro` of its own; those live in `../RoundTripKit`.
