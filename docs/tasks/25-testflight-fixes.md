# Task 25: TestFlight build 1 fixes (2026-12-16)

DK tested TestFlight Version 1.0 (Build 1) on his phone. Export worked. Four things got in the way: no sound in the in-app previews, the hook title and captions sit left of centre, no sign of the iCloud download, and no way to tell what the app is doing or whether it needs to stay open. Code read at 598b527 (the TestFlight build) and `develop`.

## Goal

The next TestFlight build plays preview sound like any media app, places the title and captions in the middle of the frame like the OptiPlex renderer does, and shows every step on the phone (iCloud download included) so DK can tell what's happening without a Mac.

## Fixes, smallest first

| # | Fix | Size | Files |
| --- | --- | --- | --- |
| A | Preview sound plays with silent mode on | S | new `Media/PlaybackAudio.swift`, `TiffTokApp.swift`, `Clips/ClipPlayerView.swift` |
| B | Hook title and captions centred on the frame | S | `Render/CaptionRenderer.swift`, `TiffTokTests/CaptionCentringTests.swift` |
| C | "Downloading from iCloud 40%" before Preparing audio | S | `Media/MediaSupport.swift`, `UploadCoordinator.swift`, `HomeView.swift` |
| D | "Keep TiffTok open" line and screen kept awake during phone steps | S | `HomeView.swift`, `UploadCoordinator.swift` |
| E | Step logs you can filter in Console | S | new `Diagnostics/AppLog.swift`, call sites |
| F | Expandable step list on the upload card, and a Diagnostics screen with Share | M | new `TiffTokCore/StepLog.swift` (+ tests), `Diagnostics/StepListView.swift`, `Diagnostics/DiagnosticsView.swift`, `HomeView.swift` |
| G | Clip preview controls: sound, pause, scrub, pause after edits | S-M | `Clips/ClipPlayerView.swift`, `Clips/ClipEditorView.swift`, `Clips/ClipFeedView.swift` |
| H | iCloud progress and Try again on the Clips and Full episode screens | S | new `Media/OriginalVideo.swift`, new `TiffTokCore/DownloadWatch.swift` (+ tests), `Media/MediaSupport.swift`, `Clips/ClipFeed*.swift`, `FullEpisode/FullEpisode*.swift` |

### A. Sound
- Cause: no `AVAudioSession` category is set anywhere, so iOS uses `.soloAmbient`, which obeys the silent switch. Spotify and video apps set `.playback`.
- Change: at launch, `PlaybackAudio.configure()` sets `.playback` / `.moviePlayback` with `.mixWithOthers`. While any clip preview is playing unmuted it drops `.mixWithOthers` and activates the session, so sound plays with the silent switch on and other apps pause, as in any video app. Clip previews keep starting muted (tap to unmute); the full-episode `VideoPlayer` already plays unmuted.
- Accept: on the phone with silent mode on, an unmuted clip preview and the podcast preview both play sound. Muted looping clip previews don't stop Spotify (activate the session only when a preview is unmuted or the episode player plays).

### B. Centring
- Cause: `CaptionRenderer` centres the caption line and the hook box inside the Reels safe area (left 6%, right 17%), whose middle is x ≈ 443, about 97 px left of the frame's centre (540). The text itself is centre-aligned inside its box; the whole block is offset. The OptiPlex renderer (`pipeline/podclip/captions.py`, margins 60/60, alignment 2 and 8) centres on the frame.
- Change: x = (1080 − width) / 2 for both. Max width = 1080 − 2 × 184 ≈ 713 px (`CaptionRenderer.centredWidth`), so the block stays clear of Instagram's right-hand buttons on both sides. Long lines shrink a little more than today (713 vs 756 px).
- Accept: unit tests on `lineImage` and `hookImage` (`CaptionCentringTests`): the drawn pixels' mid-x is 540 ± 8 px (the stroke and rounding move it a few pixels), and the right edge is at or left of 1080 × 0.83. An exported clip on the phone shows both centred.

### C. iCloud download
- Cause: `VideoLoader.requestAsset` sets `isNetworkAccessAllowed = true` but no `progressHandler`, and `UploadCoordinator.launch` shows "Preparing audio 0%" before the download starts. `docs/ios.md` already says this download shows progress.
- Change: new states `UploadCoordinator.State.opening` ("Opening the video", spinner) and `.downloading(Double)`, fed by `PHVideoRequestOptions.progressHandler`; the card reads "Downloading from iCloud 40%". Only shown when iCloud actually reports progress, so a video already on the phone goes straight to Preparing audio. When Photos can't hand over the video, the log records Photos' error and whether it was in iCloud.
- Later, built as H (2026-12-17): the same progress on the Clips and Full episode screens, which open the original from Photos.
- Accept: on the phone, a video with Optimize iPhone Storage on shows the download line, and the step list shows "Downloading from iCloud" with its time.

