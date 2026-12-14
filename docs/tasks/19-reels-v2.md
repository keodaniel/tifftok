# 19 · Reels v2: skip the ramble, cold open, picking rules

Status: built (2026-12-14), not deployed. Needs migration 0014 on remote D1 before the Worker deploy, and the OptiPlex image rebuilt. DK said "go ahead" on backlog items P1-P3 (`docs/backlog.md`, from the podcli review; iOS backlog item 14). Techniques only: podcli is AGPL, none of its code is used. Branch `claude/project-thread-0q46xi`, PR into `develop`. Migration `0014_reels_v2.sql`.

## Goal
Every Reel the AI proposes needs fewer fixes:
1. **Multi-range Reels (P1).** A Reel can leave out 1-2 stretches inside it (a ramble, a side remark), so a good 40 s moment with a 10 s detour becomes a tight 30 s Reel.
2. **Cold open (P3).** A Reel can start with its strongest line (1-15 s spoken inside it), then play from the beginning.
3. **Picking rules (P2).** The prompts ask for: the question before an answer, no opening on a word that points back, a payoff written before the hook and title, picks spread over the episode, four 1-5 sub-scores. Code checks the opener.

Nothing is show-specific: all limits are constants or config, all wording neutral.

## Data: one clip (script reel, `clips.json`, plan, D1 row, API, bundle)
New fields, all optional; an old clip without them behaves exactly as today.
```jsonc
{
  "start": 724.2, "end": 768.8,              // outer bounds, source seconds (unchanged, incl. today's padding)
  "skip": [[741.05, 749.6]],                 // source seconds left out; sorted, non-overlapping, strictly inside (start, end)
  "cold_open": {"start": 760.1, "end": 766.3, "mode": "repeat"},   // or null; inside a kept part; 1-15 s
  "payoff": "Why most beginners overtrain",  // one sentence, script.json / clips.json only
  "scores": {"standalone": 4, "hook": 5, "relevance": 4, "quotability": 3}  // 1-5, script.json / clips.json / bundle only
}
```
- `mode`: `repeat` plays the line first and again in place; `move` plays it first and removes it from the body.
- Limits (constants in `reel.py`): at most 2 skips; a skip is at least 2 s; the kept body (without the cold open) is `min_len`..`max_len`; a cold open is 1-15 s and does not start within 1 s of `start` (it would already be the opening).
- Edges sit in the gaps between words: midpoint of the gap, at most 0.3 s from the nearer word (as `snap` pads today).

### Pieces (playback order)
`reel.pieces(clip) -> [[a, b], ...]` source seconds, in the order they play: the cold open (if any), then `reel.keep(clip)` = `[start, end]` minus `skip`, minus the cold open range when `mode == "move"`. `reel.duration(clip)` = sum of pieces. Pieces shorter than 0.3 s are dropped.

## Pipeline (`pipeline/podclip`)
- **`reel.py` (new, pure):** `keep`, `pieces`, `duration`, `normalise(clip, words)` (clamps/merges/drops bad skips and cold opens, snaps edges to word gaps), `BAD_OPENERS` (default list: so, and, but, that, this, it, they, yeah, yes, right, exactly, which, because, also, then, well, like, um, uh), `opens_badly(words, start)`.
- **`script.py`:** reels in `PROMPT` gain `"skip": [{"from": i, "to": j}]` (sentence indices inside the reel, never its first or last sentence), `"cold_open": {"from": i, "to": j, "mode": "repeat|move"}`, `"payoff"`, `"scores"`, and the picking rules. `parse` maps indices to seconds via gap midpoints; `validate` enforces the limits above (drop a bad skip or cold open, never the whole reel), measures length on the kept body, and widens the start by one sentence when the reel opens badly (if still ≤ `max_len`). `clips_from_script` carries `skip`, `cold_open`, `payoff`, `scores`. Tangent logic is untouched (another thread works there).
- **`select.py` (legacy path, `SCRIPT_REVIEW=0`):** picking rules, `payoff`, `scores`, opener check. No skip or cold open (seconds-based prompt; not worth it).
- **`cli.py`:** `_shots` plans each piece (`shots.plan` + `apply_layout` per piece) and concatenates in playback order; the plan JSON gets `"pieces"`. `_write_ass` passes pieces.
- **`captions.py`:** `build(..., pieces=None)`: words inside each piece placed at output time (offset by earlier pieces); a cold-open `repeat` shows its words twice; a word that straddles a piece edge is kept only if its midpoint is inside. `brand()` gets the output duration. No pieces = today's output, byte for byte.
- **`render.py` (clip `command` only):** video: unchanged concat of shots (shots are already in playback order, all inside `[start, end]`). Audio: one `atrim` per piece, 20 ms `afade` in/out at every join (not at the very start and end), `concat`, then today's `loudnorm`. `-t` = `duration`. Plans without `pieces` render as today.

