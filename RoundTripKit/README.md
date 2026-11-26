# RoundTripKit

External-editor round trip for photographers on macOS: hand an editor a **copy**, notice when it was saved, take the edit back, and export it without ever writing to the original.

[Kiroween 2026](https://kiroween.devpost.com/) entry (Frankenstein category). A new project created during the Submission Period with Kiro: this Swift package plus the standalone app [`../DarkroomRoundTrip`](../DarkroomRoundTrip) built on it. All code was written for this project; no code from the author's earlier app 轻选片 (PhotoTriageMac) is reused. That app's requirements document (`PhotoTriageMac/软件需求规格说明书.md`, version 1.0) is used only as the list of requirements, and the tables below use its numbering.

## Status at step 27

- **79 tests in 14 suites, all passing**, with `-warnings-as-errors`. No test touches a real photo folder.
- The package has no UI and no third-party dependencies. It is used by the app, whose GUI drill on 2026-11-13 exercised check-out, save detection, reclaim, comparison and export with a real DNG.
- No new code in step 27; this README was rewritten to follow the requirement numbering.

## How to build and test

Requires macOS 14+ and Swift 6 tools (Xcode or Command Line Tools).

```sh
swift build -Xswiftc -warnings-as-errors   # build (debug)
zsh scripts/baseline.sh                    # all tests; fails on any failure or warning; prints [baseline] green
```

`RTK_SKIP_FSEVENTS=1` skips the FSEvents integration tests; the reclaim decision does not depend on them. There is no packaging script here: the library is consumed through SwiftPM (`.package(path: "../RoundTripKit")`) and the app is packaged by `../DarkroomRoundTrip/scripts/build-app.sh`.

## What it contains, by step

| Step | Area | Types | Test suites (count) |
|---|---|---|---|
| 1 | Session layout, manifest, fingerprints | `RoundTripLayout`, `RoundTripSession`, `SessionManifest`, `SessionManifestStore`, `FileFingerprinter`, `StabilityWindow` | `RoundTripSessionTests` (6), `SessionManifestTests` (7), `FileFingerprintTests` (7), `StabilityWindowTests` (7) = 27 |
| 2 | Export and its guardrail | `ExportDestinationPolicy`, `ExportService` | `ExportDestinationPolicyTests` (5), `ExportServiceTests` (8) = 13 |
| 3 | Reclaim decision, opening the editor | `ReclaimEvaluator`, `ReclaimService`, `EditorOpenService`, `EditorApplicationResolver` | `ReclaimEvaluatorTests` (8), `ReclaimServiceTests` (8), `EditorOpenServiceTests` (4) = 20 |
| 4 | Working copy (RAW / HEIC → 16-bit TIFF) | `WorkingCopyPlan`, `WorkingCopyService`, `ImageIOWorkingCopyRenderer` | `WorkingCopyPlanTests` (1), `WorkingCopyServiceTests` (8), `WorkingCopyImageIOIntegrationTests` (3) = 12 |
| 8 | Change signal | `DirectoryWatcher` (FSEvents, signal only), `ChangeSignal` | `ChangeSignalTests` (2), `DirectoryWatcherTests` (5) = 7 |

Total 79.

## Requirements traceability

The external-editor round trip itself has no number in the original spec; it is this project's addition. The package contributes to these numbered requirements:

| ID | Requirement (short) | Status | How |
|---|---|---|---|
| I-02 | JPEG, HEIC, PNG, TIFF and common RAW | Done | `WorkingCopyPlan.sourceKind`: `jpg jpeg png tif tiff` (byte copy), `heic heif` and `arw cr2 cr3 nef nrw dng raf orf rw2` (rendered). Only DNG was tried with a real file; a fake RAW is tested to fail cleanly. |
| I-03 | EXIF orientation | Done | Rendered working copies have the orientation baked in (`WorkingCopyImageIOIntegrationTests`). |
| B-09 | Existing results kept; new work on its own path | Done | Every edit is a new revision in the session manifest; working copies are built in a staging folder and published with one move. |
| N-01, N-02, N-03 | Light, native, macOS 14, offline | Done | System frameworks only: Foundation, ImageIO, Core Image, CryptoKit, UniformTypeIdentifiers, CoreServices (FSEvents), and AppKit for opening the editor. |
| N-07 | Dangerous file operations explicit | Done | Originals are only read. `ExportDestinationPolicy` refuses the original, its folder, the session folder and the app's round-trip storage. Exports are written to a temporary file, hash-checked, then renamed. |
| N-08 | Actionable errors | Partial | Errors name the file and the refused destination; there is no disk-space precheck. |
| N-09 | Task management not coupled to image editing | Done | The package knows nothing about culling, tasks or sharing; the app builds those in `DarkroomCore`. |
| N-10 | Unit tests for new code | Done | 79 tests, temporary folders only. |
| §13 | Atomic writes, damaged or newer data not silently reset | Done | Manifests are written atomically as `.roundtrip-session.json`; newer schemas are refused. Renaming damaged manifests is left to the app, which skips and reports them. |
| §16 | Failure leaves no half result | Done | Staging folders and partial export files are removed on failure. |

Requirements of the spec that are **not** in this package (culling, tasks, review, sharing, opening tasks) are implemented in the app; see its README for their status.

## Not implemented or not verified

- No render progress, disk-space precheck or async API; the services block and are called off the main thread by the app.
- No source bookmarks: a moved original is reported as missing.
- Real RAW formats other than DNG are untested.
- The export guardrail also refuses `Output/` and `Selection/RAW/` inside a 轻选片-style task. DarkroomRoundTrip's own tasks use other folder names and are guarded by the app's task builder.
- The `.kiro` spec has fallen behind: `tasks.md` checkboxes are not ticked, and `design.md` still describes two targets and Swift 6 language mode; the package uses one target and Swift 5 mode.

## Repository layout

```text
Sources/RoundTripKit/       the package (10 source files)
Tests/RoundTripKitTests/    XCTest
scripts/baseline.sh         the test gate run before and after every step
.kiro/                      specs/roundtrip (requirements, design, tasks), steering, pending hook
BASELINE.md                 day-0 baseline of the author's earlier app and a fix made there
```

## License

[MIT](LICENSE) © 2026 Canghai Yu
