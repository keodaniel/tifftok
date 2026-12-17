# 01 · MVP for Tiff's first test

Status: built and checked locally end to end (2026-12-10); not deployed. Supersedes the milestone-1 rule "nothing in web/worker before the gate": the user asked for a thin end-to-end slice so Tiff can test with a short upload.

## Goal

Tiff opens one web page in Safari on her iPhone, picks a short recording (≤ 10 min, H.264 SDR), and a while later sees 1–3 vertical clips she can play, approve/reject, copy the caption of, and save to Photos / share. Processing runs on the OptiPlex.

```
iPhone Safari ──50 MiB parts──▶ Worker (/api) ──▶ R2  episodes/<id>/source.mp4
                ◀──clips, status──  Worker ◀──▶ D1
OptiPlex server/ ──poll, Bearer token──▶ Worker /api/worker/*
   download source ─▶ podclip check ─▶ transcribe (WhisperX) ─▶ select (Claude) ─▶ plan ─▶ render ─▶ upload clips
```

Decisions (user, 2026-12-10): processing on the OptiPlex; local WhisperX; ≤ 10 min, 1–3 clips.

Design choices for the MVP (deviations from docs/spec.md, on purpose):
- **One Worker** serves the API and the built web app (Workers static assets), not Pages + Worker.
- **Upload parts go through the Worker** (R2 binding multipart, 50 MiB parts, under the 100 MB request limit). No R2 S3 keys or presigned URLs needed. Resume: re-pick the same file, only missing parts are sent.
- **No speaker setup screen.** Boxes default to the left and right halves of the frame (server env can override). Diarization label SPEAKER_00 → left, SPEAKER_01 → right; a "Swap speakers" button flips it and re-renders (transcript and clip choice are kept).
- **Auth:** Cloudflare Access in front of the hostname. The Worker verifies the Access JWT when `ACCESS_TEAM_DOMAIN` + `ACCESS_AUD` are set; when unset it allows only `localhost`/`127.0.0.1`. `/api/worker/*` instead needs `Authorization: Bearer <WORKER_TOKEN>` (the OptiPlex also sends Access service-token headers if configured, so it passes Access).

## Parts and file ownership

| Part | Owns | Must not touch |
| --- | --- | --- |
| A · API Worker | `worker/**` | `web/`, `server/`, `pipeline/` |
| B · Web app | `web/**` | `worker/`, `server/`, `pipeline/` |
| C · Input check + OptiPlex worker | `pipeline/podclip/probe.py`, `pipeline/podclip/cli.py` (add `check`), `pipeline/tests/test_probe.py`, `server/**` | `worker/`, `web/` |

## Shared contract

### D1 (`worker/migrations/0001_init.sql`)

```sql
CREATE TABLE episodes (
  id TEXT PRIMARY KEY,            -- crypto.randomUUID()
  title TEXT NOT NULL,
  file_name TEXT NOT NULL,
  size_bytes INTEGER NOT NULL,
  upload_id TEXT,                 -- R2 multipart upload id (null once complete)
  status TEXT NOT NULL,           -- uploading | queued | processing | ready | failed
  stage TEXT,                     -- downloading | checking | transcribing | selecting | rendering | uploading
  error TEXT,
  swap_speakers INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,       -- ISO 8601
  updated_at TEXT NOT NULL,
  claimed_at TEXT
);
CREATE TABLE upload_parts (
  episode_id TEXT NOT NULL, n INTEGER NOT NULL, etag TEXT NOT NULL,
  PRIMARY KEY (episode_id, n)
);
CREATE TABLE clips (
  id TEXT PRIMARY KEY,            -- crypto.randomUUID()
  episode_id TEXT NOT NULL,
  key TEXT NOT NULL,              -- podclip id, e.g. clip01
  start_s REAL NOT NULL, end_s REAL NOT NULL,
  title TEXT NOT NULL DEFAULT '', hook TEXT NOT NULL DEFAULT '', caption TEXT NOT NULL DEFAULT '',
  video_key TEXT NOT NULL,        -- R2 key
  decision TEXT,                  -- null | approved | rejected
  created_at TEXT NOT NULL
);
```

