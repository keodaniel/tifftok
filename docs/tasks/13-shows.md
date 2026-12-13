# 13 · Shows: a general podcast editor

Status: built (2026-12-13), PR open, not deployed. Branch `claude/project-thread-b3emrb`, PR into `develop`. Migration `0011_shows.sql` (0010 is task 12's).

## Goal (DK, 2026-12-13)
"This is not tank specific, make it a general podcast editor and abstract away from Tiff specifically. Keep our tank specific portions modular."

So the product knows nothing about P2P, Tiff, Wes or tanktiff. Everything that was specific to them moves into a **show**: one record per podcast that holds its hosts, its look, how the AI edits it, and its clip defaults. P2P becomes one show, imported from `shows/p2p.json`. Deployment details (domain, Cloudflare Access, the OptiPlex, email addresses) stay where they are: env and `wrangler.jsonc` vars, not product code.

## What moves where

| Was | Now |
| --- | --- |
| Host names "Wes"/"Tiff" (settings table, web, worker defaults) | `show.hosts`; neutral defaults "Host 1"/"Host 2" |
| P2P purple, Anton (pipeline defaults) | `show.brand`; pipeline defaults neutral (white, yellow highlight, dark hook box) |
| `CLIP_COUNT/MIN/MAX` env on the OptiPlex | `show.clips` (env still the fallback when a job has no show) |
| "coaching" category, "her decision", "two hosts" in prompts | `show.ai` (about, tone, categories, hashtags, keep/cut guidance); prompts written from it |
| "Tank Clips" app name | `VITE_APP_NAME` (web build env), default "Podclip" |
| `setup_status='needs_tiff'`, `setup_source='tiff'` | `needs_review`, `user` (migration rewrites rows; API maps the old values from an old worker) |
| `server/tankclip` | `server/clipworker` (Docker CMD changes; `.env` unchanged) |

## Data: a show (API JSON; the D1 `shows` row stores hosts/brand/ai/clips as JSON text)
```jsonc
{
  "id": "default",                      // the migration creates "default" from today's settings.hosts
  "name": "My podcast",
  "hosts": [                            // 1-6, in order; at most one per seat
    {"name": "Host 1", "seat": "left"},   // seat: left | right | null (off camera: named, never framed)
    {"name": "Host 2", "seat": "right"}
  ],
  "brand": {"caption_font": "Anton", "caption_color": "FFFFFF", "caption_highlight": "FFD60A",
            "caption_uppercase": true, "hook_title": true, "hook_font": "Anton", "hook_color": "FFFFFF",
            "hook_box": "1C1C1E", "end_text": ""},
  "ai": {"about": "", "tone": "", "categories": ["advice", "opinion", "story", "funny", "other"],
         "hashtags": [], "keep": "", "cut": ""},
  "clips": {"count": 5, "min_len": 20, "max_len": 60, "layout": "active_speaker"},
  "created_at": "…", "updated_at": "…"
}
```
- Colours are 6-digit RGB hex without `#`. `about`, `keep`, `cut`, `tone` ≤ 500 chars; names ≤ 40; `end_text` ≤ 80. `categories` 2-8 lowercase words (≤ 20 chars), `other` always present. `hashtags` ≤ 10, stored without `#`. `clips.count` 1-15, `min_len` 10-90, `max_len` > `min_len` and ≤ 120; `layout` `active_speaker|split|wide`.
- Framing is still two seats (left/right). More speakers are named (diarization `max_speakers` = number of hosts, at least 2) but only seated hosts get a crop. That is the seam for 3+ camera speakers later.
- Logo upload is not part of this task: the OptiPlex `BRAND_LOGO` env still decides the logo (today: none).

## API (Worker)
- `GET /api/shows` → `{shows: Show[], default_id}`; `POST /api/shows` `{name, …partial}` → Show (defaults filled, id = random); `GET /api/shows/:id`; `PATCH /api/shows/:id` (partial; `brand`, `ai`, `clips` merge key by key; `hosts` replaces); `DELETE /api/shows/:id` (409 if it is the last show or episodes use it).
- `PUT /api/settings/default_show` `{id}`: the show new uploads use (`settings` key `default_show`).
- Episodes: `POST /api/episodes` and `PATCH /api/episodes/:id` accept `show_id` (400 if unknown; default = default show); list and detail return `show_id`.
- `GET/PUT /api/settings` stay for old clients: they read/write the default show's left/right host names (`{hosts: {left, right}}`).
- Worker claim: every job (`episode`, `clip.episode`, `edit`, `setup_preview`) carries `show` (the full Show of its episode).
- Validation errors are 400 with a plain-English message.

## OptiPlex worker and pipeline
- `session_config(ep, …)` maps `ep["show"]` into session.yaml: `captions` (font, color, highlight, uppercase), `brand` (hook_title, hook_font, hook_color, hook_box, end_text; logo still from env), `selection` (count, min_len, max_len), `transcription.max_speakers` (= len(hosts), min 2), and a new `show:` section (`name, about, tone, categories, hashtags, keep, cut, hosts: [{name, seat}]`). With no `show` in the job (old API), today's env behaviour exactly.
- Pipeline `Config.show` (new dataclass `Show`). `select`, `script`, `summarize` prompts include a short show brief built from it (only the parts that are set) and use its categories (parse accepts them; unknown → `other`); neutral wording ("the hosts", "their decision", "N people talk"). Defaults are generic, so a session.yaml without `show:` still works. Captions/brand defaults become neutral (highlight FFD60A, hook box 1C1C1E).

## Web
- App name from `VITE_APP_NAME` (title, manifest, install hint, notifications), default "Podclip".
- **Show settings** replace the Settings page, Descript-like: show name and description; hosts as rows with a seat picker (Left / Right / Off camera) and "Add host"; **Look** with colour swatches, uppercase toggle, hook title toggle and a live 9:16 preview of the caption and hook; **AI editor** (what the show is about, tone, always keep, always cut, categories as chips, hashtags); **Clips** (how many, length range, default layout as a segmented control). Show switcher and "New show" when there is more than one; the upload sheet asks which show when there is more than one.
- Host names come from the episode's show (`useShow(showId)`), not one global cache.

## Profiles (`shows/`)
- `shows/p2p.json`: the P2P show (Wes left, Tiff right, Anton, purple 9B1FF2 / 7A12D4, coaching categories, clip count 3, 20-60 s).
- `worker/scripts/import-show.mjs <file> [--remote] [--id default]` writes an upsert SQL and runs `wrangler d1 execute`. Deploy step: after migration 0011, `node scripts/import-show.mjs ../shows/p2p.json --id default --remote` so existing episodes (show `default`) become P2P.

## Subtasks (parallel, separate files)
1. **Worker** (owns `worker/`): migration, shows API, claim payloads, status rename, tests. Check: `cd worker && npm test && npm run typecheck`.
2. **Web** (owns `web/`): app name, show settings, show picker, hosts from show, status rename, tests. Check: `cd web && npm test && npm run build`.
3. **Pipeline + server** (owns `pipeline/`, `server/`): `Config.show`, neutral defaults, prompts, session_config, rename `tankclip`, tests. Check: `cd pipeline && pytest -q`; `cd server && pytest -q`.
4. **Profiles + docs** (owns `shows/`, `worker/scripts/import-show.mjs`, docs, CLAUDE.md): done by the orchestrator.

## Acceptance
- No "Tiff", "Wes", "P2P", "tank" in product code, prompts, defaults or UI copy (`grep -rniE 'tiff|\bwes\b|p2p|tank' web/src worker/src pipeline/podclip server/clipworker`). `shows/p2p.json` and deployment config are the only places they live.
- All suites green; a show edit changes the next render's caption colours (worker test on `session_config`).
- Old worker against new API and new worker against old API both keep working (status mapping; missing `show`).

## Notes from the build
- Show name ≤ 80 chars (spec didn't set one). Unknown `brand`/`ai`/`clips` keys are a 400. Deleting the default show moves the default to the oldest remaining show.
- `show.clips.layout` is stored and edited but not yet used by the pipeline (clips still take the LLM's per-clip layout).
- The web reads any `needs_*` setup status as needs review, so an un-migrated database still works.
- Until `shows/p2p.json` is imported, the default show uses neutral defaults: yellow highlight, dark hook box, 5 clips. Import it straight after migration 0011.
- Web preview mock uses the system font, not Anton (the font isn't shipped to the web app).
