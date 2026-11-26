# Day-0 Baseline — PhotoTriageMac-Kiroween copy

Recorded 2026-11-11 (CST) on the Kiroween working copy `~/Downloads/PhotoTriageMac-Kiroween`. The original `~/Downloads/PhotoTriageMac` was not touched, and no source file in the copy was changed.

> Submission form decided by the author: **B** (new standalone app + RoundTripKit). New code is built in this repository and does not reuse code from the host app. This baseline documents the state of the existing app before the hackathon work starts; it is not a test suite of RoundTripKit itself.

## Environment

| Item | Value |
|---|---|
| macOS | 27.2.1 (26B131), arm64 |
| Swift | Apple Swift 6.4.2 (swiftlang-6.4.2.1.9) |
| Python | 3.14.5 |

## Results

| Suite | Command | Passed | Failed | Duration |
|---|---|---|---|---|
| Swift unit tests (XCTest) | `swift test -Xswiftc -warnings-as-errors` (step 1 of `scripts/smoke-test.sh`) | **66** | **0** | 1.66 s test time |
| Python tests (smoke step 2) | `python3 -m unittest discover -s Tests -p 'test_*.py'` | **23** | **0** | 0.006 s |
| Python tests (standalone run, `-v`) | same, `PYTHONPATH=scripts` | **23** | **0** | 0.012 s test time, 0.32 s wall |
| Info.plist lint | `plutil -lint Resources/Info.plist` | OK | — | — |
| Release build | `scripts/build-app.sh` (`-warnings-as-errors`) | OK | — | — |
| Bundle checks | executable, `AppIcon.icns`, `CFBundleIconFile` | OK | — | — |
| **Whole smoke test** | `scripts/smoke-test.sh` | **passed** (exit 0) | — | 53.2 s wall (19:33:35 → 19:34:28) |

Swift per-suite counts: GroupReviewProgress 6 · PhotoEditSuggestionBuilder 8 · PhotoHeuristics 5 · PhotoStateStore 5 · PhotoTrashService 4 · PostprocessTaskService 6 · RenderLook 4 · RenderVariantWorkflow 8 · SceneGroupingPolicy 5 · SharePackageService 7 · TaskRecovery 1 · VariantPreviewLocator 7 (total 66).

Python test files: `test_patch_capture_one_v3.py`, `test_prepare_postprocess_v3.py`, `test_project_config.py`, `test_write_lightroom_xmp_v3.py` (total 23).

## Failures

None. No warnings were reported under `-warnings-as-errors`.

## Side effects of running the baseline

- `scripts/build-app.sh` rebuilt `dist/轻选片.app` inside the copy (it deletes and recreates that bundle). This is a build artifact, not source.
- `.build/` and `__pycache__/` in the copy were updated.
- The tests use temporary directories and injected state stores; they do not read or write `~/Library/Application Support/PhotoTriageMac/photo-states.json`.

## Raw logs

Kept outside the repository: `/tmp/rtk-baseline/smoke.log`, `/tmp/rtk-baseline/python.log` (temporary, removed on reboot).

---

## Original photo-states fix

Recorded 2026-11-11 (CST). Target: the **original** app `~/Downloads/PhotoTriageMac` (not the Kiroween copy). This is a FINAL_PLAN must-do item that, under form B, is done in the original and is **not counted** in the contest budget. The original is not a git repository; pre-fix copies of the edited files were saved to `/tmp/rtk-orig/pre-fix/` (temporary) for rollback.

### Defect

`PhotoLibrary.init` loaded state with `persistedStates = (try? stateStore.load()) ?? [:]`. A damaged `photo-states.json` was silently treated as empty, and the next save overwrote it, so every project's selections and notes were lost with no message and no backup.

### Baseline before the change (original)

| Suite | Passed | Failed |
|---|---|---|
| Swift (`swift test -Xswiftc -warnings-as-errors`, smoke step 1) | 66 | 0 |
| Python (`unittest discover`, smoke step 2 and standalone) | 23 | 0 |
| `scripts/smoke-test.sh` | passed (exit 0, ended 20:09:02) | — |

### Change

- `PhotoStateStore.load(now:)`: a missing file still yields `[:]`. If the file exists but fails to decode, it is first **copied** (not moved) to `photo-states.corrupt-<yyyyMMdd-HHmmss>.json` in the same folder (`-1`, `-2`, … appended if that name exists), then `PhotoStateStoreError.corrupted(backupURL:reason:)` is thrown. Read I/O errors are rethrown as before, without a backup.
- `PhotoLibrary.init`: replaced the silent `try?` with `do/catch`. On any load error, it sets a new `@Published stateErrorMessage` (which includes the backup file name and folder) and a `statusText`. This follows the existing `taskErrorMessage` / `trashErrorMessage` pattern.
- `RootView`: one extra `.alert("选片状态文件损坏")` bound to `stateErrorMessage`, same form as the existing alerts.
- No other behaviour changed. The existing test `testMalformedStateFileThrows` still passes, because `load()` still throws.

### Files changed (original only)

| File | Changed lines (+/−) |
|---|---|
| `Sources/PhotoTriageMac/CoreLogic.swift` | 42 (`PhotoStateStore.load`, backup helper, `PhotoStateStoreError`) |
| `Sources/PhotoTriageMac/PhotoLibrary.swift` | 9 (`stateErrorMessage`, `init` load) |
| `Sources/PhotoTriageMac/RootView.swift` | 11 (one alert) |
| `Tests/PhotoTriageMacTests/PhotoStateStoreTests.swift` | 36 (2 new tests) |

New tests:

1. `testDecodingFailureCreatesCorruptBackupWithOriginalBytes`: a damaged file produces `photo-states.corrupt-<ts>.json` with byte-identical content, leaves the original file in place, and a second failure in the same second produces `-1` without overwriting the first backup.
2. `testDecodingFailureReportsBackupInsteadOfSilentEmptyState`: `load()` throws `.corrupted` with an existing backup instead of returning `[:]`, and `PhotoLibrary(stateStore:)` exposes a `stateErrorMessage` naming the backup file, plus the status text.

### Regression after the change (original)

| Suite | Passed | Failed |
|---|---|---|
| Swift (`swift test -Xswiftc -warnings-as-errors`, standalone) | **68** | **0** |
| `scripts/smoke-test.sh` (Swift 68, Python 23, plist lint, release build, bundle checks) | **passed** (exit 0, 13.4 s wall with a warm cache) | — |
| Python (`unittest discover`, standalone) | **23** | **0** |

No warnings under `-warnings-as-errors`. New baseline of the original: **68 Swift + 23 Python**.

### Known limit (not in this fix's scope)

After the backup and the alert, the app still starts with an empty in-memory state. The next selection change saves a new `photo-states.json` that replaces the damaged one. The data is preserved in the `.corrupt-*` backup, but it is not automatically merged back. Blocking writes until the user decides, and rolling backups, remain roadmap item 1 (P0).
