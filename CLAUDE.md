# tifftok (TankTiff Clipper)

Turns Tiff's podcast recordings (one iPhone, landscape, two hosts, 4K H.264 SDR) into publication-ready 1080×1920 Instagram Reels. Goal: replace most of her CapCut work. Full spec: `docs/spec.md`; read the section you need, not the whole file.

## Architecture (decided)
- **Web app** (React + TS PWA on Cloudflare Pages, behind Cloudflare Access): upload, review, export. No native app unless the Safari upload test fails.
- **API**: Cloudflare Worker (TS) + D1. Serves the web app, runs R2 multipart uploads, hands out jobs, sends push + email.
- **Storage**: R2. The phone uploads 50 MiB parts through the Worker (under its 100 MB request limit; task 01 chose this over presigned URLs, so no R2 keys).
- **Processing**: Python worker on the home server (OptiPlex, Docker Compose). It polls the API and connects outbound only; nothing is exposed.
- **Pipeline**: `pipeline/` (podclip). Each stage writes a file, so a failed stage never repeats earlier ones.

## Repo layout
- `pipeline/`: podclip (Python 3.10+, ffmpeg). Working and tested: input check (`probe.py`, `podclip check`), transcript model, speaker-switch planner, ASS captions, single-pass ffmpeg render, LLM clip selection.
- `worker/`: Cloudflare Worker (TS, no framework): API on D1 + R2 and serves `web/dist`. Deploy + Access steps: `worker/README.md`.
- `web/`: React + TS + Vite app: upload (resumable 50 MiB parts through the Worker), clip review, and the clip editor (`#/e/<id>/c/<clipId>`: trims snapped to words, layout, on-screen title, per-word subtitle fixes, caption; re-renders one clip on the OptiPlex), Home Screen app (manifest, icons) and push notifications (`public/sw.js`: push only, no caching). Specs: `docs/tasks/0N-*.md`.
- `server/`: `tankclip` worker for the OptiPlex (Docker Compose): polls the API, runs podclip, uploads clips. Setup: `server/README.md`.
- `docs/spec.md`: MVP spec v0.2. `docs/tasks/01-mvp-test.md`: the thin end-to-end slice for Tiff's first test (API contract, D1 schema).

## Commands
```bash
cd pipeline && pip install -e '.[dev]' && pytest -q   # 45 tests
cd server && pip install -e . && pytest -q            # 11 tests (needs pipeline installed)
cd web && npm install && npm test && npm run build    # 28 tests; builds web/dist
cd worker && npm install --legacy-peer-deps && npm test && npm run typecheck   # 13 tests
podclip run session.yaml                              # see pipeline/README.md
```

## Current milestone: 1, prove the clips
Done when Tiff compares five clips from one real episode against her CapCut versions and accepts the style. A thin web/worker/server slice was built early (2026-12-10, user request) so Tiff can test with a short upload: task 01. Not deployed yet: the user adds Cloudflare Access, API keys and the OptiPlex `.env`. Tasks, in order:
1. ✓ **Input check** (`podclip/probe.py`, 2026-12-10). Source is H.264 SDR (no tone mapping). ffprobe the file and stop with a clear message if it isn't: codec not `h264`, or HDR (`color_transfer` arib-std-b67/smpte2084, 10-bit). The message names the iPhone fix (Camera → Formats → Most Compatible, HDR Video off).
2. ✓ **Wide layout** (task 02). Full frame scaled to 1080 wide, centred over a blurred, cropped copy of itself. Add a per-clip `layout` override (`active_speaker | split | wide`) to the plan JSON.
3. ✓ **Clip selection output** (task 02). 5–15 clips, 30–90 s. The LLM returns `title, hook, category, score, layout, caption, reason` (schema in spec, Processing pipeline).
4. ✓ **Branding template** (task 02). Logo overlay (corner and size), hook title over the first 2–3 s, optional end card. Config section `brand:`.
5. ✓ **Captions independent of shots** (task 02: `plan --force`, `podclip captions`). A subtitle fix regenerates only the `.ass`; hand-edited shot plans are kept (today `plan` rewrites both).
6. **Verify the WhisperX step** on real audio (never run yet; API differs across versions; see `transcript.transcribe`).
7. ✓ Render both framings (`podclip render --layout split --layout active_speaker`) (switching vs split for the whole clip) so Tiff can pick a default.

## Workflow: spec, delegate, verify
For any task bigger than a quick fix (several files, or more than about an hour of work):
1. **Write a task spec first** in `docs/tasks/<NN>-<slug>.md`: goal, files touched, interfaces and data shapes, acceptance checks (tests or commands that prove it works), and how it splits into subtasks. Keep it short.
2. **Orchestrate; don't implement everything yourself.** Hand each subtask to a subagent with a self-contained prompt: the spec path, the exact files it owns, and its acceptance checks.
   - **Sonnet** for implementation: code, tests, ffmpeg filter work. A subtask that touches `render.py` includes the `check.py --platform reels` command (below) in its acceptance checks.
   - **Haiku** for mechanical work: searches, renames, boilerplate, running the test suite and reporting results.
3. **Run subtasks in parallel** when they touch different files and don't depend on each other's output. Run them in sequence when one needs another's result or they share a file.
4. **Check every result before accepting it.** Read the diff, run `pytest -q` and the subtask's acceptance checks, and confirm the render output check below for anything that touches `render.py`. Send failures back to the same subagent with the specific error, or fix small issues directly.
5. **Close out:** tick the task in the milestone list, note any spec changes in the task file, and commit with a message that names the task.

## Conventions
- Minimal dependencies (core is stdlib + PyYAML; WhisperX is an optional extra).
- Pure functions for decisions (`shots.py`, `captions.py`), with tests; ffmpeg only in `render.py`.
- Tests: synthetic footage via `ffmpeg -f lavfi testsrc2`, never committed media.
- Output check on every render: 1080×1920, 30 fps, H.264 + AAC, SDR, -14 LUFS. Run it with the ffmpeg skill (below).

## Tools: ffmpeg skill
`.claude/skills/ffmpeg-skill` (kajisho5/ffmpeg-skill, MIT) is a tool for Claude, not part of the product. `pipeline/` and `server/` never import or call it, and it is not in the Docker image; `render.py` stays the only place podclip runs ffmpeg, in a single pass. The skill's "never run raw ffmpeg" rule covers ad-hoc edits only, not podclip code.
```bash
S=.claude/skills/ffmpeg-skill/scripts
python3 $S/check.py out/clip.mp4 --platform reels      # output check: size, fps, codecs, SDR, LUFS, true peak
python3 $S/look.py out/clip.mp4 --tiles 3x2           # contact sheet; view it after any picture change (layout, captions, logo)
python3 $S/check.py ours.mp4 --compare capcut.mp4     # measured comparison with Tiff's CapCut version (milestone 1)
```
Also for prototyping a filter before it goes into `render.py`, and one-off edits. Its Reels safe zones (top 13%, bottom 22%, left 6%, right 17%) are the reference for caption, hook and logo placement.
