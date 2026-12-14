# 22 · Show memory: names, voice, posted list

Status: built (2026-12-14), not deployed. Branch `claude/project-thread-a7z8v0`, PR into `develop`. Migration `0016_show_memory.sql` (0013 cut review, 0014 Reels v2, 0015 edit time; chunk C takes 0017+).

Chunk D of the build order (`docs/ios-backlog.md`): iOS item 8 = P7, P5, P6 in `docs/backlog.md`. Three small changes on the show profile and the prompt plumbing, so the app remembers what the host already taught it:

1. **Names (P7).** Fix a misheard name once; every transcript after that is right.
2. **Show voice (P5).** The show's audience, words it never uses, titles it liked and topics to avoid go into every prompt; banned words are scrubbed from the answer.
3. **Posted list (P6).** A Reel marked posted is never suggested again.

Everything is per show (task 13). Nothing show-specific in code.

## Data

### Show (API JSON) gains
```jsonc
{
  "ai": {
    // existing: about, tone, categories, hashtags, keep, cut
    "audience": "",            // ≤ 500 chars: who listens and what they want
    "banned_words": [],        // ≤ 30 entries, each 1-40 chars, trimmed, de-duplicated case-insensitively
    "title_examples": [],      // ≤ 5 entries, each 1-100 chars: titles the show liked
    "avoid": ""                // ≤ 500 chars: topics or phrasings to stay away from
  },
  "glossary": {                // top-level; ≤ 200 entries; key = what the transcript hears, value = how to write it
    "tank tiff": "TankTiff"    // keys 1-60 chars, values 1-60 chars, both trimmed; keys unique case-insensitively (last wins)
  }
}
```
Stored: `ai` in `shows.ai_json` as today (merged over defaults on read); `glossary` in a new `shows.glossary_json` column (default `'{}'`).

### Posted
D1 table `posted`: `id TEXT PK, show_id, episode_id, clip_id (UNIQUE, nullable), title, hook, caption, start_s REAL, end_s REAL, posted_at TEXT, created_at TEXT`; index on `(show_id, posted_at)`. A posted row outlives its clip (reprocess deletes clips; the memory stays). `clips.posted_at TEXT` (null = not posted) mirrors it for the clip lists.

## API (Worker)
- `PATCH /api/shows/:id` accepts `ai.audience|banned_words|title_examples|avoid` (merge like other ai keys) and `glossary` (replaces the whole map). 400 with a plain-English message on bad input.
- `POST /api/shows/:id/glossary` `{heard, written}` → upserts one entry (replacing any key equal case-insensitively) → the Show. Used by "Always write it this way".
- `DELETE /api/shows/:id/glossary/:heard` (URL-encoded, matched case-insensitively) → the Show.
- `POST /api/clips/:id/posted` `{posted_at?: ISO string}` (default now) → sets `clips.posted_at`, upserts the `posted` row by `clip_id` from the clip's title/hook/caption/start/end, its episode and that episode's show → returns the clip, same shape as in `GET /api/episodes/:id`. Idempotent.
- `DELETE /api/clips/:id/posted` → clears `posted_at`, deletes the row → the clip.
- `GET /api/shows/:id/posted` → `{posted: [{id, episode_id, clip_id, title, hook, caption, start, end, posted_at}]}`, newest first, at most 200.
- Clip objects everywhere gain `posted_at` (string or null).
- Claims: the `show` in every job payload also carries `glossary` and `posted`: the show's last 30 posted (by `posted_at`) plus every posted row of the job's episode, de-duplicated, each `{title, hook, episode_id, start, end, posted_at}`.
- The phone (chunk C thread, `ios/`) uses posted/unposted against exactly this contract; the iPhone glossary UI is iOS item 8 (chunk A thread).

## OptiPlex: pipeline + server
- `Config.Show` gains `audience: str`, `banned_words: list[str]`, `title_examples: list[str]`, `avoid: str`, `glossary: dict[str, str]`, `posted: list[dict]` (`{title, start, end, this_episode: bool}`). Defaults empty; a session.yaml without them works as today.
- New `podclip/glossary.py` (pure, tested):
  - `apply(words, glossary) -> list[Word]`: whole-word, case-insensitive match of 1+ consecutive words (comparison ignores surrounding punctuation); the replacement keeps the leading punctuation of the first matched word and the trailing punctuation of the last. Timing: same word count → one-to-one; fewer → the last written word spans to the last matched word's end; more → the extra words split the last matched word's time evenly. Speaker = first matched word's. Longest key wins on overlap. Never touches words outside a match.
  - `prompt_terms(glossary, limit=40) -> str`: the distinct written forms, for Whisper's `initial_prompt` ("TankTiff, Jo Smith.").
  - `refresh(work_dir, glossary)`: keeps `transcript.raw.json` as Whisper's output and rewrites `transcript.json = apply(raw)`. If `transcript.raw.json` is missing it is first copied from `transcript.json` (old episodes). Idempotent; with an empty glossary and no raw file it does nothing.
