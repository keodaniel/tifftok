# Task 24: One transcript editor (backlog chunk F, first slice)

Backlog items 12 (one transcript editor everywhere) and 9 (make a Reel from any selection), from `docs/ios-backlog.md`, "Build order: chunks", chunk F. Target: about 25 minutes off Tiff's edit per episode, and the app stops feeling like three different dev tools.

## Goal

Script review, the full episode and the clip editor use **one** transcript editor that works like a document (Descript is the model): the words read as text, you select them the way you select text anywhere on an iPhone, and a bar of actions appears for the selection. The playhead follows playback word by word. Anything you can select you can cut, put back, or turn into a Reel.

## What she sees

- **Full-screen editor** ("Edit transcript" on the Full episode tab; the Script screen's transcript; the clip editor's words). Top: the video (when the phone has it) and a one-line total ("58:12 → 51:40 · 6:32 removed"). Middle: the transcript, speaker names above each turn, cuts struck through in red, put-back cuts in normal text with a faint green underline, pauses as small "· 1.2s ·" marks. Bottom: a transport bar (back 5 s, play/pause, time, speed 1x/1.5x/2x) with search, undo and redo.
- **Tap a word**: playback jumps there. **Press and drag** (the normal iPhone text selection, with handles): a context bar slides up over the transport bar with what makes sense for the selection: **Cut**, **Put back**, **Make a Reel** (5–120 s), **Fix word** (one word, clip editor), **Use as clip** (clip editor). Haptic tick on cut and put back. Undo/redo buttons and shake to undo.
- **Search**: the system find bar (magnifier), matches highlighted, next/previous.
- **Make a Reel** from the script screen adds a Reel to the script ("Added by you", marked Make). From the full episode (after approval) it creates a clip at once and opens it on the Reels tab.

## How it works

- **TiffTokCore `TranscriptDocument`** (pure, tested on Linux with `swift test`): tokens (words and pauses) grouped into speaker paragraphs; each token knows its span (a cut, a tangent, a manual cut). Binary-search playhead lookup, selection → time range, selection → spans it touches, phrase search, the text and the character range of every token (so the text view maps taps and selections back to words).
- **`EditDecisions`** (pure): the full-episode edit state = restored cut ids + manual cuts. `cutting(range)` and `restoring(range)` return a new state; `keep(base:)` gives the keep ranges for preview and export. **`EditHistory`**: a generic undo/redo stack.
- **App `TranscriptTextView`**: a non-editable, selectable `UITextView` (TextKit 2) built from the document's attributed text; selection and taps are mapped to token indexes. Playhead highlight and cut styling update attributes in place, never rebuilding the text. `isFindInteractionEnabled` gives search.
- **App `TranscriptEditor`** (SwiftUI): text view + transport + context bar. Each screen passes a `TranscriptEditorHost` (styles for spans, the actions for a selection, the player and its time mapping). Read-only reviewer accounts get no edit actions (`auth.blockedByReadOnly()`); edit-time modifiers stay on each screen.

### Server (no change to anything already shipped)

- **Migration 0017_manual_cuts.sql**: `episodes.edit_added` (JSON array of `{id, start, end}`, default `[]`).
- `GET /api/episodes/:id/edit` returns `added`; `PATCH` accepts `added` (≤ 500, ids `m` + 4–20 `[a-z0-9]`, `0 ≤ start < end`, each ≤ 30 min).
- The OptiPlex full-episode job receives `added` and the pipeline applies them as cuts of kind `manual` (`work/edit_overrides.json` gains `"added"`), so video episodes rendered on the OptiPlex match what the phone shows.
- `POST /api/episodes/:id/clips` `{start_s, end_s, title?}` → 201 with the clip. Episode must be ready, 5–120 s. Key `m<hex>`. Video episodes queue an OptiPlex render; audio episodes render on the phone as today.
- `PATCH /api/episodes/:id/script` accepts `add_reel: {start, end, title?}` while the script is proposed: appended to `reels` with id `u<hex>`, decision `make`, reason "Added by you".

## Files

- New: `ios/TiffTokCore/Sources/TiffTokCore/TranscriptDocument.swift`, `EditDecisions.swift`, tests; `ios/TiffTok/Editor/` (TranscriptTextView, TranscriptEditor, EditorTransport, SelectionBar).
- Changed (iOS): `Script/ScriptReviewView.swift`, `Script/ScriptModel.swift`, `FullEpisode/FullEpisodeView.swift`, `FullEpisode/FullEpisodeModel.swift`, `Clips/ClipEditorView.swift` (words section only), `TiffTokCore/APIClient.swift`, `Models.swift`, `Demo/DemoServer.swift`.
- Changed (server): `worker/migrations/0017_manual_cuts.sql`, `worker/src/index.ts`, `worker/test/editor.test.ts`, `server/clipworker/worker.py`, `pipeline/podclip/edit.py`, `pipeline/podclip/tighten.py` and their tests.
- Not in this slice: the web app (it keeps its current screens), the cut-review queue on the phone (chunk A thread builds it on this editor), "Find a Reel about…" on the Reels tab.

## Deploy

Migration 0017 on remote D1 **before** the Worker deploy, then the OptiPlex rebuild. Built on PR 28's branch (which contains PR 25): merge after PR 28.

## Acceptance

- `cd ios/TiffTokCore && swift test` (also runs on Linux: `docker run --rm -v $PWD:/src -w /src swift:6.1-noble swift test`): document building, playhead lookup, selection mapping, search, cutting/restoring, keep ranges, undo/redo.
- `cd worker && npm test`: manual cuts round trip and validation, make-a-clip (video queues a render, audio doesn't, length and status checks), `add_reel`.
- `cd pipeline && pytest -q`; `cd server && pytest -q`: manual cuts reach `edit.json` as `manual` cuts and leave `keep`.
- iOS CI builds; a UI test in demo mode selects words in the full-episode editor, cuts them, sees the total change, undoes, and screenshots the editor with a selection bar.
