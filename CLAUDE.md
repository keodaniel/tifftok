# tifftok (Podclip)

A general podcast editor: turns a podcast recording (one iPhone, landscape, two hosts on camera, 4K H.264 SDR) into publication-ready 1080×1920 Instagram Reels and a tightened 1920×1080 full episode. Nothing in product code is specific to one podcast: hosts, look, AI guidance and clip defaults live in a **show** (task 13, `docs/tasks/13-shows.md`). The first show is P2P (`shows/p2p.json`, Tiff and Wes); keep P2P specifics in that profile and deployment config, never in code, prompts or UI copy. Full spec: `docs/spec.md` (v0.3: Reels plus the full episode in landscape); read the section you need, not the whole file.

## Architecture (decided)
- **Web app** (React + TS PWA on Cloudflare Pages, behind Cloudflare Access): upload, review, export.
- **iPhone app** (`ios/`, task 12, 2026-12-13): uploads audio only (`source_kind='audio'`); the OptiPlex returns an edit bundle and the phone renders. See `docs/ios.md`.
- **API**: Cloudflare Worker (TS) + D1. Serves the web app, runs R2 multipart uploads, hands out jobs, sends push + email.
- **Storage**: R2. The phone uploads 50 MiB parts through the Worker (under its 100 MB request limit; task 01 chose this over presigned URLs, so no R2 keys).
- **Processing**: Python worker on the home server (OptiPlex, Docker Compose). It polls the API and connects outbound only; nothing is exposed.
- **Pipeline**: `pipeline/` (podclip). Each stage writes a file, so a failed stage never repeats earlier ones.

## Repo layout
- `pipeline/`: podclip (Python 3.10+, ffmpeg). Working and tested: input check (`probe.py`, `podclip check`), speaker setup (`faces.py`: `podclip setup|voices|preview`), transcript model, speaker-switch planner, ASS captions, single-pass ffmpeg render, LLM clip selection.
- `worker/`: Cloudflare Worker (TS, no framework): API on D1 + R2 and serves `web/dist`. Deploy + Access steps: `worker/README.md`.
- `web/`: React + TS + Vite app: upload (resumable 50 MiB parts through the Worker), clip review, and the clip editor (`#/e/<id>/c/<clipId>`: trims snapped to words, layout, on-screen title, per-word subtitle fixes, caption; re-renders one clip on the OptiPlex), Home Screen app (manifest, icons) and push notifications (`public/sw.js`: push only, no caching). Specs: `docs/tasks/0N-*.md`.
- `shows/`: show profiles that can be loaded into D1 (`worker/scripts/import-show.mjs`).
- `server/`: `clipworker` (was `tankclip`) worker for the OptiPlex (Docker Compose): polls the API, runs podclip, uploads clips. Setup: `server/README.md`.
- `ios/`: native iPhone app (SwiftUI, XcodeGen `project.yml`, `TiffTokCore` Swift package). Built only on the GitHub macOS runner (`.github/workflows/ios.yml`); no Mac here. Plan: `docs/ios.md`.
- `docs/spec.md`: MVP spec v0.2. `docs/tasks/01-mvp-test.md`: the thin end-to-end slice for Tiff's first test (API contract, D1 schema).

## Commands
```bash
cd pipeline && pip install -e '.[dev]' && pytest -q   # 208 tests (3 skipped)
cd server && pip install -e . && pytest -q            # 65 tests (needs pipeline installed)
cd web && npm install && npm test && npm run build    # 187 tests; builds web/dist
cd worker && npm install --legacy-peer-deps && npm test && npm run typecheck   # 87 tests
podclip run session.yaml                              # see pipeline/README.md
podclip episode session.yaml                          # full episode in landscape (task 07)
```

## Status
Progress, milestones and the task list live in `docs/progress.md`; read it first and update it when a task starts or finishes. Current: milestone 1 (prove the clips) has all tasks done but needs a new gate (there are no CapCut versions to compare with); task 06 (speaker setup) is built and passed its real-footage check; task 07 (full episode) is built, not yet deployed or run on a real episode.

**Deployed** (2026-12-13): Worker + web at clips.tanktiff.com behind Cloudflare Access; the OptiPlex runs the worker (`tankclip` until the task 13 rebuild, then `clipworker`). Always deploy the Worker from a clean `develop` worktree (`git worktree add ../deploy develop`), never from a task branch, and apply new D1 migrations before deploying the code that needs them. Deploy with `worker/scripts/deploy.sh`, never a bare `wrangler deploy`: the repo is public, so the Access and alert values live in a private env file (`~/.config/tifftok/deploy.env`), and a bare deploy blanks them and locks everyone out.

## Workflow: spec, delegate, verify
For any task bigger than a quick fix (several files, or more than about an hour of work):
1. **Write a task spec first** in `docs/tasks/<NN>-<slug>.md`: goal, files touched, interfaces and data shapes, acceptance checks (tests or commands that prove it works), and how it splits into subtasks. Keep it short.
2. **Orchestrate; don't implement everything yourself.** Hand each subtask to a subagent with a self-contained prompt: the spec path, the exact files it owns, and its acceptance checks.
   - **Sonnet** for implementation: code, tests, ffmpeg filter work. A subtask that touches `render.py` includes the `check.py --platform reels` command (below) in its acceptance checks.
   - **Haiku** for mechanical work: searches, renames, boilerplate, running the test suite and reporting results.
3. **Run subtasks in parallel** when they touch different files and don't depend on each other's output. Run them in sequence when one needs another's result or they share a file.
4. **Check every result before accepting it.** Read the diff, run `pytest -q` and the subtask's acceptance checks, and confirm the render output check below for anything that touches `render.py`. Send failures back to the same subagent with the specific error, or fix small issues directly.
5. **Close out:** update `docs/progress.md`, note any spec changes in the task file, and commit with a message that names the task.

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