R2 keys: `episodes/<id>/source.mp4`, `episodes/<id>/clips/<key>.mp4`.

### API (JSON unless noted; errors `{error: string}` with 4xx/5xx)

User routes (Access):

| Method + path | Body → reply |
| --- | --- |
| `POST /api/episodes` | `{title?, file_name, size_bytes}` → `201 {id, part_size, part_count}`. `part_size` = 52428800. Rejects `size_bytes` > 6 GiB or ≤ 0 (400). Starts the R2 multipart upload; status `uploading`. Title defaults to the file name without extension |
| `PUT /api/episodes/:id/parts/:n` | raw bytes (part n, 1-based) → `{n, etag}`. Upserts `upload_parts`. 409 if status ≠ uploading |
| `GET /api/episodes/:id/parts` | → `{parts: number[]}` (done part numbers) |
| `POST /api/episodes/:id/complete` | → `{status: "queued"}`. Completes the multipart with all stored parts (sorted); 400 if any of 1..part_count is missing. Idempotent: already queued/processing/ready → 200 with current status |
| `GET /api/episodes` | → `{episodes: [{id, title, status, stage, error, created_at, clip_count}]}` newest first |
| `GET /api/episodes/:id` | → `{episode: {...episode columns}, clips: [{id, key, start_s, end_s, title, hook, caption, decision}]}` clips ordered by start_s |
| `GET /api/clips/:id/video` | `video/mp4`, honours `Range` (206 + `Content-Range`, `Accept-Ranges: bytes`; iOS Safari needs this) |
| `POST /api/clips/:id/decision` | `{decision: "approved" \| "rejected" \| null}` → `{ok: true}` |
| `POST /api/episodes/:id/swap` | → `{status: "queued"}`: toggles `swap_speakers`, status `queued`, clears error. 409 while uploading/processing |

Worker routes (`Authorization: Bearer $WORKER_TOKEN`, else 401):

| Method + path | Body → reply |
| --- | --- |
| `POST /api/worker/claim` | → `204` when nothing to do, else `200 {episode: {id, title, size_bytes, swap_speakers}}`. Takes the oldest `queued` episode, or a `processing` one whose `claimed_at` is > 2 h old; sets `processing`, `claimed_at`, `stage = null` |
| `GET /api/worker/episodes/:id/source` | streams the source (`Content-Length` set) |
| `POST /api/worker/episodes/:id/stage` | `{stage}` → `{ok: true}` |
| `POST /api/worker/episodes/:id/fail` | `{error}` (≤ 2000 chars kept) → `{ok: true}`; status `failed` |
| `PUT /api/worker/episodes/:id/clips/:key` | `video/mp4` bytes (≤ 100 MB) → `{video_key}`; `key` matches `^[a-z0-9_-]{1,40}$` |
| `POST /api/worker/episodes/:id/done` | `{clips: [{key, start, end, title?, hook?, caption?}]}` → `{ok: true}`: replaces the episode's clip rows (decisions reset), status `ready`, stage null, error null. 400 if a key has no uploaded video |

### Worker env (`worker/wrangler.jsonc`)

Bindings `DB` (D1 `tifftok`), `BUCKET` (R2 `tifftok`), assets `../web/dist` (SPA fallback). Vars `ACCESS_TEAM_DOMAIN` (e.g. `https://YOUR-TEAM.cloudflareaccess.com`), `ACCESS_AUD`; secret `WORKER_TOKEN`. Local: `worker/.dev.vars` (gitignored) with `WORKER_TOKEN=dev-token`.

### Server env (`server/.env.example`, read by `docker-compose.yml`)

