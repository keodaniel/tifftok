# Progress

The one place for status. Update it when a task starts or finishes (CLAUDE.md, Workflow step 5). Spec: `docs/spec.md` (v0.3). Task specs: `docs/tasks/`.

Last updated: 2026-12-17.

## Now
- **Milestone 1, prove the clips:** all seven tasks done. **Gate needs redefining:** it asks Tiff to compare clips with her CapCut versions, but there are none to compare with (DK, 2026-12-13). New gate not decided yet.
- **Task 06 (speaker setup):** built and merged (PR 4); checked on real footage (IMG_2525, 2026-12-13): faces found in 97.5% of samples, crops on each face, voices matched correctly at confidence 0.73 (the mapping that needed a manual swap before). D1 migration 0005 is applied. To go live: deploy the Worker from a `develop` worktree, then `docker compose up -d --build` in `server/`.
- **Task 07 (full episode):** built (2026-12-13), not deployed. Pipeline (`podclip episode`), OptiPlex job, API (migration 0007) and app screens. Start it from an episode page, from Home ("Make a full episode from an uploaded video") or with "Also make the full episode" on upload. Ran end to end locally (fake pipeline and the real `podclip episode` stages on synthetic footage); not yet run on a real episode. To go live: apply migration 0007 to remote D1, deploy the Worker from a `develop` worktree, then `docker compose up -d --build` on the OptiPlex.
- **Deployed (2026-12-13):** Worker + web at clips.tanktiff.com behind Cloudflare Access; the OptiPlex runs `tankclip` with `FAKE_PIPELINE=0`. Push and email alerts are on and confirmed on a real phone and inbox. Deploy only from a `develop` worktree: a deploy from a task branch once shipped task 06 code without its migration and every API call returned 500.

- **iPhone sign-in through the system sheet (2026-12-17):** the app signs in with Apple's system sign-in sheet instead of an in-app web view, so Google sign-in works (Google blocks web views). New Worker route `GET /api/auth/app` hands the Access token back on `tifftok://signed-in`. Needs a Worker deploy before the next TestFlight build. See `docs/ios.md`, Sign-in.
- **Task 28 (full episode alongside the clips, 2026-12-17):** both episode tabs share one open (and one iCloud download) of the original and stay alive while the episode screen is open, so the full episode preview builds while the Clips tab shows, with its own status line there. Fixes the second iCloud download when switching tabs. iPhone only, no deploy. Spec `docs/tasks/28-full-episode-alongside-clips.md`.
- **Task 27 (iCloud originals, 2026-12-17):** picking an iCloud-only video downloads the file directly (`PHAssetResourceManager`) instead of through Photos' playback request, logs MB/s, and keeps the newest two originals so clips open without a second download. Needs a phone check against Photos' speed. Spec `docs/tasks/27-icloud-download.md`.
- **Task 26 (trims and off-topic talk, 2026-12-17):** built on task 24, not deployed. Chapter menu cuts audio or trims the episode's ends, Start here / End here in the transcript, the script trims pre-show and post-show chatter and asks about flagged side chat, Approve is a centered alert. Spec `docs/tasks/26-trims-and-off-topic.md`. Merge after PR 30; OptiPlex rebuild to go live.
- **iPhone app backlog (2026-12-14):** `docs/ios-backlog.md`, ranked by minutes of Tiff's 4-hour edit each item should save, plus public-release blockers. Item 1 (TestFlight + one real episode) and item 2 (measure the edit) gate the rest. Its "Build order: chunks" section (2026-12-14) is the one build order for the product: A phone, B faster full-episode edit, C Reels out the door, D show memory, E Reels v2, F one editor, G cloud-swappable backend, H public release.
- **iPhone app (task 12, 2026-12-13):** DK asked for a native SwiftUI app with full parity with the web app. Plan and milestones M0-M5: `docs/ios.md`. DK must set up the Apple Developer account, App Store Connect app, and API/APNs keys as GitHub secrets before TestFlight (M0).

