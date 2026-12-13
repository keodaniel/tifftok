"""Full-episode picture plan (task 07): shots on the edited timeline, render chunks.

Pure decisions, no ffmpeg (render.py does the encoding). Shots are on the *edited* timeline and
carry their source range so the renderer can trim the original file:

    {"start", "end", "src_start", "src_end", "framing", "crop": [x, y, w, h]}

`framing` is `wide` (whole frame) or `close_<side>` (a 16:9 punch-in on that host's face; `side` is
`left`/`right` as in setup.json). A shot never spans a join (a cut between two keep pieces).
"""
from __future__ import annotations

import hashlib
import heapq
import json
from bisect import bisect_right
from pathlib import Path

from . import edit as editlib
from . import faces, shots as shotlib
from .config import Rules
from .transcript import Word

HOLD = 1.5        # after a speaker change stay wide this long before closing in
MAX_CLOSE = 20.0  # a close-up never lasts longer than this
OUT_W, OUT_H = 1920, 1080
RENDER_VERSION = "1"  # bump when render settings change so chunk files are rebuilt
UNKNOWN = "?"


def punch(frame_w: int) -> float:
    """Punch-in factor: 2x from 4K (never upscaled); 1.3x otherwise (upscaled when the source is < 1920 wide)."""
    return 2.0 if frame_w / 2 >= OUT_W else 1.3


def warning(frame_w: int, frame_h: int) -> str | None:
    """A message when close-ups have to be upscaled (source narrower than 1920 px after the punch-in)."""
    if frame_w / punch(frame_w) < OUT_W - 1:
        return (f"Source is {frame_w}x{frame_h}: close-ups are a {punch(frame_w):g}x punch-in scaled up to "
                f"{OUT_W}x{OUT_H}, so they look softer. Shoot in 4K for sharp close-ups.")
    return None


def _even(v: float) -> int:
    return int(v) // 2 * 2


def close_crop(face: list, frame_w: int, frame_h: int) -> list[int]:
    """16:9 crop `frame_w / punch` wide centred on the face centre, kept inside the frame."""
    cw = _even(frame_w / punch(frame_w))
    ch = _even(cw * 9 / 16)
    if ch > frame_h:
        ch = _even(frame_h)
        cw = _even(ch * 16 / 9)
    cx, cy = face[0] + face[2] / 2, face[1] + face[3] / 2
    x = min(max(0.0, cx - cw / 2), frame_w - cw)
    y = min(max(0.0, cy - ch / 2), frame_h - ch)
    return [_even(x), _even(y), cw, ch]


def _side_of(label: str | None, setup: dict) -> str:
    if label is None:
        return UNKNOWN
    side = (setup.get("voices") or {}).get(label, label)
    return side if side in (setup.get("hosts") or {}) else UNKNOWN


def _edited_words(tl: editlib.Timeline, words: list[Word], setup: dict) -> list[Word]:
    out = []
    for w in words:
        if tl.piece_index((w.start + w.end) / 2) is None:
            continue
        s, e = tl.to_edited(w.start), tl.to_edited(w.end)
        out.append(Word(s, max(e, s), w.text, _side_of(w.speaker, setup)))
    return out


def _joins(tl: editlib.Timeline) -> list[float]:
    return tl.offsets[1:]


