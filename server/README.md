# Clip worker (OptiPlex)

Polls the clips Worker for uploaded episodes, runs the podclip pipeline (check, WhisperX, Claude picks clips, render) and uploads the clips. It only makes outbound connections; nothing is exposed.

## Setup on the OptiPlex

1. Install Docker and the Compose plugin (https://docs.docker.com/engine/install/).
2. `cd server && cp .env.example .env`, then fill in:
   - `API_URL` and `WORKER_TOKEN` (the same value as the Worker's `WORKER_TOKEN` secret);
   - `CF_ACCESS_CLIENT_ID` / `CF_ACCESS_CLIENT_SECRET` if the site is behind Cloudflare Access (a service token the policy allows);
   - `HF_TOKEN` (Hugging Face) and `ANTHROPIC_API_KEY`.
3. On Hugging Face, while logged in as the token's owner, accept the terms of `pyannote/speaker-diarization-community-1` (current WhisperX), `pyannote/speaker-diarization-3.1` and `pyannote/segmentation-3.0` (older WhisperX). Without this, transcription fails with a 401/403.
4. `docker compose up -d --build` (the first build is long: it installs PyTorch and WhisperX; the first job also downloads the models).
5. `docker compose logs -f` to watch jobs. Each stage is logged as `[episode-id] stage: ...`.

Episodes are kept in `./data/<episode-id>/` (source, `work/` transcript and clip choices, `out/` clips). A retried job skips stages whose files exist.

## Speaker setup flow

Planning and rendering wait for a confirmed framing, so an episode runs in two phases.

1. **Phase 1** (no confirmation needed): download, check, `podclip setup` (finds both hosts' faces, renders preview stills with the real renderer), upload the stills and `setup.json` (`PUT /api/worker/episodes/:id/setup`), transcribe, `podclip voices` (matches each voice to a host by mouth movement, writes a 5 s sample per voice), upload the samples, select clips. The user checks the framing in the web app while this runs.
2. **Phase 2**: the worker reads the setup fresh from the API. If it is not `confirmed`, the episode goes to `waiting_setup` and the job is released (no failure); when the user confirms, the API queues it again and the second claim skips every finished stage (files in `work/`, and setup/voices already on the API) and goes straight to plan, render, upload. If confirmed, the worker writes `work/setup.json` from the API setup (status `confirmed`, voices exchanged when Swap speakers is on) so the confirmed boxes and voices win over `BOX_LEFT` / `BOX_RIGHT` and the diarization order. Single-clip re-renders write it the same way.

Script review (task 11, on unless `SCRIPT_REVIEW=0`): the AI step after voices is `scripting`, not `select`. A claim without an approved script runs `podclip script` (or `podclip script --feedback <text>` when the claim carries `script_feedback` and `work/script.json` exists), uploads `work/script.json` with `PUT /api/worker/episodes/:id/script` (body = the script), reports stage `waiting_review` and returns; the setup gate and rendering wait. When the reviewer approves, the API re-queues the episode with `script` (status `approved`) in the claim: the worker writes it to `work/script.json` (only if changed), runs `podclip script --clips` (writes `work/clips.json` from the `make` Reels; Reel id = clip key), then continues to the setup gate and rendering as before. `SCRIPT_REVIEW=0` keeps the old `select` flow. "Make this Reel" clip jobs reuse the clip re-render path; a key not yet in `clips.json` takes title, hook, caption and score from the script's Reel. The edit claim also carries the approved `script`, written to `work/script.json` before `tighten` (which turns cut tangents into cuts).

Reprocess (task 08): a claim may carry `reprocess` (`render` | `clips` | `full`). The worker resets its files first (`clips` deletes `work/clips.json` and `work/script.json` (a new script is written and reviewed), `full` deletes `work/`; `source.mp4` stays), acks with `POST /api/worker/episodes/:id/reprocessed`, and sends `done` with `replace: true` for `clips`/`full`. That intent is kept in `<episode dir>/replace_clips` so it survives the setup wait after a `full` reset (the re-claim has no `reprocess`); the file is removed after a successful `done`.

Setup statuses: `none` (phase 1 has not reached setup), `proposed` (hosts found, waiting for the user), `needs_review` (older `needs_*` values are read the same) (fewer than two hosts found, or voice confidence below `VOICE_MIN`; the screen asks the user), `confirmed`. A setup whose boxes are within 5% of frame width of the last confirmed episode's confirms itself (`source: previous`). Swap speakers on a finished episode re-queues it and phase 2 re-applies the swap.

Adjust (dragging a box in the app) queues a preview-only job: the worker writes `work/setup.json` with the moved boxes, runs `podclip preview`, uploads the new stills and puts the setup back. There is one worker, so during a long transcription the new stills wait until phase 1 ends.

Settings:

- `PODCLIP_YUNET`: path to the YuNet face model (`face_detection_yunet_2023mar.onnx`). The Docker image downloads it (sha256-checked) to `/opt/models/` and sets this; outside Docker, put it there or in `~/.cache/podclip/`. Without the model podclip falls back to OpenCV's Haar cascades, which are less reliable.
- `VOICE_MIN` (default `0.6`): voice-matching confidence below this sets `needs_review` (older `needs_*` values are read the same) and the user picks who is who from the audio samples.
- With `FAKE_PIPELINE=1` the script is faked too (2 tangents, up to 6 Reels, 3 chapters; feedback is appended; the edit gets a `tangent` cut per cut tangent), and the setup is faked: hosts from `BOX_LEFT` / `BOX_RIGHT` (previews are rendered for real), voices `SPEAKER_00` left / `SPEAKER_01` right with confidence 0.9 (`FAKE_VOICE_CONFIDENCE` overrides it).

## Clip re-render jobs

Besides episodes, the worker also claims clip jobs: the user edits a clip in the web app (start/end, layout, on-screen title, subtitle fixes) and the Worker queues a re-render. The job reuses `data/<episode-id>/` (re-downloading `source.mp4` if it is gone), rewrites `session.yaml`, saves the edits into that clip's entry in `work/clips.json` (so a later "Swap speakers" keeps them), runs `podclip plan --force --clip <key>` + `podclip render --clip <key>`, uploads the video to the same key and reports it rendered. It needs `work/transcript.json` from the earlier episode run; if that is missing the clip fails with "Transcript missing: re-run the episode". After every clip video upload (episode jobs and re-renders) the worker makes a 540x960 JPEG poster (`out/<key>.jpg`, frame at 1 s) and uploads it to `PUT /api/worker/episodes/:id/clips/:key/poster`; a poster failure only logs a warning. Episode jobs upload the transcript (`PUT /api/worker/episodes/:id/transcript`) so the editor can show subtitles.

## Full episode edit jobs

A claim may also be `{"edit": {id, title, size_bytes, swap_speakers, profile, restored, generation, setup}}` (task 07). It works in the same `data/<episode-id>/` (re-downloading `source.mp4` and transcribing only if missing), writes `session.yaml` with `edit: {profile}`, writes `work/setup.json` from the claim's setup when the local one is not confirmed, and writes `work/edit_overrides.json` from `restored` only when its content changed. Stages reported to `POST /api/worker/episodes/:id/edit/stage`: `downloading`, `transcribing` (only if needed), `cutting` (`podclip levels` if missing, then `tighten --profile`), `rendering` (`episode-plan` + `episode-render`), `writing` (`summarize`), `uploading`. Upload: `POST .../edit/upload` (multipart, 50 MiB parts via `PUT .../edit/upload/<n>?uploadId=`, then `POST .../edit/upload/complete`), `PUT .../edit/srt`, then `POST .../edit/done {meta, edit}` with `meta` = `out/episode.json` and `edit` = `work/edit.json` without `keep`. Failures go to `POST .../edit/fail {error}`. With `FAKE_PIPELINE=1` the edit is synthetic (pause and filler cuts, `restored` honoured), `episode.mp4` is a 10 s 1920x1080 test video, with a small srt and episode.json.

## Tuning

- **Who is on screen:** `BOX_LEFT` / `BOX_RIGHT` are `x,y,width,height` as fractions of the frame. If a crop cuts off a head, move or widen the box, then re-run (session.yaml is rewritten on each job). The speaker setup screen normally finds the boxes itself (they override these), so these are the fallback when no faces are found. "Swap speakers" in the web app remains as a fallback.
- **Clips:** `CLIP_COUNT`, `CLIP_MIN`, `CLIP_MAX`. **Speed vs accuracy:** `WHISPER_MODEL` (`small`, `medium`, `large-v3`).
- **Dry run:** `FAKE_PIPELINE=1` skips WhisperX and Claude (invented transcript, 20 s clips cycling the three layouts) but renders for real. Set it back to 0 afterwards.
- **Branding:** clips have no logo unless `BRAND_LOGO` names one. A sample mark is at `server/brand/logo.png` (made by `make_logo.py`); compose mounts `./brand` read-only at `/brand`, so `BRAND_LOGO=/brand/logo.png` turns it on. Captions and the hook title use the show's look (see below), or by default Anton, white with a yellow highlight. In `.env` set `BRAND_LOGO_CORNER` (`tl|tr|bl|br`), `BRAND_HOOK` (1 = show each clip's hook as a title over the first seconds, 0 = off) and `BRAND_END_TEXT` (text over the last seconds, e.g. "Follow us for more"). They become the `brand:` section of session.yaml on each job. A path that doesn't exist makes the render fail naming it.

## Without Docker

```bash
pip install ./pipeline ./server        # from the repo root; add whisperx for real transcription
python -m clipworker.worker --once       # process one job and exit
```

## Tests

```bash
pip install -e './pipeline[dev]' -e './server[dev]'
cd server && pytest -q
```

## Shows

When a job carries a `show` (the API sends the full show of the episode, also inside clip jobs), `session_config` maps it into session.yaml: `captions` (font, color, highlight, uppercase from `brand.caption_*`), `brand` (hook_title, hook_font, hook_color, hook_box, end_text; the logo still comes from `BRAND_LOGO`, and `BRAND_HOOK` / `BRAND_END_TEXT` apply only where the show leaves them unset), `selection` (count, min_len, max_len from `clips`, falling back to `CLIP_*`), `transcription.max_speakers` (number of hosts, at least 2) and a `show:` section for the prompts. A job without a show gets exactly the env-only config.
