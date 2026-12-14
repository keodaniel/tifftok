# 18 · Faster full-episode edit: cut review queue, trust tiers, retakes, voice check

Status: built (2026-12-14), not deployed; iPhone part pending. Chunk B of the build order (`docs/ios-backlog.md`, "Build order: chunks"): items 4, 5, 7 and P9 (`docs/backlog.md`). Builds on task 07 (`tighten.py`, `edit.json`) and task 11 (approved tangents).

## Goal

Tiff stops listening through the hour. The OptiPlex makes every cut as today, but also says which cuts are safe (applied, not queued) and which need an ear (queued). She works through the queue like a card stack: hear 2 s before, the join, 2 s after; Keep cut or Restore in one tap; trust a whole group once she has heard a few. Restarted sentences become their own cut kind. A voice-activity check (Silero VAD, MIT) makes sure no pause cut lands on speech.

General podcast editor: nothing show-specific in code (no host or show names).

## Data contract (shared by every part)

### Cut fields in `work/edit.json` (additive; old readers ignore them)
```json
{"id": "c1a2b3c4", "start": 812.31, "end": 814.02, "kind": "retake", "text": "we went to",
 "restored": false, "tier": "review", "why": "Sounds like a restart: \"we went to\""}
```
- `kind`: `filler | pause | retake | tangent`.
- `tier`: `auto` (safe: applied and not queued) or `review` (queued). Every non-restored cut is applied in the render either way; the tier only decides what is queued.
- `why`: one short plain-English sentence for the queue card ("Long silence, maybe on purpose"). Empty for most `auto` cuts.
- edit.json top level gains `"vad": {"used": true, "trimmed": 3, "dropped": 1}` (`used: false` when VAD did not run).

### Rules (`tighten.py`, pure)
- **VAD safety net** (when `vad` segments are given): speech segments padded 0.10 s each side.
  - `pause`: the cut is shrunk to the largest sub-range free of padded speech; dropped if < 0.10 s is left (counted in `vad.dropped`; shrunk ones in `vad.trimmed`).
  - `filler`: same, but speech inside the filler words' own span (±0.05 s) is allowed.
  - `retake`, `tangent`: not trimmed; an edge inside unpadded speech makes the cut `review` ("The join may clip a word").
- **Tiers**
  - `pause` → `auto` when VAD ran and the cut needed no trim, the gap's RMS is below floor + 6 dB, and the original gap is ≤ 5 s. Otherwise `review`, why one of: "Long silence, maybe on purpose" (> 5 s), "Something quiet in the gap, maybe a laugh or a breath" (≥ floor + 6 dB), "Voice check couldn't run" (no VAD), "Trimmed to stay clear of speech".
  - `filler` → `auto` when VAD ran, both neighbouring gaps are ≥ 0.08 s (or no neighbour), and the word is not `hmm`, `mm` or `ah` (those can be reactions). Else `review`: "Tight against the next word", "\"hmm\" can be a reaction", "Voice check couldn't run".
  - `retake` → always `review`.
  - `tangent` → `auto`, why "Approved in the script review" (Tiff already decided these).
  - Any cut whose edges are within 2.0 s of a gap kept for being loud (≥ floor + 10 dB, a laugh or reaction) → `review`, "Close to a laugh or reaction".
  - Config `edit.auto_apply: false` → every cut is `review`.
