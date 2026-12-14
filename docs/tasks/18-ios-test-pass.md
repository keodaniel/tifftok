# Task 18: iPhone app test pass (usability, reliability, speed)

DK (2026-12-13): "Test usability and reliability. Performance and UX." The app has never run on a phone (no TestFlight yet) and there is no Mac here, so all of this runs in the iOS Simulator on the GitHub macOS runner.

## Goal
1. **Demo mode**: the app runs end to end in the simulator with no real server, Photos library or sign-in.
2. **UI walk-through tests** (XCUITest) that drive every screen and save a screenshot of each.
3. **Reliability tests**: offline, server 500s, slow server, an interrupted upload, a bundle that is not ready yet. The app must show a friendly message and recover, never hang or crash.
4. **Speed numbers**: cold launch, time to first episode list, preview build time, and export time for one 30 s clip and a 2 min landscape episode. The numbers are from the simulator, not a phone.
5. Review the screenshots and numbers against Descript and Opus Clip and fix what is found (a follow-up step, not in the first subtask).

## Demo mode (app target)
- On when the launch arguments contain `-demo` (or the env has `PODCLIP_DEMO=1`). Off in every other case: no change to the real paths.
- `TiffTok/Demo/DemoMode.swift` holds `DemoMode.isOn` and `DemoMode.fault`, from the env `PODCLIP_DEMO_FAULT` = `offline` | `server500` | `slow` | `none`.
- `TiffTok/Demo/DemoServer.swift` is a `URLProtocol` that answers every API route the app calls (see `APIClient`) from an in-memory, stateful store:
  - It seeds five episodes: an audio episode `done` with a bundle and clips; an audio episode `waiting_review` with a proposed script; one `transcribing` (processing); one `failed`; one video episode `done`.
  - The data comes from the TiffTokCore test fixtures (`bundle.json`, `script.json`), copied into the app bundle as resources under `TiffTok/Demo/Fixtures/`. Use the fixture shapes exactly.
  - Writes work: rename, delete, decide, patch clip, patch edit/meta/restored, script patch/revise/approve, reprocess, setup confirm/swap, multipart create/parts/complete, mouth, push register.
  - Faults: `offline` throws `URLError(.notConnectedToInternet)`; `server500` returns 500 `{"error":"Server is having a moment"}`; `slow` adds a 3 s delay.
- `AuthStore.makeClient()` uses a `URLSession` with `DemoServer` registered when demo is on, and a fake token is signed in.
- `TiffTok/Demo/SyntheticVideo.swift` writes, once, to Caches a 2-minute 1920x1080 30 fps H.264 + AAC video with AVAssetWriter: two coloured "hosts" left and right whose brightness pulses, a moving timecode, and a tone whose pitch changes when the "speaker" changes. It must be fast (simple CG drawing, no per-frame allocations beyond the pixel buffer pool).
- `VideoLoader.requestAsset(localId:)`: a localId that starts with `file://` opens an `AVURLAsset`. In demo, `LocalStore` maps the demo audio episodes to that file.
- The demo "New episode" path skips PhotosPicker: in demo, the button runs the upload pipeline (audio extract, mouth track, multipart upload) on the synthetic video, so the upload flow is tested too.

## UI tests (new target `TiffTokUITests`, XCUITest)
- Add accessibility identifiers to the key controls (no visible text changes).
- `WalkthroughTests`: Home, episode (Clips tab), clip feed, clip editor, Full episode tab, script review, episode menu, rename, speaker setup sheet, new upload with progress. One `XCTAttachment` screenshot (`lifetime = .keepAlways`, named `NN-screen-name`) per screen.
- `ReliabilityTests`: launch with each fault and check that a readable message appears, that pull to refresh recovers once the fault is cleared (relaunch without it), and that nothing waits more than 10 s without visible feedback.
- `PerformanceTests`: `XCTApplicationLaunchMetric` for cold launch; time from launch to the first episode card visible.

## Render speed (new hosted unit-test target `TiffTokTests`)
- Uses the synthetic video and the demo bundle. Times the `ClipComposition.build` preview, the `ClipExporter` export of one 30 s clip at 1080x1920, and the `EpisodeComposition` export at 1920x1080. Checks that each output has the right size, fps and duration.
- Each result prints one line `PERF <name> <seconds>` so CI logs show it.

## CI
- `.github/workflows/ios.yml` gets a second job, `ui-tests`. It picks an available iPhone simulator dynamically, runs `xcodebuild test` with `-resultBundlePath`, exports the attachments with `xcrun xcresulttool export attachments`, uploads them as an artifact, and greps `PERF` lines into the job summary. It has a 45-minute timeout.

## Acceptance
- CI green: Core tests, app build, UI tests, render tests.
- A screenshot for every screen above, PERF numbers in the job summary, and no crash in any fault mode.
- Demo code is compiled into the app but unreachable without `-demo`.