def plan(edit: dict, words: list[Word], setup: dict | None, frame_w: int, frame_h: int,
         rules: Rules) -> list[dict]:
    """Shots on the edited timeline (see module doc). Without `setup` everything is wide."""
    tl = editlib.Timeline(edit["keep"])
    dur = tl.duration
    if dur <= 0:
        return []
    hold, min_shot = max(HOLD, rules.min_shot), rules.min_shot
    joins = _joins(tl)
    framings: list[tuple[float, float, str]] = []  # runs: (start, end, framing)

    turns: list[shotlib.Turn] = []
    if setup and setup.get("hosts"):
        ws = _edited_words(tl, words, setup)
        turns = shotlib.turns(ws, 0.0, dur, rules.turn_gap)
        if turns:
            turns = shotlib._drop_backchannels(turns, rules)
    if not turns:
        framings = [(0.0, dur, "wide")]
    else:
        # when each turn takes over: a join between the old and new speaker's words, else `lead` before the first word
        starts = [0.0]
        for prev, t in zip(turns, turns[1:]):
            at = next((j for j in joins if prev.end <= j <= t.start), None)
            starts.append(at if at is not None else max(t.start - rules.lead, starts[-1] + 1e-3))
        ends = starts[1:] + [dur]
        heap: list[tuple] = []
        for i, s in enumerate(starts):
            heapq.heappush(heap, (s, 0, i, "turn", None))
        change_times = set(starts[1:])
        for j in joins:
            if j not in change_times:
                heapq.heappush(heap, (j, 1, -1, "join", None))
        cur, since, run_id = "wide", 0.0, 0
        turn = 0

        def host_framing(i: int) -> str | None:
            spk = turns[i].speaker
            return None if spk == UNKNOWN else f"close_{spk}"

        def switch(t: float, f: str):
            nonlocal cur, since, run_id
            if f == cur or t <= since:
                return
            framings.append((since, t, cur))
            cur, since, run_id = f, t, run_id + 1
            if f != "wide":
                heapq.heappush(heap, (t + MAX_CLOSE, 3, run_id, "max", None))

        while heap:
            t, _, ref, kind, _x = heapq.heappop(heap)
            if t >= dur - 1e-6:
                continue
            if kind == "turn":
                turn = ref
                if turn:
                    if t - since >= min_shot or cur == "wide":
                        switch(t, "wide")
                    else:  # the close-up just started: let it finish its minimum, then go wide
                        heapq.heappush(heap, (since + min_shot, 0, ref, "turn", None))
                        continue
                # close in once the hold has passed, if the turn lasts long enough afterwards
                if ends[turn] - (t + hold) >= min_shot and host_framing(turn):
                    heapq.heappush(heap, (t + hold, 2, turn, "hold", None))
            elif kind == "hold":
                if ref == turn and cur == "wide" and host_framing(turn):
                    switch(t, host_framing(turn))
            elif kind == "max":
                if ref == run_id and cur != "wide":
                    switch(t, "wide")
            else:  # a jump cut inside one speaker's turn: change the framing to hide it
                if t - since < min_shot:
                    continue
                if cur != "wide":
                    switch(t, "wide")
                elif (host_framing(turn) and t - starts[turn] >= hold
                      and ends[turn] - t >= min_shot):
                    switch(t, host_framing(turn))
        framings.append((since, dur, cur))

    face = {}
    for side, host in ((setup or {}).get("hosts") or {}).items():
        face[side] = close_crop(faces.face_of(host), frame_w, frame_h)
    full = [0, 0, frame_w, frame_h]
    out: list[dict] = []
    for fs, fe, framing in framings:
        crop = full if framing == "wide" else face[framing[len("close_"):]]
        cuts = [fs] + [j for j in joins if fs < j < fe] + [fe]
        for a, b in zip(cuts, cuts[1:]):
            if b - a <= 1e-6:
                continue
            out.append({"start": round(a, 3), "end": round(b, 3),
                        "src_start": round(tl.to_source(a), 3),
                        "src_end": round(tl.to_source(a) + (b - a), 3),
                        "framing": framing, "crop": list(crop)})
    return out


# --- chunks ------------------------------------------------------------------------
def shot_key(sh: dict) -> list:
    return [round(sh["src_start"], 3), round(sh["src_end"], 3), sh["framing"], list(sh["crop"])]


def chunk_name(shots: list[dict]) -> str:
    blob = json.dumps([RENDER_VERSION] + [shot_key(s) for s in shots])
    return "chunk_" + hashlib.sha1(blob.encode()).hexdigest()[:10]


def chunks(shots: list[dict], target: float = 300.0) -> list[dict]:
    """Group shots into chunks of about `target` edited seconds, split only at shot boundaries.

    Chunks are cut on a grid in *source* time (window = target / share of the source kept, rounded), so
    restoring a cut changes only the chunk that holds it and later chunks keep their names and files.
    """
    if not shots:
        return []
    edited = sum(s["end"] - s["start"] for s in shots)
    span = shots[-1]["src_end"] - shots[0]["src_start"]
    share = min(1.0, max(0.05, round(edited / span / 0.05) * 0.05)) if span > 0 else 1.0
    window = max(1.0, round(target / share))
    groups: dict[int, list[dict]] = {}
    for sh in shots:
        groups.setdefault(int(sh["src_start"] // window), []).append(sh)
    return [{"name": chunk_name(g), "shots": g} for _, g in sorted(groups.items())]


def sync_chunks(chunk_list: list[dict], directory: str | Path) -> list[dict]:
    """Chunks whose file is missing in `directory`; chunk_*.mp4 files no current chunk owns are deleted."""
    d = Path(directory)
    d.mkdir(parents=True, exist_ok=True)
    want = {c["name"] + ".mp4" for c in chunk_list}
    for f in d.glob("chunk_*.mp4"):
        if f.name not in want:
            f.unlink()
    for f in d.glob("chunk_*.mp4.tmp"):
        f.unlink()
    return [c for c in chunk_list if not (d / (c["name"] + ".mp4")).is_file()]
