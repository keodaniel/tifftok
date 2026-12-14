# UI/UX backlog

The build order for the whole product, grouped into chunks, is in [ios-backlog.md](ios-backlog.md#build-order-chunks). This file keeps the web review and the podcli P-items as detail.

From a review of the web app on 2026-12-13 (`develop` at `6e55760`). The app ran locally (`wrangler dev` + `FAKE_PIPELINE=1` worker, synthetic footage) and was screenshotted in Chromium at an iPhone 13 viewport (390×844) with the Home Screen app mode forced on. Screenshots: `docs/ui-review/`. Nothing here was checked on a real iPhone; items marked **verify** need that.

The user is Tiff, on her iPhone, in the Home Screen app. Her loop: upload an episode, check the framing, wait, review 5–15 clips, fix words or trims, keep the good ones, save them to Photos and post with the copied caption.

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
