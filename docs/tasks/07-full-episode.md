# 07 · Full episode: landscape edit, fillers and pauses out, title and chapters

Status: spec (2026-12-13). Spec: `docs/spec.md` FR-21 to FR-23, Processing pipeline "Full episode (landscape)". Needs task 06 (confirmed host boxes) and milestone task 6 (WhisperX verified on real audio, keeping fillers).

## Goal

From the same upload as the Reels: `out/episode.mp4` (1920×1080, 30 fps, H.264 + AAC, SDR, -14 LUFS) with fillers and long pauses removed, a jump cut hidden by a framing change, plus `out/episode.srt` and `out/episode.json` (title, alternatives, summary, chapters). Every cut is listed and can be restored; a restore re-renders only the affected chunk.

## Borrowed (rules and numbers, no code)
- **louisedesadeleer/cut-video** (MIT): measure the noise floor per recording, never a fixed dB; a gap louder than floor + 10 dB holds a laugh or reaction, keep it; when speech − floor < 8 dB the level test is unreliable, keep and flag; a short word lasting > 1 s hides a pause or stumble, flag it.
- **kvrancic/cutroom** (MIT, `references/joins.md`, `longform.md`): hide a filler inside a sentence (drop it from subtitles), cut fillers only at a clause edge or in a stumble; no piece < 1.2 s; piece starts ~0.1 s before its first word and ends ~0.22 s after its last; sound never drops out at a join; a jump between two pieces gets a framing change.

## Stages (each writes a file; a failed stage never repeats earlier ones)

| Command | Reads | Writes |
| --- | --- | --- |
| `podclip levels` | audio WAV, transcript | `work/levels.json`: noise floor, speech level, RMS per inter-word gap |
| `podclip tighten [--profile balanced]` | transcript, levels, `work/edit_overrides.json` (restored cut ids) | `work/edit.json` |
| `podclip episode-plan` | edit.json, transcript, setup.json | `work/episode/shots.json`, `out/episode.srt` |
| `podclip episode-render` | shots.json, source | `work/episode/audio.wav` (normalised), `work/episode/chunk_NNN.mp4`, `out/episode.mp4` |
| `podclip summarize` | edit.json, transcript | `out/episode.json` |

### `work/edit.json`

```json
{"profile": "balanced", "source_duration": 3721.4, "duration": 3302.8,
 "keep": [[0.0, 12.31], [12.84, 47.02]],
 "cuts": [{"id": "c0001", "start": 12.31, "end": 12.84, "kind": "filler", "text": "um", "restored": false},
          {"id": "c0002", "start": 47.02, "end": 49.90, "kind": "pause", "text": "", "restored": false}],
 "hidden": [{"start": 102.40, "end": 102.61, "text": "uh"}],
 "flags": [{"at": 803.2, "why": "word 'the' lasts 1.6 s"}]}
```
- `keep`: source-time ranges, sorted, non-overlapping. `cuts`: everything removed, stable ids (hash of kind + rounded start) so a restore survives a re-run. `kind`: `filler | pause` (later: `retake`). `hidden`: fillers kept in sound, dropped from subtitles.
- Map source → edited time with one helper (`edit.to_edited(t)`), used by srt, shots and chapters.

### Rules (`tighten.py`, pure)
- Fillers: standalone `um, uh, er, erm, ah, hmm, mm` (case/punctuation-insensitive). Cut when at a clause edge (after punctuation or a gap ≥ 0.15 s, or before a gap ≥ 0.15 s) or two fillers in a row; else `hidden`.
- Pauses per profile (spec table). A gap with RMS ≥ floor + 10 dB is kept whole.
- Cut points: piece head 0.10 s before its first word, tail 0.22 s after its last, never into a neighbouring word.
- Pieces shorter than 1.2 s merge with a neighbour by keeping the gap between them.

