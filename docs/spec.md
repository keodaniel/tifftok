# TankTiff AI Podcast Clipper: MVP Spec v0.3

Dec 13, 2026. Progress: `docs/progress.md`. The live version with diagrams (https://claude.ai/artifact/19R76JCpS9TY9ATgwyNtZ8) still shows v0.2.

**Changes from v0.2:** the app also edits the whole episode in landscape (fillers and long pauses out, title, summary, chapters; FR-21 to FR-23, task 07). Speaker setup moves before processing, with face detection and preview stills, so framing is right before anything renders (FR-24, task 06). Upload section matches what task 01 built (50 MiB parts through the Worker).

## Summary

Tiff records a podcast on one iPhone, picks the file, and gets back 5–15 publication-ready vertical Reels that need under 2 minutes of editing each, plus the full episode as a tightened landscape video (ums and dead air out) with a title, summary and chapters. The MVP replaces most of her CapCut workflow; it does not become another editor.

Two risks decide whether this works, and the plan tackles them in this order:

1. **Output quality.** If the clips aren't good enough, Tiff reopens CapCut and nothing else matters. Milestone 1 proves this on one existing recording before anything else is built.
2. **Reliable ingestion.** Multi-gigabyte video files have to get from her camera roll to storage without failed transfers. Safari uploads them straight to Cloudflare R2 in resumable parts; a test with her real files confirms Safari sends the original.

Tiff uses one web app and installs nothing: upload, review and export all happen in Safari. Cloudflare is the front door (R2, Pages, Access). Processing runs on the home server (the OptiPlex), which pulls work from Cloudflare and accepts no inbound connections. A native iOS uploader is a fallback, built only if leaving Safari open during uploads proves too painful.

## User workflow

1. **Record.** Same setup as today: one iPhone, landscape, both hosts, H.264 SDR (Camera → Formats → Most Compatible, HDR Video off).
2. **Import.** Open the web app in Safari (saved to the home screen) and pick the recording from Photos. Plug in, Auto-Lock off, Safari open until the upload finishes (about 2 hours for 20 GB at 20 Mbps). After a drop she picks the same file again and it resumes.
3. **Check framing.** A few minutes after the upload: preview stills of each layout with the hosts found automatically. Confirm, or swap/adjust. Processing continues meanwhile; nothing renders until framing is confirmed (or matches the last confirmed episode).
4. **Generate.** The home server transcribes, finds highlights, renders clips and the full episode. Notification when ready.
5. **Review.** Clips: watch, approve or reject, nudge start/end, fix a subtitle word, switch layout. Full episode: watch, edit title/summary/chapters, restore a cut that removed too much.
6. **Publish.** Save to Photos or share to Instagram from the share sheet; copy the suggested caption. Download the full episode and its chapters for YouTube.

## Functional requirements

| ID | Requirement | Priority |
| --- | --- | --- |
| FR-01 | Pick a recording from iPhone Photos in Safari and upload the original file, not a compressed copy | Critical |
| FR-02 | Resumable uploads that never resend completed data | Critical |
| FR-03 | Uploads need no attention while Safari stays open and the phone is plugged in | Critical |
| FR-04 | Transcript with word-level timestamps and speaker labels | Critical |
| FR-05 | Automatic highlight selection: 5–15 clips of 30–90 s per episode | Critical |
| FR-06 | Accept H.264 SDR footage; reject HEVC or HDR with a clear fix | Critical |
| FR-07 | Landscape-to-vertical conversion at 1080×1920 | Critical |
| FR-08 | Speaker-aware framing: active speaker, split screen and wide layouts | Critical |
| FR-09 | Styled subtitles with the spoken word highlighted | Critical |
| FR-10 | Branding template: logo, opening hook title, closing call to action | High |
| FR-11 | Loudness normalized to -14 LUFS | High |
| FR-12 | Preview each clip and approve or reject it | Critical |
| FR-13 | Adjust a clip's start and end | High |
| FR-14 | Correct subtitle text without losing other edits to the clip | High |
| FR-15 | Suggested Instagram caption and hook per clip | High |
| FR-16 | Save to Photos or share to Instagram from the share sheet | Critical |
| FR-17 | Log every approval, rejection and edit | High |
| FR-21 | Full episode as a landscape video, 1920×1080, framing changes at cuts (wide / close-up on the speaker) | High |
| FR-22 | Remove filler words and long pauses from the full episode; keep laughs and intentional pauses; every cut can be restored | High |
| FR-23 | Episode title (with alternatives), summary and chapters with timestamps on the edited timeline | High |
| FR-24 | Speaker setup before rendering: hosts found automatically, preview stills per layout, confirm or adjust; voices matched to hosts automatically | Critical |
| FR-18 | Trending music recommendations | Future |
| FR-19 | Direct Instagram publishing | Future |
| FR-20 | Improve clip selection from the FR-17 log | Future |

## Source footage

**Format.** Recordings are H.264 SDR (BT.709): Settings → Camera → Formats → Most Compatible, and Record Video → HDR Video off. No tone mapping: the renderer crops and re-encodes as is. Validation rejects HEVC or HDR files (10-bit, `color_transfer` arib-std-b67/smpte2084) with a message naming those two settings. Milestone 1 compares frames with her CapCut exports.

**Resolution.** A 9:16 crop of one host from a landscape two-shot uses under a third of the frame width.

| Recording | Width of a 9:16 crop | At 1080×1920 |
| --- | --- | --- |
| 4K (3840×2160) | about 1,215 px | Sharp |
| 1080p (1920×1080) | about 607 px | Soft, 1.8× upscale |

Record 4K at 30 fps; never compress on the phone. H.264 at 4K is larger than HEVC: roughly 20 GB per hour.

## Reliable ingestion

Safari uploads straight to R2 with a resumable multipart upload. Milestone 1 needs none of this (AirDrop or cable).

- **Pick:** a file input opens Photos. Safari has passed the original by default since iOS 13.6; some reports still mention compression, so the test checks the file.
- **Upload:** the Worker starts an R2 multipart upload; the browser sends 50 MiB parts through the Worker (under its 100 MB request limit; about 400 parts for 20 GB), a few in parallel, with retries. No presigned URLs, so no R2 keys (task 01).
- **Resume:** upload ID and finished parts are stored in the browser and server. After a drop or reload, she re-picks the file (matched by name, size, date) and only missing parts are sent.
- **Complete:** the Worker finishes the upload and records the episode (idempotent); the home server picks it up.
- **Limit:** iOS suspends off-screen pages, so Safari stays open, plugged in, Auto-Lock off.
- **Check:** home server verifies byte count and full-duration decode with ffprobe.

Upload test (pass if all succeed with a real 20 GB recording):
- [ ] File arrives as the original: same size, 4K, still H.264
- [ ] Recording stored only in iCloud (Optimize Storage) downloads and uploads
- [ ] Wi-Fi to cellular, then airplane mode 2 minutes: resumes without resending parts
- [ ] Safari tab reloaded mid-upload: resumes after re-picking
- [ ] 2-hour upload completes plugged in, Auto-Lock off
- [ ] Low Power Mode on

**Fallback:** SwiftUI app on Apple's PhotoKit Background Resource Upload extension (iOS 26.1+; use the job-based `PHBackgroundResourceUploadJobExtension`), same R2 flow. Costs Swift + Apple Developer membership; developers report the extension is never scheduled with iCloud Photos on.

## Architecture and stack

The phone talks only to Cloudflare. The processing worker asks the API for jobs, downloads the original from R2, and uploads clips and status back.

```
iPhone (Safari web app) ──review──▶ Cloudflare: Pages + Worker API + Access + D1
                        ──upload parts──▶ Cloudflare R2
OptiPlex worker ──jobs (outbound)──▶ Worker API
                ◀──files──▶ R2
```

| Layer | Choice |
| --- | --- |
| Web app | React + TypeScript PWA on Cloudflare Pages |
| Sign-in | Cloudflare Access (email one-time code); worker uses an Access service token |
| API | Cloudflare Worker (TypeScript) |
| Database | Cloudflare D1 |
| Storage | Cloudflare R2 |
| Processing | Python worker running podclip + ffmpeg on the OptiPlex (Docker Compose) |
| Transcription | WhisperX + pyannote; hosted API fallback (audio only) |
| Face detection | OpenCV YuNet (230 KB model, CPU), Haar fallback; approach from ShortsFlow (MIT) |
| Highlight selection | Claude API or local model via Ollama |
| Deployment | Wrangler; Docker Compose |

## Processing pipeline

1. **Validate:** ffprobe duration, resolution, rotation, codec (H.264) and colour (SDR); reject HEVC, HDR, or files that don't decode end to end.
2. **Find the hosts (task 06, < 1 min):** sample frames, detect faces, propose a box per host; render preview stills of every layout with the real renderer. Tiff confirms or adjusts in the app (< 30 s). Auto-confirmed when the boxes match the last confirmed episode.
3. **Extract audio:** 16 kHz mono WAV.
4. **Transcribe + label speakers:** WhisperX + pyannote, keeping filler words (FR-22).
5. **Match voices to hosts:** mouth movement per face, weighted by loudness, against the diarization turns. Low confidence → the app asks, with a sample line per voice.
6. **Select highlights:** LLM returns JSON clip instructions; edges snap to sentence boundaries.
7. **Plan framing:** shot rules below. Waits for confirmed setup (step 2).
8. **Render:** one ffmpeg pass per clip: crop, layout, subtitles, branding, loudness. 1080×1920, 30 fps, H.264 + AAC.
9. **Full episode (task 07):** cut list, landscape shots, render in chunks, title/summary/chapters. Below.

Highlight criteria: hook in the first sentence; standalone; coaching value, strong opinion, personal story or funny exchange; ends on a complete thought. Output:

```json
{
  "clip_id": "clip_001",
  "start_seconds": 724.2,
  "end_seconds": 768.8,
  "title": "Why lifting heavier isn't always better",
  "hook": "Stop chasing PRs every session.",
  "category": "coaching",
  "score": 87,
  "layout": "active_speaker",
  "caption": "Training smarter beats training heavier.",
  "reason": "Standalone coaching point with a strong opener"
}
```

Framing rules: responses < 0.8 s of ≤ 2 words don't cut; cuts land 0.2 s before the new speaker; no shot < 1.5 s; ≥ 3 speaker changes within 5 s → split screen until one person holds the floor.

| Layout | Shows | Used when |
| --- | --- | --- |
| Active speaker | One host, 9:16 crop | Default |
| Split screen | Both hosts stacked, 1080×960 each | Rapid exchange, or whole clip |
| Wide | Full frame centred on a blurred copy | Both reacting, laughter, a demo |

Brand template: subtitle font/size/colors/position (≤ 4 words per line, spoken word highlighted, ASS burned in); logo (file, corner, size); opening hook title (first 2–3 s); closing call to action (on/off).

### Full episode (landscape)

Rules adopted from cut-video and cutroom (both MIT; rules only, no code): cut on word boundaries and land in silence; hide a filler inside a sentence (drop it from the subtitles) rather than cut it; cut fillers only at a clause edge or in a stumble; no piece shorter than 1.2 s; never cut a gap whose level is ≥ 10 dB over the recording's measured noise floor (laughs, reactions); the noise floor is measured per recording, never a fixed dB.

| Pause | `light` | `balanced` (default) | `tight` |
| --- | --- | --- | --- |
| < 0.7 s | keep | keep | keep, > 0.45 s → 0.3 s |
| 0.7–3 s | keep | → 0.5 s | → 0.3 s |
| > 3 s | → 1.0 s | → 0.7 s | → 0.3 s |

Picture: 1920×1080 from the 4K source; `wide` (full frame) and `close` (1920×1080 crop around one host, a 2× punch-in with no upscale). A jump cut always changes framing, so it reads as a camera change; speaker changes follow the clip shot rules. Sound: short crossfades at every join; loudness measured once over the whole edit (-14 LUFS, true peak -1.5 dB). Rendered in chunks of about 5 minutes, joined without re-encoding; a restored cut re-renders only its chunk. Outputs: `episode.mp4`, `episode.srt` (fillers dropped), `episode.json` (title, alternatives, summary, chapters: first at 0:00, ≥ 3, each ≥ 10 s), later an editor project (FCPXML) for Final Cut/Resolve.

## Review and export

Same web app, no timeline editor: Episodes (status), Speaker setup (preview stills, confirm/swap/adjust), Clip gallery (sorted by score; approve/reject), Clip editor (0.5 s nudges snapping to word edges, subtitle fixes, layout, re-render), Full episode (player, title/summary/chapters, list of cuts with restore), Export (share sheet via Web Share API; copy caption; download episode and chapters). Re-render < 1 min for a 60 s clip; subtitle fixes keep trims and layout.

## Data model (D1) and API

```
Episode        id, title, source_key, duration_s, status, stage, stage_error,
               transcript_key, speaker_setup_id, created_at
Upload         id, episode_id, r2_upload_id, file_name, size_bytes,
               part_size, completed_parts[], status
SpeakerSetup   id, crop boxes per host, voice label -> host map, confidence,
               preview keys, status (proposed | confirmed), source (auto | tiff)
FullEdit       episode_id, profile, video_key, srt_key, meta (title, alternatives,
               summary, chapters), restored_cuts[], status
Clip           id, episode_id, start_s, end_s, title, hook, caption, category,
               score, layout, subtitle_overrides, template_id,
               video_key, status (proposed | approved | rejected)
ClipEvent      id, clip_id, action (approve | reject | trim | relayout |
               subtitle_fix | export), before, after, at
BrandTemplate  id, font, size, colors, highlight_color, caption_position,
               logo_key, logo_corner, opening_title_on, closing_cta
```

| Method | Endpoint | Purpose |
| --- | --- | --- |
| POST | /episodes | Create (idempotency key) |
| POST | /uploads | Start R2 multipart upload; returns upload ID, part size |
| GET | /uploads/{id} | Finished parts, for resume |
| POST | /uploads/{id}/parts | Signed links for next parts |
| POST | /uploads/{id}/complete | Finish upload, queue episode |
| GET | /episodes, /episodes/{id} | List; status and stage |
| GET, POST | /episodes/{id}/setup | Proposed setup with preview stills; confirm, swap or adjust |
| GET, PATCH | /episodes/{id}/full | Full episode: video, cuts, title/summary/chapters; restore cuts |
| POST | /episodes/{id}/full/render | Re-render changed chunks |
| GET | /episodes/{id}/clips | Gallery |
| PATCH | /clips/{id} | Trim, layout, subtitle fix |
| POST | /clips/{id}/render | Re-render |
| POST | /clips/{id}/approve, /reject | Review decision (writes ClipEvent) |
| GET | /clips/{id}/video | Signed R2 link |
| GET, PUT | /templates/{id} | Brand template |

Worker-only (Access service token): claim next job, report stage status, signed R2 links for download/upload. Episode creation, upload completion and queueing are idempotent.

## Roadmap

1. **Prove the clips:** one existing episode via AirDrop/cable; five clips with three layouts, branding; Tiff compares with CapCut.
2. **Upload test** (in parallel, 1 week): real 20 GB file, checklist above. Pass → Safari to R2; fail → native uploader.
   - Gate: Tiff accepts the clip style; upload path chosen.
3. **End-to-end processing:** web upload to R2, Cloudflare API, OptiPlex worker; no manual file transfer.
   - Gate: one real episode runs through untouched.
3b. **Full episode** (after milestone 1 tasks; speaker setup first): landscape edit, cuts, title/summary/chapters.
   - Gate: Tiff publishes one full episode with ≤ 10 minutes of fixes.
4. **Review and export:** episode list, gallery, editor, share-sheet export; every decision logged.
   - Gate (MVP done): targets below met on two episodes in a row.
5. **After the MVP:** tune selection from the review log, music suggestions, direct publishing.

## Acceptance criteria

| Metric | Target |
| --- | --- |
| Usable clips | ≥ 60% of candidates approved |
| Editing per approved clip | < 2 minutes |
| Editing labor vs CapCut | ≥ 80% less per episode |
| Turnaround | Clips ready within 2× episode length after upload |
| Clips per episode | 5–15, 30–90 s each |
| Picture | Colors match CapCut exports |
| Output | 1080×1920, 30 fps, H.264 + AAC, SDR, -14 LUFS |
| Full episode output | 1920×1080, 30 fps, H.264 + AAC, SDR, -14 LUFS |
| Full episode cuts | ≥ 90% of cuts kept by Tiff; no cut clips a word |
| Speaker setup | Right hosts and voices on the first try for ≥ 4 of 5 episodes |
| Source limits | 120 min, 50 GB |
| Upload recovery | Resumes without resending completed data |
| Manual file transfers | None from milestone 3 |
| Publishing | Never without Tiff's approval |

## Open decisions (with Tiff)

- [ ] Confirm 4K recording
- [ ] Baseline CapCut time per episode
- [ ] Subtitle and brand style
- [ ] Default framing: switching vs split screen
- [ ] Preferred Reel length
- [ ] Opening title / closing CTA on or off
- [ ] Acceptable turnaround
- [ ] How long originals stay in R2
- [ ] Whether editing existing CapCut projects is needed
- [ ] Whether a 2-hour Safari upload is acceptable
- [ ] Where the full episode goes (YouTube, Spotify video) and at what resolution (1080p or 4K)
- [ ] How tight the full edit is (`light`, `balanced`, `tight`)
- [ ] Burned-in subtitles on the full episode, or a separate `.srt` only
- [ ] Intro/outro or branding on the full episode

## Risks

| Risk | Mitigation |
| --- | --- |
| Safari compresses the video, or Tiff won't leave it open | Upload test; native uploader fallback |
| A recording arrives as HEVC or HDR | Validation rejects it with the settings to change; re-record or convert |
| CPU transcription too slow | Hosted transcription of audio only |
| Speaker labels confuse voices | Per-episode voice confirmation; layout switch in editor |
| LLM picks weak moments | Tune from ClipEvent log; add clip by timestamp |
| Hosts change seats mid-episode | Speaker setup per segment |
| Whisper leaves out "um" and "uh", so there is nothing to cut | Verify on real audio first (milestone task 6); filler-seeded prompt or a verbatim model |
| Jump cuts in the full episode look choppy | Framing change at every jump cut; hide fillers inside sentences; pieces ≥ 1.2 s |
| A 60-minute render is slow on the OptiPlex CPU | Chunks, x264 `fast`; only changed chunks re-render |

## Out of scope

Timeline editor (the full episode gets a list of cuts, not a timeline); removing repeated takes and tangents from the full episode (later); tricking/weightlifting clips; multi-camera; publishing without approval or direct publishing; licensed/trending music; AI B-roll; multi-user, SaaS, billing.
