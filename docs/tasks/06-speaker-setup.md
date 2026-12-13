# 06 · Speaker setup before rendering

Status: spec (2026-12-13). Spec: `docs/spec.md` FR-24, Processing pipeline steps 2, 5 and 7.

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

## Acceptance checks
- `cd pipeline && pytest -q`: new tests for `host_anchors` (two clusters, one cluster → None, noise), `host_boxes` clamping, `match_voices` (synthetic turns + mouth energy: right answer, swapped labels, low confidence when both mouths move equally), `same_setup`; preview renders one JPEG per layout from `testsrc2` footage; setup.json overrides session boxes.
- Detector smoke test on a real photo with two faces runs only when the YuNet model is present (skipped otherwise); never commit media.
- `cd worker && npm test && npm run typecheck`; `cd web && npm test && npm run build`; `cd server && pytest -q` (two-phase flow with `FAKE_PIPELINE=1`: stops at `waiting_setup`, finishes after confirm without re-transcribing).
- Real check on the OptiPlex with one episode: boxes land on both faces, voices right, previews match the rendered clip.

## Open
- Hosts change seats mid-episode (spec risk): out of scope here; `seen` < 0.7 for a host flags it.
