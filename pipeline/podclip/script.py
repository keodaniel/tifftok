"""Episode script (task 11): one LLM pass over the whole transcript -> `work/script.json`.

The script holds what the AI proposes and what the reviewer decides: off-topic stretches to cut ("tangents"),
Reel suggestions, title, summary, chapters and tags. Times are source seconds on sentence boundaries.
Everything except `write` (the LLM call) is pure. See docs/tasks/11-script-review.md.
"""
from __future__ import annotations

import hashlib
import json
from datetime import datetime, timezone
from pathlib import Path

from . import llm
from .brief import brief, categories, display_name, people
from .config import Config
from .select import LAYOUTS, _score, _text
from .summarize import _spaced, stamp, validate_chapters
from .transcript import Sentence, Word, sentences

MAX_REELS = 15
MIN_TANGENT = 20.0
EDGE = 30.0           # no tangent within this many seconds of the start or end
ALT_TITLES = 3

PROMPT = """You are the editor of a podcast: {people} talk, and the recording is raw footage. Below is the
diarized transcript, one sentence per line: [index] [mm:ss] Speaker: text

{brief}
Do one editorial pass over the whole recording and reply with a script:
- title: a specific, curiosity-driving title for the full episode, at most 70 characters;
- alternatives: {n_alt} other title options;
- summary: 2-4 sentences for the video description, plain prose;
- tags: 3-8 lowercase keywords;
- chapters: 3-8 chapters (at least 3 for an episode over 5 minutes), each {{"from": <sentence index where the topic starts>, "title": "<2-5 words>"}};
  the first at the start of the episode, at least 10 seconds apart;
- tangents: stretches to CUT from the full episode because they are unrelated to the episode's subject:
  logistics ("is it recording?", "move the mic"), side chat, mic checks, false starts and restarts,
  interruptions. A tangent is at least {min_tangent:.0f} seconds, starts and ends on a sentence boundary, and is
  never in the first or last {edge:.0f} seconds. NEVER mark the substance of the episode: advice, stories,
  opinions and banter that belong to the topic stay. When unsure, do not mark it;
- reels: up to {max_reels} moments for Instagram Reels, best first. Each Reel must:
  be {min_len:.0f}-{max_len:.0f} seconds long;
  make sense to someone who hasn't heard the rest of the episode (self-contained);
  open with a hook in its first sentence (a bold claim, a question, a surprising fact, a story beat);
  end on a complete thought, not mid-argument.
  Reels must not overlap each other and must not sit inside a tangent. {instructions}

Reply with only a JSON object, no prose. All indices refer to the [index] numbers; "from" and "to" are inclusive.
{{"title": "...", "alternatives": ["..."], "summary": "...", "tags": ["..."],
  "chapters": [{{"from": 0, "title": "Intro"}}],
  "tangents": [{{"from": <i>, "to": <j>, "topic": "<what it is about, 2-6 words>", "reason": "<one sentence: why it is unrelated>"}}],
  "reels": [{{"from": <i>, "to": <j>, "title": "<short internal name>", "hook": "<on-screen opening title>",
             "category": "<{categories}>", "score": <0-100>,
             "layout": "<active_speaker|split|wide>", "caption": "<Instagram caption>", "reason": "<one sentence>"}}]}}

Field rules for reels:
- hook: shown on screen over the first seconds; at most 8 words, punchy, not a copy of the first sentence.
- category: one of {categories}; "other" when none fits.
- score: integer 0-100, how likely this Reel is to do well (100 = very likely).
- layout: "split" for a fast back-and-forth between the speakers; "wide" when everyone is reacting, laughing, or a demo is shown; otherwise "active_speaker".
- caption: 1-3 sentences plus up to 3 hashtags, no emojis unless spoken in the clip.
{previous}
TRANSCRIPT ({minutes:.0f} min)
{transcript}
"""

