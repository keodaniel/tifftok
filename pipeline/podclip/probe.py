"""Input check: is the source a plain H.264 SDR file the pipeline can handle?

`probe` runs ffprobe; `problems` (blocking) and `warnings` (not blocking) are pure and return
plain-English messages for Tiff.
"""
from __future__ import annotations

import json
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
