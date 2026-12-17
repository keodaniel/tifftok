"""Episode script (task 11): one LLM pass over the whole transcript -> `work/script.json`.

The script holds what the AI proposes and what the reviewer decides: off-topic stretches to cut ("tangents"),
Reel suggestions, title, summary, chapters and tags. Times are source seconds on sentence boundaries.
Everything except `write` (the LLM call) is pure. See docs/tasks/11-script-review.md.
"""
from __future__ import annotations

import hashlib
import json
import sys
from datetime import datetime, timezone
from pathlib import Path

from . import llm, reel
from .brief import brief, categories, display_name, people, posted_block
from .memory import clean_pick, drop_posted, scrub
from .config import Config
from .select import LAYOUTS, _score, _scores, _text, opens_badly_text
from .summarize import _spaced, stamp, validate_chapters
from .transcript import Sentence, Word, sentences

MAX_REELS = 15
MIN_TANGENT = 10.0    # a middle tangent shorter than this is not worth a decision
MIN_EDGE = 3.0        # an opening or closing trim shorter than this is noise
MAX_EDGE = 0.3        # an opening or closing trim longer than this share of the recording is a model error
ALT_TITLES = 3

# Why a middle tangent is off-topic (task 26). Clear-cut kinds are cut without asking; the others are
# the producer's call and the review lists them first as questions.
AUTO_FLAGS = ("logistics", "restart")
ASK_FLAGS = ("side_chat", "inside_joke", "private", "plug", "heated")
FLAGS = AUTO_FLAGS + ASK_FLAGS
EDGE_FLAGS = {"start": "pre_show", "end": "post_show"}
BACKCHANNEL = frozenset({
    "yeah", "yes", "yep", "yup", "right", "okay", "ok", "oh", "um", "uh", "mhm", "mm", "hmm", "haha", "ha",
    "lol", "totally", "exactly", "sure", "nice", "wow", "cool", "true", "alright", "laughs",
    "laughter", "laughing", "so", "and", "like", "i", "mean", "you", "know", "for", "real", "dude", "man",
})

