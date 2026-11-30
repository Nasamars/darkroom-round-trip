# Darkroom Round-Trip — User Manual (English translation)

Version: 0.1.0 (Step 36) | Requires: macOS 14 or later

*This is the English translation of the original Chinese manual (使用说明书.md), provided for the Kiroween 2026 judges. The original Chinese text remains authoritative.*

## 0. Read first: how this manual is written

This manual only describes **verified** behavior. Each section is marked with how it was verified:

| Mark | Meaning |
|---|---|
| [Verified in UI] | Actually operated in the 2026-11-13 UI walkthrough (with real DNG files: import, culling, check-out, editing, automatic check-in, comparison, review approval, export by date, quit-and-reopen recovery; originals verified unchanged with SHA-256 before and after). |
| [Verified by automated tests] | The behavior rules are verified by unit or integration tests, **but have not yet been operated in the UI**. Button positions and appearance follow the actual UI. |

Behavior that has not been verified is not written into this manual; it is listed in the acceptance checklist （验收核对与总验证清单.md) as to-be-tested. The mapping between features and the original requirements numbering is in `README.md`.

All code was written new for this project; no code from the author's earlier app was reused.

## 1. What this is

A locally-running photo culling and post-processing task manager: open a photo folder → four-state culling → write processing requirements → build a frozen Lightroom / Capture One task → dual-software sample review and redo → share organization. You can also hand a copy of a single photo to an external editor and have the edit automatically collected back.

Three principles ([Verified by automated tests]; "originals are read-only" was also verified with SHA-256 in the UI walkthrough):

- **Originals are read-only.** The app only reads the photo folder. The single operation that can touch an original is "Move to Trash" in Section 9, and it requires your explicit confirmation.
- **Only copies are handed out.** External editors, Lightroom and Capture One all receive copies.
- **No networking.** Analysis is done on-device with system frameworks; nothing is uploaded.

## 2. Install and launch [Verified in UI]

1. Put `DarkroomRoundTrip.app` anywhere and double-click to launch.
2. The app is self-signed and not notarized. If the system blocks it, right-click the app, choose "Open", and confirm once.
3. To try the app with its data in a temporary directory: `open DarkroomRoundTrip.app --args -RoundTripRoot /tmp/drill-app`.

## 3. Import and grouping

[Verified in UI] Click "Open Folder" in the toolbar and choose a photo folder; photos load and are analyzed in the background. Only photos directly in that folder are read, not subfolders.

[Verified by automated tests]

- Supported extensions: jpg, jpeg, png, tif, tiff, heic, heif, arw, cr2, cr3, nef, nrw, dng, raf, orf, rw2. Real RAW files have only been UI-tested with DNG.
- Previews follow EXIF orientation: a photo stored landscape but flagged portrait displays as portrait, with its aspect ratio unchanged.
- Shooting date comes from EXIF capture time, falling back to TIFF time, then to the file date.
- Scene category comes from face detection: no faces = Landscape; the largest face covering 4% or more of the frame, or 4 or more faces = People; otherwise = Mixed. Photos that could not be analyzed have no category.
- Similar photos from the same day are grouped together (feature distance 0.45). Photos without features form single-photo groups; photos from different days are never merged.
- "Stack" view: a group of similar photos is one stack; stacks can be merged and split. Stack merges/splits are not saved. For culling inside a stack, see Section 4.1.

### Step 32 UI adjustments (aligned with the original app v0.3–v0.7; not yet UI-tested)