## Milestones (spec, Roadmap)

| # | Milestone | Status | Gate |
| --- | --- | --- | --- |
| 1 | Prove the clips | In progress | Tiff compares five clips from one real episode with her CapCut versions and accepts the style. **Needs a new gate:** no CapCut versions exist (2026-12-13); not decided yet |
| 2 | Upload test | Not started | Real 20 GB file passes the spec checklist; upload path chosen |
| 3 | End-to-end processing | Deployed (2026-12-13); a real 3.5-min episode (IMG_2525) ran upload → clips | One real episode runs through untouched |
| 3b | Full episode | Tasks 06 and 07 built | Tiff publishes one full episode with ≤ 10 minutes of fixes |
| 4 | Review and export | Mostly built (tasks 03, 05) | Spec targets met on two episodes in a row |
| 5 | After the MVP | — | — |

## Milestone 1 tasks
1. ✓ **Input check** (`podclip/probe.py`, 2026-12-10). Stops on non-H.264 or HDR with the iPhone fix (Camera → Formats → Most Compatible, HDR Video off).
2. ✓ **Wide layout** (task 02). Per-clip `layout` override (`active_speaker | split | wide`).
3. ✓ **Clip selection output** (task 02). `title, hook, category, score, layout, caption, reason`.
4. ✓ **Branding template** (task 02). Logo, hook title, optional end card; config `brand:`.
5. ✓ **Captions independent of shots** (task 02: `plan --force`, `podclip captions`).
6. ✓ **Verify the WhisperX step** on real audio (never run yet; API differs across versions; see `transcript.transcribe`). Also check that fillers ("um", "uh") survive; task 07 depends on it. Prep done (2026-12-13): fixed the diarization import for WhisperX 3.4+ (it would have crashed), Whisper now prompted to keep fillers (`WHISPER_PROMPT`), `podclip stats` reports speakers and fillers. Test 2 (2026-12-13, IMG_2525, 3.5 min): transcription, language detection and diarization ran without errors; 613 words, 2 speakers (515 / 98 words), 0 words without a speaker. Fillers: 6 "uh", no "um", so Whisper may still drop some (matters for task 07). DK confirmed the split is right (Wes, left, did most of the talking) and the voice samples match the hosts. Still needed one **Swap speakers**: diarization labels come in no fixed order and the worker maps SPEAKER_00 to the left seat; task 06 voice matching should remove this. Task 07 shouldn't rely on transcript fillers alone; spot-check by ear on the first full episode.
7. ✓ **Render both framings** (`podclip render --layout split --layout active_speaker`).

- **Task 11 (episode script review):** built (2026-12-13), not deployed. One AI pass after transcription (off-topic cuts, Reel ideas, title, chapters), Tiff reviews it once (with feedback for a revision), then Reels and the full episode render in one go. Needs migration 0009 on remote D1 before the Worker deploy (after 0008 from PR 8). `SCRIPT_REVIEW=0` on the OptiPlex keeps the old flow.

## Task specs

