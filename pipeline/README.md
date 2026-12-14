# podclip

Podcast recording → vertical 1080×1920 clips. The frame follows whoever is talking, switches to a
split screen during rapid back-and-forth, and burns in word-by-word captions. Audio is normalized to -14 LUFS.

```
recording ─► WhisperX (words + who spoke) ─► LLM picks clips ─► shot plan + captions ─► ffmpeg (one pass per clip)
             work/transcript.json            work/clips.json    work/plans/<id>.json/.ass   out/<id>.mp4
```

Every stage writes a plain file, and each file can be edited by hand before the next stage runs:
- Fix a word in `transcript.json`.
- Pick your own moments in `clips.json`.
- Nudge a cut in `plans/clip03.json`, then run `render` again.

## Install

The core needs Python 3.10+, ffmpeg and PyYAML. Transcription additionally needs WhisperX, which is heavy (it pulls in PyTorch).

```bash
pip install -e .                    # plan / select / render
pip install -e '.[transcribe]'      # + WhisperX
pip install -e '.[faces]'           # + OpenCV and numpy: setup / voices (face and mouth detection)
# or: docker build -t podclip:full --build-arg WHISPERX=1 .
```

Diarization uses pyannote. To set it up:
1. Create a Hugging Face token.
2. Accept the terms for `pyannote/speaker-diarization-community-1` (current WhisperX), `pyannote/speaker-diarization-3.1` and `pyannote/segmentation-3.0` (older WhisperX).
3. `export HF_TOKEN=...`

## Use

```bash
cp config.example.yaml ep12.yaml    # point it at your footage, set speaker boxes
podclip transcribe ep12.yaml        # slowest step; runs once per episode
podclip speakers ep12.yaml          # shows sample lines for SPEAKER_00/01 -> fill speaker_map
podclip select ep12.yaml            # LLM proposes clips (or write work/.../clips.json yourself)
podclip plan ep12.yaml              # shot lists + captions (keeps plans you already edited; --force rewrites)
podclip captions ep12.yaml          # rewrite only the .ass files after a transcript/caption/brand fix
podclip render ep12.yaml --preview  # half-res, fast: check the cuts
podclip render ep12.yaml            # final
podclip render ep12.yaml --layout split --layout wide   # other framings -> out/<id>.split.mp4, out/<id>.wide.mp4
podclip run ep12.yaml               # all steps, skipping any whose output already exists
```

Add `--clip clip03` to any step to work on a single clip.

A hand-written `clips.json` only needs this:

```json
[{"start": 812.4, "end": 861.0, "title": "Why we stopped deadlifting heavy"}]
```

Optional clip fields: `hook` (on-screen opening title; empty = none) and `layout` (below; unknown or missing = `active_speaker`).

## Full episode in landscape (`episode`)

The whole episode as a 1920×1080 video with filler words and long pauses taken out, plus subtitles, a title, a summary and chapters (task 07). Needs `work/transcript.json`; uses a confirmed `work/setup.json` for close-ups (without one the whole episode stays wide).

```bash
podclip episode ep12.yaml                  # all five steps below, skipping any whose output is up to date
podclip levels ep12.yaml                   # noise floor, speech level, RMS per gap -> work/levels.json
podclip vad ep12.yaml                      # Silero voice check -> work/vad.json (pip install 'podclip[vad]')
podclip tighten ep12.yaml --profile tight  # cut list -> work/edit.json (light | balanced | tight)
podclip episode-plan ep12.yaml             # wide/close shots -> work/episode/shots.json, out/episode.srt
podclip episode-render ep12.yaml           # audio master + changed ~5 min chunks -> out/episode.mp4
podclip summarize ep12.yaml                # title, alternatives, summary, chapters -> out/episode.json, episode.txt
```

