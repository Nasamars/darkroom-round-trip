---
inclusion: always
---

# Test discipline (author's rule, carried over from the Codex era)

The author built the original app with Codex under one rule: **before adding anything new, run the existing tests; if the baseline is not green, do not continue.** The same rule applies to every Kiro session in this repository.

## Every task, every time

1. **Run the baseline first**: `zsh scripts/baseline.sh`. Before that script exists, run `swift test -Xswiftc -warnings-as-errors`.
2. **If anything fails, stop.** Report the failing test names. Do not start the new task, and do not "fix" tests by weakening assertions or deleting them. Repair the baseline first, or ask the author.
3. Implement the task.
4. Add the task's new tests.
5. Run the full baseline again. The task is complete only when it is green.
6. At the end of each phase, run `zsh scripts/smoke-test.sh` (once it exists) and record the new test count as the next baseline.

## Build rules

- All builds and tests use `-Xswiftc -warnings-as-errors`. A warning is a failure.
- No third-party dependencies. System frameworks only.
- No disk I/O, hashing or image decoding on the main thread.

## Originals are read-only

- Never modify, move, rename or delete a user's original photo, its sidecars, or its folder. Only working copies inside the RoundTrip root may be handed to external editors.
- Tests and drills use temporary directories or `-RoundTripRoot <path>`, never the user's real photo folders or real Application Support data.
- The only deletions allowed are `.building_*` staging directories under the RoundTrip root and recorded `pendingExport` partial files.
- Do not touch `~/Downloads/PhotoTriageMac` (the original app) or the source code in `~/Downloads/PhotoTriageMac-Kiroween` (the frozen reference copy). Form B reuses no code from either.

## Actions the agent never performs on the author's behalf

- Submitting to Devpost, posting on Discord, forums or social media.
- Creating or changing accounts, credits, billing, API keys, signing certificates or notarization.
- `git push`, creating or changing remote repositories, tags or releases, or any force or history-rewriting git command.
- Uploading videos or files to any external service.

Prepare the material, say exactly what to run or click, and let the author do it.
