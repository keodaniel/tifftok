"""Full-episode cut decisions (task 07): transcript + audio levels -> `work/edit.json`. Pure, no media.

Rules (docs/tasks/07-full-episode.md): standalone fillers are cut at a clause edge or when two in a
row, else hidden (kept in sound, dropped from subtitles); pauses are shortened per profile unless
loud (laugh/reaction); pieces get 0.10 s head and 0.22 s tail padding and never run into a
neighbouring word; no piece shorter than 1.2 s.

Task 18 adds retake cuts (`retakes.py`), a voice-activity safety net (pause and filler cuts are shrunk off speech
the transcript missed) and a `tier` (`auto` | `review`) plus `why` on every cut. Rules: docs/tasks/18-cut-review.md.
"""
from __future__ import annotations

import re

from . import edit as E
from . import retakes as R
from . import vad as V

FILLERS = {"um", "uh", "er", "erm", "ah", "hmm", "mm"}
HEAD, TAIL = 0.10, 0.22
MIN_PIECE = 1.2
CLAUSE_GAP = 0.15
LOUD_DB = 10.0        # gap >= floor + this is kept whole
MIN_SNR_DB = 8.0      # speech - floor below this: level test unreliable, keep all pauses
LONG_SHORT_WORD = 1.0  # a word of <= 4 letters lasting longer than this is flagged
VAD_PAD = 0.10        # speech segments padded this much each side before a cut may touch them
MIN_FREE = 0.10       # a pause/filler cut with less than this left after trimming is dropped
FILLER_ALLOW = 0.05   # speech within this of the filler's own words is allowed inside its cut
QUIET_DB = 6.0        # pause gap RMS must be below floor + this to be auto
LONG_GAP = 5.0        # longer original gaps are reviewed
TIGHT_GAP = 0.08      # filler neighbours closer than this are reviewed
NEAR_LOUD = 2.0       # cuts this close to a kept-loud gap are reviewed
REACTION_FILLERS = {"hmm", "mm", "ah"}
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


