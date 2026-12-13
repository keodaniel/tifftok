# Task 10: Pro UI, phase 2 (posters, rename and delete, host names, trim by tapping words)

Follows task 09 (`docs/tasks/09-pro-ui.md`); same bar: it should feel like Descript / Opus Clip / Riverside on a phone. Backlog items 5, 10, 11, 13 (`docs/backlog.md`). Needs D1 migration **0008** on remote D1 before the Worker deploy.

## API contract (fixed; every subtask codes against this)

### D1 migration `worker/migrations/0008_pro_ui.sql`
- `ALTER TABLE clips ADD COLUMN has_poster INTEGER NOT NULL DEFAULT 0;`
- `CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);` with `INSERT INTO settings VALUES ('hosts', '{"left":"Wes","right":"Tiff"}');`

### Posters
- Worker route (worker token): `PUT /api/worker/episodes/:id/clips/:key/poster`, body `image/jpeg` (≤ 2 MB). Stored in R2 at the clip's `video_key` with `.mp4` replaced by `.jpg`; sets `has_poster=1`. 404 if the clip doesn't exist. Uploading a clip's video (`PUT /api/worker/episodes/:id/clips/:key`) sets `has_poster=0` (the poster is re-sent right after).
- Public: `GET /api/clips/:id/poster` serves it (`Cache-Control: private, max-age=31536000, immutable`; the app adds `?v=<version>`). 404 when `has_poster=0`.
- `Clip` JSON gains `has_poster: boolean`.
- Server: after each clip render (episode jobs and single-clip re-renders), make a 540×960 JPEG of the frame at 1.0 s (or the middle if the clip is shorter than 2 s), and upload it after the video. A poster failure logs a warning and never fails the job.

### Rename and delete
- `PATCH /api/episodes/:id` `{ title: string }` (trimmed, 1–120 chars, else 400) → `{ episode }`.
- `DELETE /api/episodes/:id` → `{ ok: true }`. 409 `"Episode is being processed. Try again when it's done."` while `status='processing'` or `edit_status='processing'` or any clip `render_status='rendering'`. Otherwise: abort the open multipart upload(s) (`upload_id`, `edit_upload_id`), delete every R2 object under `episodes/<id>/`, delete `upload_parts` and `clips` rows, then the episode row. Idempotent: 404 for an unknown id.

### Settings
- `GET /api/settings` → `{ hosts: { left: string; right: string } }` (defaults `Wes` / `Tiff` if the row is missing or bad).
- `PUT /api/settings` `{ hosts: { left, right } }` (each trimmed, 1–30 chars) → same shape.

## Subtasks (parallel; each owns only its files)
**W. Worker** — owns `worker/src/index.ts`, `worker/migrations/0008_pro_ui.sql`, `worker/test/*`. Everything in the contract above, with tests (rename validation, delete happy path + 409 + R2 objects gone, settings defaults + validation, poster put/get + reset on video upload, `has_poster` in clip JSON). Accept: `cd worker && npm test && npm run typecheck`.

**S. OptiPlex posters** — owns `server/tankclip/*`, `server/tests/*`, and a `poster()` helper in `pipeline/podclip/render.py` (ffmpeg stays in render.py) + its test. Accept: `cd pipeline && pytest -q`, `cd server && pytest -q`, and a FAKE_PIPELINE run uploads posters.

**E. Editor + host names** — owns `web/src/components/ClipEditor.tsx`, `web/src/editor.ts` (+test), `web/src/hosts.ts` (+test, new), `web/src/components/SettingsPage.tsx` (new, route `#/settings`), `web/src/components/SetupPage.tsx`, `web/src/setup.ts` (+test), `web/src/fullEpisode.ts` `speakerLabel` only, `web/src/components/FullEpisodeTab.tsx` (speaker labels only), `web/src/styles/editor.css`, `web/src/styles/settings.css`.
- Trim by tapping words (Descript-style): the word sheet gets **Start here** / **End here** (snaps the draft start/end to that word; End here only after the start, Start here only before the end; keeps 5–180 s). Words outside the clip are visible: show ~2 sentences before and after the clip, dimmed, and tapping one offers "Start here" / "End here" to extend. Keep ±0.5 nudges as fine-tune.
- Host names: `useHosts()` (fetch settings once, module cache) and `hostNameFor(label, voices, swap, hosts)` → "Wes" / "Tiff" / fallback "Speaker 1". Used for the editor's speaker tags, the full-episode transcript labels and the setup page ("Left host" → "Wes", voice question "Who is Voice 1? Wes / Tiff").
- Settings page: host names (left / right, with a tiny "as seen on camera" hint), push notifications card moved here from Home is NOT in scope (leave Home). Link from the library header (gear icon).

**L. Library + project** — owns `web/src/components/EpisodePage.tsx`, `ProjectMenu.tsx`, `ProjectTabs.tsx`, `ClipGrid.tsx`, `ClipViewer.tsx`, `EpisodeList.tsx`, `Home.tsx`, `web/src/project.ts` (+test), `web/src/styles/project.css`, `library.css`, `viewer.css`.
- Posters: grid tiles and the viewer use `clipPosterUrl(id, version)` when `has_poster`, else today's `#t=1` video. Library rows get a small 9:16 thumbnail (first clip's poster) when there is one.
- Rename: tap the title on the project page (or "Rename" in ⋯) → inline field, Enter/blur saves, Escape cancels.
- Delete: "Delete episode" (red) in ⋯ → confirm sheet naming what goes (video, clips, full episode); on success go to `#/`. Show the 409 message as is.
- Stalled uploads: an `uploading` episode older than 24 h that isn't the upload in progress shows "Upload stopped" with a Delete action in its row (swipe not needed; a trailing "⋯" button).
- Accept: `cd web && npx tsc --noEmit && npm test && npm run build`.

The lead adds the `api.ts` functions and the `#/settings` route before the subtasks start, and owns `api.ts`, `App.tsx`, `styles.css`.

## Acceptance (lead)
All four suites green; local run (wrangler dev + FAKE_PIPELINE) shows posters in the grid, rename, delete, host names in editor/setup/transcript, trim-by-word; iPhone-size screenshots in the PR; migration 0008 called out in the PR.

## Notes after building (2026-12-13)
- Clip length stays 5–120 s (the Worker already caps clips at 120 s), not 180.
- The poster route stores the poster next to the video key of the episode's *current* generation and needs only that video in R2, not a clip row: on a first run or a reprocess the OptiPlex sends video, poster, then `done`, and `done` sets `has_poster` from R2. Test: "posters sent before done".
- The full-episode transcript also shows cuts of kind `tangent` (off-topic stretches from task 11's script) as one collapsed block with Keep / Cut.
