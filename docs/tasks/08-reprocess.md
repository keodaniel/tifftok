# 08 · Reprocess an uploaded episode

Status: built (2026-12-13). Builds on task 06 (speaker setup).

## Goal

After a pipeline change, run an episode that is already uploaded through the pipeline again, from the episode page, without uploading the video again and without touching D1 by hand. Three depths, because transcription is the slow part (20–40 min on the OptiPlex):

| Mode | Keeps | Redoes | Clips afterwards |
| --- | --- | --- | --- |
| `render` (Re-render) | transcript, speaker setup, clip picks and Tiff's clip edits | plan + render | Same clips; approvals and edits kept |
| `clips` (Pick new clips) | transcript, speaker setup | selection, plan, render | New set replaces the old one |
| `full` (Start over) | the uploaded video | setup (faces), transcription, voices, selection, render | New set replaces the old one |

`full` resets the speaker setup, so the episode re-enters the task 06 two-phase flow: a setup that matches the last confirmed episode confirms itself, otherwise Tiff checks the framing again and rendering waits for her.

**Old clips stay visible (read-only) until the new ones are ready**, then are replaced in one step when the worker calls `done`. Until then nothing about them changes: new videos go to a new R2 prefix, so an old clip never plays a new video.

## Data

Migration `0006_reprocess.sql`:

```sql
ALTER TABLE episodes ADD COLUMN reprocess TEXT;                        -- render | clips | full, until the worker has reset its files
ALTER TABLE episodes ADD COLUMN generation INTEGER NOT NULL DEFAULT 0; -- +1 per reprocess; names the R2 prefix for clip videos
```

Clip video key: `episodes/{id}/clips/{key}.mp4` for generation 0 (unchanged), `episodes/{id}/clips/g{n}/{key}.mp4` after.

## API

- `POST /api/episodes/:id/reprocess` `{mode}` (user). 409 while `uploading`, `processing` (not stale) or `queued`. Sets `status='queued'`, `stage/error/claimed_at=NULL`, `reprocess=mode`, `generation+1`; clears queued/failed clip renders. `full` also resets setup (`setup_json/setup_source=NULL`, `setup_status='none'`, `swap_speakers=0`, `setup_preview_pending=0`) and deletes the R2 setup files. Returns `{status:'queued', mode}`.
- Claim returns `reprocess` with the episode.
- `POST /api/worker/episodes/:id/reprocessed` (worker): the worker has reset its local files; sets `reprocess=NULL`. Idempotent.
- `PUT /api/worker/episodes/:id/clips/:key` writes under the current generation.
- `POST /api/worker/episodes/:id/done` `{clips, replace?}`: `replace: true` deletes every old clip row (new ids, decisions reset) instead of upserting by key. Either way, R2 videos no longer referenced by a row are deleted afterwards (best effort).

## Worker (`server/tankclip/worker.py`)

At the start of `process()`, if `ep["reprocess"]`: `reset_work(work, mode)` (pure-ish, tested), then `api.reprocessed(eid)`. A crash before the ack repeats the reset on the next claim, which is harmless.

- `render`: nothing extra (plans/ and out/ are always rebuilt).
- `clips`: delete `work/clips.json`.
- `full`: delete the whole `work/` dir (source.mp4 stays).

`done` is sent with `replace: true` when the mode was `clips` or `full`.

## Web

Episode page: a **Run again** card when the episode is `ready` or `failed`, with the three modes, a one-line cost for each and a warning on the two that replace clips. While reprocessing with old clips present: "Showing the previous clips until the new ones are ready."

## Acceptance checks

- `cd worker && npx vitest run`: reprocess route (each mode, 409s), claim carries `reprocess`, ack clears it, generation key, `done` with `replace`, old R2 video deleted only after `done`, `full` resets setup and claim then reports `setup_status: 'none'`.
- `cd server && pytest -q`: `reset_work` per mode; a fake-pipeline `run_once` with `reprocess: 'clips'` reselects and acks, `full` re-transcribes.
- `cd web && npx vitest run && npx tsc --noEmit`.

## Subtasks

A (Worker API + migration + tests), B (server worker + tests), C (web). B and C only depend on the API shape above, so all three run in parallel.