PROMPT = """You are the editor of a podcast: {people} talk, and the recording is raw footage. Below is the
diarized transcript, one sentence per line: [index] [mm:ss] Speaker: text

{brief}
Do one editorial pass over the whole recording and reply with a script:
- title: a specific, curiosity-driving title for the full episode, at most 70 characters;
- alternatives: {n_alt} other title options;
- summary: 2-4 sentences for the video description, plain prose;
- tags: 3-8 lowercase keywords;
- chapters: 3-8 chapters (at least 3 for an episode over 5 minutes), each {{"from": <sentence index where the topic starts>, "title": "<2-5 words>"}};
  the first at the opening sentence (see opening), at least 10 seconds apart;
- opening: where the show really starts. Recordings often begin with pre-show chatter: small talk, what someone
  is wearing, mic checks, "are we rolling?". The show starts at the hosts' welcome or the first sentence about
  the episode's subject; everything before it is cut. {{"at": <index of the first sentence of the show>,
  "topic": "<what comes before it, 2-6 words>"}}, or null when the recording starts on the show;
- closing: where the show really ends: the last sentence of the sign-off or of the subject. Everything after it
  (post-show chatter, "ok stop recording") is cut. {{"at": <index of the last sentence of the show>,
  "topic": "<what comes after it, 2-6 words>"}}, or null when the recording ends on the show;
- tangents: stretches in the middle to CUT from the full episode because they are unrelated to the episode's
  subject. A tangent is at least {min_tangent:.0f} seconds and starts and ends on a sentence boundary. Give each a
  flag, the reason it is off-topic:
  "logistics" (production talk: "is it recording?", "move the mic", scheduling, breaks),
  "restart" (a false start or an answer they start over),
  "side_chat" (small talk unrelated to the subject: clothes, food, the weather, what happened on the way in),
  "inside_joke" (a joke or reference the audience can't follow),
  "private" (personal details about someone who isn't there, or that a host asks to keep off the record),
  "plug" (an unplanned promotion of a product, a business or an event),
  "heated" (an argument or off-color remark the show may not want public).
  Set "unsure": true when you are not sure it is off-topic. NEVER mark the substance of the episode: advice,
  stories, opinions and banter that belong to the topic stay;
- reels: up to {max_reels} moments for Instagram Reels, best first. Each Reel must:
  be {min_len:.0f}-{max_len:.0f} seconds long;
  make sense to someone who hasn't heard the rest of the episode (self-contained);
  open with a hook in its first sentence (a bold claim, a question, a surprising fact, a story beat);
  end on a complete thought, not mid-argument.
  Reels must not overlap each other and must not sit inside a tangent. Picking rules:
  if the moment is an answer, start on the question that prompted it (unless the question rambles on past
  about 8 seconds; then skip part of it);
  never open on a word that points back before the cut (so, and, but, that, it, they, yeah, exactly, which is why);
  never open or close on small talk, greetings, sign-offs, logistics, a side remark or a bare reaction
  ("yeah", "right", laughter): start on the first sentence of the moment and end on its last;
  a side remark in the middle of a good moment goes in skip;
  the length limits apply to the kept body (without skips and cold open);
  spread the picks over the whole episode rather than clustering them. {instructions}

Reply with only a JSON object, no prose. All indices refer to the [index] numbers; "from" and "to" are inclusive.
{{"title": "...", "alternatives": ["..."], "summary": "...", "tags": ["..."],
  "chapters": [{{"from": <opening index>, "title": "Intro"}}],
  "opening": {{"at": <i>, "topic": "..."}}, "closing": {{"at": <j>, "topic": "..."}},
  "tangents": [{{"from": <i>, "to": <j>, "topic": "<what it is about, 2-6 words>", "reason": "<one sentence: why it is unrelated>",
                "flag": "<{flags}>", "unsure": false}}],
  "reels": [{{"from": <i>, "to": <j>, "payoff": "<what the viewer walks away with>", "title": "<short internal name>",
             "hook": "<on-screen opening title>", "category": "<{categories}>", "score": <0-100>,
             "scores": {{"standalone": <1-5>, "hook": <1-5>, "relevance": <1-5>, "quotability": <1-5>}},
             "layout": "<active_speaker|split|wide>", "caption": "<Instagram caption>", "reason": "<one sentence>",
             "skip": [{{"from": <i>, "to": <j>}}], "cold_open": {{"from": <i>, "to": <j>, "mode": "repeat|move"}}}}]}}

Field rules for reels:
- payoff: one sentence, second person: what the viewer walks away with. Write it first; the hook and title come from it.
- scores: integers 1-5 for standalone (makes sense alone), hook (opening grabs), relevance (fits the show), quotability.
- skip (optional): up to 2 sentence ranges inside the Reel to leave out (a ramble, side remark or false start in the
  middle), each at least 2 seconds, never the Reel's first or last sentence. Leave it out when nothing needs cutting.
- cold_open (optional): the Reel's sharpest line, 1-15 seconds, spoken inside the Reel and not in a skip, played first.
  "repeat" plays it first and again in place; "move" plays it first only. Leave it out when the Reel already opens on its strongest line.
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
(or mark it again only if the feedback says so); an opening or closing trim they chose to keep means the show
starts or ends there, so give opening or closing as null unless the feedback says otherwise; keep Reels they chose to make unless the feedback says otherwise;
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
    return PROMPT.format(n_alt=ALT_TITLES, min_tangent=MIN_TANGENT, flags="|".join(FLAGS), max_reels=MAX_REELS,
                         min_len=s.min_len, max_len=s.max_len, instructions=s.instructions,
                         previous=block, brief=brief(cfg) + posted_block(cfg), people=people(cfg),
                         categories="|".join(categories(cfg)), minutes=dur / 60, transcript=transcript_text(sents, names))


# --- parse -------------------------------------------------------------------------------
def _edges(r: dict, sents: list[Sentence]) -> list[dict]:
    """`opening`/`closing` -> edge tangents: everything before the show's first sentence or after its last."""
    out = []
    for key, side in (("opening", "start"), ("closing", "end")):
        v = r.get(key)
        at = _idx(v.get("at") if isinstance(v, dict) else v, len(sents)) if v is not None else None
        if at is None:
            continue
        topic = _text(v.get("topic")) if isinstance(v, dict) else ""
        if side == "start" and at > 0:
            a, b = 0.0, sents[at - 1].end
        elif side == "end" and at < len(sents) - 1:
            a, b = sents[at + 1].start, sents[-1].end
        else:
            continue
        out.append({"id": make_id("tangent", a), "start": round(a, 3), "end": round(b, 3), "edge": side,
                    "flag": EDGE_FLAGS[side], "topic": topic or ("Before the show" if side == "start" else "After the show"),
                    "reason": "Before the show starts." if side == "start" else "After the show ends."})
    return out


