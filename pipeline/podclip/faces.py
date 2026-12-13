"""Find the two hosts' faces, propose crop boxes, and match diarization voices to seats.

The approach follows ghost1412/shorts-generator `engine/speaker_focus.py` (MIT licence): a YuNet face
detector (`cv2.FaceDetectorYN`, with Haar cascades as the fallback), host positions taken as the two
most common horizontal face centres over sampled frames, and active-speaker evidence from the frame
difference in the lower third of each face box, weighted by the audio loudness envelope. The code
here is written from that description, in this repo's style.

Pure functions (no I/O, no cv2/numpy; tested directly): `host_anchors`, `host_faces`, `host_boxes`,
`match_voices`, `same_setup`. I/O wrappers (cv2 and numpy are imported lazily, inside them, so the
core install stays stdlib + PyYAML): `detect`, `sample_faces`, `sample_mouth`, `loudness`.

Boxes and faces are `[x, y, w, h]` in source pixels. `side` is "left" or "right".
"""
from __future__ import annotations

import math
import os
from pathlib import Path
from statistics import median

from . import render

SIDES = ("left", "right")
RATE = 5                    # mouth and loudness samples per second
MIN_APART = 0.2             # hosts' face centres are at least this share of the frame width apart
WINDOW = 0.06               # face centres within this share of the width are the same host
MODEL_NAME = "face_detection_yunet_2023mar.onnx"
DETECT_WIDTH = 960          # frames are downscaled to this width before detection


# --- pure decisions -----------------------------------------------------------
def _cx(f) -> float:
    return f[0] + f[2] / 2


def host_anchors(frames_boxes: list[list], width: float) -> dict[str, float] | None:
    """The two most common horizontal face centres: {"left": cx, "right": cx}, or None.

    `frames_boxes`: per sampled frame, the face boxes found. A host must show up in a fair share of
    the frames (so stray detections are ignored) and the two must be >= MIN_APART * width apart.
    """
    n = len(frames_boxes)
    pts = sorted(_cx(f) for fs in frames_boxes for f in fs)
    if n == 0 or not pts:
        return None
    need = max(2, math.ceil(0.15 * n))
    win = WINDOW * width

    def densest(cands: list[float]) -> tuple[float, int] | None:
        best = None
        for c in cands:
            near = [p for p in cands if abs(p - c) <= win]
            if best is None or len(near) > best[1]:
                best = (float(median(near)), len(near))
        return best

    first = densest(pts)
    if first is None or first[1] < need:
        return None
    rest = [p for p in pts if abs(p - first[0]) >= MIN_APART * width]
    second = densest(rest) if rest else None
    if second is None or second[1] < need:
        return None
    a, b = sorted((first[0], second[0]))
    return {"left": a, "right": b}


def host_faces(anchors: dict[str, float], frames_boxes: list[list], width: float) -> dict[str, dict]:
    """Per side the median face box near its anchor and `seen`, the share of frames with that face."""
    out = {}
    for side in SIDES:
        near = []
        for fs in frames_boxes:
            hit = [f for f in fs if abs(_cx(f) - anchors[side]) <= 2 * WINDOW * width]
            if hit:  # one face per frame: the one closest to the anchor
                near.append(min(hit, key=lambda f: abs(_cx(f) - anchors[side])))
        face = [round(median(f[i] for f in near)) for i in range(4)] if near else None
        out[side] = {"face": face, "seen": len(near) / len(frames_boxes) if frames_boxes else 0.0}
    return out