### H. Stuck on "Opening the original video" (DK, 2026-12-17)
- Seen: on Build 1, over 5G, the Clips tab sat on "Opening the original video" with no end. Both screens open the original from Photos; the app keeps only its Photos id, and the OptiPlex only ever had the audio. With Optimize iPhone Storage on, Photos has to download the original from iCloud first, and when Photos may use only Wi-Fi it can wait there with no error. The request had no progress, no timeout and no way to retry.
- Change: both screens show "Downloading the original from iCloud" with a percentage while Photos reports progress. After 30 s with no new progress (`DownloadWatch`, TiffTokCore) they show "Still waiting for iCloud", how much arrived, the Wi-Fi or cellular-data hint and a Try again button (`videoRetry`). Try again cancels the Photos request (`PhotosVideoRequest`) and asks again; progress that resumes on its own clears the message. "Can't open the original video" also gets Try again. The Diagnostics log records the download, a stall and each retry.
- Accept: `DownloadWatchTests`. On the phone, an episode whose original is only in iCloud shows the percentage on Wi-Fi, and on cellular with Photos limited to Wi-Fi shows the stalled message after about 30 s; Try again after joining Wi-Fi opens it.

### D. Keep open
- Fact: phone steps (download, Preparing audio, Finding the hosts, Listening, Uploading) get about 30 s via `beginBackgroundTask` after the app leaves the screen, then pause. If iOS closes the app before the episode is created, they start over.
- Change: the upload card says "Keep TiffTok open until Uploaded" while busy, and `isIdleTimerDisabled` is on while busy so the screen doesn't lock.
- Out of scope: `BGContinuedProcessingTask` for these steps (task 23 uses it for Reel export; the face scan uses the GPU, which iPhones can't use in the background). Separate task if wanted.

### E. Step logs
- Fact: the app logs nothing today (one `NSLog` on podcast export failure).
- Change: `os.Logger` (subsystem = bundle id; categories `upload`, `media`, `render`, `api`) at each step's start, end and failure, with durations, file sizes, part numbers and HTTP status. No tokens, emails or file paths with names.
- Accept: Console.app on a Mac, filtered by the subsystem, shows one line per step for a full upload.

### F. Step list and log screen
- Step list (DK, 2026-12-16: "Expandable step logs would be useful for the end user"): the upload card has a "Show steps" disclosure while busy, after Uploaded and after a failure. Each phone step (Opening the video, Downloading from iCloud, Preparing audio, Finding the hosts, Listening for who talks when, Creating the episode, Uploading) shows a spinner, tick or cross, a short detail (size, hosts found, part 3 of 8, or the failure reason) and how long it took, ticking live. The model is `StepLog` in TiffTokCore, covered by `StepLogTests`.
- Log screen: the log lines also go to a ring buffer (last 500, kept in Application Support). A Diagnostics screen (account menu) shows the app version, the lines newest first with errors in red, and a Share button that exports a text file, so DK can read or send them without a Mac.
- Accept: during an upload, Show steps lists each step with live times; after it, Diagnostics shows the same steps with times; Share produces a text file.

### G. Clip preview controls (DK, 2026-12-16)
- Today: the editor preview always plays (`isPlaying: true`), sound is a hidden tap-to-unmute with no icon (the feed has one), there's no pause or scrubbing, and every edit rebuilds the preview, which starts playing again from the start.
- Change: keep the autoloop. Add a speaker button (as in the feed), tap the video to pause and play, and a scrub bar with the time under the preview. After an edit (hook, caption, word fix, layout, trim), the rebuilt preview waits paused at the start; a word fix waits paused just before that word. Same player in the feed.
- Overlap: PR 30 (task 24) rewrites `ClipEditorView.swift` and adds a transport bar for the transcript editor. Build G on top of PR 30 after it merges, reusing its transport where it fits.
- Accept: UI test: edit the hook, the preview shows paused at 0:00; play, pause and scrub work; the speaker button toggles sound.
- Built (2026-12-17, after PR 30 merged): `Clips/ClipPreview.swift` owns the player (loop, play/pause, seek, scrub, sound) and draws the controls bar (play/pause, scrub bar with m:ss, speaker). The editor shows the bar under the preview; the feed shows it over the bottom of each card, and tapping the video now pauses instead of muting (the sound button is in the bar). The first editor preview still plays by itself; every rebuild after an edit waits paused at 0:00, and a word fix waits paused 0.5 s before that word. Test: `ClipPreviewTests`. PR 30's transport bar drives the long transcript player, so it isn't reused here.

## Ship
Branch from `develop`, one PR. A to F touch none of PR 30's files. G overlaps PR 30's `ClipEditorView.swift`, so it goes in after PR 30 merges. After merge, a TestFlight run makes Build 2.
