# 11 · Episode script: one AI pass, Tiff's review, then one render

Status: built (2026-12-13), not yet run with a real LLM call on a real episode. Builds on task 07 (full episode) and the task 09 UI (PR 8).

## Goal (DK, 2026-12-13)
"Clip unrelated conversations since it's all raw footage. Tiff should be able to review the script and provide feedback before the render. We can use the AI API more so we can do a single review after upload then one shot the podcast clipping. Suggest reel clips based on the conversation before clipping those. This can happen in post as well."

So:
1. After transcription, **one LLM call** over the whole transcript writes `work/script.json`: off-topic stretches to cut ("tangents"), Reel suggestions, title, alternatives, summary, chapters and tags. It replaces `select` (clips) and `summarize` (episode metadata) as the AI step.
2. Processing **stops at `waiting_review`** and Tiff gets a notification. In the app she reads the script as a transcript and decides on each tangent (cut / keep) and each Reel (make / skip). She can also write feedback ("keep the bit about the dog, more Reels about deloads") and tap **Revise**, which re-runs the LLM with her notes and decisions.
3. **Approve** → one go: the chosen Reels render, then the full episode (if it was asked for on upload or from the project page) renders with the approved tangents cut as well as fillers and pauses.
4. **In post:** skipped Reel suggestions stay in the script. From the script screen she can still pick one and "Make this Reel" (renders one clip), and the full episode's tangent cuts can be restored like any other cut.

Old episodes without a script keep working as today. "Pick new clips" (task 08 mode `clips`) now writes a new script and stops for review.

## Data: `work/script.json`
```json
{"version": 1, "status": "proposed",                 // proposed | approved
 "title": "Why you stopped making progress", "alternatives": ["…"], "summary": "…", "tags": ["…"],
 "chapters": [{"at": 0.0, "title": "Intro"}],        // SOURCE time, snapped to sentence starts
 "tangents": [{"id": "t3f2a91c0", "start": 812.4, "end": 941.0, "topic": "Wes's new dog",
               "reason": "Off-topic chat before the deload segment", "decision": "cut"}],   // cut | keep
 "reels": [{"id": "r8c1d02aa", "start": 1203.1, "end": 1251.9, "title": "…", "hook": "…",
            "category": "coaching", "score": 87, "layout": "active_speaker", "caption": "…",
            "reason": "…", "decision": "make"}],    // make | skip
 "feedback": [{"at": "2026-12-13T21:00:00Z", "text": "keep the dog story"}],
 "warning": "…"}                                    // only when the LLM failed (fallback script)
```
- Times are source seconds, snapped to sentence boundaries (`transcript.sentences`). Ids are stable: `t`/`r` + 8 hex of sha1(kind, start rounded to 1 s), so a decision survives a revision when the same stretch comes back.
- Defaults: every tangent `cut`; Reels `make` for the top `selection.count` by score, the rest `skip`.
- Rules (validated in code, not trusted from the LLM): a tangent is ≥ 20 s and never covers the first or last 30 s of the episode or a Reel; Reels are `selection.min_len`–`max_len` s, don't overlap each other or a cut tangent, at most 15 suggested; chapters as in task 07 (first at 0, ≥ 10 s apart, ≥ 3 for a long episode).

## Pipeline (`pipeline/`)
- `podclip/script.py` (new, pure except the LLM call via `llm.ask`): `build_prompt(sentences, cfg, previous=None, feedback=None)`, `parse(text, sentences, cfg) -> dict` (LLM replies with sentence indices `{"from": 12, "to": 40}`; converted to times here), `validate(script, sentences, duration, cfg)`, `revise_ids(new, old)` (carry decisions over by id), `fallback(words)`, `write(cfg, words, feedback=None)`.
- CLI: `podclip script session.yaml [--feedback TEXT]` → `work/script.json` (with `--feedback`, the previous script and its decisions go into the prompt). `podclip select` still works; when `script.json` is approved, `podclip script --clips` writes `work/clips.json` from the Reels marked `make` (same clip shape as `select`).
- `tighten`: approved tangents with `decision: cut` become cuts of kind `tangent` (`text` = topic), id `edit.cut_id("tangent", start)`, restorable like the rest; fillers/pauses inside them are dropped. Head/tail padding and the 1.2 s piece rule apply at its edges.
- `summarize`: if `script.json` is approved, `out/episode.json` comes from it (chapters mapped to edited time and re-validated), no second LLM call.

