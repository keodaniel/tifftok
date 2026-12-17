# Task 28: full episode gets ready alongside the clips (2026-12-17)

DK, on TestFlight build 11: the full episode only seems to render after the clips, and it pulls the video from iCloud again.

## Cause
- The episode screen made each tab's model only while that tab showed (`ClipFeedView` and `FullEpisodeView` each owned a `@StateObject`). Switching tabs threw the other one away.
- So an iCloud download started on the Clips tab was cancelled when the Full episode tab opened (its `.part` file deleted), and the Full episode tab started its own download from 0%. Waiting for the clips' download to finish first worked only because the finished file was then in the task 27 cache.
- Two downloads of videos at once could also break each other: a new download deleted every other unfinished `.part` file, and a cancelled download could delete the file of the download that replaced it (same `.part` name). The broken one then fell back to Photos' own (slow) iCloud request.
- Leaving the Clips tab during "Save all" also dropped the model the Reel queue renders with, and leaving the Full episode tab during an export lost its progress and share sheet.

## Change
- `TiffTokCore/SharedLoads.swift`: one load per key; callers join a running load, a caller that leaves only stops waiting, and Try again restarts the load for everyone still waiting. `VideoLoader.requestAsset` goes through it, so Clips, Full episode, Script review, the upload and thumbnails share one open (and one download) per video.
- `ICloudOriginal.download`: a `.part` name per download, and every download in progress is protected from pruning (`OriginalCache.toRemove(protecting: Set)`).
- `EpisodeWork` (owned by `EpisodeView`) keeps both tabs' models for as long as the episode screen is open and opens the original for both at once. The full episode preview builds while the Clips tab shows; Reel saving and a full episode export keep going across tab switches.
- `FullEpisodeActivity` (Core, tested): the full episode's own status line on the Clips tab: opening, downloading from iCloud N%, still waiting for iCloud, building the preview, exporting N%, export finished (tap to share), or couldn't get ready. Tap opens the Full episode tab. Hidden once ready.

## Checks
- `swift test` in `ios/TiffTokCore`: `SharedLoadsTests`, `OriginalCacheTests`, `FullEpisodeActivityTests`.
- UI test `AlongsideTests.testFullEpisodeGetsReadyWhileOnClips` (runs with the `ui-tests` label).
- On the phone, with an iCloud-only episode: open it, stay on Clips; the line under the tabs shows the full episode's download and build. Switch tabs mid-download: the percentage carries on instead of restarting. Diagnostics shows one "iCloud download" line, and "The original is already opening; waiting on that" for the second tab.

No Worker or OptiPlex change, no migration.
