# Task 26: Episode trims, chapter cuts and off-topic talk

DK, 2026-12-17, after the first TestFlight build: removing a chapter didn't change the full episode, there was no obvious way to cut words or set where the episode starts and ends, the pre-show chat about Wes's shoelace stayed in and was labelled "Intro", and the Approve popup opened in the middle of the Reels list. Built on task 24 (one editor, PR 30); merge after it.

## What was wrong

1. **Chapters are labels.** The minus button on a chapter deleted the label from the episode description and cut no audio.
2. **No way to set the ends.** Cutting chosen words arrives with task 24 (select words, Cut). There was no "start here" or "end here".
3. **The script could not cut the ends.** The prompt said a tangent is "never in the first or last 30 seconds" and `validate()` dropped any that were, so pre-show and post-show chatter always stayed in. Tangents also had to be 20 s or longer.
4. **Approve popup.** On iOS 26 a `confirmationDialog` shows as a popover anchored to its view (the scroll content), so it pointed into the Reels. Its purple Approve text was hard to read on grey, and Approve was offered on an empty placeholder script.

## What changes

### Full episode (iOS)
- Each chapter's `…` menu: **Cut this chapter from the episode** (cuts its audio, from its start to the next chapter), **Start the episode here**, **End the episode before this**, **Remove the label only (keeps the audio)**.
- Transcript selection bar: **Start here** and **End here** beside Cut, Put back and Make a Reel.
- The totals card says where the episode starts and ends in the recording when either end is trimmed.
- Chapters follow cuts: when the edit changes, chapter times move with the audio (`TiffTokCore.ChapterMath`).

### Script (pipeline)
- The model gives **opening** (first sentence of the show) and **closing** (last sentence). Everything before or after becomes an edge trim: a tangent with `edge: "start"|"end"`, `flag: "pre_show"|"post_show"`, cut by default, not asked. Dropped if under 3 s or over 30% of the recording. The trim runs from 0 or to the very end of the recording.
- Middle tangents: no 30-s edge rule; at least 10 s. Each has a `flag`:
  - cut without asking: `logistics` (production talk), `restart` (false starts);
  - **your call** (`ask: true`): `side_chat`, `inside_joke`, `private`, `plug`, `heated`, and any the model marks `unsure` (those default to keep).
- Reels: never open or close on small talk, greetings, sign-offs, logistics, side remarks or bare reactions (prompt and code). A Reel that overlaps the edge of a tangent is shrunk off it instead of dropped; leading and trailing back-channel sentences ("Yeah.", "Haha right.") are trimmed. A tangent inside a Reel still drops it.
- Chapters: a chapter that starts inside a cut stretch is dropped before mapping to edited time, so the pre-show "Intro" doesn't become the first chapter.
- `cut`/`keep` stay the only decisions; the Worker needs no change.

### Script review (iOS, web)
- **Your call** card first: each flagged stretch with its kind, the AI's reason and Keep it / Cut it.
- Edge trims read "Before the show starts" / "After the show ends".
- The Approve question is a centered alert with a light tint. When the AI step failed (warning, no Reels, nothing to cut) the screen says so and the alert offers **Try the AI again**, **Approve anyway** or Cancel.

## Tests
- `pipeline/tests/test_script.py`: edge trims (made, dropped, kept on revision), flags and defaults, overlap with trims, Reel shrinking and back-channel trimming, chapter after the pre-show.
- `TiffTokCore`: `ChapterMathTests`, tangent flag decoding.
- `web/src/script.test.ts`: `tangentKind`.

## Deploy
OptiPlex rebuild for the pipeline change; app via TestFlight. No migration.