## Server (`server/tankclip/worker.py`)
- `process`: after voices, the AI step is `script` (not `select`) unless `SCRIPT_REVIEW=0` in the env (then today's flow). If the claim has no approved script: run `podclip script` (or `--feedback` when the claim carries new feedback), upload it (`PUT /api/worker/episodes/:id/script`), stage `waiting_review`, return. If the claim carries an approved script: write it to `work/script.json`, run `podclip script --clips`, then the setup gate and rendering as today.
- `process_clip`: unchanged; it already renders a clip key that isn't in clips.json yet ("Make this Reel" in post).
- `process_edit`: writes the approved script from the edit claim to `work/script.json` before `tighten`.

## API (`worker/`, migration `0009_script.sql`)
- Columns on `episodes`: `script_json TEXT` (the script incl. decisions), `script_status TEXT NOT NULL DEFAULT 'none'` (`none | writing | proposed | approved`), `script_feedback TEXT` (pending feedback for the next revision), `want_full INTEGER NOT NULL DEFAULT 0`.
- User: `GET /api/episodes/:id/script` → `{status, script}`. `PATCH /api/episodes/:id/script {decisions: {"<id>": "cut"|"keep"|"make"|"skip"}, title?, chapters?}` saves while proposed (and Reel decisions after approval). `POST /api/episodes/:id/script/revise {feedback}` (≤ 2000 chars) → status queued, `script_feedback` set, `script_status='writing'`. `POST /api/episodes/:id/script/approve {full?: boolean}` → `script_status='approved'`, episode re-queued if `waiting_review` (same pattern as setup confirm); `full` (or `want_full`) queues the edit too (it starts when the clips are done, as today). `POST /api/episodes/:id/script/reels {ids}` (after approval, episode ready) → inserts clip rows for those Reels with `render_status='queued'` (key = reel id) so the OptiPlex renders them.
- `POST /api/episodes` accepts `full: boolean` → `want_full`.
- Worker: claim's `episode` gains `script` (approved script or null) and `script_feedback`; `PUT /api/worker/episodes/:id/script` (body: script.json) → `script_status='proposed'`, status `waiting_review`, stage `waiting_review`, clears `script_feedback`, pushes "Script ready to review"; the edit claim gains `script`.
- `GET /api/episodes` rows and `GET /api/episodes/:id` gain `script_status`.

## Web (`web/`, inside the task 09 project UI)
- Route `#/e/:id/script` → `ScriptReview`. Project header call-to-action "Review the script" when status is `waiting_review` (or `script_status` proposed).
- Screen: top summary ("Cut 4 off-topic stretches, 11 min · 9 Reel ideas, 6 picked"); title with alternatives, chapters (read-only list, editable later in the Full episode tab); then the **transcript**, Descript-style, paragraphs per speaker with host names: a tangent is a grey collapsed block ("Off-topic · 2:08 · Wes's new dog", reason) with a Cut/Keep segmented control and "Show text"; a Reel is a purple-bracketed span with a header chip ("Reel · 87 · Stop chasing PRs") and Make/Skip. Filter chips jump between tangents / Reels.
- Sticky bottom: feedback field ("Tell the AI what to change…") with **Revise**, and the primary **Approve and render** (button text counts: "Make 6 Reels + full episode"). While revising: "Rewriting the script…" state, polled.
- After approval the same screen stays available (read-only tangents, Reels with "Make this Reel" for skipped ones).
- Pure helpers in `script.ts` (+ tests): paragraphs from words + speaker names, placing tangents/Reels on paragraphs, counts and durations, decision toggles, button text.

## Parts (subagents, parallel; each owns only its files)
| Part | Owns |
| --- | --- |
| P · Pipeline | `pipeline/podclip/script.py` (new), `tighten.py` (tangent cuts), `summarize.py` (from script), `cli.py` (script command, tighten/summarize read script), `config.py` only if needed, `pipeline/tests/test_script.py` (new), `pipeline/README.md` |
| S · Server | `server/tankclip/worker.py`, `server/tests/test_worker.py`, `server/README.md`, `server/.env.example` |
| A · API | `worker/migrations/0009_script.sql`, `worker/src/index.ts`, `worker/src/notify.ts`, `worker/test/script.test.ts` (new), `worker/README.md` |
| W · Web | `web/src/components/ScriptReview.tsx`, `web/src/script.ts` (+ test), `web/src/styles/script.css`, `api.ts` (append), `App.tsx` (route), project header call-to-action |

## Acceptance
- `pipeline` pytest: prompt has sentence indices and host names; parse maps indices to snapped times; validation drops a too-short tangent, overlapping Reels, a Reel inside a cut tangent; decisions carry over by id on revise; fallback without a key; tighten adds tangent cuts and drops fillers/pauses inside them; summarize uses the approved script without an LLM call.
- `server` pytest: first claim writes and uploads the script and stops at `waiting_review`; a claim with feedback runs `script --feedback`; a claim with an approved script writes clips.json from `make` Reels and renders; edit claim writes the script before tighten.
- `worker` vitest: script routes, approve re-queues and queues the edit when `full`, revise, reels-after-approval inserts queued clips, claim payloads.
- `web` vitest + build; local end-to-end run (wrangler dev + FAKE_PIPELINE) and iPhone 13 screenshots of the review screen.

## As built (2026-12-13)
- The tangent cut id is `cut_id("tangent", <script start>)`, so server and web can compute it from the script. A Reel overlapping a tangent is dropped; among overlapping Reels the higher score wins; an over-long Reel is trimmed by whole sentences or dropped.
- A failed revision keeps the previous script (with a `warning`), so Tiff's decisions are never lost.
- While revising, the claim carries `script_draft` (the saved script with Tiff's decisions) so they reach the LLM.
- `SCRIPT_REVIEW=0` in the OptiPlex env keeps the old flow (`select`, no review).
- Checked end to end locally (wrangler dev + fake pipeline): upload with Full episode on → script → review → approve → 2 Reels → full episode with both tangent cuts → "Make this Reel" renders a skipped suggestion through the real plan/render path.
