"""Post-checks on the LLM's picks from what the show remembers: banned words and already-posted moments."""
from __future__ import annotations

import re
from difflib import SequenceMatcher


def _pattern(word: str) -> re.Pattern | None:
    parts = [re.escape(p) for p in word.strip().lstrip("#").split()]
    if not parts:
        return None
    return re.compile(r"(?<![\w])#?" + r"\s+".join(parts) + r"(?![\w])", re.IGNORECASE)


def scrub(text: str, banned: list[str]) -> str:
    """Remove banned words (and #hashtags of them), then tidy spaces and stray punctuation."""
    out = text or ""
    pats = [p for p in (_pattern(b) for b in sorted(banned or [], key=len, reverse=True)) if p]
    if not pats:
        return out
    for p in pats:
        out = p.sub("", out)
    out = re.sub(r"\s+([,.;:!?])", r"\1", out)
    out = re.sub(r"([,;:])(\s*[,;:])+", r"\1", out)
    out = re.sub(r"^[\s,;:]+", "", out)
    out = re.sub(r"[ \t]{2,}", " ", out)
    return out.strip()


def clean_pick(pick: dict, banned: list[str]) -> dict:
    """The pick with title, hook and caption scrubbed; an empty hook falls back to the title."""
    if not banned:
        return pick
    for k in ("title", "hook", "caption"):
        if isinstance(pick.get(k), str):
            pick[k] = scrub(pick[k], banned)
    if not pick.get("hook"):
        pick["hook"] = pick.get("title", "")
    return pick


def _norm(t: str) -> str:
    return " ".join(re.sub(r"[^\w\s]", " ", str(t or "").lower()).split())


def drop_posted(picks: list[dict], posted: list[dict], ratio: float = 0.9) -> tuple[list[dict], list[dict]]:
    """Split picks into (kept, dropped): similar title to a posted one, or overlapping a posted range of this episode."""
    kept: list[dict] = []
    dropped: list[dict] = []
    titles = [(_norm(p.get("title")), p) for p in posted or []]
    for pick in picks:
        t = _norm(pick.get("title"))
        hit = bool(t) and any(pt and SequenceMatcher(None, t, pt).ratio() >= ratio for pt, _ in titles)
        if not hit:
            try:
                a, b = float(pick["start"]), float(pick["end"])
            except (KeyError, TypeError, ValueError):
                a = b = None
            if a is not None:
                for _, p in titles:
                    try:
                        if p.get("this_episode") and a < float(p["end"]) and b > float(p["start"]):
                            hit = True
                            break
                    except (KeyError, TypeError, ValueError):
                        continue
        (dropped if hit else kept).append(pick)
    return kept, dropped
