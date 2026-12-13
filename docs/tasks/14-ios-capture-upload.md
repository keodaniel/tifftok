# Task 14: iPhone M2, pick a video and upload only its audio

Plan: `docs/ios.md` (M2). Server side is task 12 (audio episodes, mouth track, bundle). This task is all in `ios/`.

## Goal
Tiff taps **New episode**, picks a recording, and nothing else is asked of her. The phone:
1. remembers the Photos asset (`localIdentifier`) for the episode,
2. extracts the audio to `source.m4a` (AAC, mono, 48 kHz, 64 kbps),
3. finds the two hosts with Vision on 40 frames, reusing the rules of `podclip/faces.py` (`host_anchors`, `host_faces`, `host_boxes`),
4. measures mouth movement in about 30 windows of 8 s spread over the episode, 5 samples/s, the same energy as `faces.sample_mouth` (mean absolute grey difference between consecutive samples in the lower third of each face box),
5. creates the episode (`source: "audio"`, `asset`, `setup`), uploads the parts, `PUT /mouth`, then `complete`,
6. shows progress on the Home screen as a card ("Preparing audio", "Finding Wes and Tiff", "Uploading 42%"), and survives the app going to the background (`beginBackgroundTask`; resume from `GET /parts` when reopened).

When the episode is ready, the Episode screen loads `GET /bundle` and shows clips and the full-episode meta from it. A **Speaker setup** sheet shows one still from the phone's own video with both boxes drawn, and **Looks right** (confirm) / **Swap Wes and Tiff** (swap), via `POST /api/episodes/:id/setup`.

## Shapes
- `asset`: `{"local_id": "...", "duration": 3721.4, "width": 3840, "height": 2160, "fps": 30}` (display size after the track's preferred transform).
- `setup`: `{"frame": [w, h], "hosts": {"left": {"box": [x,y,w,h], "face": [x,y,w,h], "seen": 0.94}, "right": {...}}}` in display pixels. If Vision finds fewer than two hosts, send the default boxes (`0.05,0.1,0.4,0.8` and `0.55,0.1,0.4,0.8` fractions) without `face`.
- Mouth track: `{"rate": 5, "samples": [{"t": 12.2, "left": 3.1, "right": 0.4}]}`, grey levels 0-255 like the Python.

## Files
| Part | Owns |
| --- | --- |
| Core (pure, tested on the macOS runner) | `ios/TiffTokCore/Sources/TiffTokCore/HostFinder.swift` (port of `host_anchors`, `host_faces`, `host_boxes`, `face_of`, default boxes; same constants), `MouthWindows.swift` (pick the windows), tests in `ios/TiffTokCore/Tests/TiffTokCoreTests/HostFinderTests.swift` mirroring `pipeline/tests/test_faces.py` |
| App | `ios/TiffTok/Media/AudioExtractor.swift` (AVAssetReader + AVAssetWriter), `ios/TiffTok/Media/FaceScanner.swift` (AVAssetImageGenerator + `VNDetectFaceRectanglesRequest`), `ios/TiffTok/Media/MouthTracker.swift` (AVAssetReader over time ranges, small grey frames via vImage or Core Image), `ios/TiffTok/UploadCoordinator.swift`, `ios/TiffTok/LocalStore.swift` (episode id -> asset id, pending uploads, JSON in Application Support), `ios/TiffTok/SetupSheet.swift`, edits to `HomeView.swift`, `EpisodeView.swift`, `project.yml` (frameworks are system; Info.plist keys) |

## Acceptance
- CI (`.github/workflows/ios.yml`) green: `swift test` (HostFinder cases match the Python expectations) and the simulator build.
- Read-through: no force unwraps on media paths, every failure becomes a friendly message on the card with **Try again**.
- On a phone (once TestFlight works): a 1 h recording reaches "Uploaded" in under 2 minutes of phone time.
