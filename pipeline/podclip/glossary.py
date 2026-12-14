"""The show's glossary: how names are written, applied to Whisper's words (pure, except `refresh`)."""
from __future__ import annotations

import re
import shutil
from dataclasses import replace
from pathlib import Path

from .transcript import Word, load, save

_LEAD = re.compile(r"^[^\w]+", re.UNICODE)
_TRAIL = re.compile(r"[^\w]+$", re.UNICODE)


def _core(text: str) -> str:
    return _TRAIL.sub("", _LEAD.sub("", text)).lower()


def _key(heard: str) -> tuple[str, ...]:
    return tuple(c for c in (_core(p) for p in heard.split()) if c)


def _compile(glossary: dict[str, str]) -> dict[tuple[str, ...], list[str]]:
    out: dict[tuple[str, ...], list[str]] = {}
    for heard, written in (glossary or {}).items():
        k, parts = _key(str(heard)), str(written).split()
        if k and parts:
            out[k] = parts
    return out


def _replace(match: list[Word], parts: list[str]) -> list[Word]:
    lead = (_LEAD.match(match[0].text) or [""])[0]
    trail = (_TRAIL.search(match[-1].text) or [""])[0]
    parts = list(parts)
    parts[0] = lead + parts[0]
    parts[-1] = parts[-1] + trail
    n, m = len(match), len(parts)
    start, end, speaker = match[0].start, match[-1].end, match[0].speaker
    out: list[Word] = []
    if m <= n:
        for i, text in enumerate(parts):
            last = i == m - 1
            out.append(Word(match[i].start, match[-1].end if last else match[i].end, text, speaker))
        return out
    # more written words than heard: the extras split the last heard word's time evenly
    for i in range(n - 1):
        out.append(Word(match[i].start, match[i].end, parts[i], speaker))
    extra = m - (n - 1)
    a, b = match[-1].start, match[-1].end
    step = (b - a) / extra
    for j in range(extra):
        out.append(Word(round(a + j * step, 3), round(a + (j + 1) * step, 3) if j < extra - 1 else b,
                        parts[n - 1 + j], speaker))
    assert out[0].start == start and out[-1].end == end
    return out


def apply(words: list[Word], glossary: dict[str, str]) -> list[Word]:
    """Words with every glossary match rewritten; words outside matches are returned untouched."""
    table = _compile(glossary)
    if not table:
        return list(words)
    longest = max(len(k) for k in table)
    cores = [_core(w.text) for w in words]
    out: list[Word] = []
    i = 0
    while i < len(words):
        for n in range(min(longest, len(words) - i), 0, -1):
            parts = table.get(tuple(cores[i:i + n]))
            if parts:
                out.extend(_replace(words[i:i + n], parts))
                i += n
                break
        else:
            out.append(words[i])
            i += 1
    return out


def prompt_terms(glossary: dict[str, str], limit: int = 40) -> str:
    """Distinct written forms for Whisper's initial_prompt, e.g. "Name One, Name Two."."""
    seen: list[str] = []
    for v in (glossary or {}).values():
        v = str(v).strip()
        if v and v.lower() not in {s.lower() for s in seen}:
            seen.append(v)
    return (", ".join(seen[:limit]) + ".") if seen else ""


def refresh(work_dir, glossary: dict[str, str]) -> None:
    """transcript.json = apply(transcript.raw.json). A missing raw file is first copied from transcript.json."""
    work = Path(work_dir)
    tj, raw = work / "transcript.json", work / "transcript.raw.json"
    if not raw.exists():
        if not glossary or not tj.exists():
            return
        shutil.copyfile(tj, raw)
    save(apply(load(raw), glossary), tj)