REVISE = """
PREVIOUS SCRIPT. The producer reviewed it. Items are shown as [from-to] with their decision
(tangent: cut or keep; Reel: make or skip).
Title: {title}
{items}

PRODUCER FEEDBACK:
{feedback}

Write a revised full script that follows the feedback. Keep a tangent they chose to keep out of the tangents
(or mark it again only if the feedback says so); keep Reels they chose to make unless the feedback says otherwise;
you may add new items. Reply with the complete script in the same JSON format.
"""


# --- helpers -----------------------------------------------------------------------------
def speaker_names(cfg: Config, words: list[Word]) -> dict[str, str]:
    """Diarization label -> host name (confirmed setup is already applied to `cfg` by config.load)."""
    out: dict[str, str] = {}
    for w in words:
        if w.speaker is not None and w.speaker not in out:
            out[w.speaker] = display_name(cfg, w.speaker) or w.speaker
    return out


def make_id(kind: str, start: float) -> str:
    """`t`/`r` + 8 hex of sha1(kind, start rounded to 1 s): stable across revisions."""
    prefix = "t" if kind == "tangent" else "r"
    return prefix + hashlib.sha1(f"{kind}:{round(start)}".encode()).hexdigest()[:8]


def transcript_text(sents: list[Sentence], names: dict | None = None) -> str:
    names = names or {}
    return "\n".join(f"[{i}] [{stamp(s.start)}] {names.get(s.speaker) or s.speaker or '?'}: {s.text}"
                     for i, s in enumerate(sents))


def _index_range(sents: list[Sentence], start: float, end: float) -> tuple[int, int]:
    i = min(range(len(sents)), key=lambda k: abs(sents[k].start - start))
    j = min(range(i, len(sents)), key=lambda k: abs(sents[k].end - end))
    return i, j


def _previous_block(previous: dict, sents: list[Sentence], feedback: str) -> str:
    lines = []
    for t in previous.get("tangents", []):
        i, j = _index_range(sents, t["start"], t["end"])
        lines.append(f'tangent [{i}-{j}] "{t.get("topic", "")}": {t.get("decision", "cut")}')
    for r in previous.get("reels", []):
        i, j = _index_range(sents, r["start"], r["end"])
        lines.append(f'reel [{i}-{j}] "{r.get("title", "")}" (score {r.get("score", 0)}): {r.get("decision", "skip")}')
    return REVISE.format(title=previous.get("title", ""), items="\n".join(lines) or "(no tangents or Reels)",
                         feedback=feedback.strip())


def build_prompt(sents: list[Sentence], cfg: Config, names: dict | None = None,
                 previous: dict | None = None, feedback: str | None = None) -> str:
    s = cfg.selection
    dur = sents[-1].end if sents else 0.0
    block = _previous_block(previous, sents, feedback) if previous and feedback else ""
    return PROMPT.format(n_alt=ALT_TITLES, min_tangent=MIN_TANGENT, edge=EDGE, max_reels=MAX_REELS,
                         min_len=s.min_len, max_len=s.max_len, instructions=s.instructions,
                         previous=block, brief=brief(cfg), people=people(cfg),
                         categories="|".join(categories(cfg)), minutes=dur / 60, transcript=transcript_text(sents, names))


# --- parse -------------------------------------------------------------------------------
def _idx(v, n: int) -> int | None:
    try:
        return max(0, min(n - 1, int(v)))
    except (TypeError, ValueError, OverflowError):
        return None


def _span(item, sents: list[Sentence]) -> tuple[float, float] | None:
    if not isinstance(item, dict) or not sents:
        return None
    i, j = _idx(item.get("from"), len(sents)), _idx(item.get("to"), len(sents))
    if i is None or j is None:
        return None
    if j < i:
        i, j = j, i
    return sents[i].start, sents[j].end