`API_URL`, `WORKER_TOKEN`, `CF_ACCESS_CLIENT_ID` / `CF_ACCESS_CLIENT_SECRET` (optional), `HF_TOKEN`, `ANTHROPIC_API_KEY`, `DATA_DIR=/data`, `POLL_SECONDS=15`, `CLIP_COUNT=3`, `CLIP_MIN=20`, `CLIP_MAX=60`, `WHISPER_MODEL=medium`, `BOX_LEFT=0.05,0.1,0.4,0.8`, `BOX_RIGHT=0.55,0.1,0.4,0.8` (fractions of width/height), `FAKE_PIPELINE=0`.

## Part C detail

**`podclip/probe.py`** (milestone 1, task 1): `probe(path) -> dict` (ffprobe JSON: format + first video/audio stream) and pure `problems(info) -> list[str]`: video codec ≠ `h264`; `color_transfer` in {`arib-std-b67`, `smpte2084`}; bit depth > 8 (`pix_fmt` containing `10`/`12`, or `bits_per_raw_sample` > 8); no audio stream; duration > 600 s (constant `MAX_SECONDS`, the server passes it). Messages are plain sentences for Tiff, HEVC/HDR ones naming *Settings → Camera → Formats → Most Compatible* and *Record Video → HDR Video off*. `podclip check session.yaml` prints problems for the audio source, exit 1 if any.

**`server/`**: `tankclip/worker.py` (stdlib only + `podclip` + PyYAML), `pyproject.toml`, `Dockerfile` (from `python:3.12-slim`, ffmpeg + fonts, torch CPU + whisperx, installs `../pipeline` and `server`; build context = repo root), `docker-compose.yml` (`restart: unless-stopped`, volume `./data:/data`, `env_file: .env`, model cache volume for Hugging Face), `.env.example`, `README.md` (OptiPlex setup), tests in `server/tests/`.
Loop: claim → stage `downloading` (skip when `DATA_DIR/<id>/source.mp4` already has `size_bytes`; stream to `.part` then rename) → `checking` (`problems`; any → `fail` with them joined) → write `session.yaml` (one source `wide`, speakers `left`/`right` with boxes from env × frame size, `speaker_map` SPEAKER_00→left, SPEAKER_01→right, swapped when `swap_speakers`; `selection` count/min/max from env; `transcription` model, `min_speakers: 1`, `max_speakers: 2`) → `transcribing` (skip if `work/transcript.json`) → `selecting` (skip if `work/clips.json`) → `rendering` (delete old `work/plans`, `out`; run plan + render) → `uploading` (PUT each `out/<key>.mp4`) → `done` with clips.json fields (`caption` = hook). Run podclip stages as subprocesses (`python -m podclip <stage> session.yaml`); on failure `fail` with the last 15 lines of stderr. Any exception in a job → `fail`, loop continues. Transcripts with only one speaker label still work (podclip default speaker). `FAKE_PIPELINE=1`: instead of transcribe/select, write a synthetic transcript (alternating speakers every ~6 s over the whole duration) and clips.json (up to CLIP_COUNT clips of 20 s), then plan + render for real. `--once` flag: process at most one job, then exit.

## Acceptance checks

- A: `cd worker && npm test` (vitest + `@cloudflare/vitest-pool-workers`, or a node script against `wrangler dev`): create → 2 parts → complete → claim → source bytes match → clip PUT → done → GET episode shows clip → video Range request returns 206 with the right bytes → decision → swap requeues; 401 without token; 403 on non-local host without Access config.
- B: `cd web && npm run build` passes, `tsc --noEmit` clean; screens below render at 375px and 1280px.
- C: `cd pipeline && pytest -q` (existing 9 + probe tests on dicts + one real ffprobe of a `testsrc2` libx264 clip, and a 10-bit libx265 one if the encoder exists); `cd server && pytest -q` (session.yaml generation incl. swap and boxes; job flow against a stub HTTP server with `FAKE_PIPELINE=1` and a synthetic clip).
- End to end (orchestrator): `wrangler dev` + `python -m tankclip.worker --once` with `FAKE_PIPELINE=1` on a 90 s `testsrc2` H.264 file uploaded through the web page with Playwright → clips appear and play; screenshots at 375px and 1280px.