- `podclip transcribe` writes `transcript.raw.json`, then `transcript.json` with the glossary applied. Every CLI step that loads words (`_words`) calls `refresh` first, so a glossary edit takes effect on the next re-render without re-transcribing. Whisper's `initial_prompt` = the existing prompt (env `WHISPER_PROMPT`) plus `prompt_terms`.
- Server `clipworker`: `session_config` maps `ai.audience/banned_words/title_examples/avoid`, `glossary` and `posted` (with `this_episode = posted.episode_id == ep.id`) into `cfg["show"]`; every job that loads `transcript.json` directly calls `glossary.refresh(work, glossary)` first (after the transcript exists). The words the server uploads for the apps are the glossary-applied ones.
- Prompts (`brief.py`): the brief adds `Audience:`, `Avoid:`, `Never use these words: a, b` and `Titles this show liked:` lines when set. A separate `posted_block(cfg)` lists up to 30 posted titles ("ALREADY POSTED, never pick these moments again") and is appended to the brief in `select` and `script` prompts only.
- Post-checks (new `podclip/memory.py`, pure, tested):
  - `scrub(text, banned) -> str`: removes banned words and `#banned` hashtags (whole word, case-insensitive, multi-word allowed), then tidies spaces and stray punctuation.
  - `clean_pick(pick, banned)`: scrubs `title`, `hook`, `caption`; an empty hook falls back to the title.
  - `drop_posted(picks, posted, ratio=0.9) -> (kept, dropped)`: drops a pick whose title is ≥ 90% similar (`difflib.SequenceMatcher`, lowercased, punctuation stripped) to any posted title, or whose `start..end` overlaps a posted range with `this_episode` true.
  - Applied in `select.select` and `script.write` (on the parsed reply, before `validate`), and `scrub` on the episode title/alternatives in `summarize` and the script title. Dropped picks are logged. Keep the edits to `script.py` and `cli.py` small: chunk B (PR 27) also changes them.

## Web
- **Show settings**: the AI editor section gains "Who it's for" (audience), "Titles you liked" (up to 5 rows, add/remove), "Words to never use" (chip input), "Steer clear of" (avoid). New section **Names & spellings**: rows of *Heard* → *Write it as*, add/remove, hint "Fixes every new transcript and any re-render." Same save flow as the rest of the page.
- **Caption fix → "Always write it this way"**: when the host corrects a word or short phrase in a clip's captions (1-3 words changed to non-empty text), an inline bar under the editor offers *Always write "heard" as "written"* with **Always** and **Just this once**. Always → `POST /api/shows/:id/glossary` for the episode's show, then applies the same fix to the other occurrences in this clip's captions (saved with the clip's normal edit flow). Descript-like: one quiet bar, no modal, disappears after a choice or the next edit.
- **Posted**: on a clip (viewer and editor), a "Mark as posted" button; once posted: "Posted · Dec 14" chip with Undo. Posted clips show a small "Posted" badge in the clip grid. Pure helpers `glossaryOffer(before, after)` and `applyGlossary(words, glossary)` in `web/src/memory.ts` with tests.

## Subtasks (parallel, separate files)
1. **Worker** (owns `worker/`): migration 0016, show fields + validation, glossary endpoints, posted endpoints, `posted_at` on clips, claim payload `show.glossary/posted`, tests (`worker/test/memory.test.ts`). Check: `cd worker && npm test && npm run typecheck`.
2. **Pipeline + server** (owns `pipeline/`, `server/`): Config, `glossary.py`, `memory.py`, brief, select/script/summarize hooks, transcribe, server session_config + refresh, tests. Check: `cd pipeline && pytest -q`; `cd server && pytest -q`.
3. **Web** (owns `web/`): settings sections, caption offer, posted button/badge, api.ts, `memory.ts` + tests. Check: `cd web && npm test && npm run build`.
4. **Docs** (orchestrator): this file, `docs/progress.md`, backlog ticks, `shows/README.md`.

## Acceptance
- All suites green.
- Glossary tests: multi-word key, punctuation kept ("tank tiff," → "TankTiff,"), case-insensitive, longer key wins, word count change keeps timing monotonic, `refresh` idempotent and picks up an edited glossary.
- Banned-word scrub and posted filter tests (similar title dropped, same-episode overlap dropped, other-episode overlap kept).
- Worker tests: glossary upsert/delete, validation 400s, posted round trip (POST, episode GET shows `posted_at`, DELETE), posted survives clip deletion, claim carries `show.glossary` and `show.posted`.
- `grep -rniE 'tiff|\bwes\b|p2p|tank' web/src worker/src pipeline/podclip server/clipworker` finds nothing new (test fixtures may use neutral names only).

## Notes from the build
- Deploy order: migration `0016_show_memory.sql` on remote D1 before the Worker (every clip query selects `posted_at`), then the OptiPlex rebuild. An old OptiPlex worker ignores the new show keys; a new one against an old API sees no glossary and does nothing extra.
- `DELETE /api/shows/:id/glossary/:heard` returns the show unchanged when the key isn't there (404 only for an unknown show). A supplied `posted_at` is normalised to `toISOString()` (milliseconds, `Z`).
- `banned_words` de-duplicate case-insensitively keeping the first spelling; `title_examples` are trimmed, not de-duplicated.
- The transcript the apps see (`PUT .../transcript`) gets the glossary on the next episode job; a clip re-render applies the current glossary to its captions straight away. The web applies an "Always" fix to the rest of the open clip at once.
- Web: the offer covers the one word edited in the caption sheet (the helper accepts 1-3 words). After Always the bar says "Saved. Fixed N more in this clip." and fades.
- `scrub` can leave a lone comma where a banned word sat between commas ("A bad, idea" → "A, idea"); good enough for titles and captions.
