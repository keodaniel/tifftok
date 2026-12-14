# Task 20: chunk A, get the app onto Tiff's phone (backlog items 1b, 2, 3)

DK (2026-12-14) picked chunk A from `docs/ios-backlog.md`. Item 1 (TestFlight, real episode) is ops. This task builds items 1b, 2 and 3. Migration **0015** (0011 = shows, 0012 = APNs, 0013 = cut review, 0014 = Reels v2).

## 1b. Read-only reviewer login (Worker + app)
Cloudflare Access sits in front of the whole hostname, so a reviewer request has to get past Access first. It uses an **Access service token**: DK creates it, plus an Access policy with action "Service Auth" that includes it. The app sends `CF-Access-Client-Id` / `CF-Access-Client-Secret` on every request. Access then forwards a `Cf-Access-Jwt-Assertion` whose payload has `common_name` = the client id and no `email`.

Worker:
- `checkAccess` returns the verified identity (`{ email?, commonName? }`) instead of only allow/deny. Keep the deny responses as they are.
- New vars `REVIEW_CLIENT_ID` (the service token's client id) and `REVIEW_EPISODE_ID` (the sample episode, deployment config; DK's pick is the most recent P2P episode). A request whose `common_name` equals `REVIEW_CLIENT_ID` is a **reviewer**:
  - `GET /api/episodes` lists only the sample episode.
  - `GET` on `/api/episodes/<sample>/...` (detail, clips, media, bundle, transcript, script, edit, setup, posters, srt and the like) and `GET /api/shows`, `/api/settings`, `/api/me` are allowed.
  - Any other episode id gets a 404. Every non-GET gets a 403 with `{"error":"This demo account can't change anything."}`.
  - With `REVIEW_CLIENT_ID` unset there are no reviewers (default off).
  - Any other service token (no email, `common_name` not the reviewer's) keeps today's behaviour.
- `GET /api/me` returns `{ "role": "editor" | "reviewer", "read_only": bool }`.
- Tests in `worker/test/review.test.ts`, mocking `checkAccess` or the JWT the same way the existing tests do.

App:
- The sign-in screen gets a quiet secondary link, "Sign in with a review code". It opens a sheet with two fields: "Code ID" (client id) and "Code" (client secret, secure). Both go in the Keychain.
- When a review code is stored, `AuthStore` sends the two `CF-Access-Client-*` headers instead of the cookie. Sign out clears them.
- On launch the app calls `GET /api/me`. When `read_only`, it shows a small "Demo account · read-only" pill on Home and disables New episode, rename, delete, Run again, script approve/revise, edits, keep/skip and setup confirm/swap. Each disabled control explains why when tapped. Viewing, playing and exporting to Photos or Files still work (export is local).
- No show-specific strings.

## 2. Measure the edit
Worker (migration `0015_edit_time.sql`):
- Adds `edit_seconds TEXT` (a JSON object `{screen: seconds}`) and `capcut_minutes INTEGER` to `episodes`.
- `POST /api/episodes/:id/edit-time {screen, seconds}` adds the seconds (0 < seconds ≤ 3600 per call) to that screen's total. Allowed screens: `script`, `clips`, `clip_editor`, `full_episode`, `export`, `setup`.
- `PATCH /api/episodes/:id` also accepts `capcut_minutes` (1-1440).
- `publicEpisode` returns `edit_seconds` (parsed object) and `capcut_minutes`.
- Tests.

App:
- An `EditTimer` counts active time per screen per episode: only while the app is in the foreground and the user touched the screen in the last 60 s. It flushes to the Worker when the screen disappears or the app goes to the background, and every 60 s.
- Screens: script review, clip feed, clip editor, full episode, export (time spent in the export flows), speaker setup.
- On by default when Info.plist `MeasureEditTime` is true. Set it true in project.yml; a public build would set it false until a privacy label exists.
- The episode screen shows "You've spent 34 min on this episode" once the total is ≥ 1 min.
- After the first successful full-episode export (video or audio) of an episode, one question in a sheet: "How long would this episode have taken you before?" with minutes as a number and Skip. It is stored with `capcut_minutes` and asked once per episode (the server value or a local flag).
- Reviewers never send or see this.

## 3. Export for podcast apps (app only)
- On the Full episode tab, a primary "Export for podcast apps" button, with the existing 1080p video export kept as secondary.
- It renders the edited keep ranges (the same composition `EpisodeComposition` builds) **audio only** to AAC `.m4a`, with the loudness gain applied. The target is the show's `loudness_target` if the Show model has one, else -16 LUFS for podcast apps; the true peak stays ≤ -1.5 dBTP, the same gain formula as the clips.
- The chapters from the episode meta, at times mapped through the cuts, are embedded as an M4A chapter track. Use AVAssetWriter with an AAC audio track and a text track associated with `.chapterList`, and AVAssetReaderAudioMixOutput for the audio so the gain/mix applies.
- Title and artist metadata are written: title from the meta, artist from the show name.
- When it finishes, the share sheet opens (Files, Spotify for Creators, etc.). The show notes (title, summary, chapter list with timestamps) are copied to the clipboard and a toast says so.
- A progress bar with Cancel. It must take seconds, not minutes.
- Tests in `ios/TiffTokTests`: export about 20 s of the synthetic demo video with 2 chapters. Check that the output is AAC m4a, that the duration matches the keep ranges, that it has 2 chapters (`asset.loadChapterMetadataGroups`), and print `PERF podcast_export_x_realtime`.

## Acceptance
- `cd worker && npm test && npm run typecheck` green.
- iOS CI green (Core tests, app build, UI tests, render tests).
- Walkthrough screenshots: `20-podcast-export` (Full episode tab with the new button), `21-podcast-export-done`, `22-edit-time` (episode screen with the time line), `23-capcut-question`, `24-review-sign-in`, `25-reviewer-home`.
- Demo mode gets a fault-free reviewer variant (`PODCLIP_DEMO_ROLE=reviewer`): `/api/me` says read_only, and writes return 403.