- **The left sidebar is the culling navigator**: "Content" lists All / Landscape / People / Mixed / Undetermined with counts; clicking filters the view (display only, does not change task scope). "Progress" lists Keep (green), Alternate (orange) and Reject (red) counts; click to view one state, click again to restore. "Sessions" lists external-edit round-trip sessions, or one small line of text when there are none.
- The sidebar collapses automatically when no photos are loaded and no session exists, and expands when photos load or a session appears. The leftmost toolbar button toggles it manually; a manual choice is not overridden until the "has content / has no content" condition changes again.
- **Two lines at the top**: line one is "Decided n/m stacks · Rated x/y photos"; line two is the four counts "Keep · Alternate · Reject · Undecided".
- **Task-building prompts** appear only when you click "Build Task Package…": if conditions are unmet it states exactly what is missing and does not open a folder picker. New / Cancel Revision lives in that button's dropdown menu.
- **Stack cards** show "Scene · N photos", capture time, and status (green "Done" when every photo is decided, otherwise "Rated x/N").
- **Thumbnail badges** (changed in Step 33): a solid round badge, 18 pt in diameter, at the top-right — Keep = green with a white ✓, Alternate = orange with a white star, Reject = red with a white ✗; **Undecided photos get no badge**. Decided photos get a 2.5 pt card border in their state color. The filmstrip and in-stack thumbnails use the same badges and borders.
- **Large-photo state flag** (Step 33): the top-left of the large view always shows the current photo's state — green "Keep", orange "Alternate", red "Reject", gray "Undecided". Display only; it follows the selected photo in real time.
- **Buttons show current state** (Step 33): in the top "Keep·P / Alternate·A / Reject·X / Undecided·U" buttons, the current photo's button is filled with its state color; the others use the normal style. The same applies to the "Keep this one / Alternate / Undecided" buttons under each in-stack card: "Keep this one" is green only when that photo is kept, no longer always blue. Click behavior is unchanged.
- **Sharpness** is shown as an integer 0–100%: a log scale where 0.0001 = 0% and 0.05 = 100%; the "image looks soft" threshold of 0.002 is about 48%. The threshold itself is unchanged.
- **Status text appears only in the bottom status bar**: import progress, copied, synced, moved to trash, freeze blocks and revision notices all appear there; the inspector no longer repeats them.
- **Dual-software review** first opens the in-app explanation and the recent task-package list; clicking "Open" is enough. The system folder picker is only a secondary entry, "Choose another task folder…".
- **The bottom of the inspector** has a full-width green "Keep · P" button and side-by-side "Alternate · A" and "Reject · X" buttons — the same actions as the top buttons and the P / A / X keys.

## 4. Four-state culling

[Verified in UI]

| State | Key | Meaning |
|---|---|---|
| Keep | P | Goes into the task |
| Alternate | A | Held back for now; does not go into the task |
| Reject | X | **Marks only; never deletes the file** |
| Undecided | U | Clears the mark |

- The top shows the rated count and per-state counts; the filmstrip can be filtered by state.
- Marks save automatically and survive quit-and-reopen.
- **Marks survive folder renames and moves** (Step 36): on reopening, the app recognizes the original photos by file content (file size + the first and last 64 KB), and carries over marks, looks, checkmarks, notes and freeze states, reporting in the status bar how many photos were recognized. If the same photo still exists at the original location (copied rather than moved), nothing is transferred. Photos in frozen tasks are matched by SHA-256, and requirement edits still write into the task. The `marks.json` format is unchanged.

[Verified by automated tests]

- If the marks file is corrupted, a backup is saved as `marks.corrupt-<time>.json` with a notice; the original file is not overwritten.
- After reopening, the app can compute the next not-yet-finished stack (it does not auto-jump to it at launch).

### 4.1 Culling inside a stack (changed in Step 28) [Verified by automated tests]

Feedback from real use on 2026-11-22: previously, picking one photo in a stack turned all others into alternates and immediately jumped to the next stack, leaving no time to keep several or change a pick. Step 28 changed the rules to the following (the new rules have not yet been UI-tested):

- When a stack is open, each photo has three buttons underneath: **Keep this one**, **Alternate**, **Undecided**. The top P / A / X / U buttons and keys also act on the selected photo.
- **Picking does not jump away.** After any in-stack pick or change, you stay in the current stack.
- **A stack can keep several photos.** Click "Keep this one" on the second and third photos too; earlier keeps are not changed.
- **Auto-alternate only fills empty slots.** When you click "Keep this one", photos in the same stack that **have no mark and were never manually touched** are marked Alternate automatically. Photos already marked Keep, Alternate or Reject are never auto-changed; a photo you manually set back to Undecided is not auto-filled again either (this memory lasts only while the app stays open; after reopening, saved marks are never auto-changed).
- **Auto-alternates count as decided only after you have looked at them** (Step 36): after clicking "Keep this one", auto-marked alternates do not make the stack "decided" until you click "This stack done, next stack" or mark them manually; the stack card shows "N auto-alternates awaiting review". In `marks.json` they are still alternates and count normally when building a task. The "awaiting review" list is stored in `Culling/auto-alternates.json` and survives reopening.
- **You can change a pick.** A marked photo can be clicked back to Alternate or Undecided; only the photo you click changes.
- **There are only two ways to leave a stack:** click "**This stack done, next stack**" at the top, or click "Back to stack view" and pick another stack yourself.
- "This stack done, next stack" opens the next stack after the current one that still has undecided photos (wrapping to the start at the end, never returning to the current stack). When every stack is decided it returns to the stack list and reports "All stacks decided". A stack that still has undecided photos can be skipped this way; it remains undecided.
- Progress is still counted per stack: a stack counts as "decided" only when every photo in it has a mark.
- Marks are still stored in the original `Culling/marks.json` in the same format (four states, schema 2); earlier marks are not lost.

