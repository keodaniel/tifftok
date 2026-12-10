# 03 · Clip editor

Status: built and checked locally end to end (2026-12-10). From docs/spec.md, Review and export: "Clip editor (0.5 s nudges snapping to word edges, subtitle fixes, layout, re-render). Re-render < 1 min for a 60 s clip; subtitle fixes keep trims and layout." Builds on tasks 01 and 02.

## What Tiff can do

On a clip card, **Edit** opens `#/e/<episodeId>/c/<clipId>`:

```
┌───────────────────────────┐
│ ← Back to clips           │
│ [ video 9:16, current ]   │  "Re-rendering… (about a minute)" overlay while queued/rendering
│ START  0:13.2  [−0.5][+0.5]│
│  “So the thing about PRs…”│  first words of the clip
│ END    0:41.8  [−0.5][+0.5]│
│  “…and that's the point.” │  last words
│ Length 28.6 s             │
│ LAYOUT [Active|Split|Wide]│
│ ON-SCREEN TITLE [_______] │
│ SUBTITLES                 │
│  So the thing about PRs is│  every word a button; tap → edit sheet:
│  you [chase] them every…  │  text field, Save · Hide word · Undo edit
│ INSTAGRAM CAPTION         │
│  [textarea]   Saved ✓     │  saves on blur, no re-render
│ [  Save and re-render  ]  │  enabled when start/end/layout/title/subtitles changed
└───────────────────────────┘
```

- Nudges move by 0.5 s then snap: start → the nearest word **start** to the target, end → the nearest word **end**; a nudge always moves at least one word (if the snapped value equals the current one, take the next word in that direction). Limits: 0 ≤ start, end ≤ episode duration (last word end), length 5–120 s (buttons disable at the limits).
- Edited words show underlined in the accent colour; hidden words show struck through. Edits are per clip.
- Leaving with unsaved render changes asks "Discard changes?" (confirm()).

## Data

D1 `worker/migrations/0003_clip_edits.sql`:

```sql
ALTER TABLE clips ADD COLUMN subtitle_overrides TEXT NOT NULL DEFAULT '{}';  -- JSON {"<word index>": "text"}; "" hides the word
ALTER TABLE clips ADD COLUMN render_status TEXT;          -- null | queued | rendering | failed
ALTER TABLE clips ADD COLUMN render_error TEXT;
ALTER TABLE clips ADD COLUMN version INTEGER NOT NULL DEFAULT 1;
ALTER TABLE clips ADD COLUMN render_claimed_at TEXT;
```

Word index = position in the episode's `transcript.json` `words` list (stable: the transcript is never regenerated for an episode).

R2 `episodes/<id>/transcript.json`: `{"words": [[start, end, "text", "SPEAKER_00" | null], ...]}` (compact arrays), uploaded by the server before `done`.

`work/clips.json` clip (task 02 shape) gains optional `subtitle_overrides` (object, same meaning). Hook = on-screen title.

## API changes (worker)

User routes:

| Method + path | Body → reply |
| --- | --- |
| `GET /api/episodes/:id` | clips also carry `subtitle_overrides` (parsed object), `render_status`, `render_error`, `version` |
| `GET /api/episodes/:id/transcript` | the R2 JSON as is (404 `{error}` when missing) |
| `PATCH /api/clips/:id` | any of `{start_s, end_s, layout, hook, caption, subtitle_overrides}` → the updated clip. Validates: numbers finite, 0 ≤ start < end, length 5–120 s; layout in the three; hook ≤ 120 chars; caption ≤ 2200; overrides object of index-string → string ≤ 60 chars, ≤ 2000 entries. 409 while `render_status` is queued/rendering or the episode isn't `ready` |
| `POST /api/clips/:id/render` | → `{render_status: "queued"}`; sets queued, clears render_error. 409 while queued/rendering or episode not ready |
| `GET /api/clips/:id/video?v=<version>` | unchanged (query ignored; the web app adds it to bust caches) |

Worker routes:

