"""Retakes (task 18): restarted sentences found from the transcript alone. Pure, no media.

`find(words) -> [{start, end, text, why}]` where `start` is the first word of the abandoned attempt and `end` the
first word of the new attempt (source seconds). Three rules (docs/tasks/18-cut-review.md):
repeated start (2-3 words said again within 12 words and 6 s by the same speaker; "It was good. It was good."
said for emphasis is kept); retake phrases ("let me start over", "scratch that", ...); a single repeated word
("I- I think") is too small and left to the filler logic.
"""
from __future__ import annotations

import re

FILLERS = {"um", "uh", "er", "erm", "ah", "hmm", "mm"}
PHRASES = ["let me start over", "let me say that again", "let me rephrase", "let me try that again",
           "scratch that", "start that again", "say that again"]
FUNCTION = {"the", "a", "an", "of", "to", "and", "in", "on", "at", "for", "or", "but"}
MAX_WORDS, MAX_SECONDS, MAX_BACK = 12, 6.0, 15.0
MAX_ABANDONED, MAX_ABANDONED_2, BREAK_GAP = 8, 4, 0.25


def _norm(text: str) -> str:
    return re.sub(r"[^\w]", "", text.lower())


def _ends_sentence(text: str) -> bool:
    return re.search(r"[.!?…][\"')\]]*$", text.strip()) is not None


def _repeated_start(words: list) -> list[dict]:
    ws = [w for w in words if _norm(w.text) and _norm(w.text) not in FILLERS]
    n_ = [_norm(w.text) for w in ws]
    out, i = [], 0
    while i < len(ws):
        hit, emph = None, None
        for j in range(i + 2, min(i + MAX_WORDS, len(ws) - 1) + 1):
            if ws[j].speaker != ws[i].speaker or ws[j].start - ws[i].start > MAX_SECONDS:
                continue
            m = j - i
            if n_[i:j] == n_[j:j + m] and _ends_sentence(ws[j - 1].text):
                emph = j + m  # the whole run said twice for emphasis: leave both copies alone
                break
            # an abandoned attempt is short, unfinished and followed by a break (pause or cut-off mark);
            # "I think it's great and I think we should" is two thoughts, not a restart
            if m > MAX_ABANDONED or _ends_sentence(ws[j - 1].text):
                continue
            # a hesitation anywhere in the attempt (a pause, or a filler, which leaves a gap here) or a cut-off mark
            broke = (max(ws[k + 1].start - ws[k].end for k in range(i, j)) >= BREAK_GAP
                     or re.search(r"[,\-—–…]$", ws[j - 1].text.strip()))
            if not broke:
                continue
            for n in (3, 2):
                if n == 2 and m > MAX_ABANDONED_2:
                    continue
                if j + n > len(ws) or n_[i:i + n] != n_[j:j + n] or set(n_[i:i + n]) <= FUNCTION:
                    continue
                hit = (j, n)
                break
            if hit:
                break
        if hit is None:
            i = emph if emph is not None else i + 1
            continue
        j, n = hit
        phrase = " ".join(n_[i:i + n])
        out.append({"start": ws[i].start, "end": ws[j].start, "text": phrase,
                    "why": f'Sounds like a restart: "{phrase}"'})
        i = j
    return out


def _phrases(words: list) -> list[dict]:
    ks = [k for k, w in enumerate(words) if _norm(w.text)]
    toks = [_norm(words[k].text) for k in ks]
    out = []
    for p in PHRASES:
        pt = p.split()
        m = len(pt)
        for q in range(len(toks) - m + 1):
            if toks[q:q + m] != pt:
                continue
            k, last = ks[q], ks[q + m - 1]
            s = k - 1
            if s >= 0 and words[s].speaker == words[k].speaker:
                while (s - 1 >= 0 and words[s - 1].speaker == words[k].speaker
                       and not _ends_sentence(words[s - 1].text)):
                    s -= 1
                while s < k and words[k].start - words[s].start > MAX_BACK:
                    s += 1
            else:
                s = k
            nxt = words[last + 1].start if last + 1 < len(words) else words[last].end
            out.append({"start": words[s].start, "end": nxt, "text": p, "why": f'You said "{p}"'})
    return out


def find(words: list) -> list[dict]:
    ws = sorted(words, key=lambda w: (w.start, w.end))
    found = sorted(_repeated_start(ws) + _phrases(ws), key=lambda r: (r["start"], -r["end"]))
    merged: list[dict] = []
    for r in found:
        if merged and r["start"] < merged[-1]["end"]:
            merged[-1]["end"] = max(merged[-1]["end"], r["end"])
        else:
            merged.append(dict(r))
    return merged