## 5. The right inspector: metrics and processing requirements

Step 29 moved the requirements panel from a horizontal band above the photos to a permanent inspector column on the right of the window (layout [changed in Step 29, not yet UI-tested]; rules [Verified by automated tests], same as Step 25). After a folder is opened it stays on the right; when the window narrows, the photo area shrinks first and the inspector keeps its 320 pt width; when the mark bar and condition bar above the photos no longer fit, they wrap to two lines automatically so no button or text is clipped. Minimum window width is 1100 pt.

From top to bottom:

### 5.1 Filename and date

Filename and capture time, with small tags below: Landscape / Portrait / Square (by EXIF orientation), scene category, current mark.

### 5.2 Initial-screening judgments

Neat "label — value" rows: People (number of faces detected), Sharpness, Highlight ratio, Horizon tilt ("No horizon detected" when it cannot be detected). While analysis is still running it shows "Analyzing".

### 5.3 The feel of the finished photo

Two side-by-side buttons, **Leica look / Zeiss look**, with the current look highlighted and one line underneath describing that look's visual target:

- Leica look: natural warm skin tones, gentle micro-contrast, keeps the ambient atmosphere and a slight grain.
- Zeiss look: clear and neutral, well-separated layers, solid detail, restrained color.

Defaults are assigned by category: People and Mixed get the Leica look; Landscape and uncategorized get the Zeiss look, and the description line notes "by category". Clicking the other button switches to a manual choice; clicking back to the category's own look returns to the category default. Both software pipelines share this look.

### 5.4 Post-processing suggestions

Each suggestion is a full-row card: a large checkbox on the left, then an icon and one complete sentence. Card background color encodes its nature: blue = a treatment to apply, green = a "basically normal" status, orange = something you should look at again (no reliable horizon line, soft image). Clicking the checkbox or the card toggles it; selections are saved per photo.

| Situation | Suggestion | Default |
|---|---|---|
| Faces present, or category is People / Mixed | Even out skin tone; light skin smoothing (soften blemishes and fine lines only, keep pores and skin texture, keep natural skin color, do not flatten) | Checked |
| Highlight clipping ≥ 2% | Pull down highlights, stating the clipped ratio | Checked |
| Highlight clipping < 2% | Highlights basically normal | Unchecked |
| Tilt 1°–15° | Rotate clockwise / counter-clockwise by the stated degrees to level the horizon | Checked |
| Tilt < 1° | Horizon basically level | Unchecked |
| No horizon line detected, or tilt over 15° | No reliable horizon line; please confirm level and orientation manually | Checked |
| Sharpness < 0.002 | Image looks soft; please re-confirm whether to keep it | Unchecked |

Suggestions are requirement text only; **they never modify any image automatically**.

### 5.5 My notes

A multi-line text box showing example text when empty. Every edit saves automatically and survives reopening.

### 5.6 Final processing requirements

