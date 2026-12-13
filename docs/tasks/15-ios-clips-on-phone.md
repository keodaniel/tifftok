# Task 15: iPhone M3, clips previewed, edited and exported on the phone

Plan: `docs/ios.md` (M3, "What renders where"). Builds on tasks 12 (bundle) and 14 (capture, upload). All in `ios/`; no server change.

## Goal
For an audio episode, the Clips tab works like Opus Clip, rendered by the phone from the video in Photos:
1. **Clip feed:** vertical cards that play the live preview (muted, looping), with score, title, length, and Keep / Skip (`POST /api/clips/:id/decision`).
2. **Live preview:** an `AVPlayer` whose `AVPlayerItem` has an `AVMutableComposition` (the clip's source range) and an `AVVideoComposition` with a custom `AVVideoCompositing` compositor. Per frame it picks the shot at that time and draws:
   - `single`: the speaker's crop box scaled to fill 1080x1920;
   - `dual`: top and bottom halves (1080x960 each) from the two speakers' boxes;
   - `wide`: the full frame scaled to 1080 wide, centred over a blurred, cropped copy of itself.
   Captions (≤ 4 words and ≤ 18 characters per line, the spoken word highlighted) and the hook title (first 2.5 s) are drawn into the same frame, so the preview is the export.
3. **Editor:** the transcript of the clip as tappable words. Tap a word to start there or end there (snaps to word edges, 5-120 s). A layout switch (Speaker, Split, Wide). The hook and the caption are editable inline. A word long-press edits its subtitle text (`subtitle_overrides`, keyed by the word's index in the whole transcript, as `captions.build` and the web editor do). Changes save with `PATCH /api/clips/:id` (`start_s`, `end_s`, `layout`, `hook`, `caption`, `subtitle_overrides`) and re-plan the shots on the phone instantly.
4. **Export:** `AVAssetExportSession` with the same composition, H.264 1080x1920 30 fps + AAC, the bundle's loudness turned into a fixed gain (`-14 - integrated_lufs` dB, capped so the true peak stays under -1.5 dB) through `AVAudioMix`. Then the share sheet (Instagram, Save to Photos, Files) with the caption copied to the clipboard.

## Pure code in TiffTokCore (tested on the macOS runner)
- `ShotPlanner.swift`: port of `pipeline/podclip/shots.py` (`turns`, backchannel drop, dual regions, single shots, overlay, merge, minimum shot, `plan`, `apply_layout`) with `Rules` defaults from `config.py`. Words carry speaker names (`left`/`right`) after mapping labels through `setup.voices`.
- `CaptionLines.swift`: port of `captions.lines` and `apply_overrides` (line breaks: ≤ 4 words, ≤ 18 characters, punctuation, gap > 0.8 s, speaker change).
- `ClipTrim.swift`: word snapping and length limits.
- Golden tests: `ios/tools/make_golden.py` runs the Python planner and captions on synthetic transcripts (several speaker patterns, each layout) and writes `ios/TiffTokCore/Tests/TiffTokCoreTests/Fixtures/golden_shots.json` and `golden_captions.json`; the Swift tests must reproduce them exactly (times to 3 decimals).

## Look (not show-specific)
Caption and hook style come from a `CaptionStyle` value (font name, size, text colour, highlight colour, box colour). The default is neutral and uses the app theme. Anton (OFL) is bundled as one available font; the show's branding (task 13) picks it later. No show names or colours are hard-coded beyond the app's own theme.

## Files
- Core: `ShotPlanner.swift`, `CaptionLines.swift`, `ClipTrim.swift`, `CaptionStyle.swift` (+ tests, fixtures).
- App: `ios/TiffTok/Render/ClipComposition.swift` (builds composition, video composition, audio mix), `ios/TiffTok/Render/ClipCompositor.swift` (AVVideoCompositing + Core Image), `ios/TiffTok/Render/CaptionRenderer.swift` (Core Text into a CGImage, cached per line), `ios/TiffTok/Render/ClipExporter.swift`, `ios/TiffTok/Clips/ClipFeedView.swift`, `ios/TiffTok/Clips/ClipEditorView.swift`, `ios/TiffTok/Clips/ClipPlayerView.swift`, edits to `EpisodeView.swift`, `APIClient.swift` (decision), `project.yml` (font resource, `NSPhotoLibraryAddUsageDescription`, `UIAppFonts`).

## Acceptance
- iOS CI green: golden tests pass; simulator build succeeds.
- `python3 ios/tools/make_golden.py` re-creates the fixtures byte for byte.
- On a phone (after TestFlight): five exported clips pass `check.py --platform reels` (1080x1920, 30 fps, H.264 + AAC, SDR, -14 LUFS ± 1) and look like the server's renders side by side.