def tighten(words: list, levels: dict, profile: str = "balanced", restored=frozenset(), tangents=None,
            vad=None, auto_apply: bool = True, retakes: bool = True, added=None) -> dict:
    """`vad`: speech segments `[[s, e], ...]` in source seconds, or None when the voice check did not run.
    `added`: manual cuts `[{"id", "start", "end"}, ...]` from the editor; they become kind "manual" cuts."""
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
                                "text": " ".join(_norm(w.text) for w in ws[i:j + 1]),
                                "allow": (ws[i].start - FILLER_ALLOW, ws[j].end + FILLER_ALLOW),
                                "gb": gb if prev else None, "ga": ga if nxt else None})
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
                regions.append({"start": a, "end": b, "kind": "pause", "text": "", "gap": gap, "rms": rms})

    # --- voice check: shrink pause/filler cuts off speech the transcript missed (task 18)
    padded = V.pad(vad, VAD_PAD) if vad is not None else None
    trimmed = dropped = 0
    if padded is not None:
        kept_regions = []
        for r in regions:
            segs = padded
            if r.get("allow"):  # speech wholly inside the filler's own words is the filler itself
                a0, a1 = r["allow"]
                segs = V.pad([s for s in vad if not (s[0] >= a0 and s[1] <= a1)], VAD_PAD)
            free = V.free_ranges(r["start"], r["end"], segs)
            best = max(free, key=lambda f: f[1] - f[0], default=None)
            if best is None or best[1] - best[0] < MIN_FREE:
                dropped += 1
                continue
            if abs(best[0] - r["start"]) > 1e-3 or abs(best[1] - r["end"]) > 1e-3:
                trimmed += 1
                r["trimmed"] = True
                r["start"], r["end"] = best
            kept_regions.append(r)
        regions = kept_regions

    # --- retakes: restarted sentences replace the fillers and pauses they overlap
    rcuts: list[dict] = []
    if retakes:
        by_start: dict[float, int] = {}
        for n, w in enumerate(ws):
            by_start.setdefault(w.start, n)
        for rt in R.find(ws):
            i0, j0 = by_start.get(rt["start"]), by_start.get(rt["end"])
            if i0 is None:
                continue
            prev = ws[i0 - 1] if i0 > 0 else None
            a = rt["start"]
            if prev:
                a = min(prev.end + min(TAIL, rt["start"] - prev.end), rt["start"])
            if j0 is not None:
                b = ws[j0].start - min(HEAD, max(0.0, ws[j0].start - ws[j0 - 1].end))
                b = max(b, ws[j0 - 1].end)
            else:
                b = max(w.end for w in ws[i0:]) if rt["end"] <= rt["start"] else rt["end"]
            if b - a <= 1e-3 or (rcuts and a < rcuts[-1]["end"]):
                continue
            rcuts.append({"start": a, "end": b, "kind": "retake", "text": rt["text"], "why": rt["why"],
                          "id": E.cut_id("retake", rt["start"])})
        for rc in rcuts:
            regions = [r for r in regions if r["end"] <= rc["start"] or r["start"] >= rc["end"]]
            hidden = [h for h in hidden if not (h["start"] < rc["end"] and h["end"] > rc["start"])]
        regions += rcuts

    # --- approved tangents (task 11): whole stretches, edges snapped to word boundaries
    tcuts: list[dict] = []
    for t in sorted(tangents or [], key=lambda t: t["start"]):
        if t.get("decision", "cut") != "cut":
            continue
        prev = next((w for w in reversed(ws) if (w.start + w.end) / 2 < t["start"]), None)
        nxt = next((w for w in ws if (w.start + w.end) / 2 >= t["end"]), None)
        a = min(prev.end + TAIL, t["start"]) if prev else t["start"]
        b = max(nxt.start - HEAD, t["end"]) if nxt else t["end"]
        if t.get("edge") == "start":        # an opening trim (task 26) runs from the very start of the recording
            a = 0.0
        if t.get("edge") == "end" and src_dur:   # a closing trim runs to the very end
            b = src_dur
        a, b = max(0.0, a), min(src_dur, b) if src_dur else b
        if b - a <= 1e-3:
            continue
        regions = [r for r in regions if r["end"] <= a or r["start"] >= b]
        hidden = [h for h in hidden if not (h["start"] < b and h["end"] > a)]
        flags = [f for f in flags if not (a <= f["at"] < b)]
        tcuts.append({"start": a, "end": b, "kind": "tangent", "text": str(t.get("topic") or ""),
                      "id": E.cut_id("tangent", t["start"])})
    regions += tcuts

    # --- tiers: which cuts are safe to apply without listening (task 18)
    loud = [(g["start"], g["end"]) for g in levels.get("gaps", []) if g["rms_db"] >= floor + LOUD_DB]

    def near_loud(a: float, b: float) -> bool:
        return any(min(max(0.0, g0 - t, t - g1) for t in (a, b)) <= NEAR_LOUD for g0, g1 in loud)

    def tier(r: dict) -> tuple[str, str]:
        kind = r["kind"]
        edge_in_speech = vad is not None and (V.inside(vad, r["start"]) or V.inside(vad, r["end"]))
        if kind == "pause":
            if r["gap"] > LONG_GAP:
                return "review", "Long silence, maybe on purpose"
            if r["rms"] is None or r["rms"] >= floor + QUIET_DB:
                return "review", "Something quiet in the gap, maybe a laugh or a breath"
            if vad is None:
                return "review", "Voice check couldn't run"
            if r.get("trimmed"):
                return "review", "Trimmed to stay clear of speech"
            return "auto", ""
        if kind == "filler":
            react = next((w for w in r["text"].split() if w in REACTION_FILLERS), None)
            if react:
                return "review", f'"{react}" can be a reaction'
            if any(g is not None and g < TIGHT_GAP for g in (r["gb"], r["ga"])):
                return "review", "Tight against the next word"
            if vad is None:
                return "review", "Voice check couldn't run"
            return "auto", ""
        if edge_in_speech:
            return "review", "The join may clip a word"
        if kind == "retake":
            return "review", r["why"]
        return "auto", "Approved in the script review"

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
        r["start"], r["end"] = a, b
        t_, why = tier(r)
        if t_ == "auto" and near_loud(a, b):
            t_, why = "review", "Close to a laugh or reaction"
        if not auto_apply:
            t_ = "review"
        cuts.append({"id": cid, "start": round(a, 3), "end": round(b, 3), "kind": r["kind"],
                     "text": r["text"], "restored": cid in restored, "tier": t_, "why": why})
    # cuts must not overlap each other
    clean: list[dict] = []
    for c in cuts:
        if clean and c["start"] < clean[-1]["end"]:
            continue
        clean.append(c)
    cuts = clean

    # --- manual cuts from the phone's editor: ids are fixed, never merged or dropped
    for m in sorted(added or [], key=lambda m: (m["start"], m["end"])):
        a, b = max(0.0, float(m["start"])), min(float(m["end"]), src_dur)
        if not b > a:
            continue
        inside = [w.text for w in ws if a <= (w.start + w.end) / 2 <= b]
        cuts.append({"id": str(m["id"]), "start": round(a, 3), "end": round(b, 3), "kind": "manual",
                     "text": " ".join(inside).strip(), "restored": False, "tier": "auto", "why": "Cut by you"})
    cuts.sort(key=lambda c: c["start"])

    # --- keep = complement of active cuts (manual ones may overlap others); merge pieces < MIN_PIECE by
    # dropping an adjacent automatic cut
    def complement(active: list[dict]) -> list[list[float]]:
        out, t = [], 0.0
        for c in sorted(active, key=lambda c: c["start"]):
            if c["start"] > t:
                out.append([t, c["start"]])
            t = max(t, c["end"])
        if src_dur > t:
            out.append([t, src_dur])
        return [p for p in out if p[1] - p[0] > 1e-6]

    while True:
        active = [c for c in cuts if not c["restored"]]
        pieces: list[list[float]] = []
        t = 0.0
        for c in active:
            pieces.append([t, c["start"]])
            t = max(t, c["end"])
        pieces.append([t, src_dur])
        drop = None
        for p in pieces:
            # p[1] < p[0]: covered by a longer cut; an empty piece is a cut that starts or ends the recording
            if p[1] - p[0] >= MIN_PIECE or p[1] - p[0] <= 1e-6 or len(pieces) < 2:
                continue
            adj = [c for c in active if c["kind"] != "manual" and (abs(c["end"] - p[0]) < 1e-6 or abs(c["start"] - p[1]) < 1e-6)]
            if adj:
                drop = min(adj, key=lambda c: c["end"] - c["start"])
                break
        if drop is None:
            break
        cuts.remove(drop)

    keep = E.normalise(complement([c for c in cuts if not c["restored"]]))
    return {"profile": profile, "source_duration": round(src_dur, 3),
            "duration": round(E.duration(keep), 3),
            "keep": [[round(s, 3), round(e, 3)] for s, e in keep],
            "vad": {"used": vad is not None, "trimmed": trimmed, "dropped": dropped},
            "cuts": cuts, "hidden": hidden, "flags": sorted(flags, key=lambda f: f["at"])}