## Part B screens (React + TS + Vite, hash routes, no UI kit)

```
#/                         #/e/<id>
┌─────────────────────┐    ┌─────────────────────┐
│ Tank Clips          │    │ ← Episode title     │
│ [ Upload a video ]  │    │ Rendering clips…    │  (stage text, spinner; or error card)
│ ▓▓▓▓▓░░░ 62% 1.2/2GB│    │ ┌─────────────────┐ │
│ Keep Safari open…   │    │ │  <video 9:16>   │ │
│ Episodes            │    │ │ Title           │ │
│ • Ep title  Ready ›│    │ │ Hook            │ │
│ • Ep 2  Transcribing│    │ │ [Copy caption]  │ │
└─────────────────────┘    │ │ [Save / Share]  │ │
                           │ │ [✓ Keep][✕ Skip]│ │
                           │ └─────────────────┘ │
                           │ Wrong person on     │
                           │ screen? Swap speakers│
                           └─────────────────────┘
```

- Upload: `<input type=file accept="video/*">`; 3 parts in flight, 5 retries each with backoff; Wake Lock while uploading; progress in % and GB; on failure "Upload paused — pick the same video to resume" (localStorage `tt-upload` = {id, name, size, lastModified}; re-picking a match calls `GET parts` and sends only missing ones).
- List polls every 10 s while any episode is uploading/queued/processing. Status words: Uploading, Waiting, Downloading, Checking video, Transcribing, Picking clips, Rendering clips, Saving clips, Ready (n clips), Failed.
- Video: `controls playsinline preload="metadata"`, 9:16 box, max 420px wide on desktop. Save/Share: fetch blob → `navigator.share({files: [new File([blob], "<title>.mp4", {type: "video/mp4"})]})` when `canShare`, else a download link.
- Dark theme (#111 bg, #1a1a1a surface, #f0f0f0 text, accent #CC0000), system font, phone first, accessible labels, focus rings.

## Edge cases

| Case | Behaviour |
| --- | --- |
| Network drops mid-upload | Part retries; after 5 fails the upload pauses; re-pick resumes |
| Page reloaded mid-upload | Same as above (localStorage) |
| HEVC / HDR / > 10 min file | Uploads, then fails at `checking` with the message naming the iPhone settings |
| OptiPlex off | Episode stays `Waiting`; picked up when it comes back |
| Worker crashes mid-job | Reclaimed after 2 h (`claimed_at`) |
| One voice detected | podclip default speaker; clips still render |
| LLM returns 0 usable clips | `fail`: "No clips found in this video" |
| Swap speakers | Re-plan + re-render only; old clip rows replaced |

## Results (2026-12-10)

- Tests: pipeline 19, server 7, web 5, worker 4, all passing; worker typecheck clean.
- End to end locally: `wrangler dev` + the web page at 375px (Playwright) uploaded a 90 s 1080p `testsrc2` H.264 file (67 MB, 2 parts) → `python -m tankclip.worker --once` with `FAKE_PIPELINE=1` → 2 clips, 1080×1920 H.264 + AAC, played in the page (range requests, 206), Keep saved, Swap speakers requeued.
- As built, differs from above: `PART_SIZE` env override (tests use 5 MiB); `compatibility_date` 2026-08-01 (local workerd limit); back link "← All videos"; Swap only shows once an episode has clips; a caption equal to the hook isn't shown twice; the server checks downloaded bytes against `size_bytes` and sends a `User-Agent`.
- Not checked: real WhisperX and Claude selection (need `HF_TOKEN`, `ANTHROPIC_API_KEY` on the OptiPlex), the server Docker build, the Access JWT path against a real team, upload of a multi-GB file from iPhone Safari, Save/Share on iOS, deploy.