Task 18: `podclip vad` finds speech segments; `tighten` shrinks pause and filler cuts off speech Whisper missed (or drops them) and adds `retake` cuts for restarted sentences. Every cut carries `tier` (`auto` = safe, `review` = queued for Tiff's ear) and `why`; `edit.json` has `vad: {used, trimmed, dropped}`. Without the extra, `vad.json` has `segments: null`, every pause and filler is `review` and `vad.used` is false. Config `edit.auto_apply: false` queues every cut; `edit.retakes: false` turns retake cuts off. Rules: `docs/tasks/18-cut-review.md`.

To put a cut back, list its id from `work/edit.json` in `work/edit_overrides.json` (`{"restored": ["c1a2b3c4"]}`) and run `podclip episode` again: only the chunk holding it is rendered again. Laughs and reactions (a gap at least 10 dB over the recording's noise floor) are never cut; a filler in the middle of a sentence stays in the sound and is only dropped from the subtitles. Rules and numbers: `docs/tasks/07-full-episode.md`.

## Speaker setup (`setup`, `voices`, `preview`)

Instead of guessing the crop boxes and which voice sits where, let the pipeline look. Needs the `faces` extra.

```bash
podclip setup ep12.yaml     # faces at --samples frames (default 40, skipping the first/last 5%) -> work/setup.json + previews
podclip voices ep12.yaml    # after transcribe: voice -> seat by mouth movement; 5 s audio sample per voice
podclip preview ep12.yaml   # one still per layout; --at SECONDS (default: both hosts visible, else the middle)
```

- `setup` exits with code **2** when fewer than two hosts are seen in at least half the frames. It still writes `setup.json` (with the boxes from session.yaml and `"found": false`) and the previews, so someone can fix the framing.
- `preview` writes 1080×1920 `active_left`, `active_right`, `split`, `wide` (the render's own filter graph with a one-frame plan, logo included, no captions) and 1920×1080 `land_wide` to `work/previews/*.jpg`. It uses the boxes in `setup.json` whatever its status.
- Face detector: YuNet (`face_detection_yunet_2023mar.onnx`) from `$PODCLIP_YUNET`, else `~/.cache/podclip/`; without the model, OpenCV's Haar cascades. Approach credited in `faces.py` (ghost1412/shorts-generator, MIT).

`work/setup.json`:

```json
{"frame": [3840, 2160],
 "hosts": {"left": {"box": [192, 216, 972, 1728], "face": [700, 600, 320, 380], "seen": 0.94},
           "right": {"box": [2112, 216, 972, 1728], "face": [2800, 640, 300, 360], "seen": 0.91}},
 "voices": {"SPEAKER_00": "right", "SPEAKER_01": "left"}, "voice_confidence": 0.82,
 "status": "proposed", "source": "auto", "found": true, "preview_at": 1204.5,
 "previews": {"active_left": "previews/active_left.jpg", "...": "..."},
 "samples": {"SPEAKER_00": "previews/voice_speaker_00.m4a"}}
```

`box` is the crop in source pixels (9:16, centred on the face, 4.5 face heights tall, clamped). `voices` and `samples` are empty until `voices` runs; `voice_confidence` is 0..1 (0 when both mouths move alike). Paths are relative to `work/`. `status` is `proposed` or `confirmed`.
When `status` is `confirmed`, every command loads it: `hosts.left/right` boxes replace the boxes of the speakers named `left`/`right` (otherwise the first/second configured speaker), and `voices` replace `speaker_map`.

## Layouts

| Layout | What you get |
| --- | --- |
| `active_speaker` | Follows whoever talks, with an automatic split screen for rapid exchanges (default). |
| `split` | Split screen for the whole clip, with the two speakers who talk most (one speaker configured: single shot). |
| `wide` | The whole frame at full width, centred over a blurred, darkened, cropped copy of itself. Uses the audio source's camera. |

The clip's `layout` is applied when `plan` writes `plans/<id>.json`. A hand-edited plan may also use `"layout": "wide"` in a single shot (`"speakers": []`).
To compare framings without touching the plan, use `podclip render --layout ...` (repeatable): it rebuilds the shots from the transcript and writes `out/<id>.<layout>.mp4`.

`plan` never overwrites an existing `plans/<id>.json` (so hand-edited cuts survive); pass `--force` to regenerate it. The `.ass` files are always rewritten, and `podclip captions` rewrites only those.

## Branding (`brand:`)

All optional. The hook title and end text go in `plans/<id>.brand.ass`, burned in after the captions; the logo is overlaid last.

| Key | Default | What it does |
| --- | --- | --- |
| `logo` | "" | Transparent PNG. Empty = no logo. A missing file stops the render and names the path. |
| `logo_corner` / `logo_width` / `logo_margin` / `logo_opacity` | tl / 260 / 65 / 0.9 | Corner, width and margin in px at 1080 wide (scaled in preview). The logo never enters Instagram Reels' UI bands (top 250, bottom 422, left 65, right 184 px; `render.REELS_SAFE`), whatever the margin. |
| `hook_title` / `hook_seconds` | true / 2.5 | Show the clip's `hook` over the first seconds, uppercase, at most 2 lines (longer is cut with …). |
| `hook_font` / `hook_bold` / `hook_italic` | Anton / false / false | Font of the hook and end text. Italic is synthetic for Anton and libass sizes the box on the upright glyphs, so slanted text pokes out of the box on the right. Anton (SIL OFL) is bundled in `podclip/fonts` and passed to libass with `fontsdir`; any installed font also works. |
| `hook_size` / `hook_color` / `hook_box` / `hook_margin_v` | 96 / FFFFFF / 7A12D4 / 300 | Look and distance from the top. The box is one box around all lines (ASS BorderStyle 4, libass 0.15+). `hook_box: ""` = outline only. With a logo in a top corner, the hook starts below the logo whatever `hook_margin_v` says. |
| `end_text` / `end_seconds` | "" / 2.0 | Optional closing line, e.g. "Follow us for more". Skipped if the clip is too short to show it after the hook. |

## Camera setups

- **One wide shot.** Set a `box` per speaker covering head and shoulders. The crop grows to 9:16 around the box's center, so a wider box means less zoom.
- **One camera per person.** Each speaker gets their own `source`. `offset` syncs each camera to the audio source.
  - The rule is `source_time = master_time + offset`.
  - The easiest way to find the offset is a hand clap at the start of recording. Compare when the clap happens in each file.
- **Mixed.** Both setups work together. A speaker's `source` can be any file.

## Tuning the switching (`rules:`)

| Rule | Default | What it does |
| --- | --- | --- |
| `min_shot` | 1.5 s | No shot is shorter than this. Short shots get merged into their neighbor. |
| `backchannel_max` / `backchannel_words` | 0.8 s / 2 | Short responses like "yeah" or "mm-hm" don't trigger a cut. |
| `lead` | 0.2 s | Cut slightly before the new speaker starts. Editors do this so the viewer sees them begin talking. |
| `dual_window` / `dual_switches` | 5 s / 3 | This many speaker changes inside the window switches to split screen. |
| `dual_min` | 3 s | Split-screen sections are at least this long. |

Split screen stays on for `min_shot` into the last turn of an exchange, then cuts to whoever kept talking.

## Performance

- Rendering a 36 s clip on 2 CPU cores takes about 13 s (2.7× realtime).
- Transcription with `large-v3` on CPU is the slow step. Expect roughly 1–2× the episode's length, depending on the CPU.
  - `model: medium` is much faster.
  - With a CUDA GPU, use `device: cuda` and `compute_type: float16`.
- To keep clip selection off paid APIs, run it on the homelab against Ollama with `provider: openai`.

## Known limits (v0.1)

- **Split screen shows only two people.** With 3+ speakers, single shots still work, but split screen picks the two who talk most in that section.
- **Speakers are assigned by box or camera.** Nothing detects faces, so if people change seats mid-episode, use one config per segment. Active-speaker detection (TalkNet / Light-ASD) is the planned upgrade.
- **Captions sit at a fixed height.** In split screen they land near the seam between the panes.
- **The WhisperX step is untested.** It was written against WhisperX 3.x's documented API but couldn't be run in the environment where this was built. Everything after `transcript.json` is covered by tests and end-to-end renders.

## Tests

```bash
pip install pytest && pytest -q
```

## Episode script (task 11)

`podclip script session.yaml` makes one LLM pass over the whole transcript and writes `work/script.json`:
off-topic "tangents" to cut, Reel suggestions, title, summary, chapters and tags (times are source seconds on
sentence boundaries; ids are stable so the reviewer's decisions survive a revision). `--feedback "text"` revises the
existing script with her notes and decisions. After she approves it (`"status": "approved"`),
`podclip script session.yaml --clips` writes `work/clips.json` from the Reels marked `make`; `podclip tighten`
cuts the tangents marked `cut` (kind `tangent`); `podclip summarize` builds `out/episode.json` from it with no
second LLM call. Without a script everything works as before (`select`, `summarize`).