def is_backchannel(text: str) -> bool:
    """A sentence that is only a reaction ("Yeah.", "Right, right.", "Haha okay"): never a Reel's first or last."""
    ws = [w for w in (reel._norm(x) for x in text.split()) if w]
    return 0 < len(ws) <= 4 and all(w in BACKCHANNEL for w in ws)


def asks(t: dict) -> bool:
    """Whether the review should put this tangent to the producer as a question."""
    return not t.get("edge") and (t.get("flag") in ASK_FLAGS or bool(t.get("unsure")))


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


def _edge(sents: list[Sentence], i: int, side: str) -> float:
    """Gap midpoint before sentence i ('before') or after it ('after'), at most reel.EDGE_PAD from the sentence."""
    if side == "before":
        prev = sents[i - 1].end if i > 0 else sents[i].start - reel.EDGE_PAD
        return round(max(sents[i].start - reel.EDGE_PAD, (prev + sents[i].start) / 2), 3)
    nxt = sents[i + 1].start if i + 1 < len(sents) else sents[i].end + reel.EDGE_PAD
    return round(min(sents[i].end + reel.EDGE_PAD, (sents[i].end + nxt) / 2), 3)


def _gap_span(item, sents: list[Sentence]) -> tuple[float, float] | None:
    if not isinstance(item, dict) or not sents:
        return None
    i, j = _idx(item.get("from"), len(sents)), _idx(item.get("to"), len(sents))
    if i is None or j is None:
        return None
    if j < i:
        i, j = j, i
    return _edge(sents, i, "before"), _edge(sents, j, "after")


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
            flag = _text(t.get("flag")).lower().replace(" ", "_").replace("-", "_")
            item = {"id": make_id("tangent", sp[0]), "start": round(sp[0], 3), "end": round(sp[1], 3),
                    "topic": _text(t.get("topic")), "reason": _text(t.get("reason")),
                    "flag": flag if flag in FLAGS else "side_chat"}
            if t.get("unsure") is True:
                item["unsure"] = True
            tangents.append(item)
    tangents += _edges(r, sents)
    reels = []
    for c in r.get("reels") or []:
        sp = _span(c, sents)
        if not sp:
            continue
        hook = _text(c.get("hook"))
        category, layout = _text(c.get("category")).lower(), _text(c.get("layout")).lower().replace(" ", "_")
        item = {"id": make_id("reel", sp[0]), "start": round(sp[0], 3), "end": round(sp[1], 3),
                "title": _text(c.get("title")), "hook": hook,
                "category": category if category in cats else "other",
                "score": _score(c.get("score", 50)),
                "layout": layout if layout in LAYOUTS else "active_speaker",
                "caption": _text(c.get("caption")) or hook, "reason": _text(c.get("reason"))}
        skips = [g for g in (_gap_span(k, sents) for k in (c.get("skip") if isinstance(c.get("skip"), list) else [])) if g]
        if skips:
            item["skip"] = [list(g) for g in skips]
        g = _gap_span(c.get("cold_open"), sents)
        if g:
            mode = _text(c["cold_open"].get("mode")).lower()
            item["cold_open"] = {"start": g[0], "end": g[1], "mode": mode if mode in reel.MODES else "repeat"}
        if _text(c.get("payoff")):
            item["payoff"] = _text(c.get("payoff"))
        if _scores(c.get("scores")):
            item["scores"] = _scores(c.get("scores"))
        reels.append(item)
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


def _shape(r: dict, sents: list[Sentence], i: int, j: int) -> dict:
    """The reel over sentences i..j with only its valid skips and cold open (bad ones dropped, never the reel)."""
    a, b = sents[i].start, sents[j].end
    # a skip must not touch the first or last sentence
    skip = [k for k in (r.get("skip") or []) if k[0] >= sents[i].end - 1e-6 and k[1] <= sents[j].start + 1e-6]
    clip = reel.normalise({"start": a, "end": b, "skip": skip, "cold_open": r.get("cold_open")}, None, reel.MAX_SKIPS)
    out = {k: v for k, v in r.items() if k not in ("skip", "cold_open")}
    out.update(start=a, end=b)
    if clip["skip"]:
        out["skip"] = clip["skip"]
    if clip["cold_open"]:
        out["cold_open"] = clip["cold_open"]
    return out


