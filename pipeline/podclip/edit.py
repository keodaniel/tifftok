"""Edit decision list for the full episode (task 07): `work/edit.json` and source <-> edited time.

Shape (docs/tasks/07-full-episode.md):
    {"profile": "balanced", "source_duration": 3721.4, "duration": 3302.8,
     "keep": [[0.0, 12.31], [12.84, 47.02]],
     "cuts": [{"id": "c1a2b3c4", "start": 12.31, "end": 12.84, "kind": "filler", "text": "um", "restored": false}],
     "hidden": [{"start": 102.40, "end": 102.61, "text": "uh"}],
     "flags": [{"at": 803.2, "why": "word 'the' lasts 1.6 s"}]}

`keep` is source time, sorted and non-overlapping. Every helper here is pure.
"""
from __future__ import annotations

import hashlib
import json
from bisect import bisect_right
from pathlib import Path


def cut_id(kind: str, start: float) -> str:
    """Stable id from kind + start rounded to 0.1 s, so a restore survives a re-run."""
    return "c" + hashlib.sha1(f"{kind}:{round(start, 1):.1f}".encode()).hexdigest()[:8]


def normalise(keep: list) -> list[list[float]]:
    """Sort, drop empty ranges and merge overlapping or touching ones."""
    out: list[list[float]] = []
    for s, e in sorted((float(a), float(b)) for a, b in keep):
        if e <= s:
            continue
        if out and s <= out[-1][1] + 1e-6:
            out[-1][1] = max(out[-1][1], e)
        else:
            out.append([s, e])
    return out


def duration(keep: list) -> float:
    return sum(e - s for s, e in keep)


class Timeline:
    """Maps source time to edited time and back for a list of keep ranges."""

    def __init__(self, keep: list):
        self.keep = normalise(keep)
        self.starts = [s for s, _ in self.keep]
        self.offsets: list[float] = []  # edited time at the start of each piece
        t = 0.0
        for s, e in self.keep:
            self.offsets.append(t)
            t += e - s
        self.duration = t

    def to_edited(self, t: float) -> float:
        """Edited time of source time `t`. A time inside a cut maps to the join (start of the next piece)."""
        i = bisect_right(self.starts, t) - 1
        if i < 0:
            return 0.0
        s, e = self.keep[i]
        return self.offsets[i] + min(t, e) - s

    def to_source(self, t: float) -> float:
        """Source time of edited time `t` (a time on a join maps to the start of the later piece)."""
        if not self.keep:
            return 0.0
        i = max(0, bisect_right(self.offsets, t) - 1)
        s, e = self.keep[i]
        return min(e, s + t - self.offsets[i])

    def kept(self, start: float, end: float) -> float:
        """Seconds of source range [start, end] that survive the edit."""
        return sum(max(0.0, min(e, end) - max(s, start)) for s, e in self.keep)

    def piece_index(self, t: float) -> int | None:
        """Index of the keep piece holding source time `t`, or None if `t` was cut."""
        i = bisect_right(self.starts, t) - 1
        if i >= 0 and t <= self.keep[i][1]:
            return i
        return None


def to_edited(edit: dict, t: float) -> float:
    return Timeline(edit["keep"]).to_edited(t)


def load(path: str | Path) -> dict:
    return json.loads(Path(path).read_text())


def save(edit: dict, path: str | Path) -> None:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(edit, indent=1))


def _overrides(path: str | Path) -> dict:
    p = Path(path)
    if not p.is_file():
        return {}
    data = json.loads(p.read_text())
    return data if isinstance(data, dict) else {}


def load_overrides(path: str | Path) -> set[str]:
    """`work/edit_overrides.json`: {"restored": ["c1a2b3c4", ...], "added": [...]}. Missing file = nothing restored."""
    return {str(x) for x in _overrides(path).get("restored", [])}


def load_added(path: str | Path) -> list[dict]:
    """Manual cuts from the same file: [{"id", "start", "end"}, ...]; older files without "added" give []."""
    out = []
    for m in _overrides(path).get("added", []) or []:
        try:
            out.append({"id": str(m["id"]), "start": float(m["start"]), "end": float(m["end"])})
        except (KeyError, TypeError, ValueError):
            continue
    return out


def save_overrides(restored: set[str] | list[str], path: str | Path, added: list[dict] | None = None) -> None:
    p = Path(path)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps({"restored": sorted(set(restored)),
                             "added": [{"id": m["id"], "start": m["start"], "end": m["end"]} for m in added or []]}, indent=1))
