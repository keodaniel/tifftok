# Progress

The one place for status. Update it when a task starts or finishes (CLAUDE.md, Workflow step 5). Spec: `docs/spec.md` (v0.3). Task specs: `docs/tasks/`.

Last updated: 2026-12-13.

## Now
- **Milestone 1, prove the clips:** only task 6 (WhisperX on real audio) is left, and it needs the OptiPlex.
- **Task 06 (speaker setup) built** (2026-12-13), not yet tried on real footage: face detection, voice matching and the setup screen need one real episode on the OptiPlex.
- **Next to build:** task 07 (full episode).
- **Not deployed yet:** the user adds Cloudflare Access, API keys and the OptiPlex `.env` (`worker/README.md`, `server/README.md`).

## Milestones (spec, Roadmap)

| # | Milestone | Status | Gate |
| --- | --- | --- | --- |
| 1 | Prove the clips | In progress | Tiff compares five clips from one real episode with her CapCut versions and accepts the style |
| 2 | Upload test | Not started | Real 20 GB file passes the spec checklist; upload path chosen |
| 3 | End-to-end processing | Slice built (task 01), not deployed | One real episode runs through untouched |
| 3b | Full episode | Task 06 built, 07 specced | Tiff publishes one full episode with ≤ 10 minutes of fixes |
| 4 | Review and export | Mostly built (tasks 03, 05) | Spec targets met on two episodes in a row |
| 5 | After the MVP | — | — |

## Milestone 1 tasks
1. ✓ **Input check** (`podclip/probe.py`, 2026-12-10). Stops on non-H.264 or HDR with the iPhone fix (Camera → Formats → Most Compatible, HDR Video off).
2. ✓ **Wide layout** (task 02). Per-clip `layout` override (`active_speaker | split | wide`).
3. ✓ **Clip selection output** (task 02). `title, hook, category, score, layout, caption, reason`.
4. ✓ **Branding template** (task 02). Logo, hook title, optional end card; config `brand:`.
5. ✓ **Captions independent of shots** (task 02: `plan --force`, `podclip captions`).
6. ☐ **Verify the WhisperX step** on real audio (never run yet; API differs across versions; see `transcript.transcribe`). Also check that fillers ("um", "uh") survive; task 07 depends on it. Prep done (2026-12-13): fixed the diarization import for WhisperX 3.4+ (it would have crashed), Whisper now prompted to keep fillers (`WHISPER_PROMPT`), `podclip stats` reports speakers and fillers. Waiting on DK running setup guide Test 2.
7. ✓ **Render both framings** (`podclip render --layout split --layout active_speaker`).

## Task specs

| Task | What | Status |
| --- | --- | --- |
| [01](tasks/01-mvp-test.md) | Thin end-to-end slice: upload, worker, server | Built, checked locally (2026-12-10); not deployed |
| [02](tasks/02-clip-features.md) | Layouts, selection output, branding, caption edits | Built (2026-12-10) |
| [03](tasks/03-clip-editor.md) | Clip editor | Built (2026-12-10) |
| [04](tasks/04-app-polish.md) | Home Screen app | Built (2026-12-10) |
| [05](tasks/05-notifications.md) | Push notifications and email | Built; real push untested (2026-12-10) |
| [06](tasks/06-speaker-setup.md) | Speaker setup before rendering: faces, previews, voice matching | Built (2026-12-13); real-footage check and D1 migration 0005 pending |
| [07](tasks/07-full-episode.md) | Full episode in landscape: fillers and pauses out, title, chapters | Spec (2026-12-13); needs 06 and milestone task 6 |

## Small items (no task spec)
- ✓ Logo clear of Instagram's covered area by default; `podclip check` warns on variable frame rate (`bb5381c`, 2026-12-13). Still to do: confirm the placement on a real Reels screenshot.

## Open decisions
In `docs/spec.md`, Open decisions.
