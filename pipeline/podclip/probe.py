"""Input check: is the source a plain H.264 SDR file the pipeline can handle?

`probe` runs ffprobe; `problems` (blocking) and `warnings` (not blocking) are pure and return
plain-English messages for the user.
"""
from __future__ import annotations

import json
import math
import subprocess

MAX_SECONDS = 600
HDR_TRANSFERS = {"arib-std-b67", "smpte2084"}

FIX_CODEC = ("On your iPhone go to Settings → Camera → Formats and choose “Most Compatible”, "
             "then record again.")
FIX_HDR = "Turn off Settings → Camera → Record Video → HDR Video, then record again."


def _num(v, default=0.0) -> float:
    try:
        return float(v)
    except (TypeError, ValueError):
        return default


def _rate(v) -> float:
    """ffprobe rate such as "30000/1001" as fps; 0 when unknown ("0/0")."""
    try:
        n, _, d = str(v).partition("/")
        return float(n) / float(d or 1)
    except (ValueError, ZeroDivisionError):
        return 0.0


def _rotation(stream: dict) -> int:
    for d in stream.get("side_data_list") or []:
        if "rotation" in d:
            return int(_num(d["rotation"]))
    return int(_num((stream.get("tags") or {}).get("rotate")))


def probe(path) -> dict:
    out = subprocess.run(
        ["ffprobe", "-v", "error", "-show_format", "-show_streams", "-of", "json", str(path)],
        check=True, capture_output=True, text=True).stdout
    raw = json.loads(out)
    streams = raw.get("streams", [])
    v = next((s for s in streams if s.get("codec_type") == "video"), None)
    a = next((s for s in streams if s.get("codec_type") == "audio"), None)
    dur = _num((raw.get("format") or {}).get("duration"))
    if not dur and v:
        dur = _num(v.get("duration"))
    video = None
    if v:
        bits = int(_num(v.get("bits_per_raw_sample")))
        video = {"codec": v.get("codec_name"), "width": int(v.get("width", 0)), "height": int(v.get("height", 0)),
                 "pix_fmt": v.get("pix_fmt", ""), "color_transfer": v.get("color_transfer", ""),
                 "bits": bits, "rotation": _rotation(v),
                 "r_frame_rate": _rate(v.get("r_frame_rate")), "avg_frame_rate": _rate(v.get("avg_frame_rate"))}
    return {"duration": dur, "video": video, "audio": {"codec": a.get("codec_name")} if a else None}


def frame_size(info: dict) -> tuple[int, int]:
    """Displayed (width, height): swapped when the file is stored rotated by 90/270."""
    v = info["video"]
    if abs(v.get("rotation", 0)) % 360 in (90, 270):
        return v["height"], v["width"]
    return v["width"], v["height"]


def problems(info: dict, max_seconds: float = MAX_SECONDS) -> list[str]:
    out: list[str] = []
    v = info.get("video")
    if not v:
        return ["This file has no video. Please pick a video recording."]
    if v.get("codec") != "h264":
        out.append(f"This video uses {str(v.get('codec')).upper()}, which we can't process yet. " + FIX_CODEC)
    pix = v.get("pix_fmt") or ""
    if v.get("color_transfer") in HDR_TRANSFERS:
        out.append("This video was recorded in HDR, which makes the colours wrong in the clips. " + FIX_HDR)
    elif v.get("bits", 0) > 8 or "10" in pix or "12" in pix:
        out.append("This video is 10-bit (HDR-style) colour, which we can't process yet. "
                   + FIX_CODEC + " Also check " + FIX_HDR)
    if not info.get("audio"):
        out.append("This video has no sound, so there is nothing to transcribe. Check the microphone and record again.")
    dur = info.get("duration") or 0
    if dur > max_seconds:
        out.append(f"This video is {dur / 60:.1f} minutes long; the limit is {max_seconds / 60:g} minutes. "
                   "Please pick a shorter recording.")
    return out


