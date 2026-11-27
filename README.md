# Darkroom Round-Trip

**Cull first, edit outside, compare** — a native macOS darkroom that sends a
photo to the editor you already own and brings the edit back, without ever
touching your original.

Built spec-first with [Kiro](https://kiro.dev) for **Kiroween 2026**. The full
spec (requirements, design, task list) and steering notes live in
[`/.kiro`](.kiro/) at the root of this repository.

## What it does

- **Stack-first culling.** Import a folder read-only, grouped by shooting
  date. Similar scenes are stacked by Vision feature-vector distance — you
  pick the best shot inside the stack, the rest become alternates
  automatically. Mark every photo Keep / Alternate / Reject / Undecided
  (P / A / X / U).
- **Measured, not guessed.** Sharpness, highlight clipping and horizon tilt
  are measured per photo, with plain-language suggestions that never decide
  for you.
- **The round-trip.** ⌘E builds a 16-bit TIFF working copy (RAW / HEIC
  rendered via ImageIO / CoreImage) and opens the copy in your editor —
  Preview, GIMP, Affinity Photo, Pixelmator Pro, Photoshop, or any app you
  choose. The original is never opened for writing. A watcher reclaims the
  edit only when its SHA-256 fingerprint has changed and two consecutive
  samples agree past a stability window.
- **Compare, then decide.** Slider compare and hold-Space blink compare,
  rendered fresh from disk; edited versions pass a review queue before
  anything is accepted.
- **Freeze a task, then trust it.** Freeze a finished selection into a task
  package (manifest, read-only Selects, Lightroom and Capture One
  workspaces, notes, review/share folders). Move or delete the source
  folder afterwards — the task still opens from the package alone. Corrupt
  manifests are quarantined and reported, never silently zeroed.
- **Sessions survive a restart**, with every original's fingerprint
  re-verified on recovery.

## Layout

| Path | What |
|---|---|
| `DarkroomRoundTrip/` | The macOS app (SwiftUI shell + `DarkroomCore`), its tests, build scripts and user manual (使用说明书.md) |
| `RoundTripKit/` | The standalone round-trip core library (fingerprints, session manifests, working copies, reclaim evaluation, FSEvents monitoring) and its tests |
| `.kiro/` | Kiro specs (`specs/roundtrip/`: requirements, design, tasks) and steering notes used to build this project |

The app package depends on the library by relative path (`../RoundTripKit`),
so keep the two folders side by side.

## Build & test

Requires macOS 14+ and a Swift 6 toolchain. No third-party dependencies.

```sh
# Run the full test baseline (both packages)
cd DarkroomRoundTrip && zsh scripts/baseline.sh

# Build the app bundle into DarkroomRoundTrip/dist/
zsh scripts/build-app.sh
```

383 tests, all green (RoundTripKit 79 + app 304; full baseline re-run
2026-11-27: 383 executed, 0 failures).

## Verification

Beyond the test baseline, the complete loop — import, stack-first culling,
⌘E checkout to Preview, edit, auto-reclaim, compare, review, freeze a task
package, recovery after deleting / moving the source folder, corrupt
manifest self-healing, date-based export, kill-and-reopen recovery — was
run hands-on in the real GUI, with SHA-256 fingerprints of all originals
identical before and after — most recently on 2026-11-27 with Sony ARW
files (the run shown in the demo video).

## License

MIT — see [LICENSE](LICENSE). Copyright (c) 2026 Canghai Yu.
