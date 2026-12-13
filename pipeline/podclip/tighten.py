"""Full-episode cut decisions (task 07): transcript + audio levels -> `work/edit.json`. Pure, no media.

Rules (docs/tasks/07-full-episode.md): standalone fillers are cut at a clause edge or when two in a
row, else hidden (kept in sound, dropped from subtitles); pauses are shortened per profile unless
loud (laugh/reaction); pieces get 0.10 s head and 0.22 s tail padding and never run into a
neighbouring word; no piece shorter than 1.2 s.
"""
from __future__ import annotations

import re

from . import edit as E

FILLERS = {"um", "uh", "er", "erm", "ah", "hmm", "mm"}
HEAD, TAIL = 0.10, 0.22
MIN_PIECE = 1.2
CLAUSE_GAP = 0.15
LOUD_DB = 10.0        # gap >= floor + this is kept whole
MIN_SNR_DB = 8.0      # speech - floor below this: level test unreliable, keep all pauses
LONG_SHORT_WORD = 1.0  # a word of <= 4 letters lasting longer than this is flagged
PROFILES = ("light", "balanced", "tight")


def _norm(text: str) -> str:
    return re.sub(r"[^\w]", "", text.lower())


def is_filler(text: str) -> bool:
    return _norm(text) in FILLERS


def pause_target(gap: float, profile: str) -> float | None:
    """Target length for a pause of `gap` seconds under the spec table, or None to keep it."""
    if profile not in PROFILES:
        raise ValueError(f"unknown profile {profile!r}; use one of {', '.join(PROFILES)}")
    if gap < 0.7:
        return 0.3 if profile == "tight" and gap > 0.45 else None
    if gap <= 3:
        return {"light": None, "balanced": 0.5, "tight": 0.3}[profile]
    return {"light": 1.0, "balanced": 0.7, "tight": 0.3}[profile]


def _gap_rms(levels: dict, a: float, b: float) -> float | None:
    best, dist = None, 0.06
    for g in levels.get("gaps", []):
        d = abs(g["start"] - a) + abs(g["end"] - b)
        if d < dist:
            best, dist = g["rms_db"], d
    return best


