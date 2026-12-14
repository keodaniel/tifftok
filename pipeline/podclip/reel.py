"""A Reel's playback: the stretches it skips, its cold open, and the pieces that play, in order.

Pure functions on clip dicts (task 19). A clip without `skip` or `cold_open` plays [start, end],
exactly as before. All times are source seconds.
"""
from __future__ import annotations

from .transcript import Word

MAX_SKIPS = 2          # skips the AI may propose per Reel
MAX_EDIT_SKIPS = 4     # skips a person may add in the editor
MIN_SKIP = 2.0         # a skip shorter than this isn't worth a join
COLD_MIN, COLD_MAX = 1.0, 15.0
COLD_NOT_AT_START = 1.0  # a cold open starting this close to `start` is already the opening
MIN_PIECE = 0.3
EDGE_PAD = 0.3         # an edge sits in the gap between words, at most this far from the nearer word
MODES = ("repeat", "move")

# Words that point back to something before the cut. A Reel should not open on one.
BAD_OPENERS = frozenset({
    "so", "and", "but", "that", "this", "it", "they", "yeah", "yes", "right", "exactly", "which",
    "because", "also", "then", "well", "like", "um", "uh", "or", "plus", "anyway",
})


def _norm(text: str) -> str:
    return "".join(ch for ch in text.lower() if ch.isalpha() or ch == "'")


def opens_badly(words: list[Word], start: float, openers=BAD_OPENERS) -> bool:
    """True when the first word at or after `start` (by midpoint) points back."""
    first = next((w for w in words if (w.start + w.end) / 2 >= start), None)
    return first is not None and _norm(first.text) in openers


def _ranges(v) -> list[list[float]]:
    out = []
    for r in v or []:
        try:
            a, b = float(r[0]), float(r[1])
        except (TypeError, ValueError, IndexError, KeyError):
            continue
        if b > a:
            out.append([a, b])
    return sorted(out)


def _cold(clip: dict) -> dict | None:
    c = clip.get("cold_open")
    if not isinstance(c, dict):
        return None
    try:
        a, b = float(c["start"]), float(c["end"])
    except (KeyError, TypeError, ValueError):
        return None
    return {"start": a, "end": b, "mode": c.get("mode") if c.get("mode") in MODES else "repeat"} if b > a else None


def _subtract(ranges: list[list[float]], holes: list[list[float]]) -> list[list[float]]:
    out = [list(r) for r in ranges]
    for ha, hb in holes:
        nxt = []
        for a, b in out:
            if hb <= a or ha >= b:
                nxt.append([a, b])
                continue
            if ha > a:
                nxt.append([a, ha])
            if hb < b:
                nxt.append([hb, b])
        out = nxt
    return [[round(a, 3), round(b, 3)] for a, b in out if b - a >= MIN_PIECE]


def keep(clip: dict) -> list[list[float]]:
    """The body: [start, end] minus the skips, minus the cold open when it is moved."""
    holes = _ranges(clip.get("skip"))
    c = _cold(clip)
    if c and c["mode"] == "move":
        holes.append([c["start"], c["end"]])
    return _subtract([[float(clip["start"]), float(clip["end"])]], sorted(holes))


def pieces(clip: dict) -> list[list[float]]:
    """Source ranges in playback order: the cold open (if any), then the body."""
    c = _cold(clip)
    head = [[round(c["start"], 3), round(c["end"], 3)]] if c else []
    return head + keep(clip)


def duration(clip: dict) -> float:
    return round(sum(b - a for a, b in pieces(clip)), 3)


def body_duration(clip: dict) -> float:
    return round(sum(b - a for a, b in keep(clip)), 3)


def gap_edge(words: list[Word], t: float, side: str) -> float:
    """Move `t` into the gap between words: `side='before'` the word starting nearest t, 'after' the word
    ending nearest t. Midpoint of the gap, at most EDGE_PAD from the word."""
    if not words:
        return t
    if side == "before":
        i = min(range(len(words)), key=lambda k: abs(words[k].start - t))
        prev_end = words[i - 1].end if i > 0 else words[i].start - EDGE_PAD
        return round(max(words[i].start - EDGE_PAD, (prev_end + words[i].start) / 2), 3)
    i = min(range(len(words)), key=lambda k: abs(words[k].end - t))
    next_start = words[i + 1].start if i + 1 < len(words) else words[i].end + EDGE_PAD
    return round(min(words[i].end + EDGE_PAD, (words[i].end + next_start) / 2), 3)


def normalise(clip: dict, words: list[Word] | None = None, max_skips: int = MAX_EDIT_SKIPS) -> dict:
    """The clip with valid `skip` and `cold_open` (bad ones dropped, never the clip). Edges snapped
    into word gaps when `words` is given. Always sets both keys."""
    s, e = float(clip["start"]), float(clip["end"])
    ws = [w for w in (words or []) if w.end > s - 1 and w.start < e + 1]
    skips: list[list[float]] = []
    for a, b in _ranges(clip.get("skip")):
        if ws:
            a, b = gap_edge(ws, a, "before"), gap_edge(ws, b, "after")
        a, b = max(a, s), min(b, e)
        if b - a < MIN_SKIP or a <= s + MIN_PIECE or b >= e - MIN_PIECE:
            continue
        if skips and a <= skips[-1][1]:
            skips[-1][1] = max(skips[-1][1], b)
            continue
        skips.append([round(a, 3), round(b, 3)])
    skips = skips[:max_skips]
    out = {**clip, "skip": skips, "cold_open": None}
    c = _cold(clip)
    if c:
        a, b = c["start"], c["end"]
        if ws:
            a, b = gap_edge(ws, a, "before"), gap_edge(ws, b, "after")
        inside_kept = any(ka - 0.05 <= a and b <= kb + 0.05 for ka, kb in _subtract([[s, e]], skips))
        if COLD_MIN <= b - a <= COLD_MAX and a >= s + COLD_NOT_AT_START and b <= e and inside_kept:
            out["cold_open"] = {"start": round(a, 3), "end": round(b, 3), "mode": c["mode"]}
    return out