## Worker API (`worker/`)
- Migration `0014_reels_v2.sql`: `clips.skip TEXT NOT NULL DEFAULT '[]'`, `clips.cold_open TEXT` (JSON or NULL).
- `outClip` returns `skip` (array) and `cold_open` (object or null). `CLIP_COLS` includes both.
- `PATCH /api/clips/:id`: `skip` (array of ≤ 4 `[a, b]` finite numbers, `a < b`, inside the clip's start..end after this patch) and `cold_open` (null or `{start, end, mode}` inside start..end, 1-15 s, mode `repeat|move`); the client then asks for a re-render with `POST /api/clips/:id/render`, as for a trim (built that way; the spec first said PATCH would queue it).
- Clip rows created from an approved script and from the OptiPlex's clip upload store `skip`/`cold_open` when present; the render claim returns them.

## OptiPlex worker (`server/clipworker`)
- `clips.json` from the script keeps the new fields; the one-clip re-render job writes `skip`/`cold_open` into the clip before planning.
- Clip upload sends `skip`/`cold_open`. Bundle clips (`CLIP_KEYS`) add `skip`, `cold_open`, `scores` and `pieces` (from `reel.pieces`), so the phone needs no new logic: shots are in playback order and `pieces` lists the source ranges to join. Bundle version stays 1 (additive).

## Web (`web/`)
- Clip editor: words inside a skip are struck through and dimmed; tapping one offers **Bring back** (removes that skip). The word sheet gets **Skip this sentence** (adds a skip for the sentence, not the first or last of the clip). A **Cold open** chip shows the opening line with **Remove**. The length shown is the kept length.
- Clip types in `api.ts` add `skip` and `cold_open`.

## iPhone (`ios/`, owned by the "Test the iPhone app" thread)
Not changed here. The bundle fields are additive; until the app joins `pieces`, it renders the full `start..end` (today's behaviour). Contract sent to that thread.

## Acceptance checks
- `cd pipeline && pytest -q` green, with new tests: `reel.py` (keep/pieces/duration/normalise/opener), script parse + validate of skip and cold open (incl. bad ones dropped, length on kept body, opener widening), captions with pieces (offsets, repeat twice, no pieces unchanged), render command for a 2-piece clip with a cold open (filter graph has one atrim per piece and afades).
- A synthetic 2-piece clip with a cold open rendered from `testsrc2` passes `python3 .claude/skills/ffmpeg-skill/scripts/check.py out.mp4 --platform reels` and its `look.py` contact sheet is looked at.
- `cd server && pytest -q`; `cd worker && npm test && npm run typecheck`; `cd web && npm test && npm run build`.

## Subtasks (parallel, separate files)
| # | Owns | Depends on |
| --- | --- | --- |
| A | `pipeline/podclip/reel.py`, `script.py` (reels parts), `select.py`, tests `test_reel.py`, `test_script.py`, `test_select.py` | this spec |
| B | `pipeline/podclip/captions.py`, `cli.py`, `render.py` (clip command), tests `test_logic.py`/new `test_pieces.py` | `reel.pieces` signature (stubbed by B if A isn't merged) |
| C | `worker/` (migration, `src/index.ts`, tests) | this spec |
| D | `server/clipworker/worker.py`, `server/tests` | A's `reel.pieces` |
| E | `web/src` (editor, api types, ClipEditor, tests) | C's API shape |

## Notes
- The AI may propose at most 2 skips per Reel; a person may add up to 4 in the editor (the API and `reel.normalise` allow 4).
- Synthetic render check (2026-12-14): a 12 s clip with a skip and a repeat cold open came out 11.0 s, passed `check.py --platform reels` (1080×1920, 30 fps, -14.0 LUFS); the contact sheet shows the cold-open words first, then the body, with no caption across a join.
- Real-episode check still to do: one A/B on a real episode (old prompt against new), the joins listened to.
