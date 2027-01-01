# iPhone app backlog

Started 2026-12-14 from `develop` at `7af25b9`. Owner: DK. Plan and milestones: `docs/ios.md`. Web backlog and podcli P-items: `docs/backlog.md`. **Build order for everything: [Build order: chunks](#build-order-chunks).**

## The rule for this list

Every item has to cut Tiff's editing time or remove a blocker to a public release. "It would be nice" is not enough. Each item says how many minutes of Tiff's time it should save per one-hour episode, and how sure we are.

**The problem we're solving:** Tiff spends about 4 hours editing a 1-hour episode today. The episode ships audio-only on Spotify; Reels go to Instagram. The target from the spec is at least 80% less labor, so under 50 minutes per episode.

**Where the 4 hours go (assumed, not measured).** Nobody has broken the 4 hours down yet. Until item 2 measures it, this list uses the split below. Ask Tiff to correct it; the priorities move if it's wrong.

| Step in CapCut today | Assumed minutes |
| --- | --- |
| Import, scrub, get oriented | 15 |
| Full episode: cut fillers, dead air, false starts, tangents (listening through the hour) | 100 |
| Audio polish: levels between hosts, noise | 20 |
| Find Reel moments (scrubbing) | 40 |
| Cut, frame and caption Reels (about 5) | 40 |
| Titles, show notes, Reel captions | 10 |
| Export, save, post | 15 |
| **Total** | **240** |

**Columns.** *Saves*: minutes of Tiff's hands-on time per episode, against the table above. *Conf*: how sure we are (H/M/L). *Size*: S under half a day, M 1-2 days, L 3+ days. *Public*: whether a public release needs it. *Where*: app, OptiPlex (`server/` + `pipeline/`), Worker.

**Public release and the OptiPlex.** Everything Tiff-specific stays in the show profile (`shows/p2p.json`) and deployment config. The app talks to "a backend" through one client; the OptiPlex is today's backend and a hosted one must be a config change (item 15). Open-source parts must be MIT, Apache-2.0 or BSD (no AGPL).

## Summary

Ranked by minutes saved per day of work, with blockers first.

| # | Item | Saves | Conf | Size | Public | Where |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | Get the app onto Tiff's phone and run one real episode | gate | H | S | yes | DK, ops |
| 1b | A way in for App Review: read-only reviewer login on a stored sample episode | 0 | H | S | blocker | Worker, app |
| 2 | Measure the edit: per-screen timer and a one-line "how long did this take?" | gate | H | S | yes | app, Worker |
| 3 | Spotify-ready audio export from the phone | 15 | H | S | yes | app |
| 4 | Cut review queue: hear each cut, keep or restore in one tap | 60 | M | M | yes | app |
| 5 | Trust tiers: apply safe cuts silently, review only the risky ones | 20 | M | M | yes | OptiPlex, app |
| 6 | Batch export of kept Reels that keeps going in the background | 15 | H | M | yes | app |
| 7 | Retakes and false starts as a cut kind | 15 | M | M | yes | OptiPlex |
| 8 | Fix a name once: show glossary for transcripts and captions | 8 | M | S | yes | OptiPlex, app |
| 9 | Make a Reel from any transcript selection | 15 | M | M | yes | app |
| 10 | Post flow: Share to Reels, caption ready, mark as posted | 10 | M | M | yes | app |
| 11 | Even out the two hosts' levels | 15 | L | M | yes | app, OptiPlex |
| 12 | One transcript editor everywhere (Descript-style) | 10 | M | L | yes | app |
| 13 | Processing you can leave: Live Activity with stages and time left | 0 (wait) | H | M | yes | app, Worker |
| 14 | Better Reels from the AI: multi-range, cold-open hook, picking rules | 15 | M | M | yes | OptiPlex |
| 15 | Swappable backend: server picked at runtime, capability handshake | 0 | H | M | blocker | app, Worker |
| 16 | Public sign-in and accounts (keep Access for in-house) | 0 | H | L | blocker | app, Worker |
| 17 | New-show onboarding on the phone | 0 | H | M | blocker | app |
| 18 | On-device transcription and diarization | 0 (wait), cost | M | L | big | app |
| 19 | App Store readiness: privacy manifest, account deletion, crash reports | 0 | H | S | blocker | app |

Items 3 to 12 add up to about 180 of the 240 assumed minutes, which would land near the 50-minute target if the estimates hold. Item 2 tells us whether they do.

## Status

Updated 2027-01-01 (11 AM Pacific review run). Merged into `develop` means built, not deployed.

| Item | State | Phone part |
| --- | --- | --- |
| 1 | **2026-12-17 evening:** a TestFlight build from `develop` uploaded at 10:41 PM Pacific on 12-16 ([run 49994113423](https://github.com/keodaniel/tifftok/actions/runs/49994113423)) after PR 40 fixed the build number, and DK has been testing it (task 27 cites TestFlight 1.0 (9)). His findings became PRs 39 (play Reels and off-topic parts in Script review), 41 (status labels, honest 1-2 h wait text), 42 (put back a whole cut chapter), 43 (tap a word to edit it) and 44 (task 27: download iCloud originals directly, keep the last two). PR 46 (pause the feed card under the editor, fit long caption lines) merged 2026-12-17 11:07 AM Pacific. PR 45 (task 28, full episode prepares alongside the clips from one shared download) merged 2026-12-19 3:36 AM Pacific. Tiff has not run a real episode yet. *Before that:* **DK ran TestFlight build 1 on his phone (2026-12-16/17):** export worked; what got in the way became task 25 (PRs 33, 35, 37: preview sound, centring, iCloud progress and Try again, step list, Diagnostics) and task 26 (PR 34: chapter cuts, Start/End here, pre-show trims), plus Google sign-in through the system sheet (PR 36, needs a Worker deploy before the next build). All merged 2026-12-17, none on a phone yet. Left: the next TestFlight build, then Tiff runs one real episode. *Earlier:* first TestFlight build uploaded on 2026-12-15 at 12:01 PM Pacific ([run 49632830157](https://github.com/keodaniel/tifftok/actions/runs/49632830157), "Upload succeeded"), built from PR 32's branch head (598b527) on the Intel macOS runner, so the signing blocker is cleared. PR 32 merged 2026-12-16. Left for item 1: DK installs from TestFlight on his phone, then Tiff runs one real episode. Deploy of PR 28 and PR 30 (migration 0017) also pending. Upload warned that builds must use the iOS 27 SDK from April 2027 (see Proposed D) | - |
| 1b, 2, 3 | **Merged** (PR 25, task 20) | built |
| 4, 5, 7, P9 | **Merged** (PR 27, task 18): queue on the web, tiers and retakes on the OptiPlex | **Not built.** The bundle's cuts carry `tier` and `why`, but the app has no queue yet (no task spec; PR 30 says it will sit on the new transcript editor). If Tiff edits on the phone, chunk B saves her nothing until it is |
| 6, 10, P11 | **Merged** (PR 28, task 23) | built. Meta's Sharing to Reels still takes only 3-60 s videos ([Meta docs](https://developers.facebook.com/docs/ios/sharing-to-reels-instagram/)), so Reels of 61-90 s take the fallback (caption copied, Instagram opens on the library) |
| 8, P5, P6 | **Merged** (PR 29, task 22) | Glossary UI not built ("Always write it this way" on the phone) |
| 12, 9 | **Merged** (PR 30, task 24, 2026-12-17), not deployed (migration 0017) | built |
| 14, P1-P3 | **Merged** (PR 26, task 19) | **Not built.** Checked 2026-12-15 on `develop` and PR 30: the app's clip model and compositor still don't read `pieces`, `skip` or `cold_open`, so a Reel with a skipped ramble or a cold open comes out of the phone with the ramble in and no cold open (see Proposed C). Rechecked 2026-12-17 on `develop`: still true |

**What this means for the order.** Chunks B to E are merged and F is in review, but Tiff is meant to edit on the phone and none of it reaches her until item 1 is unblocked. After that, the phone halves (cut review queue, `pieces` rendering, glossary prompt) are the next app work, before anything in chunk G. They are remainders of items 4, 8 and 14, not new items. **No new proposals this run:** nothing since the last run (PRs 24, 25, 28 merged; PRs 30, 32 open; no comments from DK on PR 31) points to new time savings beyond these remainders. *2026-12-15 evening (8 PM Pacific; labelled by UTC date before):* no new commits on `develop` and no comments from DK on PR 31; the one new fact is the first TestFlight upload and its SDK warning, which gives proposal D. Item 1 now waits on DK installing the build, not on Apple. *2026-12-16, 11 AM Pacific:* nothing new: no commits on `develop`, no new commits on PRs 30 or 32, no workflow runs, no comments from DK on PR 31. No new proposals. Still waiting on: merge PR 32, DK installs the TestFlight build, deploy PR 28 + PR 30 (migration 0017). *2026-12-17, 11 AM Pacific:* DK's first run of TestFlight build 1 produced PRs 30 and 33-37, all merged; no comments from DK on PR 31. One new proposal (E): task 25 found that the phone's upload steps pause 30 s after Tiff leaves the app and start over if iOS closes it, so today she has to hold the app open through the iCloud download, face scan and upload. Still waiting on: merge PR 32, deploy the Worker (PR 36's sign-in route, migration 0017) and rebuild the OptiPlex (PRs 26-30, 34), then TestFlight build 2. Next app work is still the phone cut review queue (item 4's remainder; no task spec yet). *2026-12-17, about 10:40 AM Pacific (labelled 8 PM before):* DK's TestFlight testing produced PRs 39-44 (all merged) and 45-46 (open), all polish and fixes for item 1; no comments from DK on PR 31 (merged). **No new proposals:** nothing new points to a saving beyond items already listed. Task 27 makes the iCloud download faster but doesn't let Tiff leave during upload, so proposal E still stands. Rechecked on `develop`: the app still doesn't read `pieces` or `cold_open` (proposal C), has no cut review queue (item 4), and both workflows still pin Xcode 26 (proposal D). Still waiting on: deploy the Worker (PR 36's sign-in route, migration 0017) and rebuild the OptiPlex, then Tiff runs one real episode. *2026-12-17 evening to 2026-12-22, 8 PM Pacific (eleven runs, condensed):* the only changes on `develop` were PR 46 (polish) and PR 45 (task 28, one shared iCloud download), and a TestFlight build with both uploaded on 2026-12-19 at 3:55 AM Pacific. No comments from DK on PR 47. **No new proposals.** Rechecked 2026-12-22 on `develop`: no phone cut review queue (item 4), the app still doesn't read `pieces` or `cold_open` (proposal C), and both workflows still pick Xcode 26 (proposal D). Still waiting on: Tiff runs one real episode on the 2026-12-19 build. That needs the Worker deployed (PR 36's sign-in route, migration 0017) and the OptiPlex rebuilt; nothing in the repo records either as done, so check with DK first. Next app work is still the phone cut review queue (item 4's remainder; only an outline in `docs/tasks/18-cut-review.md`, no full task spec yet). *2026-12-23, 11 AM Pacific:* no commits on `develop` and no comments from DK on PR 47. One new proposal (F, the "um"s Whisper leaves out), from a web check for new filler detectors and a reread of the task 18 voice check. Everything else above still stands. *2026-12-23, 8 PM to 2027-01-01, 11 AM Pacific (eighteen runs):* no new proposals: no commits on `develop`, no workflow runs, no comments from DK on PR 47. The 2026-12-31 morning run added an MIT-licensed method to proposal F.

## Build order: chunks

Added 2026-12-14 (DK asked for one prioritized backlog, grouped). **This is the one build order for the whole product** (app, OptiPlex, Worker, web). The numbered items below and the P-items in `docs/backlog.md` (podcli review) are the detail; the chunks say what gets built together and in what order.

Ranked by DK's rule: minutes cut from Tiff's ~4 h edit of a 1 h episode (target under 50 min), then what unblocks a public release. Within the minutes, by minutes saved per day of work. *Saves* uses the assumed 240-minute split above, so the order after chunk A gets re-checked once item 2 has real numbers. Sizes are working days for us, rough.

| Order | Chunk | Items | Saves | Size | Why here |
| --- | --- | --- | --- | --- | --- |
| A | **Get on Tiff's phone** | 1 (incl. PR 19 test-pass fixes), 1b, 2, 3 | 15 + unlocks all | ~3 d + DK's TestFlight steps | Nothing saves a minute until she uses it on a real episode. Item 2 replaces the guessed time split; item 3 makes the full episode usable for Spotify. |
| B | **Faster full-episode edit** | 4, 5, 7, P9 | ~95 | ~8 d | The biggest chunk of her 4 h is listening through the hour to cut. Build 4 first; 5 and P9 make most cuts safe to apply silently; 7 catches restarts. |
| C | **Reels out the door** | 6, 10, P11 (= Proposed B) | ~27 | ~4 d | All app-side, high confidence: batch export in the background, Share to Reels with the caption ready, safe-zone overlay. **Built 2026-12-14: task 23, PR 28.** |
| D | **Show memory** | 8 (= P7), P5, P6 | ~14 | ~2–3 d | Three small changes on the same show-profile and prompt plumbing: fix a name once, the show's voice in prompts, never re-suggest a posted moment. Can run beside B (different files). |
| E | **Reels v2** | 14 = P1, P2, P3, P8, plus P4 (= Proposed A) | ~15–20 | ~5 d | Fewer trims and rejects: multi-range Reels, picking rules, cold-open hook, keep overlapping picks, laughter as a signal (P4 also feeds item 5's tiers). Medium confidence, so after the surer wins. |
| F | **One editor (Descript-style)** | 12, 9 | ~25 | ~6 d | One transcript editor for script, full episode and clips, with "Make a Reel" from any selection. The consumer feel DK wants; build it before 9 so 9 lands in it. |
| G | **Cloud-swappable backend** | 15, 18 (spike first) | 0 (wait, cost) | ~2 wk | Public blocker: the app can't depend on one home server. 18 cuts the 1–2 h wait and the hosted cost. |
| H | **Public release readiness** | 16, 17, 19, 13 | 0 | ~2–3 wk | Accounts, new-show onboarding, App Store requirements, and a Live Activity so waiting doesn't look stuck. After G, since accounts sit on the backend contract. |

**Parked until Tiff asks or data says so:** 11 (host levels: ask Tiff whether she rides levels today), P10 (inset layout, a look not a time saving). Web leftovers in `docs/backlog.md` (6, 8, 14, 15, 16) only matter if she stays on the web app; 8 is covered on the phone by item 13.

**Later (DK, 2026-12-14):** migrate to a fresh public repo with clean history. The repo went public with history as is, and one old commit still has DK's personal email. A history rewrite can't reach GitHub's saved PR copies, so only a new repo fully removes it. Keep this one private as the archive; open PRs, the OptiPlex checkout and the project's repo setting move to the new one.

**What moves the order.** Item 2's numbers: if Reels take more of the 4 h than assumed, C and E move ahead of B. A public launch date moves G and H up, but not ahead of A.

## Items

### 1. Get the app onto Tiff's phone and run one real episode (gate, S)

**Why.** All of M0-M5 is built and merged, and nothing has run on a real iPhone. No item below saves a minute until Tiff has a TestFlight build and a deployed backend.

**What.**
- DK: Apple Developer account, App Store Connect app, ASC API key and APNs key as GitHub secrets (`ios/README.md`, TestFlight). Push `ios-v0.1.0`.
- Deploy the pending migrations (0008-0012) and the Worker from a clean `develop` worktree, then rebuild the OptiPlex (see project memory for order).
- Run one real 1-hour episode end to end from the phone: pick, upload, script review, Reels, full episode, export. Log every crash, wait and confusing screen as new backlog items.

**Done when** Tiff exports one Reel and the full episode from the phone.

### 1b. A way in for App Review (blocker for public, S)

**Approved by DK (2026-12-14)**, ranked right after item 1. His answers: the sample episode is the most recent P2P episode, and a separate read-only reviewer login that opens only that sample is fine.

**Why.** PR 19 (task 18, open) adds a `-demo` launch mode with a fake server and sample episodes, built for simulator tests. That raises a release question the list doesn't cover: Apple's reviewer has to get past sign-in. Guideline 2.1 asks for a demo account with the backend switched on; a built-in demo mode counts only with Apple's prior approval and must show the full app ([Apple news](https://developer.apple.com/news?id=xk8d7p8c), [summary](https://newly.app/how-to/app-store-demo-account-requirement)). Today the app signs in with Cloudflare Access email codes, which a reviewer can't receive, and the backend is a home server that may be off during review. Item 16 (accounts) is the long fix; this is the small one that unblocks the first submission, and is needed even for TestFlight external testers (Beta App Review has the same rule).

**What.**
- Worker: a reviewer login that doesn't need an email code: a per-deployment service token (already the planned fallback auth, see `docs/ios.md`) entered as user name and password on the sign-in screen, that is read-only and opens only one fully processed sample episode (script, Reels, full episode): the most recent P2P episode, chosen in deployment config. No show-specific strings in the app.
- The reviewer can't upload or change anything; every screen reads the stored episode from R2/D1, so review doesn't depend on the OptiPlex being up. Upload and edit buttons say why they're off for this account.
- App Store Connect: credentials and a two-line walkthrough in App Review Information notes (DK).
- Keep `-demo` as a test-only flag; don't rely on it for review unless Apple approves it.

**Saves** no editing minutes. **Public:** blocker (App Review and external TestFlight). **Conf:** H. **Size:** S. **Where:** Worker, app (sign-in screen). **Reuses:** the service-token auth path; PR 19's demo mode stays for tests only.

### 2. Measure the edit (gate, S)

**Why.** "4 hours" is the only number we have. Without a breakdown we can't tell which item matters, and we can't show the saving to anyone, including future users.

**What.**
- The app records active time per screen per episode (script review, Reels, full episode, export), counting only while the app is in front and touched in the last 60 s. Sent with the episode (`PATCH /api/episodes/:id {edit_seconds: {...}}`), shown on the episode page as "You spent 34 min on this episode".
- After her first full export, one question: "How long would this have taken in CapCut?" (number of minutes). Stored once per episode.
- Off by default for public users until there's a privacy label for it (item 19).

**Saves** nothing directly. It replaces the assumed table above with real numbers and lets the scheduled backlog run rank by data.

### 3. Spotify-ready audio export from the phone (saves ~15 min, S)

**Why.** The episode ships audio-only on Spotify. The full-episode tab exports a 1080p video, which is the wrong product today: she'd still have to strip the audio out in another app, and the video render takes minutes. **Approved by DK (2026-12-14)** as a phone-only export. The 2026-12-13 call not to add an audio-only path to task 07 still holds for the server pipeline, which doesn't change.

**What.** On the Full episode tab, "Export for podcast apps": the edited keep ranges (`AVMutableComposition`, already built in `EpisodeComposition`) exported audio-only as AAC `.m4a` (`AVAssetExportPresetAppleM4A`), with the loudness gain applied (-14 LUFS, per-show setting; many podcast hosts ask for -16), chapters embedded as M4A chapter markers, title and summary copied to the clipboard as show notes. Takes seconds instead of minutes. The share sheet then goes to Files or the Spotify for Creators app (check whether it accepts uploads from the share sheet). *Checked 2026-12-14:* the Spotify for Creators mobile app uploads from "Podcast → + → Select a file", mono or stereo, no size limit, so saving the `.m4a` to Files first is enough ([Spotify help](https://support.spotify.com/creators/article/12584546836507)).

**Saves** the video render wait plus the strip-the-audio step: about 15 min, high confidence. Also makes the whole full-episode feature usable for where the show actually publishes.

### 4. Cut review queue (saves ~60 min, M)

**Why.** The largest assumed chunk is listening through the hour to place and check cuts. The app already makes the cuts (fillers, pauses, tangents); today she checks them by reading a struck-through transcript, which still means scrolling an hour of text, and she can't hear a cut without seeking by hand.

**What.** A "Review cuts" mode on the Full episode tab, like a card stack:
- One cut at a time: 2 s before, the cut (played faintly or skipped, toggle), 2 s after. Big Keep cut / Restore buttons and swipe; auto-advance.
- Grouped by kind (pauses, fillers, retakes, tangents) with counts, so she can trust a whole group ("Keep all 46 pauses") after hearing five.
- Playback at 1x-2x; headphone remote / AirPods double-tap = next.
- Progress: "18 of 64 checked · 41 min saved".

**Saves** listening through the hour becomes about 10-15 minutes of checking. Estimate 60 min; medium confidence, because we don't know how much of her 100 min is checking versus deciding.

### 5. Trust tiers for cuts (saves ~20 min, M)

**Why.** Even with item 4, 60-100 cuts per hour is a lot to review. Most fillers and pauses are safe; tangents and long pauses near laughs are not.

**What.** The OptiPlex gives each cut a confidence (filler with clean word boundaries and Silero VAD silence (MIT) on both sides = high; cuts next to laughter, inside a sentence, or tangents = low). High-confidence cuts are applied and counted ("52 small cuts applied, tap to see them"); only low-confidence ones go in the queue. Every cut she restores is logged per kind (FR-17), so the thresholds can be tuned per show.

**Saves** about 20 min on top of item 4. Depends on 4. Spec target "≥ 90% of cuts kept" is what makes silent cuts acceptable; measure it first.

**Scoped in** `docs/backlog.md` P9 (Silero VAD) and P4 (where the laughs are).

### 6. Batch export of kept Reels, in the background (saves ~15 min, M)

**Why.** Today each Reel exports on its own, and the full episode says "Keep the app open while it renders". With 5-10 Reels, she waits and taps per clip.

**What.**
- "Export 6 kept Reels" on the Reels tab: renders all kept clips in one go and saves them to an album named after the show in Photos, with each caption stored for the post flow (item 10).
- Long exports keep running when she leaves the app: `BGContinuedProcessingTask` (iOS 26) with the system's progress UI; on iOS 17-25, `beginBackgroundTask` plus a local notification when done.
- Exports run one at a time with hardware encoding; a notification "6 Reels saved to Photos" at the end.

**Saves** about 2 min of tapping and waiting per Reel: about 15 min. High confidence.

### 7. Retakes and false starts as a cut kind (saves ~15 min, M)

**Why.** The spec lists "removing repeated takes" as later. In a conversational podcast, restarted sentences ("we went to, we drove to the...") and "let me say that again" are a large part of what an editor removes by hand, and they're harder to spot than fillers.

**What.** In the OptiPlex's script pass, detect restarts: repeated n-grams within a few seconds, a sentence abandoned mid-way and restarted, explicit retake phrases. Emit them as `kind: "retake"` cuts that remove the first attempt. They show up in item 4's queue as their own group. Pure-function detection in `pipeline/` with tests, like the existing planners.

**Saves** about 15 min. Medium confidence; depends on how often the hosts restart.

### 8. Fix a name once (saves ~8 min, S)

**Why.** Whisper misspells names, places and in-jokes the same way every episode, and each misspelling shows up in Reel captions and the transcript. Fixing them per word per clip repeats work.

**What.** A per-show glossary (in the show record): when she fixes a word in any caption, offer "Always write it this way". The OptiPlex applies the glossary to every transcript (and passes it to Whisper's initial prompt); the phone applies it to the current episode right away.

**Saves** about 1 min per Reel plus transcript fixes: about 8 min. Medium confidence.

**Scoped in** `docs/backlog.md` P7 (OptiPlex side and glossary format).

### 9. Make a Reel from any transcript selection (saves ~15 min, M)

**Why.** When the AI misses the moment she wants, the only way to get it today is to go back to CapCut and scrub. That one miss can cost more than the app saves.

**What.** In the script and full-episode transcript: search (words and speaker), select a range of words, "Make a Reel". It's added to the Reels tab with the show's layout and captions, ready to trim. Also "Find a Reel about..." as feedback to the AI (already possible on the script screen through "Ask for changes"; surface it on the Reels tab too).

**Saves** the scrub-for-a-moment case: about 15 min when it happens, which we assume is most episodes.

### 10. Post flow (saves ~10 min, M)

**Why.** For each Reel she saves the video, opens Instagram, picks it, pastes the caption, picks a cover. With 5-10 Reels that's real time and easy to mix up.

**What.**
- "Post" on each kept Reel. For clips up to 60 s, Meta's Sharing to Reels on iOS (custom URL scheme, needs a Meta App ID) opens the Instagram Reels composer with the video loaded; the caption is on the clipboard. Longer clips: saved to Photos and Instagram opens.
- A cover frame: pick a frame (defaults to the one with the hook title) saved as an image next to the video.
- Mark as posted, with the date. The posted list later feeds clip selection (FR-20) and avoids reposting.
- Direct publishing via the Instagram Graph API (server side) stays out of scope until Tiff asks; the spec says never publish without her approval.

**Saves** about 1-2 min per Reel: about 10 min. Medium confidence.

**Scoped in** `docs/backlog.md` P6 (posted list feeding clip selection).

### 11. Even out the two hosts' levels (saves ~15 min, low confidence, M)

**Why.** One iPhone records both hosts at different distances, so one is louder. If she rides levels in CapCut today, that's slow work. We don't know that she does, hence low confidence. Ask Tiff before building.

**What.** The OptiPlex measures loudness per speaker turn (diarization is already there) and writes a gain per turn into the bundle; the phone applies them with `AVAudioMix` volume ramps (short fades at turn changes) before the overall -14 LUFS gain. A "Balance voices" switch, on by default. Noise reduction (RNNoise, BSD) only if she asks.

**Saves** up to 15-20 min if she does this today; zero if not.

### 12. One transcript editor everywhere (saves ~10 min, L)

**Why.** The script review, the full episode and the clip editor each have their own word list with different gestures (tap to restore, tap to jump, tap first and last word, long-press to fix). That is the "dev-style" feel DK doesn't want, and every new gesture has to be learned three times. Descript's core is one transcript you edit like a document.

**What.** One `TranscriptEditor` component: words as text, playhead follows playback, tap to seek, drag to select, a context bar on selection (Cut, Restore, Make a Reel, Fix word, Start here / End here), speaker names in the margin, search. Used by Script, Full episode and Clip editor. Haptics on cut/restore; undo/redo (shake and buttons).

**Saves** about 10 min of fumbling per episode, more importantly it's what makes the app feel like a product. It's the base for items 4, 8 and 9; build it first if those come in the same release.

### 13. Processing you can leave (wait time, M)

**Why.** Processing takes 1-2 hours on the OptiPlex (transcription 20-40 min, diarization 20-60 min). It doesn't cost her editing minutes, but "is it stuck?" makes her open the app repeatedly and is the first thing a public user judges.

**What.** A Live Activity on the Lock Screen and Dynamic Island: stage (Uploading, Transcribing, Picking Reels, Ready for review), progress and time left from the recorded stage timings; updated by ActivityKit push through the Worker's existing APNs sender. Ends with "Script ready to review" and a tap into it.

### 14. Better Reels from the AI (saves ~15 min, M)

**Why.** Every Reel she trims or rejects costs time. The picking rules found in the podcli review (`podcli.md` in project memory) aim straight at that: Reels that skip a ramble in the middle, a cold-open hook, a question before its answer, no opening word that points back ("So", "And that's why").

**What.** OptiPlex: multi-range Reels (keep ranges inside one clip), cold-open hook (replay the best line first), the picking rules and four sub-scores in the selection prompt. App: the clip composition already supports keep ranges; show the joins in the clip editor and allow removing one. Ideas only from podcli (AGPL), no code.

**Saves** fewer trims and rejections: about 15 min. Medium confidence. Tune from the approve/reject log.

**Scoped in** `docs/backlog.md` P1 (multi-range), P2 (picking rules), P3 (cold open), P8 (overlaps).

### 15. Swappable backend (blocker for public, M)

**Why.** The OptiPlex is fine in-house, but a public app can't depend on one home server. Swapping must be a config change, not a rewrite.

**What.**
- App: the server URL moves from compile-time `ServerURL` to a runtime setting (default from `project.yml`), with `GET /api/meta` returning API version and capabilities (`audio_jobs`, `script_review`, `apns`, `auth: access|token`). The app hides what the backend can't do.
- `TiffTokCore.APIClient` behind a `Backend` protocol so a hosted backend with a different auth or job model can be added without touching screens.
- Worker: the OptiPlex is "a job runner that polls". Document the job contract (claim, stage, bundle upload) in `docs/` so a cloud runner (GPU container, or a hosted transcription API for audio only) can replace it. In-house stays the default.

### 16. Public sign-in and accounts (blocker for public, L)

**Why.** Cloudflare Access email codes work for two people, not for the public.

**What.** An `AuthProvider` in the app: `AccessAuth` (today, in-house) and `TokenAuth` (email code or Sign in with Apple, issuing a Worker token). The Worker gets users and per-user shows and episodes. App Store rules to plan for: in-app account deletion (guideline 5.1.1(v)); Sign in with Apple only if other third-party logins are offered (4.8).

### 17. New-show onboarding on the phone (blocker for public, M)

**Why.** Today a show is set up by importing a JSON file on the server (`scripts/import-show.mjs`). A new user has no way in.

**What.** First run: name the show, add hosts (names, and a 10 s voice sample from the first episode instead of left/right seats), colours and caption style from a few presets, logo from Photos, a few lines about the show for the AI. Then a sample episode or "pick your first recording". P2P becomes one show set up this way.

### 18. On-device transcription and diarization (wait time and running cost, L)

**Why.** Transcription and diarization are most of the 1-2 hour wait and the expensive part of any hosted backend. On a recent iPhone both can run on the phone while it uploads.

**What.** A spike first: Apple's `SpeechAnalyzer` / `SpeechTranscriber` (iOS 26, on-device, reported much faster than Whisper large on long files) for words with time ranges; FluidAudio (Apache-2.0 SDK; check each bundled model's licence) for diarization on Core ML. Compare against the OptiPlex's WhisperX output on one real episode: word timing accuracy, fillers kept (the cuts depend on them), speaker accuracy, battery and time. If it holds up, the phone uploads the transcript with the audio and the backend only does the AI script pass.

**Saves** no editing minutes; cuts the wait from about 1-2 hours to minutes and the hosted cost of a public release. Risks: fillers dropped (same issue as Whisper), iOS 26 only, word-timestamp coverage reported uneven in early betas.

### 19. App Store readiness (blocker for public, S)

**What.** Privacy manifest (`PrivacyInfo.xcprivacy`) and App Store privacy labels (audio and transcripts leave the phone), a data retention setting (how long audio stays on the server), in-app account deletion (with item 16), crash and hang reports from MetricKit (no third-party SDK), an App Icon and the product name (still the placeholder "Podclip").

## Not on the list, and why

- **More layouts, effects, music, B-roll, templates.** None of them is in the 4 hours, and each adds choices. Revisit if Tiff asks.
- **A timeline editor.** The spec keeps the full episode as a list of cuts; items 4 and 12 cover editing without one.
- **Direct Instagram publishing.** Out of scope until Tiff asks (spec: never publish without approval). Item 10 gets most of the saving without it.
- **Video for the full episode on Spotify.** Not where the show publishes today; reconsider if the show moves to video.

## How this list grows

A scheduled task ("iPhone backlog review", approved by DK 2026-12-14) runs daily at 10:38 AM and 7:38 PM Pacific, so results are waiting at 11 AM and 8 PM. Each run reads this file, recent `develop` commits and DK's comments on the rolling PR from `claude/ios-backlog-proposals`, then adds at most 2 items under "Proposed" (same fields as above), each naming the chunk it would join, only when something new justifies them. It edits only this file. Items move into the ranked list only after DK agrees; items he turns down go under "Rejected" with his reason so they aren't proposed again.

## Proposed

From the podcli review (2026-12-14). Waiting for DK. (The earlier 2026-12-14 proposal became item 1b.) If accepted, A joins chunk E. B was taken into chunk C and merged in PR 28 (Instagram view toggle). D (2026-12-16), E (2026-12-17) and F (2026-12-23) wait for DK.

### A. Laughter and reaction signal (saves ~5 min, M, conf M; OptiPlex)

**Why.** Funny moments are the Reels most often missed from the transcript alone, and item 5's trust tiers need to know where laughs are to keep cuts away from them. **What.** YAMNet (Apache-2.0) via `onnxruntime` on the OptiPlex, once per episode; laugh times go to the script prompt and give a small score boost; a clip built on a laugh starts up to 8 s earlier, on the setup. Nothing new on the phone. Scoped as `docs/backlog.md` P4. **Saves** fewer missed funny Reels (feeds item 9's "scrub for the moment" case) and safer silent cuts in item 5: about 5 min. **Public:** yes, any show. *Still needed after PR 27 (evening run):* the trust tiers in `pipeline/podclip/tighten.py` only guess a laugh from loudness in a gap ("Something quiet in the gap, maybe a laugh"), so a real laugh detector would make that rule exact.

### B. Instagram overlay on the clip preview (saves ~2 min, S, conf L; app) (built: merged in PR 28)

**Why.** Captions or the hook title under Instagram's buttons are only noticed after posting, then the Reel is fixed and posted again. **What.** A toggle on the clip player that draws the Reels UI wireframe (safe zones from the ffmpeg skill) over the video. Scoped as `docs/backlog.md` P11. **Saves** about 2 min per episode, only when a layout is off; low confidence. **Public:** yes.

### C. Don't let an old app build render a Reel wrong (blocker for public, S, conf H; OptiPlex + app)

Proposed 2026-12-14 evening run, after PR 26 (Reels v2) merged. Would join chunk A, or chunk G as part of item 15 if DK prefers.

**Problem.** PR 26 added `skip`, `cold_open` and `pieces` to the bundle without raising its version ("additive, so the bundle version is still 1"). The phone renders Reels itself, and today's app ignores those fields: a Reel the AI trimmed comes out with the ramble back in and no cold open. Nothing tells Tiff. She'd post it, notice, and redo it. The same will happen with every later bundle change, because TestFlight and App Store users keep old builds (each TestFlight build lives 90 days on its own clock, [Apple forums](https://developer.apple.com/forums/thread/702282)). Item 15's handshake tells the app what the *server* can do. Nothing tells the server what the *app* can render.

**What.**
- OptiPlex: each clip in the bundle lists the features it needs (`needs: ["pieces"]`, `["cold_open"]`), and the bundle has `min_features`. It's still additive, so web and old readers keep working.
- App: one list of features this build can render. A clip that needs one it can't render shows "Update TiffTok to export this Reel" with a TestFlight / App Store link, and Save all and Post skip it with a count. Never a silent wrong render.
- One test per side: a bundle fixture with `needs: ["pieces"]` against an app that doesn't list it.

**Saves** one re-export and repost per Reel that would otherwise go out wrong: a few minutes per episode for as long as the app lags the server, and protection against a public user posting a broken Reel. **Public:** blocker (public users won't all update). **Conf:** H. **Size:** S. **Where:** OptiPlex (`server/clipworker` bundle), app (`TiffTokCore` bundle decoding). **Reuses:** the plain feature-flag pattern; no library.


### D. Build with the iOS 27 SDK before April 2027 (blocker for public, S, conf H; app CI)

Proposed 2026-12-16 morning run, after the first TestFlight upload. Would join chunk H (item 19, App Store readiness), or chunk A if DK wants TestFlight builds to keep flowing past March.

**Problem.** The first upload passed but App Store Connect warned: "This app was built with the iOS 26.2 SDK. Starting April 2027, iOS and iPadOS apps must be built with the iOS 27 SDK or later" ([run log](https://github.com/keodaniel/tifftok/actions/runs/49632830157)). Apple announced the rule in September 2026 ([Mac Observer](https://www.macobserver.com/news/april-2027-sdk-requirement-five-platforms/)) and won't give the exact day ([Apple forums](https://developer.apple.com/forums/thread/839939)). Both workflows pin Xcode 26 on purpose: `ios-testflight.yml` (PR 32) fails with "no Xcode 26 on this runner", and `ios.yml` picks `Xcode_26*`. So from some day in April every upload, including a TestFlight fix for Tiff, is refused until CI moves, and a public release can't ship on Xcode 26 at all.

**What.**
- Both workflows pick the newest installed Xcode 27 (fall back to 26 only for the PR check job, with a warning), on a runner image that has it; keep the Intel fallback for TestFlight.
- Build once on Xcode 27, fix what the new SDK flags (Swift 6 strictness, deprecations; the app is SwiftUI so the UIScene lifecycle rule in [this thread](https://developer.apple.com/forums/thread/813300) should already hold), run the TiffTokCore and UI tests, upload one TestFlight build.
- Leave the deployment target where it is, so Tiff's phone doesn't need iOS 27.

**Saves** no editing minutes; it keeps the phone path alive after April. **Public:** blocker. **Conf:** H (Apple's rule and our pin are both certain; only the size of the SDK fixes is unknown). **Size:** S. **Where:** app CI (`.github/workflows/`), possibly small Swift fixes. **Reuses:** nothing.

### E. An upload Tiff can walk away from (saves ~10 min, M, conf M; app, small OptiPlex change)

Proposed 2026-12-17 morning run, after task 25 (TestFlight build 1 fixes). Would join chunk A.

**Problem.** Task 25 (fix D, PR 33) measured how the phone half of an upload behaves: Opening the video, Downloading from iCloud, Preparing audio, Finding the hosts, Listening and Uploading get about 30 s after Tiff leaves the app, then pause, and if iOS closes the app before the episode exists they start over. So PR 33 asks "Keep TiffTok open until it says Uploaded" and keeps the screen awake, and lists `BGContinuedProcessingTask` for these steps as out of scope. For a 1-hour 4K episode stored in iCloud (Optimize iPhone Storage), the download alone is many gigabytes, so Tiff sits with the phone unlocked for roughly 10-20 minutes before the OptiPlex can start, and an incoming call or a switch to Instagram costs her a restart. The OptiPlex's 20-40 min transcription also can't begin until the face scan is done, because everything uploads at the end.

**What.**
- App: run the upload steps inside a `BGContinuedProcessingTask` (iOS 26; the app already registers one for Reel export, task 23), so leaving the app shows the system's progress Live Activity with Cancel instead of pausing ([Apple docs](https://developer.apple.com/tutorials/data/documentation/backgroundtasks/bgcontinuedprocessingtask.md)). On iOS 17-25 keep today's "Keep TiffTok open". Each step saves its output (downloaded original's Photos id, `source.m4a`, upload part numbers) so a stop resumes from the last finished step, not from zero.
- App: upload the audio and create the episode as soon as Preparing audio ends, before Finding the hosts. Tiff can leave once she sees "Audio uploaded, the server has started". The face scan continues in the background task on the CPU (iPhones have no background GPU, see `reels-out` notes) or, if iOS stops it, when she next opens the app.
- OptiPlex: voice matching (`audio_voices` in `server/clipworker/worker.py`) already falls back when no mouth track exists; make it wait a bounded time (for example until diarization ends) for a late mouth track before falling back. No Worker change: `PUT /api/episodes/:id/mouth` already takes the track separately.
- Considered and not used: Photos' `PHBackgroundResourceUploadExtension` (iOS 26.1) uploads whole originals, and developers report it skips iCloud-optimized assets and doesn't run when iCloud Photos is on ([forum](https://developer.apple.com/forums/thread/819034), [forum](https://developer.apple.com/forums/thread/822256)). We only send audio, so it doesn't fit.

**Saves** about 10 min of Tiff holding the phone per episode (the Import row of the time table), plus a restart whenever she leaves early, and the server starts transcription earlier, which cuts the wait by the length of the face scan. **Public:** yes (any user with iCloud Photos). **Conf:** M: the API is new and some developers report tasks ending early in the background ([forum](https://developer.apple.com/forums/thread/804919)), which is why each step must resume on its own. **Size:** M. **Where:** app (`UploadCoordinator`), small OptiPlex change. **Reuses:** task 23's `BGContinuedProcessingTask` setup; no library.

### F. Catch the "um"s the transcript leaves out (saves ~10 min, S, conf L; OptiPlex)

Proposed 2026-12-23 morning run. Would join chunk B, as an addition to items 4 and 5.

**Problem.** Filler cuts come only from words in the transcript (`is_filler` in `pipeline/podclip/tighten.py`), and Whisper tends to leave fillers out. The one real test (IMG_2525, 3.5 min) found 6 "uh" and no "um" even with the filler prompt, and `docs/progress.md` already says task 07 shouldn't rely on transcript fillers alone. The task 18 voice check can make a missed "um" harder to remove: it counts as speech the transcript missed, so the pause cut around it is shrunk or dropped to protect it. Tiff would then have to find those by ear, which is the listening-through-the-hour work chunk B is meant to end.

**What.**
- Count first (about an hour): on one real episode, list the short stretches (about 0.15-0.8 s) where Silero VAD hears speech but the transcript has no word, and listen to 30. If few are fillers, drop this item.
- If it holds up: `tighten.py` turns those stretches into `filler` cuts with `tier: "review"` and why "Sounds like an um the transcript missed". They are never applied silently, because a short "yeah" or a laugh looks the same to a voice detector. The restore log (FR-17) then shows whether any can become safe cuts.
- *Added 2026-12-31:* reuse the detection ideas from erm (MIT, v0.4.0, [PyPI](https://pypi.org/project/erm/), read from source, not run on our audio). It looks for hidden fillers in three places: sound in a gap between words, an "um" folded into a neighbouring word's timestamps, and a word that lasts far longer than its text should. The count above only covers the first, so include the other two. Its vowel check (steady tone, mostly voiced) could separate a drawn-out "uhh" from a "yeah" or a laugh before we need a classifier. Port the checks as pure functions rather than add the package: it brings its own Whisper run and librosa, which the pipeline doesn't use.
- Only if too many are wrong: add a small sound classifier. Candidates seen, none cleared for use: Uhm ([model card](https://huggingface.co/desert-ant-labs/uhm)) finds "uh", "um" and "hmm" without a transcript, but is reported to have a custom source-available licence with a device cap ([Better Stack](https://betterstack.com/community/guides/ai/desert-device-ai/)), so it fails our licence rule. Crisp's detector ([model page](https://huggingface.co/rafay99-epic/crisp-models)) has a licence we couldn't check. Training our own on PodcastFillers (35K labelled fillers, [paper](https://arxiv.org/abs/2203.15135)) needs its data licence checked first.

**Saves** about 10 min of the 100-minute full-episode row, a guess until the count is done: it depends on how many fillers Whisper drops and how many Tiff would cut. On the phone it needs the cut review queue (item 4's remainder) first. **Public:** yes, any show, though not a blocker. **Conf:** L. **Size:** S (without a classifier). **Where:** OptiPlex (`pipeline/podclip/tighten.py`, a pure function with tests); no Worker or app change beyond the queue. **Reuses:** Silero VAD (MIT), already installed by task 18, and erm's detection checks (MIT, keep its copyright notice); both also run on a hosted backend.

## Rejected

(Empty.)