def warnings(info: dict) -> list[str]:
    """Things worth knowing that the pipeline handles anyway."""
    out: list[str] = []
    v = info.get("video") or {}
    r, avg = v.get("r_frame_rate") or 0, v.get("avg_frame_rate") or 0
    if r and avg and abs(r - avg) / r > 0.01:
        out.append(f"This video has a variable frame rate (about {avg:.2f} fps on average, up to {r:.2f}), "
                   "as iPhones record. That's fine: the clips are rendered at a steady 30 fps.")
    return out


# --- audio levels for the full-episode edit (task 07) -------------------------------------------

LEVEL_WINDOW = 0.05   # seconds per RMS window
MIN_GAP = 0.15        # inter-word gaps shorter than this get no level
SILENCE_DB = -90.0


def window_levels(wav) -> list[float]:
    """RMS in dB for each consecutive 50 ms window of `wav` (one ffmpeg pass; digital silence = -90)."""
    import re
    n = max(1, int(round(16000 * LEVEL_WINDOW)))
    af = (f"aresample=16000,aformat=channel_layouts=mono,asetnsamples=n={n}:p=0,astats=metadata=1:reset=1,"
          "ametadata=mode=print:key=lavfi.astats.Overall.RMS_level:file=-")
    out = subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-i", str(wav), "-vn",
                          "-af", af, "-f", "null", "-"], check=True, capture_output=True, text=True).stdout
    vals = []
    for m in re.finditer(r"lavfi\.astats\.Overall\.RMS_level=(\S+)", out):
        try:
            v = float(m.group(1))
        except ValueError:
            v = SILENCE_DB
        vals.append(SILENCE_DB if v != v or v < SILENCE_DB else v)
    return vals


GAP_EDGE = 0.1  # s trimmed from each side of a gap before measuring it


def summarize_levels(windows: list[float], words, win: float = LEVEL_WINDOW) -> dict:
    """Pure: per-window dB values and transcript words -> floor_db, speech_db and per-gap RMS."""
    if not windows:
        return {"floor_db": SILENCE_DB, "speech_db": SILENCE_DB, "gaps": [], "duration": 0.0}
    srt = sorted(windows)
    floor = srt[min(len(srt) - 1, int(len(srt) * 0.10))]

    def idx(t: float) -> int:
        return min(len(windows) - 1, max(0, int(t / win)))

    def span(a: float, b: float) -> list[float]:
        lo, hi = idx(a + win / 2), idx(b - win / 2)
        # windows whose centre lies inside [a, b]; fall back to the nearest one for very short spans
        vals = [windows[i] for i in range(lo, hi + 1) if a <= (i + 0.5) * win <= b]
        return vals or [windows[idx((a + b) / 2)]]

    inside: list[float] = []
    for w in words:
        inside.extend(span(w.start, w.end))
    inside.sort()
    speech = inside[len(inside) // 2] if inside else floor
    gaps = []
    for a, b in zip(words, words[1:]):
        if b.start - a.end >= MIN_GAP:
            # Word timestamps are loose, so the edges of a gap hold the tails of words: measure the inside
            # (GAP_EDGE trimmed each side) and take its loud end (75th percentile), so a laugh that fills
            # part of the pause still counts while one word tail does not.
            pad = min(GAP_EDGE, (b.start - a.end) / 4)
            vals = sorted(span(a.end + pad, b.start - pad))
            gaps.append({"start": round(a.end, 3), "end": round(b.start, 3),
                         "rms_db": round(vals[min(len(vals) - 1, int(len(vals) * 0.75))], 2)})
    return {"floor_db": round(floor, 2), "speech_db": round(speech, 2), "gaps": gaps,
            "duration": round(len(windows) * win, 3)}


def levels(wav, words) -> dict:
    """`work/levels.json`: {"floor_db", "speech_db", "gaps": [{"start","end","rms_db"}], "duration"}."""
    return summarize_levels(window_levels(wav), words)
