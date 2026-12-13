# Task 09: Pro UI, phase 1 (project page, upload choices, clip feed, text-based cut review)

DK, 2026-12-13: the app reads as a script, not a product ("also make the full episode" checkbox, "Make a full episode from an uploaded video" button). Rework the UI around the patterns people know from paid podcast editors. Front end only: no API, D1 or server changes in this phase. Backlog: `docs/backlog.md`.

## Patterns we copy (and from whom)
| Pattern | Seen in | Here |
| --- | --- | --- |
| One **project** per recording; outputs live inside it as tabs | Descript projects, Riverside's Clips / editor per recording | Episode page = project with tabs **Clips** and **Full episode** |
| **Choose outputs before processing**, in one sheet with defaults | Opus Clip's settings step (genre, clip length, AI hook) before it runs | After the file is picked: a sheet with two output cards, Reels clips (on) and Full episode (on/off, remembered) |
| **Grid of 9:16 thumbnails with a score**, filters | Opus Clip's clip grid with virality score | Clips tab: 2-column grid, score badge, Keep/Skip state, filter chips "To review · Kept · Skipped" |
| **Full-screen vertical feed**, swipe between clips, actions on the right rail | Riverside iOS Clips tab, Reels/TikTok | Clip viewer `#/e/:id/v/:clipId`: one clip fills the screen, swipe up/down or arrows, right rail Keep / Skip / Save / Caption / Edit |
| **Text-based edit**: cuts shown in the transcript, struck through, tap to restore | Descript "Remove filler words", Riverside text editing | Full episode tab shows the transcript with fillers struck through and pauses as pills; tap to restore/cut, sticky "Re-render" bar |
| Global progress, never lose an upload | All of them | App-level upload store; a slim progress banner on every page; the uploading episode is the first row of the library |

## Routes (App.tsx, done by the lead before subtasks)
- `#/` Library (Home).
- `#/e/:id` project, Clips tab. `#/e/:id/full` project, Full episode tab.
- `#/e/:id/v/:clipId` clip viewer (new). `#/e/:id/c/:clipId` clip editor (unchanged). `#/e/:id/setup` framing (unchanged).

## Design rules (all subtasks)
- Dark theme tokens in `styles.css` `:root`. New CSS goes in a per-feature file under `web/src/styles/` imported by the component; don't edit `styles.css` (the lead owns it).
- Touch targets ≥ 44 px. One primary action per screen. No raw checkboxes or radio lists for product choices: use cards, segmented controls, switches, sheets.
- Sentence-case copy, no jargon ("render", "generation", "profile" stay out of the UI where a plain word works).
- No new npm dependencies.
- Keep existing behaviour and API calls; move them, don't drop them (swap speakers, run again modes, framing check, push card, install hint).

## Subtasks (parallel; each owns only its files)
**A. Upload + library** — owns `components/Home.tsx`, `components/EpisodeList.tsx`, new `uploadStore.ts` (+ test), new `components/UploadSheet.tsx`, new `components/UploadBanner.tsx`, `styles/library.css`. Deletes `components/MakeEpisodePicker.tsx` and its use.
- Tap "New episode" → `cancel`-aware "Waiting for iPhone to prepare the video…" state (backlog 1) → file picked → UploadSheet: file name and size, title field (prefilled from file name, sent as `title` to `createEpisode`), output cards (Reels clips always on in phase 1, Full episode switch remembered in localStorage `tt-also-full`), primary "Start upload". After upload, `startEdit` if Full episode is on (as today).
- Upload state in a module store (`useSyncExternalStore`) so it survives navigation; no auto-navigation when done; UploadBanner (rendered by App) shows name, %, size, and "Done. Processing started" for 4 s.
- Library rows: two lines (title; status), badges right, never overflow at 320 px (backlog 2); the in-progress upload is the first row. Refetch on `visibilitychange` (backlog 7).
- Accept: `npm test`, `npm run build`, upload store unit tests (progress, done, error/paused, survives unsubscribe).