| Method + path | Body → reply |
| --- | --- |
| `POST /api/worker/claim` | episodes first (unchanged reply `{episode}`); else the oldest clip with `render_status='queued'` or `'rendering'` with `render_claimed_at` > 30 min old, whose episode is `ready` → `{clip: {id, episode_id, key, start, end, layout, hook, subtitle_overrides, episode: {id, title, size_bytes, swap_speakers}}}`; sets `rendering` + `render_claimed_at` |
| `PUT /api/worker/episodes/:id/transcript` | JSON body ≤ 20 MB → `{ok: true}` |
| `POST /api/worker/clips/:id/rendered` | → `{version}`: requires the clip's video to exist in R2 (re-uploaded with the existing clip PUT to the same key); version + 1, render_status null, error null |
| `POST /api/worker/clips/:id/fail` | `{error}` → `{ok: true}`; render_status `failed`, render_error (≤ 2000) |
| `POST /api/worker/episodes/:id/done` | now **upserts by key**: existing rows keep `id`, `decision`, `subtitle_overrides`, `version` (+1 so players reload) and take the new times/fields; rows whose key isn't in the payload are deleted; new keys are inserted. Payload clips may carry `subtitle_overrides` |

## Server (OptiPlex)

- After `uploading` clips in an episode job: PUT the transcript (compact form) before `done`. `done` includes each clip's `subtitle_overrides` from clips.json (default `{}`).
- Clip job (`claim` returned `{clip}`): ensure `DATA_DIR/<episode>/source.mp4` (download if missing, as in episode jobs) and `work/transcript.json` (if missing → fail "Transcript missing: re-run the episode"); write `session.yaml` again (swap from `clip.episode.swap_speakers`); update the entry for `key` in `work/clips.json` (`start`, `end`, `layout`, `hook`, `subtitle_overrides`; keep other fields) so a later swap keeps the edits; run `podclip plan --force --clip <key>` and `podclip render --clip <key>`; PUT the video to the same key; POST `rendered`. Any failure → `POST /api/worker/clips/:id/fail`. FAKE_PIPELINE changes nothing here (no transcribe/select in clip jobs).

## Pipeline

- `captions.build(words, cs, ce, c, width, height, overrides=None)`: before building, word `i` takes `overrides[str(i)]` as its text; `""` drops the word. Indices are into the full `words` list passed in (cli passes the full raw transcript). Pure; tested.
- `cli._write_ass` passes `c.get("subtitle_overrides")`. `_clips` defaults it to `{}`.

## Parts and file ownership

| Part | Owns |
| --- | --- |
| A · worker | `worker/**` |
| B · web | `web/**` |
| C · server + pipeline | `server/**`, `pipeline/podclip/captions.py`, `pipeline/podclip/cli.py`, `pipeline/tests/test_overrides.py` (new) |

## Checks

- A: `npm test` covers PATCH validation + 409s, render queue → claim returns `{clip}` only when no episode is queued → rendered bumps version → fail; transcript PUT/GET; done upsert keeps id/decision/overrides and deletes missing keys. `npm run typecheck`.
- B: `npm test` (unit tests for the pure snapping/nudge helper and override application), `npm run build`; screenshots of the editor at 375px (mocked API incl. transcript), one with a word edit sheet open, one in the re-rendering state; look at them.
- C: `pipeline pytest -q`, `server pytest -q` (stub-server clip job: transcript present → plan+render+PUT+rendered; transcript missing → clip fail; episode job uploads the transcript before done).
- Orchestrator end to end: wrangler dev + FAKE_PIPELINE episode → edit a clip in the page (nudge start, change layout, hide a word, edit the title) → Save and re-render → `python -m tankclip.worker --once` → the clip plays the new version (length changed, layout changed, word gone).

## Edge cases

| Case | Behaviour |
| --- | --- |
| Edit while the episode is processing (swap) | Edit button hidden; PATCH/render 409 |
| Swap after edits | Server re-renders from clips.json, which holds the edits; done upsert keeps decisions |
| Render fails | Card and editor show "Re-render failed: <error>" with Try again (POST render) |
| Transcript not uploaded (episodes processed before this task) | Editor shows trims as times only, subtitles section says "Not available for this video"; layout/title still work |
| Two tabs edit the same clip | Last PATCH wins (acceptable for one user) |

## Results (2026-12-10)

- Tests: pipeline 45, server 11, worker 6 (+ typecheck), web 12 (+ build).
- End to end locally (wrangler dev, fake transcript): in the page at 375px, Edit → start +0.5 ×4 (12.5 → 14.5 s), layout Wide, title "Edited title", one word hidden → Save and re-render → `tankclip.worker --once` ran the clip job → version 2, 18.0 s, wide, new title, the hidden word missing from the burned subtitles.
- As built: PATCH only stores; rendering is an explicit POST. Editor picks words by midpoint inside start/end; speaker changes show as S1/S2 tags; Back and page unload warn on unsaved render changes; a clip key missing from clips.json is appended by the server; `done` clears pending re-renders.
- Not checked: real footage; polling across a long render on a phone; the no-transcript fallback in a browser.
