# Task 19: keep the app in step with R2 when files are deleted outside it

DK deleted R2 objects by hand in the Cloudflare dashboard (2026-12-14) and expects the app to catch up on its own: no broken players, thumbnails or jobs that can never run.

## Rules (`worker/src/reconcile.ts`, pure `planReconcile`)
Per episode, given every R2 key under `episodes/<id>/`:

| What is gone | What happens |
|---|---|
| Every file of the episode | Episode, its clips and upload parts are removed from D1. |
| A finished (or failed) clip's video | That clip is removed. Queued or rendering clips are left alone (no file yet). |
| A clip's poster | `has_poster=0`, so the app shows its placeholder, not a broken image. |
| The full-episode video (`edit/<gen>/episode.mp4`) while `edit_status='ready'` | `edit_status='none'`: the app offers to make it again (if the source is still there). |
| The source, with clips or a full episode still there | Episode stays; API returns `source_missing: true`. Work that needs the source is refused with 409 `SOURCE_GONE`; pending work (`queued`, `processing`, `waiting_setup`, `waiting_review`) is marked `failed` with that message. |
| The source, with nothing left to watch | Episode removed (leftover files such as the transcript are deleted too). Audio episodes count as watchable while `bundle.json` and clip rows remain, since the phone renders them. |

Never touched: episodes in `uploading` (a multipart upload has no listed object yet).
All D1 writes are guarded (`video_key`, `edit_generation`, `status`) so a worker finishing at the same moment wins.

## When it runs
- **Cron** every 15 minutes (`triggers.crons` in `wrangler.jsonc`): whole bucket.
- **GET /api/episodes**: whole bucket (up to 10 list pages), reused for 30 s per isolate.
- **GET /api/episodes/:id**: that episode, reused for 10 s.
- **A 404 on a clip video, poster or full-episode video**: that episode, in the background.
- **Worker claim**: a claimed job whose source is gone is failed with `SOURCE_GONE` and the next job is handed out, so the OptiPlex never gets it.

## API changes
- `source_missing: boolean` on each episode in `GET /api/episodes` and on `episode` in `GET /api/episodes/:id`.
- 409 `{ error: SOURCE_GONE }` from reprocess, swap, edit (make full episode) and clip render when the source is gone.
- No migration.

## Apps
- **Web** (`EpisodePage`, `ProjectMenu`, `api.ts`): a calm notice when `source_missing` ("Original recording deleted. Your finished clips are kept; making new clips or the full episode needs the original."), and Run again / swap / make full episode / re-render hidden or disabled with that reason. Removed episodes and clips simply disappear on the next load.
- **iPhone** (`Models.swift`, `EpisodeView.swift`): decode `source_missing` (optional, default false), the same notice, the same actions disabled. A 404 on the episode already returns to the list.

## Acceptance
- `cd worker && npm test && npm run typecheck` (tests in `test/reconcile.test.ts`).
- `cd web && npm test && npm run build`.
- iOS: `swift build` of TiffTokCore where available; the app builds on the GitHub macOS runner.

## Deploy
No migration. Deploy the Worker from a clean `develop` worktree; the cron trigger is part of `wrangler.jsonc`. The first page load (or cron run) after deploy applies the changes to the files DK already deleted.