### Picture (`episode.py`, pure; `render.py` does the ffmpeg)
- Framings: `wide` (full frame → 1920×1080) and `close_<host>` (1920×1080 crop centred on the host's face from setup.json; a 2× punch-in from 4K, never upscaled; 1080p sources get 1.3× with upscale and a warning).
- Shots on the edited timeline: start `wide`; after a speaker change hold ≥ 1.5 s then go `close` on the speaker (reuse `shots.py` turn rules); at every jump cut (a cut inside one speaker's turn) switch framing (`close` ↔ `wide`); no shot < 1.5 s; no `close` longer than 20 s (go `wide`).

### Sound and render
- Audio master first: all `keep` pieces from the WAV with 20 ms crossfades at each join, loudness two-pass to -14 LUFS / -1.5 dBTP over the whole edit → `work/episode/audio.wav`. One measurement for the whole episode, so chunks never differ in level.
- Video in chunks of ~5 min (split at a join): trim + crop + scale + concat per chunk, no audio, x264 `fast`, CRF 20, GOP aligned, identical settings → concat demuxer `-c copy` with the master audio muxed in. Chunk files named by a hash of their pieces + framings, so restoring one cut re-renders only that chunk.
- Output check: `check.py out/episode.mp4 --platform youtube` and `look.py out/episode.mp4 --tiles 3x2` (ffmpeg skill, CLAUDE.md).

### `out/episode.json` (`summarize.py`)
```json
{"title": "Why you stopped making progress",
 "alternatives": ["...", "..."],
 "summary": "2–4 sentences for the description.",
 "chapters": [{"at": 0.0, "title": "Intro"}, {"at": 412.5, "title": "Deloads"}],
 "tags": ["strength", "coaching"]}
```
- Chapters in edited time; first at 0, ≥ 3, each ≥ 10 s apart (validated; snapped to a sentence start). Description text block with `0:00 Intro` lines for YouTube.
- LLM call shares the provider code of `select.py`: move `_post` and the provider switch into `pipeline/podclip/llm.py` (Anthropic or OpenAI-compatible, plain HTTP). A 60-min transcript is ~10k words: send sentences with edited-time stamps, one call.

## Parts and file ownership

| Part | Owns | Must not touch |
| --- | --- | --- |
| 0 · Verify fillers (user + OptiPlex; with milestone task 6) | `pipeline/podclip/transcript.py` (filler-keeping option: `initial_prompt` seeded with "Um, uh, so, like," via WhisperX `asr_options`) | everything else |
| A · Cuts (Sonnet) | `pipeline/podclip/tighten.py` (new), `pipeline/podclip/edit.py` (new: EDL helpers, time mapping), `levels` in `probe.py` (ffmpeg `astats` per gap; probe already shells out), `pipeline/tests/test_tighten.py` (new) | render, episode, summarize |
| B · Picture + render (Sonnet, parallel with A against the edit.json shape) | `pipeline/podclip/episode.py` (new), `pipeline/podclip/render.py` (episode render functions only; the clip render path unchanged), srt writer in `pipeline/podclip/captions.py`, `pipeline/tests/test_episode.py` (new) | tighten, summarize |
| C · Title, summary, chapters (Sonnet, parallel) | `pipeline/podclip/llm.py` (new), `pipeline/podclip/select.py` (use llm.py only), `pipeline/podclip/summarize.py` (new), `pipeline/tests/test_summarize.py` (new) | tighten, episode, render |
| D · CLI + config (Haiku, after A–C) | `pipeline/podclip/cli.py`, `pipeline/podclip/config.py` (section `edit:` with `profile`, `enabled`), `pipeline/README.md`, `pipeline/config.example.yaml` | |
| E · Server, worker, web (Sonnet, after D) | `server/**`, `worker/migrations/0006_full_edit.sql`, `worker/src/**`, `web/src/**` (Full episode screen: player, editable title/summary/chapters, cuts list grouped by kind with play-around and restore, "Re-render" button, download links) | `pipeline/` |
| F · Editor project export (later) | FCPXML from edit.json + shots.json, so Tiff can finish in Final Cut/Resolve | |

## Acceptance checks
- `cd pipeline && pytest -q`, new tests (synthetic transcripts, no media): filler at clause edge cut, mid-sentence filler hidden; pause table per profile; loud gap kept; piece < 1.2 s merged; restored cut stays restored with stable ids; `to_edited` round trip; shots switch framing at every jump cut and respect 1.5 s / 20 s; chapters validated (first at 0, ≥ 10 s apart, edited time).
- Render test on `testsrc2` + sine footage (60 s, 20 keep pieces, 2 chunks): output 1920×1080, 30 fps, H.264 + AAC, duration = sum of keeps ± 1 frame, -14 ± 1 LUFS, no gap in audio at joins; restoring one cut re-renders one chunk only.
- `check.py out/episode.mp4 --platform youtube` passes; `look.py` sheet reviewed.
- Real episode on the OptiPlex: runtime reduction reported, ≥ 20 joins listened to, none clips a word; render time ≤ 1.5× the edited duration.

## Open
- Repeated takes and tangents (cutroom's "tight" edit): later, needs the LLM.
- Output 4K vs 1080p, burned subtitles, intro/outro: open decisions in the spec.
