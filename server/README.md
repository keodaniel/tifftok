# Tank Clips server (OptiPlex)

Polls the Tank Clips Worker for uploaded episodes, runs the podclip pipeline (check, WhisperX, Claude picks clips, render) and uploads the clips. It only makes outbound connections; nothing is exposed.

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

## Clip re-render jobs

Besides episodes, the worker also claims clip jobs: Tiff edits a clip in the web app (start/end, layout, on-screen title, subtitle fixes) and the Worker queues a re-render. The job reuses `data/<episode-id>/` (re-downloading `source.mp4` if it is gone), rewrites `session.yaml`, saves the edits into that clip's entry in `work/clips.json` (so a later "Swap speakers" keeps them), runs `podclip plan --force --clip <key>` + `podclip render --clip <key>`, uploads the video to the same key and reports it rendered. It needs `work/transcript.json` from the earlier episode run; if that is missing the clip fails with "Transcript missing: re-run the episode". Episode jobs upload the transcript (`PUT /api/worker/episodes/:id/transcript`) so the editor can show subtitles.

## Tuning

- **Who is on screen:** `BOX_LEFT` / `BOX_RIGHT` are `x,y,width,height` as fractions of the frame. If a crop cuts off a head, move or widen the box, then re-run (session.yaml is rewritten on each job). Use "Swap speakers" in the web app when the wrong person is shown.
- **Clips:** `CLIP_COUNT`, `CLIP_MIN`, `CLIP_MAX`. **Speed vs accuracy:** `WHISPER_MODEL` (`small`, `medium`, `large-v3`).
- **Dry run:** `FAKE_PIPELINE=1` skips WhisperX and Claude (invented transcript, 20 s clips cycling the three layouts) but renders for real. Set it back to 0 afterwards.
- **Branding:** put your logo (transparent PNG) at `server/brand/logo.png`; compose mounts `./brand` read-only at `/brand`. In `.env` set `BRAND_LOGO=/brand/logo.png`, `BRAND_LOGO_CORNER` (`tl|tr|bl|br`), `BRAND_HOOK` (1 = show each clip's hook as a title over the first seconds, 0 = off) and `BRAND_END_TEXT` (text over the last seconds, e.g. "Follow @tanktiff for more"). They become the `brand:` section of session.yaml on each job. Leave `BRAND_LOGO` empty for no logo; a path that doesn't exist makes the render fail naming it.

## Without Docker

```bash
pip install ./pipeline ./server        # from the repo root; add whisperx for real transcription
python -m tankclip.worker --once       # process one job and exit
```

## Tests

```bash
pip install -e './pipeline[dev]' -e './server[dev]'
cd server && pytest -q
```
