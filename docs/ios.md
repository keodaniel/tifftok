# TiffTok for iPhone: architecture and milestones

Status: draft v0.1 (2026-12-13). DK asked for a native app with the web app's full functionality, built in Swift/SwiftUI in `ios/`. The web app keeps working alongside it; both talk to the same API and share the same episode state.

## Not show-specific

DK (2026-12-13): the app is a general podcast editor. Nothing about one show is compiled in: the server address is `ServerURL` in `ios/project.yml`; host names, branding (colours, caption font, logo) and AI prompts come from the show record on the server (task 13), with neutral defaults ("Host 1", "Host 2", the app's own purple theme). The app name and bundle id stay "TiffTok" / `com.tanktiff.tifftok` until DK picks a product name.

## Why native

- **Upload in minutes, not hours.** The app pulls the audio out of the video on the phone (AVFoundation, about 30 MB per hour at 64 kbps AAC mono) and uploads only that. A 1 h 4K episode is 20+ GB; its audio is under 1% of that.
- **No download wait.** The video never leaves the phone. The OptiPlex sends back a small edit plan (transcript, clips, shot lists, cuts, titles), and the phone previews and renders the result with hardware encoding, the way CapCut does.
- **A real editor.** Live preview of every edit (trim by words, struck-through cuts, captions, framing) with no re-render round trip.

## How an episode flows

```
Tiff picks a video (Photos)
  └─ phone, automatic, no extra step:
       1. extract audio -> source.m4a                    (AVAssetExportSession, ~10-20 s per hour)
       2. find the hosts: Vision faces on ~40 frames     -> setup.hosts (boxes), frame size
       3. mouth-movement track, 5 samples/s per host     -> mouth.json   (Vision face landmarks)
       4. upload source.m4a + mouth.json + setup         (background URLSession, resumable parts)
  └─ OptiPlex (audio job, no video):
       transcribe + diarize (WhisperX) -> match voices with mouth.json -> pick clips + shot lists
       -> full-episode cuts (fillers, pauses) -> title, summary, chapters -> loudness gains
       -> uploads one edit bundle (JSON, a few hundred KB)
  └─ phone: push "Episode ready" -> Clips and Full episode tabs, previewed live from the
       original video; Export renders on device (H.264 1080x1920 or 1920x1080, SDR, -14 LUFS)
       and opens the share sheet (Instagram, Photos, Files).
```

The app stores the Photos asset id (`PHAsset.localIdentifier`) with the episode. If the original is in iCloud only, the app downloads it from iCloud on open (allowed, with progress). If the video was deleted, the app says so and offers the server-rendered path (upload the video, as the web app does).

## The edit bundle (one contract for phone and OptiPlex)

`GET /api/episodes/:id/bundle` returns the OptiPlex's results in the shapes the pipeline already writes, so the phone and the web read the same thing:

```json
{
  "version": 1,
  "episode": {"id": "...", "title": "...", "source": "audio", "duration": 3721.4},
  "transcript": [[0.00, 0.31, "So", "SPEAKER_00"], ...],
  "setup": {"frame": [3840, 2160], "hosts": {"left": {"box": [...], "face": [...]}, "right": {...}},
            "voices": {"SPEAKER_00": "left", "SPEAKER_01": "right"}, "voice_confidence": 0.73},
  "clips": [{"id": "clip01", "start": 724.2, "end": 768.8, "title": "...", "hook": "...",
             "category": "coaching", "score": 87, "layout": "active_speaker", "caption": "...",
             "reason": "...", "shots": [{"start": 724.2, "end": 731.0, "layout": "single", "speakers": ["left"]}]}],
  "edit": {"profile": "balanced", "source_duration": 3721.4, "duration": 3302.8,
           "keep": [[0.0, 12.31], ...], "cuts": [...], "hidden": [...], "flags": [...]},
  "meta": {"title": "...", "alternatives": [], "summary": "...", "chapters": [{"at": 0, "title": "Intro"}]},
  "loudness": {"integrated_lufs": -19.2, "true_peak_db": -3.1}
}
```

- `clips[].shots` is `podclip plan` output, `edit` is `work/edit.json` (task 07), `meta` is `out/episode.json`, `setup` is `work/setup.json` (task 06). No new formats.
- Tiff's edits go back through the existing endpoints (`PATCH /api/clips/:id`, `PATCH /api/episodes/:id/edit`, setup confirm/swap), so the web app sees them too.
- Live preview needs instant shot lists after a trim, so the pure planners are ported to Swift (`shots.plan`, `edit` keep-range maths) and checked against golden files the Python tests write. One source of truth for the rules (Python); Swift is checked against it.

## What renders where

| Episode uploaded from | Clips and full episode rendered by | Video files in R2 |
| --- | --- | --- |
| iPhone app (default) | the phone, on export | none |
| Web app (today's path) | the OptiPlex, as now | yes; the app plays and shares them |

On-device render: `AVMutableComposition` for the keep ranges and clip trims; a custom `AVVideoCompositing` compositor (Core Image) does the crop per shot (active speaker, split, wide on a blurred copy); captions and hook title are drawn with Core Text into the same frames (word highlight, Anton, P2P purple), so preview and export share one code path. HDR (iPhone HLG) is tone-mapped by asking the composition for BT.709 output. Loudness: the OptiPlex measured the whole recording, so the phone applies a fixed gain plus a limiter (`AVAudioMix`) to reach -14 LUFS. Output check on every export, as for the server: size, 30 fps, H.264 + AAC, SDR.

## Sign-in (Cloudflare Access)

The API stays behind Access. The app signs in through **Apple's system sign-in sheet** (`ASWebAuthenticationSession`, SwiftUI `webAuthenticationSession`), not an in-app web view, because Google blocks its sign-in inside `WKWebView` (2026-12-17). Flow:

1. Sign in opens `https://<server>/api/auth/app?state=<nonce>` in the sheet (shared Safari session, so a Google or Access login is remembered).
2. Access signs the person in with any login method the Access application allows (Google, GitHub, email code).
3. The Worker route `GET /api/auth/app` (behind Access, people only, never a service token) redirects to `tifftok://signed-in?token=<Access JWT>&state=<nonce>`. The scheme is fixed in the Worker, so it is never an open redirect.
4. The sheet hands that URL back; the app checks `state`, keeps the token in the Keychain as `CF_Authorization` and sends it as that cookie with every request (including background uploads), as before. When it expires (the Access session length, set in Zero Trust), the app shows Sign in again.

No Access or DNS change is needed: the Access application already covers every path on the Worker. Pure helpers and tests: `TiffTokCore/AccessSignIn.swift`.

Fallback if that proves flaky on device: a per-phone Access **service token** (Client ID + Secret, `CF-Access-Client-Id/Secret` headers), entered once by scanning a QR code from the web app's settings, stored in the Keychain, revocable in Zero Trust. Needs a "Service Auth" policy on the Access app and `checkAccess` to accept service-token JWTs (they have no email).

## Push alerts

The web app uses Web Push (VAPID). The native app needs APNs: the Worker signs an APNs token with a `.p8` key (ES256, the same crypto it already uses for VAPID) and sends the same messages (`msgReady`, `msgSetup`, `msgFailed`, ...) to device tokens stored in a new `apns_devices` table. Tapping an alert opens the episode.

## Full parity with the web app

| Web app | iPhone app | Milestone |
| --- | --- | --- |
| Episodes list with status and stage | Home: episode cards with cover still, progress ring per stage | M1 |
| Upload (video, resumable) | Pick from Photos; audio extracted and uploaded automatically, in the background | M2 |
| Speaker setup (stills, confirm, swap, adjust boxes) | Same screen, stills drawn on the phone from the real video; drag boxes | M2 |
| Clips gallery (score, approve/reject) | Clips tab: vertical feed like Opus Clip, swipe to approve/reject | M1 (server clips), M3 (on-device) |
| Clip editor (trim, layout, hook, caption, subtitle fixes) | Transcript-driven editor: tap words to trim, edit caption text inline, layout picker, live preview | M3 |
| Re-render a clip | Instant (live preview); Export renders | M3 |
| Full episode: player, cuts with restore, title/summary/chapters | Full episode tab: transcript with struck-through cuts (tap to restore), chapters, live preview | M4 |
| Download episode and SRT | Export to Photos/Files, share sheet, SRT and chapters text | M4 |
| Run again (re-render, pick new clips, start over) | Same three actions in the episode's menu | M5 |
| Push and email alerts | APNs alerts (email stays server-side) | M5 |
| Install as Home Screen app | n/a (TestFlight, later App Store) | M0 |
| Script review: AI cuts and Reels proposal, feedback, approve (task 11) | Script screen: struck-through tangents, Reel cards to keep or skip, "Ask for changes", Approve | M3 |
| Rename and delete an episode, clip posters (tasks 09-10) | Episode menu: Rename, Delete; posters drawn on the phone from the video | M1 |
| Trim by tapping words (task 10) | Transcript editor: tap first and last word | M3 |
| Shows: host names, branding, prompts (task 13, "general podcast editor") | Show picker and settings; host names, colours, caption style and logo come from the show | M2 (names), M5 (branding) |

## Milestones

Each milestone ends with a TestFlight build on Tiff's phone and one thing she can judge.

| # | Milestone | Done when |
| --- | --- | --- |
| M0 | **Accounts and CI** (DK, see below). CI builds every PR on a GitHub macOS runner; tagged builds go to TestFlight. | A "Hello Tiff" build installs from TestFlight. |
| M1 | **Sign-in and episodes.** Access sign-in, Home, episode page with Clips and Full episode tabs, play and share server-rendered clips (episodes uploaded on the web). | Tiff signs in and shares an existing clip to Instagram from the app. |
| M2 | **Audio-only upload.** Pick a video, automatic audio extract + face pass + mouth track, background upload; `audio` job on the OptiPlex returns the edit bundle; speaker setup screen. | A real 1 h episode goes from Photos to "ready" with < 2 min of phone time and no video upload. |
| M3 | **Clips on the phone.** Live preview (shot switching, split, wide, captions, hook), transcript trim, layout, caption edits, approve/reject, export 1080x1920. | Five exported clips pass the output check and Tiff accepts the look next to the server-rendered ones. |
| M4 | **Full episode on the phone.** Transcript editor with struck-through cuts, restore, title/summary/chapters, landscape export. | Tiff publishes one full episode with ≤ 10 min of fixes. |
| M5 | **Parity and polish.** Run again, APNs alerts, iCloud originals, error states, empty states, accessibility, App Icon. | Tiff stops opening the web app. |

## What DK needs to set up (no Mac needed)

1. **Apple Developer Program**, $99/year, at developer.apple.com (individual is fine; takes 1-2 days to approve).
2. In **App Store Connect**: create the app (bundle id `com.tanktiff.tifftok`), add Tiff as an internal TestFlight tester.
3. An **App Store Connect API key** (Users and Access → Integrations, role App Manager) and an **APNs key** (Certificates, Identifiers & Profiles → Keys). Add to GitHub repo secrets: `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8`, `APPLE_TEAM_ID`. CI signs with automatic signing through the API key; no Mac, no certificates by hand.
4. Tiff installs **TestFlight** from the App Store.

GitHub-hosted macOS runners bill at 10x Linux minutes on private repos (about 2,000 free Linux minutes = 200 macOS minutes a month on the free plan; a build is ~8-12 min). CI builds only when `ios/` changes. Xcode Cloud (25 free hours a month with the developer account) is the alternative if minutes run short.

## Repo layout

```
ios/
  project.yml              XcodeGen spec (the .xcodeproj is generated in CI, never committed)
  TiffTok/                 SwiftUI app: App, Screens/, Components/, Media/ (extract, Vision, render)
  TiffTokCore/             Swift package, no UIKit: API client, models, edit maths, shot planner
    Tests/                 unit tests + golden files from the Python pipeline
.github/workflows/ios.yml  build + test on macOS for PRs touching ios/; TestFlight on tags ios-v*
```

`TiffTokCore` has no Apple-only imports beyond Foundation, so its tests also run on Linux with a Swift toolchain.

## API changes (task 12)

- `POST /api/episodes` takes `source: "audio"` (default `"video"`): the upload goes to `episodes/<id>/source.m4a`, size limit 2 GiB, and the body may carry `setup` (hosts boxes + frame from Vision) and `asset` (Photos id, duration, frame size, fps).
- `PUT /api/episodes/:id/mouth`: the mouth track (JSON, ≤ 5 MB).
- The OptiPlex claims an audio episode like any other; the claim says `source: "audio"`. The audio job runs transcribe, voices (from the uploaded mouth track), select, plan, tighten, summarize and loudness, then `PUT /api/worker/episodes/:id/bundle` and `done` without clip videos.
- `GET /api/episodes/:id/bundle`: the bundle above.
- Web app: an audio episode shows its clips and transcript with "Rendered on iPhone" instead of a player (no video in R2).

## Decisions (DK, 2026-12-13)

1. Bundle id `com.tanktiff.tifftok`, Home Screen name "TiffTok".
2. The Apple Developer account is DK's.
3. Tiff records in SDR (HDR off). The app still tone-maps HDR to BT.709 on export in case an HDR file slips through.
