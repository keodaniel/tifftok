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

from podclip import captions, episode, shots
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


# --- full episode (task 16) ----------------------------------------------------------
HOST_L = {"box": [0.0, 0.0, 1900.0, 2160.0], "face": [620.0, 480.0, 420.0, 520.0], "seen": 1.0}
HOST_R = {"box": [1940.0, 0.0, 1900.0, 2160.0], "seen": 1.0}  # no face: box guess
SETUP = {"frame": [3840, 2160], "hosts": {"left": HOST_L, "right": HOST_R}, "voices": VOICES}


def episode_words(seed: int, spec) -> list:
    """spec: list of (speaker, n_words, gap_before, per)."""
    rng = random.Random(seed)
    w, t = [], 0.0
    for spk, n, gap, per in spec:
        t = speak(w, t + gap, spk, n, rng, per=per)
    return w


def fillers(words, every=9):
    """Hidden filler ranges taken from words (every n-th word)."""
    return [{"start": r3(x.start), "end": r3(x.end), "text": x.text} for x in words[every::every]]


def golden_episode():
    rules = Rules()
    alt = [(A if i % 2 == 0 else B, 14, 0.3, 0.3) for i in range(14)]
    words = episode_words(11, alt)
    end = words[-1].end
    keep_joins = [[0.0, 14.0], [15.2, 38.0], [39.5, 61.0], [62.0, r3(end + 1)]]
    keep_restored = [[0.0, 14.0], [14.0, 38.0], [39.5, 61.0], [62.0, r3(end + 1)]]
    mono = episode_words(12, [(B, 120, 0.2, 0.3), (A, 30, 0.5, 0.3)])
    pingpong = episode_words(13, [(A, 12, 0, 0.3)] + [(B if i % 2 == 0 else A, 4, 0.1, 0.4) for i in range(14)]
                             + [(A, 40, 0.3, 0.3)])
    # joins in the middle of one speaker's turn, and a join at a speaker change
    solo = episode_words(14, [(A, 60, 0.2, 0.3), (B, 40, 0.4, 0.3)])
    solo_keep = [[0.0, 8.0], [9.0, 20.0], [22.0, 31.0], [r3(solo[60].start - 0.1), r3(solo[-1].end + 1)]]
    cases = [
        ("no_setup_wide", words, None, keep_joins, 3840, 2160),
        ("two_hosts_4k_joins", words, SETUP, keep_joins, 3840, 2160),
        ("two_hosts_4k_restored", words, SETUP, keep_restored, 3840, 2160),
        ("two_hosts_1080p", words, SETUP, keep_joins, 1920, 1080),
        ("two_hosts_720p_warning", words, dict(SETUP, frame=[1280, 720]), keep_joins, 1280, 720),
        ("short_frame_clamped", words, SETUP, keep_joins, 3840, 1000),
        ("long_monologue", mono, SETUP, [[0.0, r3(mono[-1].end + 1)]], 3840, 2160),
        ("monologue_with_joins", solo, SETUP, solo_keep, 3840, 2160),
        ("fast_pingpong", pingpong, SETUP, [[0.0, r3(pingpong[-1].end + 1)]], 3840, 2160),
        ("unmapped_voices", words, dict(SETUP, voices={}), keep_joins, 3840, 2160),
        ("hosts_without_words", [], SETUP, keep_joins, 3840, 2160),
        ("empty_keep", words, SETUP, [], 3840, 2160),
    ]
    out = []
    for name, ws, setup, keep, fw, fh in cases:
        # unmapped_voices: labels are SPEAKER_xx and not in hosts -> unknown -> wide
        plan = episode.plan({"keep": keep}, ws, setup, fw, fh, rules)
        out.append({"name": name, "keep": [[r3(a), r3(b)] for a, b in keep], "words": [wj(w) for w in ws],
                    "setup": setup, "frame_w": fw, "frame_h": fh, "expected": plan,
                    "warning": episode.warning(fw, fh)})
    return {"cases": out}


def golden_srt():
    out = []
    # sentences, a join, hidden fillers, speaker changes, long cues, a gap
    texts = ["Well,", "that's", "not", "it.", "Really?", "Yes!", "ok", "so", "the", "international", "cooperation",
             "agreement", "between", "the", "two", "organisations", "is", "unbelievably", "complicated", "and", "um",
             "tiring", "to", "explain", "uh", "properly"]
    rng = random.Random(21)
    w, t = [], 0.0
    t = speak(w, t, A, len(texts), rng, texts=texts)
    t = speak(w, t + 1.2, B, 12, rng)
    t = speak(w, t + 0.1, A, 30, rng)
    t = speak(w, t + 0.2, A, 3, rng, texts=["   ", "end", "\"fine.\""])
    hid = [{"start": x.start, "end": x.end, "text": x.text} for x in w if x.text in ("um", "uh")]
    cases = [
        ("fillers_hidden_with_joins", w, {"keep": [[0.0, 5.0], [5.6, 14.0], [14.0, r3(t + 1)]], "hidden": hid}),
        ("no_hidden_no_cuts", w, {"keep": [[0.0, r3(t + 1)]], "hidden": []}),
        ("middle_cut_out", w, {"keep": [[0.0, 3.0], [9.0, r3(t + 1)]], "hidden": hid[:1]}),
        ("empty_keep", w, {"keep": []}),
    ]
    mono = episode_words(22, [(A, 80, 0.2, 0.3)])
    cases.append(("monologue_split", mono, {"keep": [[0.0, r3(mono[-1].end + 1)]], "hidden": fillers(mono, 7)}))
    for name, ws, edit in cases:
        out.append({"name": name, "keep": [[r3(a), r3(b)] for a, b in edit["keep"]], "hidden": edit.get("hidden", []),
                    "words": [wj(x) for x in ws], "expected": captions.srt(ws, edit)})
    return {"cases": out}


def dump(obj, path: Path):
    path.write_text(json.dumps(obj, sort_keys=True, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    dump(golden_shots(), OUT / "golden_shots.json")
    dump(golden_captions(), OUT / "golden_captions.json")
    dump(golden_episode(), OUT / "golden_episode.json")
    dump(golden_srt(), OUT / "golden_srt.json")
    print(f"wrote {OUT}")
