# Task 23: Reels out the door (backlog chunk C)

Backlog items 6 (batch export), 10 (post flow) and P11 (Instagram overlay), from `docs/ios-backlog.md`, "Build order: chunks", chunk C. Target: about 27 minutes off Tiff's edit per episode, all on the phone.

## Goal

After Tiff keeps her Reels, one tap saves all of them to Photos, and each Reel goes to Instagram in a couple of taps with its caption ready and a cover image picked. She can check Instagram's buttons won't cover the captions before she posts.

## What she sees

- **Reels tab header.** "6 kept" and a primary **Save all to Photos** button. While it runs: a progress strip ("Saving 2 of 6 · 40%") with Cancel. When done: "6 Reels saved to Photos" and a notification if she left the app. Edited Reels are saved again; unchanged ones are not.
- **Post** on every card (replaces Export). Opens the post sheet: the Reel, a cover strip (default frame shows the hook title), the caption with Copy, and one big **Post to Instagram** button. Secondary: Save video, Share…, Mark as posted. After she comes back from Instagram the sheet asks "Posted it?" with **Mark as posted**.
- **Instagram view** toggle on the player (and on the clip editor preview): draws Instagram's Reels buttons, header and caption area over the video, so anything under them is obvious. Remembered across launches.
- Posted Reels show "Posted Dec 14" on their card.

## How it works

- **Batch export** (`Reels/ReelExportQueue.swift`): one job per kept clip whose fingerprint (settings + caption) differs from the last saved one. One at a time, same `ClipComposition` + `ClipExporter` as today. Each finished file is saved to a Photos album named after the show, the cover frame (1.0 s, where the hook title is up) is saved as an image beside it, and the file is kept in Caches for the post flow. Records live in `Reels/ReelStore.swift` (`reels.json`, clip id → Photos ids, fingerprint, posted).
- **Leaving the app.** The screen stays awake while it runs. iOS 26: a `BGContinuedProcessingTask` gives the system progress UI and more time. Older iOS: `beginBackgroundTask`. iPhones can't use the GPU in the background (`supportedResources` lacks `.gpu` on iPhone), and the compositor uses Core Image on the GPU, so a job that fails in the background is not an error: it waits and the queue carries on by itself when she opens the app. A local notification says when everything is saved.
- **Post** (`Reels/InstagramShare.swift`): Meta's Sharing to Reels (`instagram-reels://share`, pasteboard keys `com.instagram.sharedSticker.backgroundVideo` and `.appID`) when there is a Meta App ID in Info.plist (`MetaAppID`), Instagram is installed, the Reel is 3–60 s and under 50 MB. The caption goes on the same pasteboard item as plain text. Otherwise: the video is already in Photos, the caption is copied, and Instagram opens on its library (`instagram://library?LocalIdentifier=`), else the share sheet. The route is a pure function in TiffTokCore (`ReelPostRoute`).
- **Mark as posted**: `POST /api/clips/:id/posted` (`{posted_at}`), `DELETE` to undo, built by task 22 (show memory, chunk D), which owns the Worker side and the migration. The phone also keeps the flag in `ReelStore`, so it works before task 22 ships (404 → local only).
- **Overlay** (`Reels/ReelsOverlay.swift`): safe zones from the backlog (top 13%, bottom 22%, left 6%, right 17%), drawn as Instagram's real furniture (right action column, bottom caption and audio rows, top "Reels" header) at low opacity plus a dashed safe-zone frame. Front end only; the web clip editor gets the same toggle.
- **Read-only demo account**: Mark as posted goes through `auth.blockedByReadOnly()`. Saving and sharing stay allowed (the account "can look and export").

## Files

- New: `ios/TiffTokCore/Sources/TiffTokCore/Reels.swift` (pure: export plan, post route, safe zones) and its tests; `ios/TiffTok/Reels/` (ReelStore, PhotoAlbum, ReelExportQueue, InstagramShare, PostSheet, ReelsOverlay).
- Changed: `Clips/ClipFeedModel.swift`, `Clips/ClipFeedView.swift`, `Clips/ClipEditorView.swift` (overlay toggle), `Push/PushManager.swift` (register the background task), `TiffTokCore` `Models.swift` (`Clip.postedAt`) and `APIClient.swift` (`markPosted`), `Demo/DemoServer.swift` (posted endpoint), `project.yml` (Info keys).
- Web: the overlay toggle on the clip preview in `web/src`.
- No Worker change, no migration (task 22 owns posted).

## What DK has to do

Create a Meta app (free, developers.facebook.com → My Apps → Create app) and put its App ID in `project.yml` under `MetaAppID`. Until then Post uses the Photos + open Instagram route, which still saves most of the time.

## Acceptance

- `swift test` in `ios/TiffTokCore`: export plan (new, edited, unchanged, skipped clips), post route (every branch), safe-zone checks.
- iOS CI builds the app; the UI test walks: keep two clips → Save all → post sheet opens → Mark as posted shows on the card.
- Web: `npm run build` and the overlay renders in the clip editor.
- By hand on a phone (DK): save 6 Reels, leave the app mid-way, come back and see it finish; Post one Reel to Instagram.
