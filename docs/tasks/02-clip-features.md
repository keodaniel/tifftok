# 02 · Clip features: layouts, selection output, branding, caption edits

Status: built and checked locally end to end (2026-12-10). Milestone 1 tasks 2, 3, 4, 5 and 7 (CLAUDE.md). Task 6 (WhisperX on real audio) waits for the OptiPlex and its Hugging Face token.

## Parts and file ownership

| Part | Owns | Must not touch |
| --- | --- | --- |
| P · Pipeline render side (tasks 2, 4, 5, 7) | `pipeline/podclip/{config,cli,shots,render,captions}.py`, `pipeline/tests/test_layouts.py` (new), `pipeline/README.md`, `pipeline/config.example.yaml` | `select.py`, `server/`, `worker/`, `web/` |
| S · Selection output through to the app (task 3) | `pipeline/podclip/select.py`, `pipeline/tests/test_select.py` (new), the `snap` test in `pipeline/tests/test_logic.py`, `server/**`, `worker/**`, `web/**` | the files P owns |

## Clip JSON (`work/clips.json`, written by select, read by plan/render/server)

```json
{"id": "clip01", "start": 724.2, "end": 768.8,
 "title": "Why lifting heavier isn't always better",
 "hook": "Stop chasing PRs every session.",
 "category": "coaching", "score": 87, "layout": "active_speaker",
 "caption": "Training smarter beats training heavier. #strength",
 "reason": "Standalone coaching point with a strong opener"}
```

- `hook`: the on-screen opening title (≤ 8 words). `title`: short internal name. `caption`: the Instagram caption.
- `category` ∈ `coaching | opinion | story | funny | other` (unknown → `other`); `score` int 0–100 (clamped; missing → 50); `layout` ∈ `active_speaker | split | wide` (unknown/missing → `active_speaker`); `caption` missing → hook; `reason` missing → "".
- Hand-written clips.json with only `start`, `end`, `title` must keep working (defaults above, applied by plan/render too).

## P · Pipeline render side

**Layouts (task 2).** Plan JSON keeps the clip fields plus `shots`. New pure function `shots.apply_layout(shots, layout, cs, ce, speakers) -> list[Shot]`: `active_speaker` → unchanged (switching, with automatic split for rapid exchanges); `split` → one `dual` shot for the whole clip with the two speakers who talk most in the clip (fall back to the first two configured; one speaker configured → single); `wide` → one shot `layout="wide"`, `speakers=[]`. Render `wide`: the audio source's full frame scaled to W wide (aspect kept, even height), centred over a copy of the same frame cropped to W:H aspect, scaled to W×H and blurred (`boxblur=20:2` or `gblur=sigma=30`), slightly darkened. `wide` is also allowed as a per-shot layout in hand-edited plans.

**Framings (task 7).** `podclip render --layout {active_speaker,split,wide}` renders with that layout instead of the clip's, writing `out/<id>.<layout>.mp4` (default render stays `out/<id>.mp4`). Needs only the plan + transcript. `--layout` can be given more than once.

**Captions independent of shots (task 5).** `podclip plan` writes `plans/<id>.json` only when missing (`--force` rewrites) and always rewrites `plans/<id>.ass` (and the hook file below). New `podclip captions` rewrites only the `.ass` files. A hand-edited plan survives `plan` and `captions`.

**Branding (task 4).** Config section `brand:` (dataclass `Brand` in config.py, all optional):

```yaml
brand:
  logo: ""              # PNG path (transparent); "" = no logo
  logo_corner: tr       # tl | tr | bl | br
  logo_width: 180       # px at 1080 wide (scaled with preview)
  logo_margin: 48       # px from both edges; top corners also clear 120 px of Instagram's top bar
  logo_opacity: 0.9
  hook_title: true      # show the clip's hook over the first hook_seconds
  hook_seconds: 2.5
  hook_size: 76
  hook_color: FFFFFF
  hook_box: CC0000      # colour of the box behind the hook; "" = outline only
  hook_margin_v: 300    # px from the top
  end_text: ""          # e.g. "Follow @tanktiff for more"; shown over the last end_seconds
  end_seconds: 2.0
```

Hook title and end text are ASS events in a second file `plans/<id>.brand.ass` (`captions.brand(clip, brand, width, height, duration)`), burned after the captions with fade in/out (`\fad(200,200)`), wrapping to ≤ 2 lines, uppercase. Logo: an extra `-loop 1 -i logo` input, scaled, `format=rgba,colorchannelmixer=aa=<opacity>`, overlaid in its corner. Missing logo file → clear error naming the path.