| Task | What | Status |
| --- | --- | --- |
| [01](tasks/01-mvp-test.md) | Thin end-to-end slice: upload, worker, server | Built (2026-12-10); deployed (2026-12-13) |
| [02](tasks/02-clip-features.md) | Layouts, selection output, branding, caption edits | Built (2026-12-10) |
| [03](tasks/03-clip-editor.md) | Clip editor | Built (2026-12-10) |
| [04](tasks/04-app-polish.md) | Home Screen app | Built (2026-12-10) |
| [05](tasks/05-notifications.md) | Push notifications and email | Built (2026-12-10); deployed, push and email confirmed on real devices (2026-12-13) |
| [06](tasks/06-speaker-setup.md) | Speaker setup before rendering: faces, previews, voice matching | Built, real-footage check passed (2026-12-13); PR 4 |
| [07](tasks/07-full-episode.md) | Full episode in landscape: fillers and pauses out, title, chapters | Built (2026-12-13); not deployed. Needs migration 0007 on remote D1 before the Worker deploy. Still to do: a real episode on the OptiPlex (runtime, ≥ 20 joins listened to) |
| [13](tasks/13-shows.md) | Shows: a general podcast editor. Hosts, look, AI guidance and clip defaults per show; P2P becomes `shows/p2p.json`; show settings page; app named Podclip; `tankclip` → `clipworker` | Built (2026-12-13), PR 16 open; not deployed. Deploy order: migration 0011, then `node scripts/import-show.mjs ../shows/p2p.json --id default --remote` (otherwise P2P clips lose the purple and go to 5 clips), then the Worker, then the OptiPlex rebuild |
| [12](tasks/12-ios-audio-path.md) | iPhone app scaffold (ios/, macOS CI) and the audio-only path: phone uploads audio, OptiPlex returns an edit bundle. Plan: [ios.md](ios.md) | Merged into develop (PR 13, 2026-12-13); not deployed. Needs migration 0010 on remote D1 before the Worker deploy. iOS CI is the only compile check (no Mac) |
| [14](tasks/14-ios-capture-upload.md) | iPhone M2: pick a video, audio extracted and uploaded automatically, hosts found with Vision, mouth track, speaker check sheet; no show-specific strings | Merged (PR 14, 2026-12-13). Compiled only by iOS CI; not yet run on a phone (needs TestFlight) |
| [15](tasks/15-ios-clips-on-phone.md) | iPhone M3: clips previewed, edited and exported on the phone (Swift ports of the shot planner and captions, checked against podclip golden files) | Merged (PR 15, 2026-12-13); not run on a phone yet |
| [16](tasks/16-ios-full-episode-and-shows.md) | iPhone M4: full episode on the phone (cuts, restore, chapters, landscape export, SRT); shows (host names, branding) in the app; placeholder app name "Podclip" (not decided) | Done, PR 17 merged (2026-12-13) |
| [17](tasks/17-ios-parity.md) | iPhone M5: script review on the phone (OptiPlex runs the script pass for audio episodes), rename/delete/Run again, APNs push (migration 0012), TestFlight workflow (waits for Apple secrets) | Built, not deployed (2026-12-13) |
| [18](tasks/18-cut-review.md) | Faster full-episode edit (chunk B): cut review queue (hear each cut with 2 s either side, keep or restore), trust tiers (safe cuts applied, risky ones queued), retakes as a cut kind, Silero VAD safety net | Built (2026-12-14), not deployed. Needs migration 0013 on remote D1 before the Worker deploy, and the OptiPlex image rebuilt (silero-vad). iPhone queue still to do |
| [19](tasks/19-reels-v2.md) | Reels v2: Reels that skip a ramble, cold-open hook, picking rules (from the podcli review) | Built (2026-12-14); not deployed. Needs migration 0014 on remote D1 before the Worker deploy, and the OptiPlex rebuilt. Still to do: an A/B on a real episode; the iPhone app joins `pieces` later |
| [21](tasks/21-r2-reconcile.md) | Keep the app in step with R2 when files are deleted outside it (cron + on load): gone episodes and clips disappear, a deleted original shows a clear notice and blocks work that needs it | Built (2026-12-14); not deployed. No migration; adds a 15-min cron trigger |
| [22](tasks/22-show-memory.md) | Show memory (chunk D): per-show name glossary applied to every transcript and offered from caption fixes ("Always write it this way"); show voice in prompts (audience, words to never use, liked titles, avoid) with banned words scrubbed; posted list so a posted Reel is never suggested again | Built (2026-12-14); not deployed. Needs migration 0016 on remote D1 BEFORE the Worker deploy (clip queries read `posted_at`), then the OptiPlex rebuilt. iPhone glossary UI is iOS item 8 (chunk A thread); iPhone "mark as posted" is chunk C |
| [24](tasks/24-one-editor.md) | One transcript editor (chunk F): Script, Full episode and clip editor share a Descript-style editor on the phone (select words → Cut / Put back / Make a Reel; playhead, search, undo); manual cuts; Make a Reel from any selection | Built (2026-12-14), PR 30, not deployed. Needs migration 0017 on remote D1 before the Worker deploy, then the OptiPlex rebuild. Merge after PR 28. Web screens not changed |
| [26](tasks/26-trims-and-off-topic.md) | Trims and off-topic talk: chapter menu cuts audio or sets the episode's start/end; Start here / End here in the transcript; the script trims pre-show and post-show chatter, flags side chat as your call; Reels don't start or end on small talk; Approve is a centered alert | Built (2026-12-17), not deployed. Merge after PR 30, then the OptiPlex rebuild. No migration |
| [11](tasks/11-script-review.md) | Episode script: one AI pass, Tiff's review, one render | Built (2026-12-13); not deployed. Needs migration 0009 |
| [08](tasks/08-reprocess.md) | Reprocess an uploaded episode: re-render, pick new clips, or start over | Built (2026-12-13); not deployed. Needs migration 0006 on remote D1 before the Worker deploy |
| [09](tasks/09-pro-ui.md) | Pro UI phase 1: upload sheet, project page with Clips / Full episode tabs, clip grid, full-screen clip viewer, text-based full-episode review | Built (2026-12-13), not deployed; front end only, no migration |
| [10](tasks/10-pro-ui-2.md) | Pro UI phase 2: clip posters, rename and delete, host names (settings), trim by tapping words | Built (2026-12-13), not deployed. Needs migration 0008 on remote D1 before the Worker deploy, and the OptiPlex image rebuilt for posters |
| [20](tasks/20-ios-chunk-a.md) | iPhone chunk A: read-only review login (Worker + app), edit-time measurement (migration 0015), Export for podcast apps (m4a with chapters) | Worker done and tested; app side written (2026-12-14), compiled only by iOS CI, not yet run |
| [23](tasks/23-reels-out-the-door.md) | iPhone chunk C, Reels out the door: Save all kept Reels to Photos (show album, covers, background where iOS allows), Post to Instagram (Sharing to Reels with a Meta App ID, else Photos + Instagram), Mark as posted (task 22's endpoint), Instagram view overlay (iPhone and web) | Built (2026-12-14), PR 28; app compiled only by iOS CI, not yet run on a phone. No migration. DK: add a Meta App ID to `ios/project.yml` (`MetaAppID`) for the Reels composer route |
| [25](tasks/25-testflight-fixes.md) | TestFlight build 1 fixes: preview sound with silent mode on, hook title and captions centred on the frame, iCloud download progress, "Keep TiffTok open" and screen kept awake during phone steps, step logs (Console), an expandable step list on the upload card and a Diagnostics screen with Share. Clip preview controls (G) wait for PR 30 | A to F merged (PR 33, 2026-12-17). G built (2026-12-17). All compiled only by iOS CI, not yet run on a phone. Next TestFlight build when DK batches it |

## Small items (no task spec)
- ✓ Logo clear of Instagram's covered area by default; `podclip check` warns on variable frame rate (`bb5381c`, 2026-12-13). Mock-up check against the Reels UI passed; the hook title now starts below a top-corner logo (it overlapped it). Still to do: one screenshot from a real Reel on a phone.

- P2P branding (2026-12-13): P2P mark `server/brand/logo.png`, cut from the cover art (`server/brand/cover.jpg`, kept for episode thumbnails) by `server/brand/make_logo.py`. DK then turned the logo off (2026-12-13): no logo unless `BRAND_LOGO` is set. Captions and hook title restyled to match: Anton (OFL, bundled in `podclip/fonts`), white with P2P purple highlight and hook box. Hook upright: italic Anton overhung the box on the right (libass sizes the box on upright glyphs). Checked on synthetic stills only; still to check on real footage.

## UI/UX backlog
Prioritized list from the 2026-12-13 review, with screenshots: [backlog.md](backlog.md).

## Open decisions
In `docs/spec.md`, Open decisions.
