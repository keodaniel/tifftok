"""Pick self-contained clips from the transcript with an LLM, then snap them to sentence boundaries.

LLM calls live in llm.py.
"""
from __future__ import annotations

import sys

from . import llm, reel
from .brief import brief, categories, display_name, people, posted_block
from .memory import clean_pick, drop_posted
from .config import DEFAULT_CATEGORIES, Config
from .llm import _post, ask  # noqa: F401  (re-exported; tests and callers patch select.ask)
from .transcript import Sentence, Word, sentences

PROMPT = """You are a short-form video editor. Below is a diarized podcast transcript, one sentence per line:
[start_seconds] SPEAKER: text

{brief}
Choose the {count} best moments for Instagram Reels. Each clip must:
- be {min_len:.0f}-{max_len:.0f} seconds long;
- make sense to someone who hasn't heard the rest of the episode;
- open with a hook in the first sentence (a bold claim, a question, a surprising fact, a story beat);
- end on a complete thought, not mid-argument.
Clips must not overlap. Picking rules:
- if the moment is an answer, start on the question that prompted it (unless the question rambles on past about 8 seconds);
- never open on a word that points back before the cut (so, and, but, that, it, they, yeah, exactly, which is why);
- never open or close on small talk, greetings, sign-offs, production talk ("is it recording?"), a side remark
  or a bare reaction ("yeah", "right", laughter), and never pick pre-show or post-show chatter;
- spread the picks over the whole episode rather than clustering them.
{instructions}

Reply with only a JSON array, no prose. Every clip object has all of these fields:
[{{"start": <seconds>, "end": <seconds>, "title": "<short internal name>", "hook": "<on-screen opening title>",
  "category": "<{categories}>", "score": <0-100>, "layout": "<active_speaker|split|wide>",
  "caption": "<Instagram caption>", "reason": "<one sentence: why this clip works>",
  "payoff": "<what the viewer walks away with>",
  "scores": {{"standalone": <1-5>, "hook": <1-5>, "relevance": <1-5>, "quotability": <1-5>}}}}]

Field rules:
- payoff: one sentence, second person: what the viewer walks away with. Write it first; the hook and title come from it.
- scores: integers 1-5 for standalone (makes sense alone), hook (opening grabs), relevance (fits the show), quotability.
- hook: shown on screen over the first seconds; at most 8 words, punchy, not a copy of the first sentence.
- title: a short internal name for the clip.
- category: one of {categories}; "other" when none fits.
- score: integer 0-100, how likely this clip is to do well as a Reel (100 = very likely).
- layout: "split" for a fast back-and-forth between {people}; "wide" when everyone is reacting, laughing, or a demo is shown; otherwise "active_speaker".
- caption: 1-3 sentences plus up to 3 hashtags, no emojis unless spoken in the clip.
- reason: one short sentence.

TRANSCRIPT
{transcript}
"""


def transcript_text(sents: list[Sentence], cfg: Config) -> str:
    return "\n".join(f"[{s.start:.1f}] {display_name(cfg, s.speaker) or s.speaker}: {s.text}" for s in sents)


def parse(reply: str) -> list[dict]:
    r = llm.parse_json(reply)
    if not isinstance(r, list):
        raise ValueError(f"no JSON array in model reply:\n{reply[:500]}")
    return r


CATEGORIES = tuple(DEFAULT_CATEGORIES)
LAYOUTS = ("active_speaker", "split", "wide")


def _score(v) -> int:
    try:
        return max(0, min(100, int(round(float(v)))))
    except (TypeError, ValueError, OverflowError):
        return 50


def _text(v) -> str:
    return "" if v is None else str(v).strip()


def _scores(v) -> dict:
    """Sub-scores 1-5; unknown or unreadable keys are dropped."""
    out = {}
    for k in ("standalone", "hook", "relevance", "quotability"):
        try:
            out[k] = max(1, min(5, int(round(float((v or {})[k])))))
        except (KeyError, TypeError, ValueError, OverflowError, AttributeError):
            continue
    return out


def opens_badly_text(text: str) -> bool:
    """True when the first word of a sentence points back (reel.BAD_OPENERS)."""
    first = text.split()[0] if text.split() else ""
    return reel._norm(first) in reel.BAD_OPENERS


def snap(raw: list[dict], sents: list[Sentence], min_len: float, max_len: float,
         cats: tuple[str, ...] = CATEGORIES) -> list[dict]:
    """Move each clip's ends to the nearest sentence boundaries; drop bad or overlapping clips."""
    clips: list[dict] = []
    for c in raw:
        try:
            a, b = float(c["start"]), float(c["end"])
        except (KeyError, TypeError, ValueError):
            continue
        si = min(range(len(sents)), key=lambda k: abs(sents[k].start - a))
        start = sents[si].start
        end = min((s for s in sents if s.end > start), key=lambda s: abs(s.end - b), default=None)
        if end is None:
            continue
        end = end.end
        if not (min_len * 0.8 <= end - start <= max_len * 1.25):
            continue
        if (si > 0 and opens_badly_text(sents[si].text) and end - sents[si - 1].start <= max_len * 1.25
                and not any(sents[si - 1].start < k["end"] - 0.35 and end > k["start"] + 0.15 for k in clips)):
            start = sents[si - 1].start
        if any(start < k["end"] and end > k["start"] for k in clips):
            continue
        hook = _text(c.get("hook"))
        category, layout = _text(c.get("category")).lower(), _text(c.get("layout")).lower().replace(" ", "_")
        clips.append({"start": round(max(0, start - 0.15), 3), "end": round(end + 0.35, 3),
                      "title": _text(c.get("title")), "hook": hook,
                      "category": category if category in cats else "other",
                      "score": _score(c.get("score", 50)),
                      "layout": layout if layout in LAYOUTS else "active_speaker",
                      "caption": _text(c.get("caption")) or hook,
                      "reason": _text(c.get("reason"))})
        if _text(c.get("payoff")):
            clips[-1]["payoff"] = _text(c.get("payoff"))
        if _scores(c.get("scores")):
            clips[-1]["scores"] = _scores(c.get("scores"))
    clips.sort(key=lambda k: k["start"])
    for i, k in enumerate(clips, 1):
        k["id"] = f"clip{i:02d}"
    return clips


def select(cfg: Config, words: list[Word]) -> list[dict]:
    s = cfg.selection
    sents = sentences(words)
    prompt = PROMPT.format(count=s.count, min_len=s.min_len, max_len=s.max_len,
                           instructions=s.instructions, transcript=transcript_text(sents, cfg),
                           brief=brief(cfg) + posted_block(cfg), categories="|".join(categories(cfg)), people=people(cfg))
    picks = snap(parse(ask(cfg, prompt)), sents, s.min_len, s.max_len, categories(cfg))
    picks = [clean_pick(p, cfg.show.banned_words) for p in picks]
    picks, dropped = drop_posted(picks, cfg.show.posted)
    for p in dropped:
        print(f"dropped already-posted pick: {p.get('title')!r}", file=sys.stderr)
    return picks
