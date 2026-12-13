# 06 · Speaker setup before rendering

Status: built (2026-12-13); not yet run on real footage. Spec: `docs/spec.md` FR-24, Processing pipeline steps 2, 5 and 7.

## Goal

Framing is right before anything renders. Today the crop boxes are fixed guesses (`BOX_LEFT` / `BOX_RIGHT` in the OptiPlex `.env`) and voices map to seats by diarization order (`SPEAKER_00` → left). When that is wrong, **Swap speakers** re-plans and re-renders every clip. After this task:

1. Right after the input check, the OptiPlex finds both hosts' faces and renders preview stills of every layout with the real renderer.
2. Tiff confirms, swaps or adjusts on a setup screen. Processing (transcription, selection) continues while she does.
3. After transcription, voices are matched to hosts by mouth movement. Low confidence → the setup screen asks, with a sample line per voice.
4. Planning and rendering wait for a confirmed setup. A setup that matches the last confirmed episode (boxes within 5% of frame width) confirms itself.

Swap stays in the app as a fallback.

## Borrowed (MIT, ghost1412/shorts-generator `engine/speaker_focus.py`)

Approach, rewritten in our style (pure functions, tests): YuNet face detector via `cv2.FaceDetectorYN` (`face_detection_yunet_2023mar.onnx`, opencv_zoo, 230 KB), Haar cascades when the model is missing; host positions = the two most common horizontal face centres across sampled frames (≥ 0.2 of width apart); mouth energy = frame difference in the lower third of each face box, weighted by the audio loudness envelope. Credit in the module docstring.

## Data shapes

`work/setup.json` (written by `podclip setup`, read by plan/render and the server):

```json
{"frame": [3840, 2160],
 "hosts": {"left": {"box": [192, 216, 1536, 1728], "face": [700, 600, 320, 380], "seen": 0.94},
           "right": {"box": [2112, 216, 1536, 1728], "face": [2800, 640, 300, 360], "seen": 0.91}},
 "voices": {"SPEAKER_00": "right", "SPEAKER_01": "left"},
 "voice_confidence": 0.82,
 "status": "proposed",
 "source": "auto",
 "previews": {"active_left": "previews/active_left.jpg", "active_right": "previews/active_right.jpg",
              "split": "previews/split.jpg", "wide": "previews/wide.jpg",
              "land_wide": "previews/land_wide.jpg", "land_close_left": "previews/land_close_left.jpg",
              "land_close_right": "previews/land_close_right.jpg"}}
```

- `box`: the speaker crop in source pixels (same meaning as `speakers.<name>.box` in session.yaml), derived from the face: centred on the face, 9:16-friendly height, clamped to the frame. `seen`: share of sampled frames with that face.
- `voices` is empty and `voice_confidence` null until `podclip voices` runs (after transcription).
- `status`: `proposed | confirmed`. `source`: `auto | tiff | previous`.
- Session config: when `work/setup.json` is confirmed, its boxes and `voices` override `speakers.*.box` and `speaker_map` (config.py loads it if present).

## Parts and file ownership