def parse(text: str, sents: list[Sentence], cfg: Config) -> dict:
    """Model reply (sentence indices) -> script dict with times and ids. Not validated yet."""
    r = llm.parse_json(text)
    if not isinstance(r, dict):
        raise ValueError(f"no JSON object in model reply:\n{text[:500]}")
    title = _text(r.get("title"))
    if not title:
        raise ValueError("reply has no title")
    chapters = []
    for c in r.get("chapters") or []:
        i = _idx(c.get("from"), len(sents)) if isinstance(c, dict) else None
        if i is not None and _text(c.get("title")):
            chapters.append({"at": round(sents[i].start, 3), "title": _text(c.get("title"))})
    cats = categories(cfg)
    tangents = []
    for t in r.get("tangents") or []:
        sp = _span(t, sents)
        if sp:
            tangents.append({"id": make_id("tangent", sp[0]), "start": round(sp[0], 3), "end": round(sp[1], 3),
                             "topic": _text(t.get("topic")), "reason": _text(t.get("reason"))})
    reels = []
    for c in r.get("reels") or []:
        sp = _span(c, sents)
        if not sp:
            continue
        hook = _text(c.get("hook"))
        category, layout = _text(c.get("category")).lower(), _text(c.get("layout")).lower().replace(" ", "_")
        reels.append({"id": make_id("reel", sp[0]), "start": round(sp[0], 3), "end": round(sp[1], 3),
                      "title": _text(c.get("title")), "hook": hook,
                      "category": category if category in cats else "other",
                      "score": _score(c.get("score", 50)),
                      "layout": layout if layout in LAYOUTS else "active_speaker",
                      "caption": _text(c.get("caption")) or hook, "reason": _text(c.get("reason"))})
    alts = [_text(a) for a in (r.get("alternatives") or []) if _text(a)][:4]
    tags = [_text(t).lstrip("#").replace(" ", "") for t in (r.get("tags") or []) if _text(t)][:8]
    return {"version": 1, "status": "proposed", "title": title, "alternatives": alts,
            "summary": _text(r.get("summary")), "tags": tags, "chapters": chapters,
            "tangents": tangents, "reels": reels, "feedback": []}


# --- validate ----------------------------------------------------------------------------
def _snap(a: float, b: float, sents: list[Sentence]) -> tuple[int, int] | None:
    """Sentence index range whose start/end are nearest to a/b."""
    if not sents:
        return None
    i = min(range(len(sents)), key=lambda k: abs(sents[k].start - a))
    cand = [k for k in range(i, len(sents))]
    j = min(cand, key=lambda k: abs(sents[k].end - b))
    return i, j


def _overlaps(a: float, b: float, items: list[dict]) -> bool:
    return any(a < o["end"] and b > o["start"] for o in items)


def validate(script: dict, sents: list[Sentence], duration: float, cfg: Config) -> dict:
    """Enforce the rules in code (the LLM is not trusted); fill default decisions. Returns the script."""
    s = cfg.selection
    # tangents: snapped, long enough, away from the episode's ends, not overlapping each other
    tangents: list[dict] = []
    for t in sorted(script.get("tangents", []), key=lambda t: t["start"]):
        rng = _snap(t["start"], t["end"], sents)
        if not rng:
            continue
        a, b = sents[rng[0]].start, sents[rng[1]].end
        if b - a < MIN_TANGENT or a < EDGE or b > duration - EDGE or _overlaps(a, b, tangents):
            continue
        tangents.append({**t, "id": make_id("tangent", a), "start": round(a, 3), "end": round(b, 3),
                         "decision": t.get("decision") if t.get("decision") in ("cut", "keep") else "cut"})
    # reels: best first wins an overlap; trimmed to sentence boundaries into min_len..max_len
    reels: list[dict] = []
    for r in sorted(script.get("reels", []), key=lambda r: -float(r.get("score", 0))):
        rng = _snap(r["start"], r["end"], sents)
        if not rng:
            continue
        i, j = rng
        while j > i and sents[j].end - sents[i].start > s.max_len:
            j -= 1
        a, b = sents[i].start, sents[j].end
        if not (s.min_len <= b - a <= s.max_len) or _overlaps(a, b, tangents) or _overlaps(a, b, reels):
            continue
        reels.append({**r, "id": make_id("reel", a), "start": round(a, 3), "end": round(b, 3)})
        if len(reels) >= MAX_REELS:
            break
    ranked = sorted(reels, key=lambda r: -r["score"])
    top = {r["id"] for r in ranked[:s.count]}
    for r in reels:
        if r.get("decision") not in ("make", "skip"):
            r["decision"] = "make" if r["id"] in top else "skip"
    reels.sort(key=lambda r: r["start"])
    starts = [x.start for x in sents]
    chapters = validate_chapters(script.get("chapters"), duration, starts)
    return {**script, "tangents": tangents, "reels": reels, "chapters": chapters}