def validate(script: dict, sents: list[Sentence], duration: float, cfg: Config) -> dict:
    """Enforce the rules in code (the LLM is not trusted); fill default decisions. Returns the script."""
    s = cfg.selection
    # opening/closing trims first: from 0 or to the end, a sane length, cut unless the reviewer kept them
    tangents: list[dict] = []
    for t in script.get("tangents", []):
        if t.get("edge") not in EDGE_FLAGS:
            continue
        rng = _snap(t["start"], t["end"], sents)
        if not rng:
            continue
        a, b = (0.0, sents[rng[1]].end) if t["edge"] == "start" else (sents[rng[0]].start, round(duration, 3))
        if b - a < MIN_EDGE or b - a > MAX_EDGE * duration or any(x.get("edge") == t["edge"] for x in tangents):
            continue
        tangents.append({**t, "id": make_id("tangent", a), "start": round(a, 3), "end": round(b, 3),
                         "flag": EDGE_FLAGS[t["edge"]], "ask": False,
                         "decision": t.get("decision") if t.get("decision") in ("cut", "keep") else "cut"})
    # middle tangents: snapped, long enough, not overlapping each other or a trim; the producer's call
    # ones are cut by default unless the model was unsure
    for t in sorted(script.get("tangents", []), key=lambda t: t["start"]):
        if t.get("edge"):
            continue
        rng = _snap(t["start"], t["end"], sents)
        if not rng:
            continue
        a, b = sents[rng[0]].start, sents[rng[1]].end
        if b - a < MIN_TANGENT or _overlaps(a, b, tangents):
            continue
        item = {**t, "id": make_id("tangent", a), "start": round(a, 3), "end": round(b, 3),
                "flag": t.get("flag") if t.get("flag") in FLAGS else "side_chat"}
        item["ask"] = asks(item)
        default = "keep" if item.get("unsure") else "cut"
        item["decision"] = t.get("decision") if t.get("decision") in ("cut", "keep") else default
        tangents.append(item)
    tangents.sort(key=lambda t: t["start"])
    # reels: best first wins an overlap; trimmed to sentence boundaries into min_len..max_len
    reels: list[dict] = []
    for r in sorted(script.get("reels", []), key=lambda r: -float(r.get("score", 0))):
        rng = _snap(r["start"], r["end"], sents)
        if not rng:
            continue
        i, j = rng
        # never start or end inside an off-topic stretch or on a bare reaction: move the ends inwards
        while i < j and (_overlaps(sents[i].start, sents[i].end, tangents) or is_backchannel(sents[i].text)):
            i += 1
        while j > i and (_overlaps(sents[j].start, sents[j].end, tangents) or is_backchannel(sents[j].text)):
            j -= 1
        shaped = _shape(r, sents, i, j)
        while j > i and reel.body_duration(shaped) > s.max_len:
            j -= 1
            shaped = _shape(r, sents, i, j)
        if i > 0 and opens_badly_text(sents[i].text) and not is_backchannel(sents[i - 1].text):
            wide = _shape(r, sents, i - 1, j)           # widen by the sentence before, if it still fits
            if (reel.body_duration(wide) <= s.max_len
                    and not _overlaps(sents[i - 1].start, sents[j].end, tangents + reels)):
                i, shaped = i - 1, wide
        a, b = sents[i].start, sents[j].end
        if not (s.min_len <= reel.body_duration(shaped) <= s.max_len) or _overlaps(a, b, tangents) or _overlaps(a, b, reels):
            continue
        reels.append({**shaped, "id": make_id("reel", a), "start": round(a, 3), "end": round(b, 3)})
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


def _remember(out: dict, cfg: Config) -> dict:
    """Show memory on the parsed reply: banned words scrubbed, already-posted Reels dropped."""
    banned = cfg.show.banned_words
    out["title"] = scrub(out["title"], banned) or out["title"]
    out["alternatives"] = [a for a in (scrub(a, banned) for a in out["alternatives"]) if a]
    out["reels"] = [clean_pick(r, banned) for r in out["reels"]]
    out["reels"], dropped = drop_posted(out["reels"], cfg.show.posted)
    for r in dropped:
        print(f"dropped already-posted reel: {r.get('title')!r}", file=sys.stderr)
    return out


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
        out = _remember(out, cfg)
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
        for k in ("skip", "cold_open", "payoff", "scores"):
            if r.get(k):
                out[-1][k] = r[k]
    return out
