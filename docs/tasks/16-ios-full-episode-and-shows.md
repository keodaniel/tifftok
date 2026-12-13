# Task 16: iPhone M4, full episode on the phone; shows in the app

Plan: `docs/ios.md` (M4, "Not show-specific"). Builds on tasks 12, 14, 15. Shows API: task 13 (PR 16; may not be merged yet, so the app falls back to `GET /api/settings`).

## Goal
1. **Full episode tab** (audio episodes): the transcript as paragraphs with the cuts from the bundle's `edit.cuts` struck through (pauses as a small "⏸ 1.4 s" chip, fillers and tangents as struck words). Tap a cut to restore it (or cut it again); restored ids save with `PATCH /api/episodes/:id/edit {restored}` and load from `GET /api/episodes/:id/edit` (its `restored`, falling back to the bundle). A running total: "62:10 → 54:32, 7:38 removed".
2. **Title, summary, chapters**: from the bundle's `meta` (or `GET /edit` `meta` once edited); editable inline (title with alternatives as chips, summary, chapter titles), saved with `PATCH /api/episodes/:id/edit {meta}`. Chapters list with tap-to-seek. Copy description (summary + chapters as `0:00 Title` lines) to the clipboard.
3. **Live preview, landscape**: 1920x1080 from the video in Photos, keep ranges (after restores) stitched in an `AVMutableComposition`, framing per shot from a Swift port of `pipeline/podclip/episode.py` `plan` (`wide` or `close_<side>` crops), using the same compositor approach as task 15 (a landscape mode). Short audio crossfade at every join is not required in preview; export uses 30 ms volume ramps at joins.
4. **Export** 1920x1080 30 fps H.264 + AAC, loudness gain from the bundle, plus `episode.srt` (fillers hidden; port of `captions.srt`) and the description text, all into the share sheet.
5. **Shows**: `Show` models in TiffTokCore matching the API below; `APIClient.shows()` (`GET /api/shows`, 404 → nil). Host names by seat (`left`/`right`) from the episode's show (`show_id`) or the default show, falling back to `GET /api/settings`. `CaptionStyle(brand:)` maps the show's brand (`caption_font`, `caption_color`, `caption_highlight`, `caption_uppercase`, `hook_title`, `hook_font`, `hook_color`, `hook_box`; hex without `#`) onto the clip renderer; defaults stay neutral.
6. **App name** on the Home Screen: "Podclip", a placeholder until DK picks the product name; set only in `project.yml` (`CFBundleDisplayName`), read in the UI through `AppInfo.name`. Bundle id unchanged.

## Shows API (from task 13)
`GET /api/shows -> {shows: [Show], default_id}`. `Show = {id, name, hosts: [{name, seat: "left"|"right"|null}], brand: {caption_font, caption_color, caption_highlight, caption_uppercase, hook_title, hook_font, hook_color, hook_box, end_text}, ai: {...}, clips: {count, min_len, max_len, layout}, created_at, updated_at}`. Episodes carry `show_id`.

## Pure code in TiffTokCore
- `EpisodePlanner.swift`: port of `episode.plan` (+ `close_crop`, `punch`, `_edited_words`, `_joins`), constants `HOLD`, `MAX_CLOSE`, output `{start, end, src_start, src_end, framing, crop}`.
- `Srt.swift`: port of `captions.srt` (+ `_srt_split`, `_srt_ts`).
- `Shows.swift`: models, `hostNames(show:)`, `CaptionStyle(brand:)`.
- Golden files from `ios/tools/make_golden.py` (extend it): episode plans for several edits/setups (no setup → all wide; two hosts; restored cuts), and SRT text.

## Files
| Part | Owns |
| --- | --- |
| Core | `ios/TiffTokCore/Sources/TiffTokCore/{EpisodePlanner,Srt,Shows}.swift`, tests + fixtures, `ios/tools/make_golden.py` |
| App | `ios/TiffTok/FullEpisode/**` (new), `ios/TiffTok/Render/**` (landscape mode, export joins), `ios/TiffTok/EpisodeView.swift`, `ios/TiffTok/AuthStore.swift` (show-aware host names and style), `ios/TiffTokCore/Sources/TiffTokCore/APIClient.swift` (edit GET/PATCH, shows), `ios/project.yml` (display name) |

## Acceptance
- iOS CI green (golden tests for episode plans and SRT; simulator build).
- `python3 ios/tools/make_golden.py` regenerates identical fixtures.
- On a phone (after TestFlight): a full episode exports at 1920x1080 30 fps, and its SRT lines up with the export.