def revise_ids(new: dict, old: dict) -> dict:
    """Carry the reviewer's decisions over from `old` to the items of `new` that have the same id."""
    for key in ("tangents", "reels"):
        prev = {i["id"]: i.get("decision") for i in old.get(key, [])}
        for item in new.get(key, []):
            if prev.get(item["id"]):
                item["decision"] = prev[item["id"]]
    return new


# --- fallback and write ------------------------------------------------------------------
def fallback(words: list[Word], cfg: Config, warning: str = "LLM script failed") -> dict:
    """No-LLM script: no tangents, no Reels, the first sentence as title, evenly spaced chapters."""
    sents = sentences(words)
    dur = words[-1].end if words else 0.0
    title = (sents[0].text if sents else "Episode").strip()
    if len(title) > 70:
        title = title[:67].rsplit(" ", 1)[0] + "..."
    starts = [x.start for x in sents]
    n = max(3, min(8, int(dur // 300) or 3)) if dur >= 60 else 1
    chapters = validate_chapters(_spaced(dur, starts, n) if dur >= 30 else [], dur, starts)
    return {"version": 1, "status": "proposed", "title": title, "alternatives": [], "summary": "", "tags": [],
            "chapters": chapters, "tangents": [], "reels": [], "feedback": [], "warning": warning}


def _now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def write(cfg: Config, words: list[Word], names: dict | None = None, previous: dict | None = None,
          feedback: str | None = None) -> dict:
    """One LLM call -> a validated script. Any failure gives the fallback (or the previous script) + a warning."""
    sents = sentences(words)
    log = list((previous or {}).get("feedback") or [])
    if feedback and feedback.strip():
        log.append({"at": _now(), "text": feedback.strip()})
    try:
        if not sents:
            raise ValueError("no transcript")
        prompt = build_prompt(sents, cfg, names, previous, feedback)
        out = parse(llm.ask(cfg, prompt, max_tokens=8000), sents, cfg)
        out = validate(out, sents, words[-1].end, cfg)
        if previous:
            revise_ids(out, previous)
    except (Exception, SystemExit) as e:  # no key, network, bad reply: the pipeline still goes on
        msg = f"LLM script failed: {e}"
        if previous:
            out = {**previous, "status": "proposed", "warning": msg}
        else:
            out = fallback(words, cfg, msg)
    out["feedback"] = log
    return out


# --- files and consumers -----------------------------------------------------------------
def path(cfg: Config) -> Path:
    return cfg.work / "script.json"


def load(cfg: Config) -> dict | None:
    p = path(cfg)
    if not p.is_file():
        return None
    try:
        s = json.loads(p.read_text())
    except ValueError:
        return None
    return s if isinstance(s, dict) else None


def load_approved(cfg: Config) -> dict | None:
    s = load(cfg)
    return s if s and s.get("status") == "approved" else None


def cut_tangents(script: dict | None) -> list[dict]:
    """Tangents the reviewer approved for cutting (source time)."""
    return [t for t in (script or {}).get("tangents", []) if t.get("decision", "cut") == "cut"]


def clips_from_script(script: dict) -> list[dict]:
    """clips.json entries (same shape and padding as `select`) for the Reels marked `make`."""
    out = []
    for r in sorted(script.get("reels", []), key=lambda r: r["start"]):
        if r.get("decision") != "make":
            continue
        out.append({"id": r["id"], "start": round(max(0.0, r["start"] - 0.15), 3), "end": round(r["end"] + 0.35, 3),
                    "title": r.get("title", ""), "hook": r.get("hook", ""), "category": r.get("category", "other"),
                    "score": r.get("score", 50), "layout": r.get("layout", "active_speaker"),
                    "caption": r.get("caption") or r.get("hook", ""), "reason": r.get("reason", "")})
    return out