The bottom of the panel shows the merged result directly, updating live as you change things: **Look + checked suggestions (in the table's order) + My notes**. Unchecked suggestions are not included. The "Copy" button next to the title puts exactly the displayed text on the clipboard.

## 6. Building tasks, freezing, and revisions [Verified by automated tests]

### 6.1 Conditions for building a task

The scope is the opened folder; if a capture day is selected, only that day counts. Both conditions must hold at the same time:

- No undecided photos in scope;
- At least one kept photo.

When conditions are unmet, no files are generated and the missing conditions are listed **together**, e.g. "3 photos are still undecided — please decide all of them first. No kept photos — keep at least one."

When conditions are met, a confirmation dialog states the scope first, e.g. "Build task. Scope: folder Trip, capture day 2026-10-26 · 12 photos in total · 5 kept go into the task." Only after clicking "Continue, choose task location…" do you pick a folder. If you change the date filter while the confirmation is open, it will not proceed (Step 35).

### 6.2 Task directory

The task is written into a hidden staging directory first and published in one move only when everything succeeded. A failure midway rolls back the partial product; the original photos and older tasks are unaffected.

```text
<task>/
├── task.json        Task manifest: version, ID, revision relation, scope, and the final requirement for every photo (written first)
├── Selects/         Original copies + selected-list.json + selected-list.csv (read-only)
├── Lightroom/       Import/  Notes/  Export/v001/
├── CaptureOne/      Selects/ Notes/  Output/v001/  Capture/  Trash/
├── Review/          Dual-software review records
├── Redo/            Per-photo redo requirements
├── Share/           Share decisions and share packages
└── Logs/task-log.txt
```

- Each software gets its own working directory, one set per task; a revision is a new set.
- The app **does not create** Lightroom catalog files (`.lrcat`) or Capture One session files; import `Lightroom/Import/` in your software yourself, or point the session at `CaptureOne/Selects/`.
- Counts can be cross-checked: manifest photo count = copies in `Selects/` = rows in both lists = copies for both software pipelines. Lists, XMP files and `.DS_Store` count as extra files, not photos.

### 6.3 Freezing

- Once built, **kept photos in the task** are locked and cannot be changed; the app reports "Locked… to change the list, build a new revision". Alternate and rejected photos in scope are not frozen and can be edited as usual, or moved straight to the Trash (changed in Step 35). If you change an alternate to Keep, adding it to the task still requires a new revision.
- Freezing follows the `task.json` in the task folder: if you switch computers, clear the app data, or move the task, open it once with "Open Existing Task…" and the freeze is restored; requirement edits then write to the task's new location (Step 35).
- The `Selects/` folder and its files are set read-only, so originals cannot be deleted.
- **Processing requirements can still be edited after freezing**: edits sync to `task.json`, both lists, and both software pipelines' `Notes/` requirement files; a software pipeline that already has finished output is marked "Needs re-review".

### 6.4 Revisions

- To change the list, click "New Revision…", make your changes, and build again to get a new task (name suffixed `_r02`); its `task.json` records which task it revises. **The old task is preserved as-is.**
- "Cancel Revision" restores marks, looks and notes to their frozen state.
- Changing the list (a revision) and redoing a single finished photo (Section 7) are different things.

## 7. Dual-software review and redo [Verified by automated tests]

- After you place exported results into `Lightroom/Export/v001/` and `CaptureOne/Output/v001/`, click "Refresh" to read them. Files are matched to originals by filename without extension; small images with `2048px` in the name do not count as finished output.
- Each software pipeline has its own state — Awaiting output, Awaiting review, Satisfied, Needs redo, Needs re-review — independent of the other.
- "Redo…" requires a specific written requirement. That pipeline then moves to its next version (e.g. v002), and the requirement is written to `Redo/<software>/<filename>_v001_redo-requirement.txt`.
- Only samples in the current version folder count. If v002 has not been exported yet, the app reports "No v002 samples yet" and **never passes off v001 as v002**; older versions are kept for reference.
- A task counts as complete only when every photo is Satisfied in both pipelines.

## 8. Share organization [Verified by automated tests]

- Each photo has four direct buttons: **To confirm, With friends / group photo, Landscape / still life, Just myself**. One click saves. Landscape-category photos default to "Landscape / still life"; everything else defaults to "To confirm".
- **Only "With friends / group photo" and "Landscape / still life" go into a share package.** Who counts as a friend is your judgment; the app does not identify anyone.
- Which software and version is chosen for each photo, in priority order:
  1. Your manual choice (including deselecting everything);
  2. A review-Satisfied version;
  3. By default, the highest version from each pipeline; if only one pipeline has output, that one.
- "Restore default selection" returns to rules 2 and 3. A manual single selection does not revert to dual selection after reopening.
- Before generating, the app shows the photo count and file count for confirmation (e.g. 10 photos × 2 pipelines = 20 files). Photos that were let through as "Landscape" only because no face was detected are counted out separately, reminding you to check them first (Step 35). When there is nothing shareable, no empty package is generated and the reason is stated.
- Share packages are placed in `<task>/Share/Packages/SharePackage_<time>/Photos/<software>/<vNNN>/`, with a `share-manifest.json` recording scope, original files, sources and copy paths. Existing packages are kept; a failure rolls back the unfinished package.
- Only one task can be shared at a time; EXIF/GPS is not stripped from photos.

## 9. Moving rejected photos to the Trash [Verified by automated tests]

- Marking Reject (X) **does not delete files**. To clear rejects, use the separate "Move to Trash" menu.
- Only photos marked Reject can be moved; a confirmation dialog states the photo count and file count first, and **nothing moves unless you click Confirm** — cancelling changes nothing.
- A photo and its same-named XMP move to the system Trash together; you can "Put Back" in Finder, or restore via the in-app menu. A missing XMP is not an error.
- After moving, the photo disappears from lists, filter counts and stacks, leaving no empty entries.
- **Kept photos in a frozen task cannot be moved**; the app reports "Blocked by freeze". Rejected photos in the same scope can be moved (Step 35). A photo currently checked out for external editing cannot be moved either.

> Automated tests use a fake Trash. For the real Trash, only try it with drill material generated by `zsh scripts/make-drill-photos.sh` — **never with a real photo library**.

## 10. Opening an existing task [Verified by automated tests]

- Toolbar: "Open Existing Task…". You can select: the root folder holding tasks, a task folder, any subfolder or file inside a task, `task.json`, or `task-manifest.json`. From a subfolder, the search goes up at most 6 levels.
- When the root holds several tasks, the most recently created one in the manifest is opened, and the top states which task was opened and how it was found; the "Other tasks" menu switches between them.
- It reads only files inside the task package and **does not depend on the original photo folder**: the task still opens after the original folder is deleted.
- After a task is moved as a whole, the newly selected location wins; later refreshes use the new location too.
- Missing copies are reported as "M of N photos are missing copies", shown with placeholder icons in the list.
- If review records, share records or `task.json` are corrupted, the app reports it and does not modify the original files.

## 11. External-edit round trip

[Verified in UI]

- Choose an editor (default "Preview"), select a photo and press **⌘E**: the app generates a working copy and opens it in the editor.
- Edit in the editor and press ⌘S to save. Within seconds the app automatically collects the edit and registers it as a new version.
- "Compare": original on the left, edited on the right, drag the divider; **hold Space** to see the original.
- The status line shows "Original unchanged · verified at HH:MM" — a freshly computed SHA-256 result.
- Quit and reopen: the session restores automatically.

[Verified by automated tests]

- Working copies of RAW and HEIC photos are 16-bit TIFFs; JPEG, PNG and TIFF are copied byte-for-byte.
- ⌘-click / ⇧-click to select several photos, then ⌘E for batch check-out: only the first one opens, one failure does not affect the others, and results are listed per photo.
- A corrupted session file is skipped with a notice and is not rewritten.

## 12. Review queue (original vs. edited)

[Verified in UI] Collected edits enter the review queue; after comparing, press **⌘Return** to approve.

[Verified by automated tests] ⌘⌫ rejects. A review verdict belongs to that version only; after re-editing, the new version returns to awaiting review. Verdicts are stored in the app data and survive reopening.

## 13. Export by date

[Verified in UI] Click "Export by Date…" and choose an empty folder: kept photos are placed into `YYYY-MM-DD/` folders by capture date, and a zip share package is generated.

[Verified by automated tests]

- For each photo, the edited version is used when one exists, otherwise a copy of the original; **review verdicts are ignored** — rejected versions are exported too.
- `results.txt` and `share-manifest.json` are included; failed photos state the reason.
- If the target is the originals' folder, a session directory, or the app's round-trip storage, the export is refused with the reason stated.

## 14. Leica / Zeiss look preview [Verified by automated tests]

- The toolbar "Look" previews Original, Leica look and Zeiss look; "Export Look…" exports a JPEG with the look applied.
- These are newly written Core Image approximations — not Lightroom or Capture One presets, and not the brands' official color science.
- They affect only previews and exported files, never originals or copies.

## 15. Where data lives

App data is in `~/Library/Application Support/DarkroomRoundTrip/` (or the folder given by `-RoundTripRoot`):

| Path | Contents |
|---|---|
| `Culling/marks.json` | Culling marks |
| `Culling/requirements.json` | Each photo's look, checkmarks and notes |
| `Culling/task-freezes.json` | Freeze records and the revision being edited |
| `Review/review-decisions.json` | Review verdicts for original vs. edited |
| `RoundTrip/<photo>-<short hash>/<session>/` | External-edit working copies and session manifests |

The task's own data lives in the task folder (see 6.2). Note: personal notes and checkmark states live in the local app data; a task stores only the merged final requirement text. If you copy a task to another computer you can see the requirement text, but the editing controls will not be restored.

## 16. Keyboard shortcuts

| Shortcut | Function | Verified |
|---|---|---|
| P / A / X / U | Keep / Alternate / Reject / Undecided (in a stack, changes only the selected photo; does not jump away) | In UI (new in-stack rules: automated tests) |
| ⌘E | Check out; batch check-out when several are selected | In UI (single photo) |
| Space (hold) | See the original while comparing | In UI |
| ⌘Return / ⌘⌫ | Approve / reject in review | Approve: in UI; Reject: automated tests |
| ⌘-click / ⇧-click | Multiple selection | Automated tests |

## 17. Not yet implemented

- Merging several tasks / several dates into one share package: **on the roadmap, not implemented**.
- Automatic judgment of expressions, closed eyes, or action quality: **on the roadmap, not implemented**.
- Trip coverage checks, batch scope controls, "Open workspace" / "Open share package folder" buttons, share-page thumbnails, empty-folder notices, stripping EXIF/GPS when sharing: not implemented.