def tighten(words: list, levels: dict, profile: str = "balanced", restored=frozenset(), tangents=None) -> dict:
    if profile not in PROFILES:
        raise ValueError(f"unknown profile {profile!r}; use one of {', '.join(PROFILES)}")
    restored = set(restored)
    ws = sorted(words, key=lambda w: (w.start, w.end))
    src_dur = float(levels.get("duration") or (ws[-1].end + 1.0 if ws else 0.0))
    floor, speech = levels.get("floor_db", -60.0), levels.get("speech_db", -30.0)
    flags: list[dict] = []
    low_snr = speech - floor < MIN_SNR_DB
    if low_snr:
        flags.append({"at": 0.0, "why": f"speech is only {speech - floor:.1f} dB over the noise floor; pauses kept"})

    # --- fillers: group runs, decide cut vs hidden
    regions: list[dict] = []   # {start, end, kind, text}
    hidden: list[dict] = []
    skip_gap: set[int] = set()  # gap index i = between ws[i] and ws[i+1], already handled by a filler cut
    is_f = [is_filler(w.text) for w in ws]
    i = 0
    while i < len(ws):
        if not is_f[i]:
            i += 1
            continue
        j = i
        while j + 1 < len(ws) and is_f[j + 1]:
            j += 1
        prev = ws[i - 1] if i > 0 else None
        nxt = ws[j + 1] if j + 1 < len(ws) else None
        gb = ws[i].start - prev.end if prev else 1.0
        ga = nxt.start - ws[j].end if nxt else 1.0
        edge = (j > i or prev is None or nxt is None or gb >= CLAUSE_GAP or ga >= CLAUSE_GAP
                or re.search(r"[.,;:!?…\-—]$", prev.text.strip()) is not None
                or re.search(r"[.,;:!?…\-—]$", ws[j].text.strip()) is not None)
        if edge:
            a = prev.end + min(TAIL, gb) if prev else ws[i].start
            b = nxt.start - min(HEAD, ga) if nxt else ws[j].end
            if prev and a > ws[i].start:
                a = ws[i].start
            if nxt and b < ws[j].end:
                b = ws[j].end
            if b - a > 1e-3:
                regions.append({"start": a, "end": b, "kind": "filler",
                                "text": " ".join(_norm(w.text) for w in ws[i:j + 1])})
            skip_gap.update(range(max(i - 1, 0), j + 1))
        else:
            for w in ws[i:j + 1]:
                hidden.append({"start": round(w.start, 3), "end": round(w.end, 3), "text": _norm(w.text)})
        i = j + 1

    # --- pauses
    if not low_snr:
        for k in range(len(ws) - 1):
            if k in skip_gap:
                continue
            a_w, b_w = ws[k], ws[k + 1]
            gap = b_w.start - a_w.end
            target = pause_target(gap, profile)
            if target is None:
                continue
            rms = _gap_rms(levels, a_w.end, b_w.start)
            if rms is not None and rms >= floor + LOUD_DB:
                continue
            remain = max(target, HEAD + TAIL)
            extra = (remain - HEAD - TAIL) / 2
            a, b = a_w.end + TAIL + extra, b_w.start - HEAD - extra
            if b - a > 1e-3:
                regions.append({"start": a, "end": b, "kind": "pause", "text": ""})

    # --- approved tangents (task 11): whole stretches, edges snapped to word boundaries
    tcuts: list[dict] = []
    for t in sorted(tangents or [], key=lambda t: t["start"]):
        if t.get("decision", "cut") != "cut":
            continue
        prev = next((w for w in reversed(ws) if (w.start + w.end) / 2 < t["start"]), None)
        nxt = next((w for w in ws if (w.start + w.end) / 2 >= t["end"]), None)
        a = min(prev.end + TAIL, t["start"]) if prev else t["start"]
        b = max(nxt.start - HEAD, t["end"]) if nxt else t["end"]
        a, b = max(0.0, a), min(src_dur, b) if src_dur else b
        if b - a <= 1e-3:
            continue
        regions = [r for r in regions if r["end"] <= a or r["start"] >= b]
        hidden = [h for h in hidden if not (h["start"] < b and h["end"] > a)]
        flags = [f for f in flags if not (a <= f["at"] < b)]
        tcuts.append({"start": a, "end": b, "kind": "tangent", "text": str(t.get("topic") or ""),
                      "id": E.cut_id("tangent", t["start"])})
    regions += tcuts

    # --- flags
    for w, f in zip(ws, is_f):
        letters = len(_norm(w.text))
        if not f and letters <= 4 and w.end - w.start > LONG_SHORT_WORD:
            flags.append({"at": round(w.start, 3), "why": f"word '{_norm(w.text)}' lasts {w.end - w.start:.1f} s"})

    # --- cuts with stable ids; restored ones stay in `cuts` but are kept in `keep`
    cuts = []
    for r in sorted(regions, key=lambda r: r["start"]):
        a, b = max(0.0, r["start"]), min(src_dur, r["end"]) if src_dur else r["end"]
        if b - a <= 1e-3:
            continue
        cid = r.get("id") or E.cut_id(r["kind"], a)
        cuts.append({"id": cid, "start": round(a, 3), "end": round(b, 3), "kind": r["kind"],
                     "text": r["text"], "restored": cid in restored})
    # cuts must not overlap each other
    clean: list[dict] = []
    for c in cuts:
        if clean and c["start"] < clean[-1]["end"]:
            continue
        clean.append(c)
    cuts = clean

    # --- keep = complement of active cuts; merge pieces < MIN_PIECE by dropping an adjacent cut
    def complement(active: list[dict]) -> list[list[float]]:
        out, t = [], 0.0
        for c in active:
            out.append([t, c["start"]])
            t = c["end"]
        out.append([t, src_dur])
        return [p for p in out if p[1] - p[0] > 1e-6]

    while True:
        active = [c for c in cuts if not c["restored"]]
        pieces: list[list[float]] = []
        t = 0.0
        for c in active:
            pieces.append([t, c["start"]])
            t = c["end"]
        pieces.append([t, src_dur])
        short = next((n for n, p in enumerate(pieces) if p[1] - p[0] < MIN_PIECE and len(pieces) > 1), None)
        if short is None:
            break
        adj = [n for n in (short - 1, short) if 0 <= n < len(active)]
        drop = min(adj, key=lambda n: active[n]["end"] - active[n]["start"])
        cuts.remove(active[drop])

    keep = E.normalise(complement([c for c in cuts if not c["restored"]]))
    return {"profile": profile, "source_duration": round(src_dur, 3),
            "duration": round(E.duration(keep), 3),
            "keep": [[round(s, 3), round(e, 3)] for s, e in keep],
            "cuts": cuts, "hidden": hidden, "flags": sorted(flags, key=lambda f: f["at"])}
