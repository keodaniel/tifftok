# UI/UX backlog

The build order for the whole product, grouped into chunks, is in [ios-backlog.md](ios-backlog.md#build-order-chunks). This file keeps the web review and the podcli P-items as detail.

From a review of the web app on 2026-12-13 (`develop` at `6e55760`). The app ran locally (`wrangler dev` + `FAKE_PIPELINE=1` worker, synthetic footage) and was screenshotted in Chromium at an iPhone 13 viewport (390×844) with the Home Screen app mode forced on. Screenshots: `docs/ui-review/`. Nothing here was checked on a real iPhone; items marked **verify** need that.

The user is Tiff, on her iPhone, in the Home Screen app. Her loop: upload an episode, check the framing, wait, review 5–15 clips, fix words or trims, keep the good ones, save them to Photos and post with the copied caption.

Pipeline ideas from the podcli review are at the end, as P-items (P1–P11).

**Priority:** P1 = she hits it on every episode, or it can lose work. P2 = friction or confusion she can work around. P3 = polish.
**Size:** S = under half a day, M = 1–2 days, L = 3+ days or touches the pipeline.

## Summary

Task 09 (2026-12-13) addressed items 1, 2, 3, 4, 7 (refetch on return; no pull-to-refresh), 9 and 12. Task 10 addressed 5, 10, 11 (trim by tapping words; no source preview yet) and 13. Still open: 6, 8 (step bar done, no time estimate), 14–16.

| # | Item | Pri | Size |
| --- | --- | --- | --- |
| 1 | Set expectations for the iOS picker wait, show the upload the moment it closes | P1 | S |
| 2 | Episode list row hides the title when the status is long | P1 | S |
| 3 | Upload lives only on Home: invisible in the list, yanks navigation | P1 | M |
| 4 | Clip review is a 9-screen scroll for 3 clips | P1 | M |
| 5 | Clip videos are black until played (no poster) | P1 | M |
| 6 | Save / Share may fail on iOS after a long download (**verify**) | P1 | S |
| 7 | Status goes stale when the app is reopened | P2 | S |
| 8 | Processing shows one word, no sense of progress or time left | P2 | M |
| 9 | Waiting-for-framing page says the same thing twice and nothing about what's next | P2 | S |
| 10 | Hosts and voices are "Left / Right / Voice 1 / S1", not Wes and Tiff | P2 | S |
| 11 | Trim is ±0.5 s taps only | P2 | S–M |
| 12 | Swap speakers and Run again sit under every clip, with a no-op default | P2 | S |
| 13 | No rename or delete; abandoned uploads stay "Uploading" forever | P2 | M |
| 14 | Upload resume likely never matches on iOS (**verify**) | P2 | S |
| 15 | Word sheet may sit under the iOS keyboard (**verify**) | P3 | S |
| 16 | Keep / Skip has no follow-through | P3 | S |

## Items

### 1. Picker wait: set expectations, show the upload as soon as the picker closes (P1, S)
![Uploading](ui-review/home-uploading.jpg)

**Problem.** When Tiff picks a long video from Photos, the iOS picker stays open with a loading bar while iOS copies the file out of the library (longer if the video is in iCloud and has to download first). DK expected the picker to close and the clip to appear as pending. The page can't run anything while the picker covers it: the input's `change` event only fires once iOS hands over the file. After it closes, the button shows "Uploading…" with 0% until `createEpisode` answers, and the list doesn't show the new episode at all (see 3).

**Fix.**
- One line under the button before she picks: "After you choose, iPhone takes a minute or two to prepare a long video. Leave it open; the upload starts on its own."
- On tapping the button, switch to a "Waiting for iPhone to prepare the video…" state, so that's what she sees the moment the picker closes. Clear it on the input's `cancel` event (Safari 16.4+) or on `focus` with no file.
- On `change`, show the file name and size right away ("IMG_2601 · 18.2 GB · starting…") before any API call, and add a pending row to Episodes.
- Spec FR-01 still needs the real-file check that Photos hands over the original. Developer reports say Photos can hand over a compressed copy where Files → Browse doesn't ([Apple forums](https://developer.apple.com/forums/thread/731042)); if milestone 2 confirms that, the hint should steer her to Files.

### 2. Episode list row hides the title (P1, S) — bug
![Home](ui-review/home-check-framing.jpg)

**Problem.** In `waiting_setup` the row shows the "Check framing" badge plus "Waiting for you to check the framing" (`white-space: nowrap`). The title shrinks to nothing, and the row is wider than the screen (the page scrolls sideways). Tiff can't tell which episode needs her.

**Fix.** Two-line row: title on top, status underneath, badge on the right. For `waiting_setup` show only the badge, not both. Add a test at 390 px.

### 3. The upload only lives on the Home component (P1, M)

**Problem.** Upload state is local to `Home`. The list doesn't re-fetch when the upload starts, so the new episode isn't listed. If she taps another episode mid-upload, the progress UI is gone (the upload keeps running), and when it finishes she is thrown onto the new episode's page from wherever she was.

**Fix.** Move the upload into an app-level store. Show a slim progress bar on every page and the uploading episode as the top row with its percentage. When it finishes, show a toast ("IMG_2601 uploaded. Processing started.") instead of navigating.

### 4. Clip review is a very long scroll (P1, M)
![Episode, 3 clips](ui-review/episode-ready-full.jpg)

**Problem.** Every clip card is a full-width 9:16 player plus text and 5 buttons, about 1.3 screens tall. 3 clips is about 9 screens (10,900 px at 3×); a normal 10-clip episode would be about 30. Keep / Skip sits below the video and text, so she has to scroll to decide. There's no count of what's left to review.

**Fix.** Make the episode page a compact list: poster thumbnail, title, hook, score, length, with Keep / Skip on the row. Add a header like "4 to review · 3 kept · 1 skipped" with a filter. Tapping a row opens a clip page: the full player with Keep / Skip / Save / Copy caption / Edit, and swipe or next arrows to move between clips. The editor can stay a separate route reached from there.

### 5. Clip videos are black until played (P1, M)

**Problem.** With `preload="metadata"` and no `poster`, every clip but the first showed as a black box (see 4). On iOS, Safari often shows nothing until playback starts. She can't scan the clips by eye.

**Fix.** The server writes a poster JPEG per clip (a frame about 1 s in, after the hook title shows) and uploads it next to the video; the Worker serves it; `<video poster>` and the list thumbnails from 4 use it. This touches `server/`, `worker/` and `web/`.

### 6. Save / Share may fail on iOS (P1, S, verify)

**Problem.** `save()` downloads the whole clip (50–150 MB) and only then calls `navigator.share`. WebKit requires a recent user tap for `share()`, so after a slow download it may reject with `NotAllowedError`, which shows as an error. "Preparing…" also gives no progress.

**Fix.** Try it on the phone with a 60 s clip on mobile data. If it fails: two steps (tap Save → download with progress → button becomes "Share to Photos", tap again), or prefetch the blob when the clip page opens (item 4).

### 7. Status goes stale when the app is reopened (P2, S)

**Problem.** The list polls only while something is busy; the episode page stops once it's ready. Coming back to the Home Screen app from the background (or from a push notification) can show old state until she force-closes it.

**Fix.** Re-fetch on `visibilitychange` / `pageshow`, and add pull-to-refresh on the list.

### 8. Processing shows one word, no progress or time left (P2, M)

**Problem.** During a 20–40 minute run the page says "Transcribing…" with a spinner. There's nothing about what's done or how long is left, and nothing tells her she can close the app and get a notification.

**Fix.** A step list (Uploaded ✓ · Finding hosts ✓ · Transcribing… · Picking clips · Rendering) with a rough estimate from the episode's length and recorded stage timings. Add "You can close the app. We'll notify you." when push is on.

### 9. Waiting-for-framing page repeats itself (P2, S)
![Waiting for framing](ui-review/episode-waiting-setup.jpg)

**Problem.** The status line and the banner both say "Waiting for you to check the framing". Nothing says that transcription and clip picking are already done and that rendering starts the moment she confirms.

**Fix.** Drop the status line in this state. Make the banner the call to action: "Check who's where. 1 minute. Clips start rendering as soon as you confirm." After "Looks right", show "Rendering 8 clips, about N minutes" on the episode page.

### 10. Hosts and voices have generic names (P2, S)
![Setup](ui-review/setup.jpg) ![Editor](ui-review/editor.jpg)

**Problem.** The setup page says "Left host: Voice 1 · Right host: Voice 2". The editor tags lines "S1" / "S2", which come from diarization labels, not the hosts, and don't match the confirmed setup. Tiff thinks "Wes" and "Tiff".

**Fix.** Host names in config (Worker var or a settings row: left = Wes, right = Tiff). Use them on the setup page, the voice question and the editor's speaker tags (mapped through the confirmed voices and the swap).

### 11. Trim is ±0.5 s taps only (P2, S–M)

**Problem.** Moving the start by 8 s is 16 taps, and each result can only be seen after a full re-render.

**Fix.** S: in the word sheet add "Start here" / "End here", so she taps the word she wants as the first or last word. Optionally add "previous / next sentence" nudges. M+: a low-res source proxy so the editor can preview the new range before re-rendering.

### 12. Swap speakers and Run again sit under every clip, with a no-op default (P2, S)
![Run again](ui-review/run-again-confirm.jpg)

**Problem.** Two cards sit at the bottom of every ready episode. "Swap speakers" does the same as "Swap hosts" on the setup page, but its effect (re-renders every clip; are approvals kept?) isn't stated. Run again preselects "Re-render", which with no edits only re-renders the same clips. The "tap again to replace 3 clips" confirm works but is easy to trigger by accident with a double tap.

**Fix.** Put both behind one "Something wrong?" disclosure: "Wrong person on screen → Check framing" (links to the setup page), "Pick new clips", "Start over". No preselected mode. Use a real confirm sheet for the replacing modes.

### 13. No rename or delete; abandoned uploads stay forever (P2, M)

**Problem.** Episodes are titled from the file name ("IMG_2601") with no way to rename them. Nothing can be deleted, so test runs and abandoned uploads (status `uploading` forever, with an open R2 multipart upload) pile up in the list.

**Fix.** Rename from the episode page (`PATCH /api/episodes/:id`). Delete with confirmation, which aborts the multipart upload and removes the R2 objects. List `uploading` rows older than 24 h as "Upload stopped. Pick the same video to resume", and expire them after 7 days.

### 14. Upload resume likely never matches on iOS (P2, S, verify)

**Problem.** Resume needs the same `name`, `size` and `lastModified`. The iOS picker hands Safari a fresh copy each time, and `lastModified` may change between picks, so "pick the same video to resume" may start a new 20 GB upload.

**Fix.** Check on the phone (pick the same video twice and log `lastModified`). If it changes, match on name and size only, and say "Resuming at 63%" so she can tell.

### 15. Word sheet may sit under the iOS keyboard (P3, S, verify)
![Word sheet](ui-review/word-sheet.jpg)

**Problem.** The sheet is fixed to the bottom and focuses its input, which opens the keyboard. In iOS standalone mode, fixed-bottom elements are often covered by the keyboard.

**Fix.** Check on the phone. If it's covered, position the sheet with `visualViewport` or put it at the top.

### 16. Keep / Skip has no follow-through (P3, S)

**Problem.** Keep and Skip only tint the card. Skipped clips stay full size in the list, and there's no "save all kept" step.

**Fix.** Collapse skipped clips (with an undo). Covered mostly by 4. Later: "Save all kept" as one share sheet, if iOS allows several files.

## Pipeline ideas from the podcli review (P-items)

Added 2026-12-14 from a review of [podcli](https://github.com/nmbrthirteen/podcli) v2.12.0, an open-source desktop podcast clipper. The full comparison, with studio screenshots, is in the project doc "What TiffTok can build on from podcli". podcli is AGPL-3.0, so **we take techniques, never code**: every item is written fresh in our repo. The models named below are MIT or Apache-2.0 and can be used directly.

Every item works for any show. Show-specific settings go in the show profile (`shows/*.json` → D1, task 13), never in code. *Saves* is in minutes of the host's hands-on time per one-hour episode, measured against the assumed 240-minute breakdown in `docs/ios-backlog.md`. *Where*: OptiPlex = `pipeline/` + `server/`; Worker; web; app = iPhone app.

| # | Item | Saves | Conf | Size | Where | iOS backlog |
| --- | --- | --- | --- | --- | --- | --- |
| P1 | Multi-range Reels: skip the ramble inside a clip | 8 | M | M | OptiPlex, web, app | 14 |
| P2 | Picking rules and sub-scores in the selection prompt | 5 | M | S | OptiPlex | 14 |
| P3 | Cold-open hook: replay the best line first | 2 + reach | L | M | OptiPlex, web, app | 14 |
| P4 | Laughter and reaction signal | 5 | M | M | OptiPlex | Proposed A |
| P5 | Show voice in the AI prompt (extends `ai` in the show profile) | 3 | M | S | OptiPlex, Worker | 17 |
| P6 | Posted list: never re-suggest a published moment | 3 | M | S | OptiPlex, Worker | 10 |
| P7 | Name glossary applied to every transcript | 8 | M | S | OptiPlex, Worker | 8 |
| P8 | Trim overlapping picks instead of dropping them | 2 | M | S | OptiPlex | — |
| P9 | Silero VAD as a safety net for cuts | 5 | M | S | OptiPlex | 5 |
| P10 | Inset layout (speaker full frame, co-host in a corner) | 0 + look | L | M | OptiPlex, web, app | — |
| P11 | Instagram overlay toggle on the clip preview | 2 | L | S | web, app | Proposed B |

P1–P3 are one task spec ("Reels v2"), about 3 days. P5–P7 share the show-profile and prompt plumbing and fit one more task. P10 and P11 only if Tiff asks.

### P1. Multi-range Reels (saves ~8 min, M)

**Problem.** A Reel is one continuous range today (`select.py` `start/end`, the script's `from/to`). When the best 40 s has a 10 s ramble in the middle, the AI either picks a long clip or skips the moment, and the host trims it by hand.

**Build.** The script pass returns `keep: [[from, to], …]` sentence ranges per Reel (1–3 ranges, each on sentence boundaries, total within `min_len`–`max_len`). `render.py` joins the pieces with the same 20 ms audio fades the full episode uses, in its single pass. Captions are retimed onto the joined timeline. The clip editor shows each skipped stretch as struck-through text that can be brought back with one tap. Old plans with one range still load.

**Accept.** Unit tests for range validation and caption retiming; a 2-range clip renders and passes `check.py --platform reels`; the join is checked by ear on one real episode.

### P2. Picking rules and sub-scores (saves ~5 min, S)

**Problem.** The prompt asks for a hook and a self-contained clip, but the picks still open on words like "So", "That" or "Yeah" that point back before the cut, or start on an answer without its question.

**Build.** In `script.py` and `select.py` prompts: start on the question when the clip is an answer (unless the question rambles past ~8 s); never open on a back-pointing word (list in config); write a one-sentence payoff for the viewer before the hook, and the title from it; spread picks across the whole episode; score four 1–5 dimensions (standalone, hook, relevance, quotability) beside the 0–100 score. A post-check widens the start by one sentence when it still opens on a listed word.

**Accept.** Tests for the post-check; an A/B on one real episode (old prompt against new) reviewed by the host.

### P3. Cold-open hook (saves ~2 min plus reach, L)

**Problem.** The strongest line often sits mid-clip; the on-screen hook title is the only thing working in the first 2 s.

**Build.** An optional `cold_open: {from, to, mode: "repeat" | "move"}` on a Reel: 1–15 s of words spoken inside the clip, chosen by the script pass. `repeat` plays it first and again in place; `move` lifts it out. The renderer orders pieces as cold open, then body. The editor gets a "Cold open" chip on the clip with Remove.

**Accept.** Tests for validation (inside the clip, on word boundaries, 1–15 s); one rendered sample looked at with `look.py`.

### P4. Laughter and reaction signal (saves ~5 min, M)

**Problem.** Funny moments are the easiest Reels to miss from text alone, and laughter is the clearest sign of one. The trust tiers in iOS item 5 also need to know where laughter is, to keep cuts away from it.

**Build.** Run YAMNet (Apache-2.0, a waveform-in ONNX export) with `onnxruntime` (no torch) once per episode on the OptiPlex, on the 16 kHz mono audio we already extract. Write `reactions.json` (laughter, applause, cheering per second). Pass laugh times to the script prompt as "reaction anchors"; add a small score boost (at most +3 on the 0–100 score, a tie-breaker only) to clips containing a laugh; for a clip built around a laugh, extend the start back up to 8 s to the sentence that caused it. Normalize per episode, never with fixed thresholds.

**Accept.** Unit tests on synthetic curves; on one real episode, laughs land within 1 s of where a listener hears them (spot-check 10). A one-hour episode adds under a minute of CPU.

### P5. Show voice in the AI prompt (saves ~3 min, S)

**Problem.** Titles and captions come out generic. The show profile has `ai.about` and `ai.tone` but nothing about banned words, title shapes or what the audience wants.

**Build.** Extend the show profile's `ai` block: `audience`, `banned_words`, `title_examples` (3–5 titles the show liked), `avoid` (topics or phrasings). Pass them to every prompt; check titles and captions for banned words after the model answers. Editable in Settings and in new-show onboarding (iOS item 17).

**Accept.** Migration plus tests for the prompt builder and the banned-word check.

### P6. Posted list (saves ~3 min, S)

**Problem.** Re-running clip picking, or picking from a later episode that revisits a topic, can suggest a moment that's already posted.

**Build.** When a Reel is marked posted (iOS item 10, or a web button), store its title, transcript text and source range per show. The prompt lists the last 30 posted titles to avoid; after the model answers, drop any pick whose title is 90% similar (`difflib`) or whose range overlaps a posted range in the same episode.

**Accept.** Tests for the similarity filter; a Worker test for the posted endpoint.

### P7. Name glossary (saves ~8 min, S)

**Problem.** Whisper misspells the same names, brands and in-jokes every episode, and each one is fixed by hand in every caption.

**Build.** `glossary` in the show profile (`{"heard": "written"}`, matched as whole words, case-insensitive, multi-word allowed). Applied right after transcription, before any AI pass, and given to Whisper's initial prompt. In the caption editor, fixing a word offers "Always write it this way", which adds a glossary entry. Same as iOS item 8, which owns the phone side.

**Accept.** Tests for multi-word and punctuation-preserving replacement.

### P8. Trim overlapping picks (saves ~2 min, S)

**Problem.** `script.py` drops the weaker of two overlapping Reels, losing a good moment.

**Build.** Cut the weaker clip back to the last sentence boundary before the overlap (or the first one after), and keep it if it is still at least `min_len`. Pure function with tests.

### P9. Silero VAD safety net (saves ~5 min, S)

**Problem.** Full-episode pauses are judged by gap level and transcript words. When Whisper misses a word, a cut can land on speech; the host finds it by ear.

**Build.** Run Silero VAD (MIT, ONNX, CPU) once per episode; never cut where VAD hears speech, and pad cuts by about 0.1 s. Feeds the confidence used by iOS item 5's trust tiers.

**Accept.** Tests on synthetic audio (tone bursts in silence); on one real episode, no cut lands inside a VAD speech segment.

### P10. Inset layout (look, L)

**Problem.** For a long answer, `active_speaker` hides the listener's reactions, and `split` halves both faces.

**Build.** A fourth `layout`: the speaker full frame with the co-host in a rounded corner picture, placed inside the Reels safe zone. Single-pass render; contact sheet checked with `look.py`.

### P11. Instagram overlay toggle (saves ~2 min, L)

**Problem.** The host can't see whether captions or the hook title sit under Instagram's own buttons and caption until the Reel is posted.

**Build.** A toggle on the clip preview that overlays a wireframe of the Reels UI (safe zones: top 13%, bottom 22%, left 6%, right 17%, per the ffmpeg skill). Front end only.