- **Retakes** (`retakes.py`, pure, `find(words) -> list[{start, end, text, why}]`; `start`/`end` = first word of the abandoned attempt / first word of the new attempt, both source time):
  1. **Repeated start**: same speaker, the 2-3 normalised words at `i` (no fillers) reappear at `j` with `j - i` in 2..12 words and `words[j].start - words[i].start` ≤ 6 s. The abandoned attempt is `i..j-1`. Skip when the run between them is exactly the repeated phrase said twice for emphasis *and* ends in sentence punctuation ("It was good. It was good.").
  2. **Stutter restart**: one non-stopword-free word repeated back to back with a cut-off ("I- I think", "the, the") is left alone (too small, `hidden` territory); only multi-word restarts count.
  3. **Retake phrases**: "let me start over", "let me say that again", "let me rephrase", "let me try that again", "scratch that", "start that again", "say that again" (case and punctuation-insensitive) → cut from the start of the abandoned sentence (the same speaker's last sentence start, at most 15 s back) through the end of the phrase.
  - In `tighten`, retake regions get the same edge padding as fillers (`a` = previous word end + tail, never into a word; `b` = next attempt's first word start − head) and replace any filler or pause cut they overlap. Tangents replace retakes. Ids: `edit.cut_id("retake", start)`.
- Pieces < 1.2 s still merge as today.

### `work/vad.json` (`podclip vad`)
`{"model": "silero-vad", "segments": [[0.52, 3.91], ...]}` (source seconds). When Silero is not installed: `{"model": null, "segments": null, "warning": "..."}`, and `tighten` runs without the safety net (`vad.used: false`).

### API (Worker, migration `0013_cut_review.sql`)
- `episodes.edit_reviewed TEXT` (JSON list of cut ids Tiff heard and kept as cuts).
- Table `cut_feedback(id INTEGER PK AUTOINCREMENT, show_id, episode_id, cut_id, kind, tier, action, created_at)`; `action` is `kept` or `restored`. Index on `(show_id, kind)`. One row per decision change, so restore rates per kind and tier can tune thresholds per show later (FR-17).
- `GET /api/episodes/:id/edit` adds `reviewed: string[]` and `audio: boolean` (preview audio exists).
- `PATCH /api/episodes/:id/edit` accepts `reviewed` (same validation as `restored`). Ids newly added to `restored` or `reviewed` write `cut_feedback` rows (kind and tier looked up in `edit_cuts`). A cut in both lists counts as restored.
- `GET /api/episodes/:id/edit/audio`: preview audio (`audio/mp4`, Range), R2 key `editKey(id, gen, "preview.m4a")`.
- `GET /api/shows/:id/cut-stats` → `{"kinds": {"pause": {"auto": {"kept": 0, "restored": 0}, "review": {...}}, ...}}`.
- Worker route `PUT /api/worker/episodes/:id/edit/audio` (worker auth, body ≤ 95 MB) stores the preview for the current generation.
- Deploy: migration 0013 on remote D1 before the Worker deploy (DK runs it).

### OptiPlex (`server/clipworker/worker.py`)
- Edit job and the audio-path bundle: after `levels`, run `podclip vad` when `work/vad.json` is missing.
- Edit job (video source only): make `work/preview.m4a` from the source (`-vn -ac 1 -ar 24000 -c:a aac -b:a 48k`, source timeline, ~22 MB/h) and PUT it before `edit/done`.
- `FAKE_PIPELINE=1`: `fake_edit` gives cuts `tier`/`why` (every third cut `review`) and one `retake` cut; a fake preview is the source's audio or a 10 s sine.
- Dockerfile: `pip install silero-vad` (torch is already there for WhisperX); pipeline extra `vad = ["silero-vad", "numpy"]`.

### Web (`web/src`)
- Full episode tab: a review card above the transcript: "**12 cuts to check** · 52 applied automatically · saves 41 min" with a primary "Review cuts" button; "All checked" state once the queue is empty.
- Review mode (full-screen sheet, `ReviewQueue.tsx`, Descript-like, no checkboxes):
  - Filter chips by kind with counts (Retakes 4 · Fillers 6 · Pauses 2), plus "Applied automatically 52" to look at safe ones too.
  - Card: kind label, `why`, the transcript around the cut (~10 words each side) with the cut words struck through.
  - Playback from the preview audio (source time): 2 s before → the cut (skipped, or played at 25% volume with "Hear what's cut" on) → 2 s after; replay; speed 1× / 1.5× / 2×. A strip shows before / cut / after with a playhead. Without preview audio (older edits) it seeks the edited video around the join and says the cut itself can't be heard.
  - Big **Restore** and **Keep cut** buttons, swipe left/right on touch, ← / → / space on a keyboard; auto-advance and auto-play the next card; Undo.
  - After 3 kept in a kind with none restored: "Keep the other 41 pauses" in one tap.
  - Progress "18 of 64 checked · 41 min saved". Done screen: "3 restored. Re-render to apply" with the existing re-render action.
  - Saves `reviewed` and `restored` with PATCH (debounced, flushed on close).
- Pure logic in `web/src/cutReview.ts` with tests: queue order, groups and counts, progress and minutes saved, the playback plan (segments with volume), bulk keep.

### iPhone (`ios/`)
Later, after the server side is merged, coordinated with the chunk A thread (it owns `ios/` now). The bundle's cuts already carry `tier` and `why`; `Cut` in `Models.swift` gains two optional fields. Same queue, played from the local source audio.

## Parts and file ownership

| Part | Owns | Accept |
| --- | --- | --- |
| A · Pipeline | `pipeline/podclip/{vad,retakes,tighten,cli,config}.py`, `pipeline/pyproject.toml`, `pipeline/README.md`, `pipeline/tests/test_{vad,retakes,tighten}.py` | `pytest -q`; synthetic VAD test (tone bursts in silence → segments ± 0.1 s, skipped without silero); a pause cut over a hidden word is trimmed; tiers per rule; retake cases (restart cut, emphasis kept, phrase) |
| B · OptiPlex + API | `server/clipworker/worker.py`, `server/Dockerfile`, `server/tests/`, `worker/migrations/0013_cut_review.sql`, `worker/src/index.ts`, `worker/test/cut-review.test.ts` | `cd server && pytest -q`; `cd worker && npm test && npm run typecheck` |
| C · Web | `web/src/cutReview.ts`, `web/src/cutReview.test.ts`, `web/src/components/ReviewQueue.tsx`, `web/src/components/FullEpisodeTab.tsx`, `web/src/api.ts`, `web/src/styles/review.css` | `cd web && npm test && npm run build`; screenshots of the review card, a queue card, and the done screen |
| D · iPhone | `ios/` | later, coordinated |

## Real-episode check (after deploy)
On one real episode: no pause cut inside a VAD speech segment; count of `auto` vs `review`; listen to 20 auto cuts (none should need restoring) and every retake. Then measure Tiff's review time against the item 2 timer.

## As built (2026-12-14): changes from the spec above
- **Retakes are stricter than rule 1 above**, because a retake cut is applied by default and a false one loses real content. The abandoned attempt must be at most 8 words (4 when only 2 words repeat), must not end a sentence, and must show a hesitation: a pause ≥ 0.25 s or a filler inside it, or a cut-off mark (`-`, `,`, `…`) on its last word. "I think it's great and I think we should go" is not a retake.
- Pause tier reasons are checked in the order long, quiet (or no level measured), no voice check, trimmed. The "close to a laugh" rule only demotes a cut that would otherwise be `auto`. Tangents with an edge inside speech become `review` ("The join may clip a word").
- `cut_feedback` rows need the cut to exist in `edit_cuts`; `cut-stats` returns 404 for an unknown show.
- Web: "Hear what's cut" plays at most 6 s of a long cut. On iOS Safari `audio.volume` is read-only, so the cut plays at full volume there (the native app will use its own player). Swipe is built with pointer events but only the buttons and keys were driven in tests.
- Screenshots: `/mnt/project-files/cut-review/` (project files).