**Docs.** `pipeline/README.md` and `config.example.yaml` describe `--layout`, `captions`, `--force`, `brand:`.

**Checks.** `pytest -q` (all existing tests still pass) + `tests/test_layouts.py`: `apply_layout` cases; plan keeps a hand-edited plan and rewrites `.ass`; `brand` ASS events (timing, text, wrap); a real render of a 12 s `testsrc2` 1920×1080 source for each of `active_speaker`, `split`, `wide`, with logo (a generated PNG) and hook, asserting 1080×1920 / 30 fps / H.264 + AAC; extract one frame of the wide render (`-ss 1 -frames:v 1`) to the scratch folder for the orchestrator to look at.

## S · Selection output through to the app

**select.py (task 3).** The prompt asks for all fields of the clip JSON (with the category list, the score meaning "how likely this does well as a Reel", layout guidance: `split` for a back-and-forth, `wide` for both reacting / laughter / a demo, else `active_speaker`; `hook` ≤ 8 words, punchy, not a copy of the first sentence; `caption` 1–3 sentences + up to 3 hashtags, no emojis unless spoken). `snap` keeps and normalises the fields (rules above). Clips are returned ordered by start with ids `clip01..`. Tests in `tests/test_select.py` (parse + normalise, defaults, clamping) with no network.

**server.** `done` payload per clip: `key, start, end, title, hook, caption, category, score, layout, reason` (from clips.json, defaults as above). Brand env → `session.yaml` `brand:` section: `BRAND_LOGO` (path inside the container, default `""`; compose mounts `./brand:/brand:ro`, e.g. `/brand/logo.png`), `BRAND_LOGO_CORNER` (tr), `BRAND_HOOK` (1), `BRAND_END_TEXT` (""). `.env.example` and `server/README.md` updated. `FAKE_PIPELINE` clips get category/score/layout values (cycle the three layouts so all render paths run). Tests updated.

**worker.** `migrations/0002_clip_fields.sql`: `ALTER TABLE clips ADD COLUMN category TEXT NOT NULL DEFAULT 'other'`, `score INTEGER`, `layout TEXT NOT NULL DEFAULT 'active_speaker'`, `reason TEXT NOT NULL DEFAULT ''`. `done` accepts them (validated as above; bad values → defaults, not 400); `GET /api/episodes/:id` returns them, clips ordered by score desc (nulls last), then start. Tests updated.

**web.** Clip card: a small score badge (e.g. "87") and category chip above the title; layout name in the meta line ("0:13–0:33 · Split screen"); "Why this clip" line with the reason (muted, small); caption shown when different from the hook. Cards arrive sorted by the API. Types updated. Build + tests pass; screenshot the episode page at 375px with mocked data and look at it.

**Checks.** `pipeline pytest -q`, `server pytest -q`, `worker npm test && npm run typecheck`, `web npm test && npm run build`.

## Edge cases

| Case | Behaviour |
| --- | --- |
| Old clips.json without the new fields | Defaults; renders `active_speaker` |
| `split` with one speaker in the transcript | single shot of that speaker |
| `wide` and a two-camera setup | uses the audio source's camera |
| Logo path set but missing | render fails naming the path |
| Hook longer than 2 lines | wrapped, then truncated with "…" |
| Clip shorter than hook_seconds + end_seconds | hook shows; end text starts after the hook ends or is skipped |

## Results (2026-12-10)

- Tests: pipeline 38, server 9, worker 5 (+ typecheck), web 5 (+ build).
- End to end locally (wrangler dev, fake transcript): 3 clips cycling active_speaker / split / wide, with logo, hook title and end text "Follow @tanktiff"; all 1080×1920, played in the page; cards sorted by score with category, layout and reason.
- As built: `render --layout X` reuses the plan's shots when X is the plan's layout, else re-plans from the transcript; preview names `<id>.<layout>_preview.mp4`; split puts the first-seen speaker on top; top-corner logo clears 120 px; end text needs ≥ 1 s after the hook; a numeric-string score is accepted.
- Not checked: real Claude output against the new prompt; real footage crops for split/wide; the look with Tiff's real logo.
- Later change (logo safe zones): default logo is now top-left (`logo_corner: tl`, `logo_margin: 65`) and every corner keeps clear of the Reels UI bands from the ffmpeg skill (top 250, bottom 422, left 65, right 184 px), replacing the 120 px top clearance above. The hook box can overlap the logo during the first 2.5 s; accepted.
