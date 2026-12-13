#!/usr/bin/env python3
"""Writes the golden fixtures for TiffTokCore from podclip's own planner and caption code.

    python3 ios/tools/make_golden.py

Output is deterministic (fixed synthetic transcripts, sorted keys, 3-decimal floats).
"""
from __future__ import annotations

import json
import random
from dataclasses import replace
from pathlib import Path

from podclip import captions, shots
from podclip.config import Captions, Rules
from podclip.transcript import Word

OUT = Path(__file__).resolve().parent.parent / "TiffTokCore" / "Tests" / "TiffTokCoreTests" / "Fixtures"
VOICES = {"SPEAKER_00": "left", "SPEAKER_01": "right"}
LAYOUTS = ["active_speaker", "split", "wide"]
A, B = "SPEAKER_00", "SPEAKER_01"


def r3(x: float) -> float:
    return round(x, 3)


def speak(words_out, t, spk, n, rng, texts=None, per=0.3):
    """n words from `spk` starting at t; returns the time after the last word."""
    for k in range(n):
        d = r3(per * rng.uniform(0.6, 1.4))
        text = texts[k] if texts else rng.choice(["so", "the", "thing", "is", "really", "good", "okay", "right", "we", "know"])
        words_out.append(Word(r3(t), r3(t + d), text, spk))
        t = r3(t + d + rng.uniform(0.02, 0.12))
    return t


def build_cases():
    cases = {}
    rng = random.Random(1)

    # alternating turns, a few seconds each
    w, t = [], 0.0
    for i in range(10):
        t = speak(w, t, A if i % 2 == 0 else B, 12, rng) + 0.2
    cases["alternating"] = (w, 0.0, r3(t))

    # rapid exchanges (should trigger dual) between slower stretches
    w, t = [], 0.0
    t = speak(w, t, A, 25, rng)
    for i in range(8):
        t = speak(w, t + 0.1, B if i % 2 == 0 else A, 3, rng, per=0.45)
    t = speak(w, t + 0.2, A, 20, rng)
    t = speak(w, t + 0.2, B, 15, rng)
    cases["rapid_exchanges"] = (w, 0.0, r3(t))

    # backchannels inside a long A turn
    w, t = [], 0.0
    for i in range(4):
        t = speak(w, t, A, 14, rng)
        t = speak(w, t + 0.05, B, 1, rng, texts=["yeah"], per=0.3)
        t = speak(w, t + 0.05, A, 8, rng)
    t = speak(w, t + 0.3, B, 12, rng)
    cases["backchannels"] = (w, 0.0, r3(t))

    # long monologue
    w = []
    t = speak(w, 0.0, B, 90, rng)
    cases["monologue"] = (w, 0.0, r3(t))

    # gaps: pauses and silence at the start and end, a clip window inside the transcript
    w, t = [], 4.0
    t = speak(w, t, A, 10, rng)
    t = speak(w, t + 2.5, B, 10, rng)
    t = speak(w, t + 1.1, B, 10, rng)
    t = speak(w, t + 3.0, A, 10, rng)
    cases["gaps"] = (w, 1.0, r3(t + 5.0))

    # single speaker
    w = []
    t = speak(w, 0.5, A, 40, rng)
    cases["single_speaker"] = (w, 0.0, r3(t + 0.5))

    # no usable words in the window (default speaker) and an unmapped label
    w = []
    t = speak(w, 0.0, A, 10, rng)
    w.append(Word(r3(t + 0.1), r3(t + 0.5), "hmm", "SPEAKER_09"))
    t = speak(w, t + 1.0, B, 10, rng)
    cases["unknown_label"] = (w, 0.0, r3(t))
    cases["empty_window"] = (w, 500.0, 530.0)

    # punctuation, long words, closing quotes/brackets, overlapping and untagged words
    texts = ["Well,", "that's", "not", "it.", "Really?", '"Yes!"', "ok", "(sure)", "the", "international", "cooperation",
             "agreement;", "and", "so", "on...", "wait:", "no", "…", "fine", "I'm", "unbelievably", "tired."]
    w, t = [], 0.0
    t = speak(w, t, A, len(texts), rng, texts=texts)
    w.append(Word(r3(t), r3(t + 0.2), "uh", None))
    t = speak(w, t + 0.3, B, 6, rng)
    cases["punctuation"] = (w, 0.0, r3(t))

    # two quick pairs close together and a short A burst: min-shot merging
    w, t = [], 0.0
    t = speak(w, t, A, 8, rng)
    for i in range(5):
        t = speak(w, t + 0.05, B if i % 2 == 0 else A, 4, rng, per=0.35)
    t = speak(w, t + 0.3, B, 3, rng, per=0.4)
    t = speak(w, t + 0.3, A, 30, rng)
    cases["min_shot"] = (w, 0.0, r3(t))
    # fast ping-pong: many short turns, several dual regions
    w, t = [], 0.0
    t = speak(w, t, B, 12, rng)
    for i in range(16):
        t = speak(w, t + 0.1, A if i % 2 == 0 else B, 4, rng, per=0.4)
    t = speak(w, t + 0.2, A, 25, rng)
    for i in range(7):
        t = speak(w, t + 0.1, B if i % 2 == 0 else A, 4, rng, per=0.4)
    cases["fast_pingpong"] = (w, 0.0, r3(t))
    return cases


def wj(w: Word):
    return [r3(w.start), r3(w.end), w.text, w.speaker]


def shotj(s):
    return {"start": r3(s.start), "end": r3(s.end), "layout": s.layout, "speakers": list(s.speakers)}


def golden_shots():
    rules = Rules()
    out = []
    for name, (words, cs, ce) in build_cases().items():
        named = [replace(w, speaker=VOICES.get(w.speaker, w.speaker) if w.speaker else None) for w in words]
        for layout in LAYOUTS:
            sl = shots.plan(named, cs, ce, rules, "left")
            sl = shots.apply_layout(sl, layout, cs, ce, ["left", "right"])
            out.append({"name": f"{name}/{layout}", "layout": layout, "start": r3(cs), "end": r3(ce),
                        "voices": VOICES, "words": [wj(w) for w in words],
                        "expected": [shotj(s) for s in sl]})
    return {"cases": out}


def golden_captions():
    c = Captions()
    out = []
    for name, (words, cs, ce) in build_cases().items():
        base = [w for w in words if w.end > cs and w.start < ce]
        overrides = {}
        if len(base) > 6:
            overrides = {"0": "  Hello ", "2": "", "5": "BIG", "999": "x", "3": "   "}
        ov = captions.apply_overrides(base, overrides)
        out.append({
            "name": name, "start": r3(cs), "end": r3(ce),
            "words": [wj(w) for w in words],
            "clip_words": [wj(w) for w in base],
            "overrides": overrides,
            "expected_lines": [[wj(w) for w in ln] for ln in captions.lines(base, c)],
            "expected_overridden": [wj(w) for w in ov],
            "expected_overridden_lines": [[wj(w) for w in ln] for ln in captions.lines(ov, c)],
            "max_words": c.max_words, "max_chars": c.max_chars,
        })
    return {"cases": out}


def dump(obj, path: Path):
    path.write_text(json.dumps(obj, sort_keys=True, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    dump(golden_shots(), OUT / "golden_shots.json")
    dump(golden_captions(), OUT / "golden_captions.json")
    print(f"wrote {OUT}")
