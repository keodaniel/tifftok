"""Voice-activity detection (task 18): Silero VAD (MIT) -> speech segments in source seconds.

`speech_segments` is the only function that needs the optional `vad` extra (silero-vad, numpy; torch comes with
it). It decodes the audio with one small ffmpeg call, as `probe.window_levels` does for levels. The helpers below
are pure and are what `tighten` uses to keep pause cuts off speech Whisper missed.
"""
from __future__ import annotations

import subprocess

RATE = 16000


class VadUnavailable(RuntimeError):
    """silero_vad, torch or numpy is not installed."""


def speech_segments(wav_path) -> list[list[float]]:
    """Speech ranges `[[start, end], ...]` in seconds of the audio in `wav_path` (any ffmpeg-readable file)."""
    try:
        import numpy as np
        import torch
        from silero_vad import get_speech_timestamps, load_silero_vad
    except ImportError as e:
        raise VadUnavailable(f"{e}; install the vad extra: pip install 'podclip[vad]'") from e
    try:
        import onnxruntime  # noqa: F401
        model = load_silero_vad(onnx=True)
    except ImportError:
        model = load_silero_vad()
    raw = subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-i", str(wav_path), "-vn", "-ac", "1",
                          "-ar", str(RATE), "-f", "s16le", "-"], check=True, capture_output=True).stdout
    audio = torch.from_numpy(np.frombuffer(raw, dtype="<i2").astype(np.float32) / 32768.0)
    ts = get_speech_timestamps(audio, model, sampling_rate=RATE, return_seconds=True)
    return [[round(float(t["start"]), 3), round(float(t["end"]), 3)] for t in ts]


def pad(segments, p: float) -> list[list[float]]:
    """Each segment widened by `p` seconds each side; overlapping or touching ones merged."""
    out: list[list[float]] = []
    for s, e in sorted((float(a) - p, float(b) + p) for a, b in segments):
        if out and s <= out[-1][1]:
            out[-1][1] = max(out[-1][1], e)
        else:
            out.append([s, e])
    return out


def inside(segments, t: float) -> bool:
    return any(s <= t <= e for s, e in segments)


def free_ranges(a: float, b: float, segments, allow=None) -> list[tuple[float, float]]:
    """Sub-ranges of [a, b] not covered by `segments`; speech inside the `allow` span (start, end) is ignored."""
    blocked: list[tuple[float, float]] = []
    for s, e in segments:
        if e <= a or s >= b:
            continue
        if allow is None or e <= allow[0] or s >= allow[1]:
            blocked.append((s, e))
            continue
        if s < allow[0]:
            blocked.append((s, allow[0]))
        if e > allow[1]:
            blocked.append((allow[1], e))
    out, t = [], a
    for s, e in sorted(blocked):
        if s > t:
            out.append((t, min(s, b)))
        t = max(t, e)
    if t < b:
        out.append((t, b))
    return [(s, e) for s, e in out if e - s > 1e-6]
