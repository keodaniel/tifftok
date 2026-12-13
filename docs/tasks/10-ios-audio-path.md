# Task 10: iPhone app scaffold and the audio-only path

Architecture and milestones: `docs/ios.md`. This task is M0 (scaffold, CI) plus the server half of M2 (audio-only episodes and the edit bundle), so the app has an API to build against.

## Goal
1. An episode can be created with `source: "audio"`: the phone uploads `source.m4a` (and a mouth track), never the video.
2. The OptiPlex processes an audio episode without video: transcript, voices, clips with shot lists, full-episode cuts, title/chapters, loudness. It uploads one edit bundle; no clip or episode video.
3. `GET /api/episodes/:id/bundle` returns it. Web app shows an audio episode without a player.
4. `ios/` builds on a GitHub macOS runner: XcodeGen project, SwiftUI app shell, `TiffTokCore` Swift package with API models and tests.

## Data shapes

D1 `0010_audio_source.sql`:
```sql
ALTER TABLE episodes ADD COLUMN source_kind TEXT NOT NULL DEFAULT 'video';  -- video | audio
ALTER TABLE episodes ADD COLUMN asset_json TEXT;   -- phone: {"local_id","duration","width","height","fps"}
```

R2: `episodes/<id>/source.m4a` (audio-only source), `episodes/<id>/mouth.json`, `episodes/<id>/bundle.json`.

`POST /api/episodes` body adds: `source: "audio" | "video"` (default video), `asset` (object, ≤ 10 KB), `setup` (`{frame:[w,h], hosts:{left:{box,face},right:{box,face}}}`, from Vision). Audio: size ≤ 2 GiB, content type `audio/mp4`. With `setup`, `setup_json` is stored with `setup_status='proposed'`, `setup_source='auto'`.

`mouth.json` (same samples `faces.match_voices` takes): `{"rate": 5, "samples": [{"t": 0.0, "left": 0.12, "right": 0.03}, ...]}`.

Bundle: see `docs/ios.md`, "The edit bundle". `version: 1`.

## API
| Method | Path | Who | What |
| --- | --- | --- | --- |
| POST | /api/episodes | user | + `source`, `asset`, `setup` |
| PUT | /api/episodes/:id/mouth | user | mouth track JSON, ≤ 5 MB |
| GET | /api/episodes/:id/bundle | user | bundle JSON, 404 until the worker uploads it |
| POST | /api/worker/claim | worker | episode job gains `source_kind`, `asset` |
| GET | /api/worker/episodes/:id/source | worker | serves `source.m4a` (`audio/mp4`) for audio episodes |
| GET | /api/worker/episodes/:id/mouth | worker | mouth track, 404 if none |
| PUT | /api/worker/episodes/:id/bundle | worker | bundle JSON, ≤ 20 MB |
| POST | /api/worker/episodes/:id/done | worker | audio episodes: clips need no uploaded video (`video_key` = ''); requires the bundle |

Parts, complete and the parts list work unchanged (same part size, key by kind). `GET /api/episodes` and `/api/episodes/:id` expose `source_kind`. Clip re-render (`POST /api/clips/:id/render`) and full-edit render return 409 for audio episodes ("Rendered on iPhone"); `PATCH` edits still work.

## OptiPlex (`server/tankclip/worker.py`)
`process_audio(api, ep, env)`, chosen when `ep["source_kind"] == "audio"`; the setup-preview and clip/edit render jobs never run for audio episodes.
1. Download `source.m4a` to the episode dir; session.yaml with `sources: {wide: source.m4a}`, boxes from the phone's setup (fallback: configured boxes scaled to `asset.width/height`).
2. Transcribe (or fake), then voices: `faces.match_voices` with the downloaded mouth track and `faces.loudness(source.m4a)`; no mouth track → voices empty, `needs_tiff`. Put setup (status per `voices_status`).
3. Select clips; `podclip plan` (shot lists, no render); levels + tighten (`edit.json`, profile `balanced`); summarize (`episode.json`); loudness via `probe`/ffmpeg ebur128 on the audio.
4. Build the bundle (pure function `build_bundle(...)`, tested), `PUT` it, put transcript, then `done` with the clips (no uploads).
No waiting for a confirmed setup: the phone frames at render time, and confirming/swapping changes only `setup.voices`/boxes, which the phone applies.

FAKE_PIPELINE=1 works for audio episodes too (fake transcript, clips, edit, meta; plans from the real planner).

## iOS scaffold (`ios/`)
- `project.yml` (XcodeGen): app target `TiffTok` (iOS 17+, bundle id `com.tanktiff.tifftok`, SwiftUI), depends on local package `TiffTokCore`.
- `TiffTokCore` (SPM, Foundation only): `Models.swift` (Episode, Clip, Bundle, EditList, Setup, Word as Codable, matching the shapes above), `APIClient.swift` (async/await URLSession; base URL + auth cookie provider; endpoints: list, get, create, put part, complete, mouth, bundle), `EditMath.swift` (source ↔ edited time over `keep`, port of `podclip/edit.py`). Tests decode a fixture bundle and check the time maths.
- App shell: sign-in screen (WKWebView to Access, keeps `CF_Authorization`), Home (episodes list), Episode (Clips / Full episode tabs, placeholder content). Design tokens: P2P purple `#7A12D4`/`#9B1FF2`, dark UI, SF Pro (Anton for captions later).
- `.github/workflows/ios.yml`: on PRs touching `ios/`: `macos-26`, `brew install xcodegen`, `xcodegen`, `swift test` in `TiffTokCore`, `xcodebuild build` for the simulator, no signing. TestFlight lane comes in M0 once DK's secrets exist.

## Parts and file ownership
| Part | Owns | Must not touch |
| --- | --- | --- |
| A · Worker + web | `worker/migrations/0010_audio_source.sql`, `worker/src/**`, `worker/test/**`, `web/src/**` (audio episode: no player, "Rendered on iPhone") | `server/`, `pipeline/`, `ios/` |
| B · OptiPlex | `server/tankclip/**`, `server/tests/**` | `worker/`, `web/`, `pipeline/`, `ios/` |
| C · iOS scaffold | `ios/**`, `.github/workflows/ios.yml` | everything else |

All three run in parallel against the shapes above.

## Acceptance
- `cd worker && npm test && npm run typecheck`: new tests for audio create (key, size limit, setup stored), mouth put/get, bundle put/get, done without videos for audio, 409 on render for audio.
- `cd web && npm test && npm run build`.
- `cd server && pytest -q`: `build_bundle` shape; a FAKE_PIPELINE audio episode end to end against a stub API (claim → bundle → done, no clip uploads); voices from a synthetic mouth track.
- `cd pipeline && pytest -q` unchanged.
- iOS: CI green on the PR (macOS runner). Locally (Linux) the Swift sources can't be built; reviewed by reading.