| Part | Owns | Must not touch |
| --- | --- | --- |
| A · Pipeline (Sonnet) | `pipeline/podclip/faces.py` (new), `pipeline/podclip/cli.py` (`setup`, `voices`, `preview` commands), `pipeline/podclip/render.py` (still-frame preview: same filter graph, one frame at a chosen time), `pipeline/podclip/config.py` (load setup.json), `pipeline/pyproject.toml` (extra `faces = ["opencv-python-headless", "numpy"]`), `pipeline/tests/test_faces.py` (new), `pipeline/README.md` | `server/`, `worker/`, `web/` |
| B · Worker + web (Sonnet, after A's shapes are fixed; can run in parallel with A) | `worker/migrations/0005_setup.sql`, `worker/src/**`, `worker/test/**`, `web/src/**` (setup screen at `#/e/<id>/setup`, banner on the episode page when setup needs Tiff) | `pipeline/`, `server/` |
| C · Server flow (Sonnet, after A and B) | `server/tankclip/**`, `server/tests/**`, `server/Dockerfile` (download the YuNet model at build time, pinned URL + sha256), `server/README.md` | `pipeline/`, `worker/`, `web/` |

### A · Pipeline
- `faces.py` pure functions, no I/O: `host_anchors(frames_boxes, width) -> {"left": cx, "right": cx} | None`; `host_boxes(anchors, faces, frame) -> {"left": box, "right": box}`; `match_voices(turns, mouth, loudness) -> (voices, confidence)` where `turns` are diarization `(start, end, label)`, `mouth` is per-sample `{"left": e, "right": e}`; `same_setup(a, b, tol=0.05) -> bool`.
- `faces.py` I/O wrappers (only these import cv2): `detect(frame)`, `sample_faces(video, times)`. Frames come from ffmpeg-decoded stills (probe-style subprocess in `render.py`, keeping ffmpeg there) or `cv2.VideoCapture`.
- `podclip setup session.yaml [--samples 40]`: faces at 40 times spread over the recording (skip first/last 5%), writes `work/setup.json` with `status: proposed`, renders previews (`podclip preview`). Exit with a clear message if fewer than two hosts are found in ≥ 50% of samples (setup then falls back to the configured boxes and asks Tiff).
- `podclip voices session.yaml`: needs `transcript.json`; samples mouth energy at 5 fps over up to 10 turns per voice (longest turns), fills `voices` and `voice_confidence`.
- `podclip preview session.yaml [--at SECONDS]`: one JPEG per layout from the same filter graph as `render` (so a preview is what renders). Landscape previews (`land_*`) are 1920×1080 crops for task 07; until 07 lands, `land_wide` only.

### B · Worker + web
- D1 `0005_setup.sql`: `episodes.setup_json TEXT`, `episodes.setup_status TEXT` (`none | proposed | needs_tiff | confirmed`), `episodes.setup_source TEXT`; preview images in R2 under `episodes/<id>/setup/`.
- API: `GET /api/episodes/:id/setup` (setup + signed preview links); `POST /api/episodes/:id/setup` `{action: "confirm" | "swap" | "adjust", hosts?}` (adjust = moved boxes, re-queues a preview-only job); worker routes `PUT /api/worker/episodes/:id/setup` (JSON + preview uploads). Confirm while the episode waits → status back to `queued`.
- Web: setup screen with the stills in a grid (vertical layouts, then landscape), buttons Looks right / Swap hosts / Adjust (drag the box on the wide still; fractions sent back). When `voice_confidence` < 0.6: two 5-s audio samples ("Who is this?" left/right).
- Push notification "Check the framing for <title>" when setup becomes `proposed` or `needs_tiff` (reuse task 05).

### C · Server flow
Processing becomes two phases in `process()`:
1. download → check → `podclip setup` → upload setup + previews (`setup_status` proposed, or confirmed when `same_setup` as the previous confirmed episode) → transcribe → `podclip voices` → select.
2. If setup is confirmed: plan → render → upload (as today). If not: report `stage: waiting_setup` and release the job; the API re-queues it on confirm. Phase 1 outputs are files, so the second claim skips straight to planning.
`swap_speakers` keeps working: it now swaps `voices` in `setup.json`.

## Contract between parts (fixed 2026-12-13, before building)

Decided so the three parts can be built in parallel. Where this and the sections above differ, this wins.

**setup.json additions.** `samples`: `{"SPEAKER_00": "previews/voice_SPEAKER_00.m4a", ...}`, one 5-s mono AAC sample per voice from its longest turn, written by `podclip voices` (ffmpeg in `render.py`). Paths in `previews` and `samples` are relative to `work/`; the file names (`active_left.jpg`, `voice_SPEAKER_00.m4a`) are what the server uploads under.

**Hosts and speaker names.** `hosts.left` / `hosts.right` apply to speakers named `left` / `right` (the server's session.yaml); a session.yaml with other names maps `left` to its first speaker and `right` to its second. `voices` values (`left`/`right`) map the same way. `config.load` applies `work/setup.json` only when `status` is `confirmed`.

**YuNet model.** Looked up at `$PODCLIP_YUNET`, then `~/.cache/podclip/face_detection_yunet_2023mar.onnx`; Haar cascades (bundled with OpenCV) when missing. The Docker image downloads it to `/opt/models/` and sets `PODCLIP_YUNET`.

**Who swaps.** `setup_json` in D1 always holds the automatic `voices`. Tiff's Swap flips `episodes.swap_speakers` (as today). The server applies it when it writes the confirmed `work/setup.json` before planning (voices values exchanged). The setup screen shows the mapping with the swap applied.

**Statuses** (`episodes.setup_status`): `none` (before phase 1 reaches setup), `proposed`, `needs_tiff` (fewer than two hosts found, or `voice_confidence` < 0.6), `confirmed`. `setup_source`: `auto | previous | tiff`. Episode `status` gains `waiting_setup`.

**API, worker side** (bearer token, like the other worker routes):
- Claim reply gains a third kind, handed out before episodes and clips: `{"setup_preview": {id, title, size_bytes, swap_speakers, setup}}` for an episode whose `setup_preview_pending` = 1 (set by Adjust; the claim clears it). The `episode` reply gains `setup_status`, `setup` (parsed `setup_json` or null) and `last_setup` (the `setup_json` of the most recently updated other episode with `setup_status = 'confirmed'`, or null).
- `PUT /api/worker/episodes/:id/setup/files/:name` raw body (`image/jpeg` or `audio/mp4`), stored in R2 at `episodes/<id>/setup/<name>`. Names match `^[a-z0-9_]+\.(jpg|m4a)$` (labels lower-cased: `voice_speaker_00.m4a`).
- `PUT /api/worker/episodes/:id/setup` `{"setup": {...}, "status": "proposed|needs_tiff|confirmed", "source": "auto|previous"}`, sent after the files. Stored as given, except: when the stored `setup_source` is `tiff`, the stored `hosts` are kept; a stored `confirmed` is never lowered to `proposed` (it can go to `needs_tiff`). Push "Check the framing for <title>" when the stored status becomes `proposed` or `needs_tiff` from something else.
- `GET /api/worker/episodes/:id/setup` → `{status, source, setup, swap_speakers}` (the server reads it fresh before deciding phase 2).
- `POST /api/worker/episodes/:id/wait_setup` → episode `status = 'waiting_setup'`, `stage = 'waiting_setup'`, `claimed_at = NULL`.

**API, user side:**
- `GET /api/episodes/:id/setup` → `{status, source, setup, swap_speakers, files: {"<name>": "/api/episodes/<id>/setup/files/<name>"}}`; files served like clip videos (`GET /api/episodes/:id/setup/files/:name`, Range support for the audio).
- `POST /api/episodes/:id/setup` `{action}`:
  - `confirm`: `setup_status = 'confirmed'`, `setup_source = 'tiff'` (unless already confirmed); an episode in `waiting_setup` goes back to `queued`.
  - `swap`: flips `swap_speakers`. A `ready` episode is re-queued as the existing Swap does; otherwise nothing else changes.
  - `adjust` with `hosts: {"left": [fx, fy, fw, fh], "right": [...]}` (fractions of the frame): converted to pixels with `setup.frame`, stored as `hosts.<side>.box`, `setup_source = 'tiff'`, `setup_status = 'proposed'`, `setup_preview_pending = 1`.
- `GET /api/episodes` and `GET /api/episodes/:id` include `setup_status`.

**Preview-only job (server).** Write `work/setup.json` from `setup` (status `confirmed` so the boxes apply), run `podclip preview`, upload the stills, PUT the setup back with the stored status and source. Only one worker runs on the OptiPlex, so during a long transcription the new stills wait until phase 1 ends; the setup screen draws the moved boxes on the wide still right away, and Tiff can confirm without waiting.

## Acceptance checks
- `cd pipeline && pytest -q`: new tests for `host_anchors` (two clusters, one cluster → None, noise), `host_boxes` clamping, `match_voices` (synthetic turns + mouth energy: right answer, swapped labels, low confidence when both mouths move equally), `same_setup`; preview renders one JPEG per layout from `testsrc2` footage; setup.json overrides session boxes.
- Detector smoke test on a real photo with two faces runs only when the YuNet model is present (skipped otherwise); never commit media.
- `cd worker && npm test && npm run typecheck`; `cd web && npm test && npm run build`; `cd server && pytest -q` (two-phase flow with `FAKE_PIPELINE=1`: stops at `waiting_setup`, finishes after confirm without re-transcribing).
- Real check on the OptiPlex with one episode: boxes land on both faces, voices right, previews match the rendered clip.

## Open
- Hosts change seats mid-episode (spec risk): out of scope here; `seen` < 0.7 for a host flags it.

## Notes from building (2026-12-13)

- Host boxes are 9:16 (about 4.5 face heights tall, 0.5–0.8 of the frame height, face a third from the top), tighter than the old 0.4w × 0.8h default. Change `faces.host_boxes` if the framing looks too close.
- `setup.json` also carries `found` (both hosts seen in ≥ 50% of samples) and `preview_at` (a time where both faces were seen; `podclip preview` uses it).
- `podclip setup` exits 2 when the hosts are not found; the server then sets `needs_tiff`.
- `voice_confidence` = difference of the two voices' (right − left)/(right + left) mouth scores, / 0.8, capped at 1. The 0.8 and the server's `VOICE_MIN` 0.6 are guesses: tune on the first real episode.
- New worker stages `setup` and `voices`. `wait_setup` queues the episode instead when the setup was confirmed meanwhile. Swap from the setup screen works during processing (flag only).
- A `setup_preview` job that fails is only logged (there is no fail route for it); the old stills stay.
- Not checked yet: YuNet on a real photo (`PODCLIP_FACE_PHOTO=... pytest`), the real setup/voices path on the OptiPlex, the setup screen on an iPhone, the Docker build.
- Real-footage check (IMG_2525, 2026-12-13, on the OptiPlex): faces in 97.5% of samples, crops on each face, voices right at confidence 0.729 (the mapping that needed a manual swap before). `previews/wide.jpg` was listed but not written; not reproduced here (ffmpeg 6.1, synthetic 4K). Fix: stills now use a 1 s window instead of 0.2 s, and a still that ffmpeg exits 0 on without writing raises with ffmpeg's warnings, so setup.json never lists a missing file.
