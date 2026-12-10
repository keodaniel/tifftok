"""Decide which speaker is on screen: single shots, plus split screen for rapid exchanges.

Pure functions over the transcript, so the rules are easy to test and tune.
"""
from __future__ import annotations

from collections import defaultdict
from dataclasses import asdict, dataclass

from .config import Rules
from .transcript import Word


@dataclass
class Turn:
    speaker: str
    start: float
    end: float
    words: int


@dataclass
class Shot:
    start: float
    end: float
    layout: str              # "single" | "dual" | "wide"
    speakers: list[str]      # 1 for single, 2 for dual (top, bottom), none for wide

    @property
    def dur(self) -> float:
        return self.end - self.start

    def same_view(self, o: "Shot") -> bool:
        return self.layout == o.layout and self.speakers == o.speakers

    def to_dict(self):
        return asdict(self)


def turns(words: list[Word], cs: float, ce: float, gap: float) -> list[Turn]:
    out: list[Turn] = []
    for w in words:
        if w.speaker is None or w.end <= cs or w.start >= ce:
            continue
        s, e = max(w.start, cs), min(w.end, ce)
        if out and out[-1].speaker == w.speaker and s - out[-1].end <= gap:
            out[-1].end = max(out[-1].end, e)
            out[-1].words += 1
        else:
            out.append(Turn(w.speaker, s, e, 1))
    return out


def _drop_backchannels(ts: list[Turn], r: Rules) -> list[Turn]:
    real = [t for t in ts if not (t.end - t.start < r.backchannel_max and t.words <= r.backchannel_words)]
    if not real:
        real = ts
    merged: list[Turn] = []
    for t in real:  # A, "yeah", A  ->  A
        if merged and merged[-1].speaker == t.speaker:
            merged[-1].end = t.end
            merged[-1].words += t.words
        else:
            merged.append(Turn(t.speaker, t.start, t.end, t.words))
    return merged


def _dual_regions(ts: list[Turn], r: Rules, cs: float, ce: float) -> list[tuple[float, float, list[str]]]:
    """Sections with many speaker changes in a short window."""
    changes = [i for i in range(1, len(ts)) if ts[i].speaker != ts[i - 1].speaker]
    spans: list[list[float]] = []
    for a, i in enumerate(changes):
        window = [j for j in changes[a:] if ts[j].start - ts[i].start <= r.dual_window]
        if len(window) >= r.dual_switches:
            last = ts[window[-1]]
            s = max(cs, ts[i].start - r.lead)
            # stay split briefly into the last turn, then cut to whoever kept talking
            e = min(ce, last.end, last.start + r.min_shot)
            if spans and s <= spans[-1][1]:
                spans[-1][1] = max(spans[-1][1], e)
            else:
                spans.append([s, e])
    out = []
    for s, e in spans:
        if e - s < r.dual_min:  # pad short sections out to dual_min
            pad = (r.dual_min - (e - s)) / 2
            s, e = max(cs, s - pad), min(ce, e + pad)
        talk = defaultdict(float)
        for t in ts:
            talk[t.speaker] += max(0.0, min(t.end, e) - max(t.start, s))
        top = sorted(talk, key=lambda k: -talk[k])[:2]
        if len(top) == 2:
            top.sort(key=lambda k: next(t.start for t in ts if t.speaker == k))  # first talker on top
            out.append((s, e, top))
    return out


def _single_shots(ts: list[Turn], r: Rules, cs: float, ce: float) -> list[Shot]:
    shots = [Shot(cs, ce, "single", [ts[0].speaker])]
    for t in ts[1:]:
        cut = max(shots[-1].start, t.start - r.lead)
        shots[-1].end = cut
        shots.append(Shot(cut, ce, "single", [t.speaker]))
    return shots


def _overlay(shots: list[Shot], regions) -> list[Shot]:
    for s, e, spk in regions:
        out: list[Shot] = []
        for sh in shots:
            if sh.end <= s or sh.start >= e:
                out.append(sh)
                continue
            if sh.start < s:
                out.append(Shot(sh.start, s, sh.layout, sh.speakers))
            if sh.end > e:
                out.append(Shot(e, sh.end, sh.layout, sh.speakers))
        out.append(Shot(s, e, "dual", spk))
        shots = sorted(out, key=lambda x: x.start)
    return shots


def _merge_same(shots: list[Shot]) -> list[Shot]:
    out: list[Shot] = []
    for sh in shots:
        if out and out[-1].same_view(sh):
            out[-1].end = sh.end
        else:
            out.append(Shot(sh.start, sh.end, sh.layout, list(sh.speakers)))
    return out


def _enforce_min(shots: list[Shot], min_shot: float) -> list[Shot]:
    shots = _merge_same(shots)
    while len(shots) > 1:
        i = min(range(len(shots)), key=lambda k: shots[k].dur)
        if shots[i].dur >= min_shot:
            break
        if i == 0:
            shots[1].start = shots[0].start
        else:
            shots[i - 1].end = shots[i].end
        del shots[i]
        shots = _merge_same(shots)
    return shots


def plan(words: list[Word], cs: float, ce: float, r: Rules, default: str) -> list[Shot]:
    """Shot list covering [cs, ce]. `words` must carry configured speaker names (not raw labels)."""
    ts = turns(words, cs, ce, r.turn_gap)
    if not ts:
        return [Shot(cs, ce, "single", [default])]
    ts = _drop_backchannels(ts, r)
    shots = _single_shots(ts, r, cs, ce)
    shots = _overlay(shots, _dual_regions(ts, r, cs, ce))
    shots = _enforce_min(shots, r.min_shot)
    for sh in shots:
        sh.start, sh.end = round(sh.start, 3), round(sh.end, 3)
    return shots


LAYOUTS = ("active_speaker", "split", "wide")


def apply_layout(shots: list[Shot], layout: str, cs: float, ce: float, speakers: list[str]) -> list[Shot]:
    """Per-clip layout override. `shots` is the switching plan; `speakers` the configured names in order.

    active_speaker: unchanged. split: one split-screen shot of the two speakers on screen longest
    (one speaker configured: a single shot). wide: one full-frame shot with a blurred fill.
    """
    if layout == "wide":
        return [Shot(cs, ce, "wide", [])]
    if layout != "split":
        return shots
    if len(speakers) < 2:
        return [Shot(cs, ce, "single", list(speakers[:1]) or (shots[0].speakers[:1] if shots else []))]
    weight = {s: 0.0 for s in speakers}
    first: dict[str, float] = {}
    for sh in shots:
        for s in sh.speakers:
            if s in weight:
                weight[s] += sh.dur
                first.setdefault(s, sh.start)
    ranked = sorted(speakers, key=lambda s: (-weight[s], speakers.index(s)))[:2]
    ranked.sort(key=lambda s: (first.get(s, float("inf")), speakers.index(s)))  # first on screen on top
    return [Shot(cs, ce, "dual", ranked)]