def host_boxes(anchors: dict[str, float], faces: dict[str, list | None],
               frame: tuple[int, int]) -> dict[str, list[int]]:
    """Crop box per host: centred on the anchor, 9:16, tall enough for head, shoulders and headroom.

    Height is about 4.5 face heights, between 0.5 and 0.8 of the frame (the same 0.8 as the default
    seat boxes); the face sits at about a third of the box. Clamped to the frame, even numbers.
    """
    fw, fh = frame
    out = {}
    for side in SIDES:
        face = faces.get(side)
        h = min(0.8 * fh, max(0.5 * fh, 4.5 * face[3])) if face else 0.8 * fh
        w = min(h * 9 / 16, fw)
        cy = face[1] + face[3] / 2 if face else 0.4 * fh
        x = min(max(0.0, anchors[side] - w / 2), fw - w)
        y = min(max(0.0, cy - 0.35 * h), fh - h)
        out[side] = [int(x) // 2 * 2, int(y) // 2 * 2, int(w) // 2 * 2, int(h) // 2 * 2]
    return out


def face_of(host: dict) -> list:
    """The host's face box, or a guess inside its crop box when no face was found."""
    if host.get("face"):
        return host["face"]
    x, y, w, h = host["box"]
    return [x + w * 0.3, y + h * 0.1, w * 0.4, h * 0.3]


def match_voices(turns: list[tuple], mouth: list[dict], loudness: list[float] | None = None
                 ) -> tuple[dict[str, str], float]:
    """Which diarization label sits on which side, and how sure that is (0..1).

    `turns`: (start, end, label). `mouth`: samples `{"t": seconds, "left": e, "right": e}` of mouth
    movement. `loudness`: the audio envelope, one value per 1/RATE s from t=0 (None = unweighted).
    Per label, each sample inside one of its turns counts for `energy * loudness`; the label's score
    is (right - left) / (right + left). With two voices the answer is their score difference, so
    both mouths moving equally gives confidence 0 whatever the labels are.
    """
    def weight(t: float) -> float:
        if not loudness:
            return 1.0
        i = int(t * RATE)
        return loudness[i] if 0 <= i < len(loudness) else 0.0

    acc: dict[str, list[float]] = {}  # label -> [left, right, seconds spoken]
    for s, e, label in turns:
        a = acc.setdefault(label, [0.0, 0.0, 0.0])
        a[2] += e - s
        for m in mouth:
            if s <= m["t"] < e:
                w = weight(m["t"])
                a[0] += m["left"] * w
                a[1] += m["right"] * w
    score = {k: (v[1] - v[0]) / (v[0] + v[1]) if v[0] + v[1] > 0 else 0.0 for k, v in acc.items()}
    if not score:
        return {}, 0.0
    main = sorted(score, key=lambda k: -acc[k][2])[:2]
    voices = {k: "right" if s > 0 else "left" for k, s in score.items()}
    if len(main) == 2:
        a, b = main
        d = score[a] - score[b]  # > 0: a is the more "right" voice
        voices[a], voices[b] = ("right", "left") if d > 0 else ("left", "right")
        conf = abs(d)
    else:
        conf = abs(score[main[0]])
    return voices, round(min(1.0, conf / 0.8), 3)


def same_setup(a: dict, b: dict, tol: float = 0.05) -> bool:
    """Both setups frame the same hosts: boxes within tol * frame width, same frame size."""
    try:
        if list(a["frame"]) != list(b["frame"]):
            return False
        t = tol * a["frame"][0]
        return all(abs(p - q) <= t for side in SIDES
                   for p, q in zip(a["hosts"][side]["box"], b["hosts"][side]["box"]))
    except (KeyError, TypeError, ValueError):
        return False


# --- I/O wrappers (cv2 / numpy imported here only) ------------------------------
def _cv():
    try:
        import cv2
        import numpy as np
    except ImportError as e:  # pragma: no cover
        raise SystemExit("Face detection needs OpenCV: pip install 'podclip[faces]'") from e
    return cv2, np


def model_path() -> Path | None:
    for p in (os.environ.get("PODCLIP_YUNET"), "~/.cache/podclip/" + MODEL_NAME):
        if p and Path(p).expanduser().is_file():
            return Path(p).expanduser()
    return None


_detectors: dict = {}


def detect(frame) -> list[list[int]]:
    """Face boxes [x, y, w, h] in a BGR frame (numpy array). YuNet, or Haar cascades without the model."""
    cv2, _ = _cv()
    h, w = frame.shape[:2]
    model = model_path()
    if model:
        det = _detectors.get(("yunet", w, h))
        if det is None:
            det = _detectors[("yunet", w, h)] = cv2.FaceDetectorYN.create(str(model), "", (w, h), 0.7)
        _, found = det.detect(frame)
        return [[int(v) for v in f[:4]] for f in (found if found is not None else [])]
    cas = _detectors.get("haar")
    if cas is None:
        cas = _detectors["haar"] = cv2.CascadeClassifier(
            cv2.data.haarcascades + "haarcascade_frontalface_default.xml")
    gray = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
    return [[int(v) for v in f] for f in cas.detectMultiScale(gray, 1.1, 5, minSize=(max(24, w // 40),) * 2)]


def _frames(video, start, dur, fps, width):
    """(scale factor to source px, frames as numpy arrays) from render's ffmpeg decoder."""
    _, np = _cv()
    sw, sh, raw = render.frames(str(video), start, dur, fps, width)
    sw0 = render.probe(str(video))[0]
    return sw0 / sw, (np.frombuffer(b, np.uint8).reshape(sh, sw, 3) for b in raw)


def sample_faces(video, times: list[float]) -> list[list[list[int]]]:
    """Face boxes (source pixels) at each time."""
    out = []
    for t in times:
        scale, frames = _frames(video, t, 1.0, 1, DETECT_WIDTH)
        f = next(frames, None)
        out.append([[round(v * scale) for v in b] for b in detect(f)] if f is not None else [])
    return out


def sample_mouth(video, faces: dict[str, list], windows: list[tuple[float, float]],
                 max_window: float = 20.0) -> list[dict]:
    """Mouth movement per host at RATE fps inside each (start, end) window.

    Energy = mean absolute grey difference between consecutive frames in the lower third of the
    host's face box. Samples: {"t", "left", "right"}.
    """
    cv2, np = _cv()
    out = []
    for s, e in windows:
        scale, frames = _frames(video, s, min(e - s, max_window), RATE, DETECT_WIDTH)
        prev = None
        for i, fr in enumerate(frames):
            gray = cv2.cvtColor(fr, cv2.COLOR_BGR2GRAY).astype(np.float32)
            if prev is not None:
                m = {"t": s + i / RATE}
                for side in SIDES:
                    x, y, w, h = (v / scale for v in faces[side])
                    y0, y1, x0, x1 = int(y + 2 * h / 3), int(y + h), int(x), int(x + w)
                    reg, was = gray[y0:y1, x0:x1], prev[y0:y1, x0:x1]
                    m[side] = float(np.abs(reg - was).mean()) if reg.size else 0.0
                out.append(m)
            prev = gray
    return out


def loudness(audio) -> list[float]:
    """RMS envelope of the audio, one value per 1/RATE s, scaled to 0..1."""
    _, np = _cv()
    rate = 8000
    x = np.frombuffer(render.pcm(str(audio), rate), np.int16).astype(np.float32)
    step = rate // RATE
    n = len(x) // step
    env = np.sqrt((x[: n * step].reshape(n, step) ** 2).mean(axis=1)) if n else np.zeros(0)
    top = float(env.max()) if n else 0.0
    return [float(v) / top for v in env] if top > 0 else [0.0] * n
