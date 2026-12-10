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
# or: docker build -t podclip:full --build-arg WHISPERX=1 .
```

Diarization uses pyannote. To set it up:
1. Create a Hugging Face token.
2. Accept the terms for `pyannote/speaker-diarization-3.1` and `pyannote/segmentation-3.0`.
3. `export HF_TOKEN=...`

## Use

```bash
cp config.example.yaml ep12.yaml    # point it at your footage, set speaker boxes
podclip transcribe ep12.yaml        # slowest step; runs once per episode
podclip speakers ep12.yaml          # shows sample lines for SPEAKER_00/01 -> fill speaker_map
podclip select ep12.yaml            # LLM proposes clips (or write work/.../clips.json yourself)
podclip plan ep12.yaml              # shot lists + captions
podclip render ep12.yaml --preview  # half-res, fast: check the cuts
podclip render ep12.yaml            # final
podclip run ep12.yaml               # all steps, skipping any whose output already exists
```

Add `--clip clip03` to any step to work on a single clip.

A hand-written `clips.json` only needs this:

```json
[{"start": 812.4, "end": 861.0, "title": "Why we stopped deadlifting heavy"}]
```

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