**B. Project page + clip grid** — owns `components/EpisodePage.tsx`, new `components/ProjectTabs.tsx`, new `components/ClipGrid.tsx`, new `components/ProjectMenu.tsx`, `styles/project.css`, `components/ClipCard.tsx` (may delete if unused), `components/FullEpisodeCard.tsx` (may delete).
- Header: back, title, one status line with a step bar while processing (stages from `format.ts`), framing call-to-action when needed.
- Tabs: "Clips (n)" and "Full episode" (status dot). Tab state comes from the route (`full` prop); switching tabs changes the hash.
- Clips tab: summary "4 to review · 3 kept", filter chips, 2-column grid of 9:16 tiles: `<video preload="metadata" src=…#t=1 muted playsInline>` as the poster, score badge, length, title (2 lines), kept/skipped mark. Tap → `#/e/:id/v/:clipId`.
- Full episode tab renders `<FullEpisodeTab id episodeStatus />` (subtask D's component). If no edit exists: one card explaining it with "Make the full episode".
- "⋯" menu (sheet) holds: Check framing, Swap speakers, Re-render clips, Pick new clips, Start over (confirm sheet for the replacing ones). No Run-again card on the page.
- Accept: `npm test`, `npm run build`.

**C. Clip viewer** — owns new `components/ClipViewer.tsx`, `styles/viewer.css`, new `viewer.ts` (+ test: next/prev index, filter-aware).
- Full-screen black page, video fills the width (9:16), autoplay muted with tap to unmute, loop. Swipe up/down (pointer events, threshold) and ▲▼ buttons move between clips in list order; URL updates with `replace`.
- Right rail: Keep, Skip (toggle, `setDecision`), Save (same share/download logic as today's ClipCard, with "Preparing…"), Caption (sheet with the caption text + Copy), Edit (→ `#/e/:id/c/:clipId`). Bottom: title, hook, score, length. Close ✕ → `#/e/:id`.
- Shows "Re-rendering…" / failed states like ClipCard did.
- Accept: `npm test`, `npm run build`.

**D. Full episode tab, text-based** — owns `components/FullEpisodePage.tsx` (rename to `FullEpisodeTab.tsx`, export default `FullEpisodeTab({ id, episodeStatus })`, no page chrome: no back link, no h1), `fullEpisode.ts` (+ tests), `styles/full.css`.
- Keep: status/progress, player, downloads, title & chapters editor, profile choice (as a segmented control "Light · Balanced · Tight" inside a "Edit style" sheet, not a radio list).
- Replace "What was cut" groups with a **transcript view**: words from `getTranscript(id)` in source time; a word inside a filler cut is shown struck through and dimmed; a pause cut is a pill "⏸ 1.8 s" between words; restored cuts show normal with an underline. Tap a cut → toggles restore (same `restored` set and PATCH as today) and seeks the player to it. Summary chips on top: "38 fillers · 54 pauses · 6 min 12 s saved", each chip filters/jumps to the next one. Sticky bar "N changes · Re-render" as today.
- Fallback to today's grouped list if the transcript is missing.
- Pure function `transcriptWithCuts(words, cuts, restored)` in `fullEpisode.ts` with tests.
- Accept: `npm test`, `npm run build`.

## Acceptance (lead)
- `cd web && npm test && npm run build`; worker tests untouched.
- Local run (worker dev + FAKE_PIPELINE): screenshots at iPhone 13 of library, upload sheet, project clips tab, viewer, full episode tab; before/after in the PR.
- No horizontal scroll at 320 px on any screen.

## Later phases (not in this task)
- Server posters per clip, poster URLs in the API (backlog 5).
- Episode rename and delete in the API (backlog 13).
- Clip editing in the transcript (select words → new clip; trim by tapping words), Descript-style.
- Host names (Wes / Tiff) in config (backlog 10).
