"""Episode title, summary and chapters for the full edit (out/episode.json). One LLM call; chapters validated."""
from __future__ import annotations

from . import llm
from .brief import brief, display_name
from .memory import scrub
from .edit import Timeline
from .transcript import Word, sentences

MIN_GAP = 10.0

PROMPT = """You are helping publish a podcast episode to YouTube. Below is the transcript of the edited episode,
one sentence per line: [mm:ss] SPEAKER: text. Stamps are in the final video's time.

{brief}
Write:
- title: a specific, curiosity-driving title, at most 70 characters, no clickbait lies;
- alternatives: {n_alt} other title options;
- summary: 2-4 sentences for the video description, plain prose;
- chapters: {chapters} chapters, each {{"at": <seconds from the start, at a topic change>, "title": "<2-5 words>"}};
  the first at 0, at least 10 seconds apart;
- tags: 3-8 lowercase keywords.

Reply with only a JSON object, no prose:
{{"title": "...", "alternatives": ["..."], "summary": "...", "chapters": [{{"at": 0, "title": "Intro"}}], "tags": ["..."]}}

TRANSCRIPT ({minutes:.0f} min)
{transcript}
"""


def stamp(t: float) -> str:
    """h:mm:ss at one hour or more, else m:ss."""
    t = int(max(0, t))
    h, rem = divmod(t, 3600)
    m, s = divmod(rem, 60)
    return f"{h}:{m:02d}:{s:02d}" if h else f"{m}:{s:02d}"


def kept_words(words: list[Word], edit: dict) -> list[Word]:
    """Words whose midpoint is not inside a cut that is still cut (restored cuts keep their words)."""
    cuts = [(c["start"], c["end"]) for c in edit.get("cuts", []) if not c.get("restored")]
    return [w for w in words if not any(a <= (w.start + w.end) / 2 < b for a, b in cuts)]


def edited_sentences(words: list[Word], edit: dict) -> list[tuple[float, str | None, str]]:
    """[(edited start, speaker, text)] for the sentences that survive the edit."""
    tl = Timeline(edit["keep"])
    return [(tl.to_edited(s.start), s.speaker, s.text) for s in sentences(kept_words(words, edit))]


def _spaced(duration: float, starts: list[float], n: int) -> list[dict]:
    out: list[dict] = []
    for i in range(n):
        target = duration * i / n
        at = min(starts, key=lambda s: abs(s - target)) if starts else target
        if i == 0:
            at = 0.0
        if out and at - out[-1]["at"] < MIN_GAP:
            continue
        out.append({"at": round(at, 3), "title": "Intro" if i == 0 else f"Part {i + 1}"})
    return out


def validate_chapters(chapters: list, duration: float, sentence_starts: list[float]) -> list[dict]:
    """Snap to sentence starts (edited time), sort, first at 0, >= 10 s apart, < duration; fall back to Part N."""
    starts = sorted(sentence_starts)
    first_title = ""
    cand: list[dict] = []
    for c in chapters or []:
        try:
            at, title = float(c["at"]), str(c.get("title") or "").strip()
        except (KeyError, TypeError, ValueError, AttributeError):
            continue
        if at < 0 or at >= duration:
            continue
        cand.append({"at": min(starts, key=lambda s: abs(s - at)) if starts else at, "title": title})
    cand.sort(key=lambda c: c["at"])
    if cand and cand[0]["at"] < MIN_GAP:
        first_title = cand[0]["title"]
    out = [{"at": 0.0, "title": first_title or "Intro"}]
    for c in cand:
        if c["at"] >= duration or c["at"] - out[-1]["at"] < MIN_GAP or not c["title"]:
            continue
        out.append({"at": round(c["at"], 3), "title": c["title"]})
    if duration < 30:
        return out[:1]
    if len(out) < 3 and duration >= 60:
        n = max(3, min(8, int(duration // 120) or 3))
        out = _spaced(duration, starts, n)
        while len(out) < 3:  # sentence snapping collapsed neighbours: space by time instead
            out = [{"at": round(duration * i / 3, 3), "title": "Intro" if i == 0 else f"Part {i + 1}"} for i in range(3)]
    return out


def fallback(words: list[Word], edit: dict) -> dict:
    sents = edited_sentences(words, edit)
    dur = Timeline(edit["keep"]).duration
    title = (sents[0][2] if sents else "Episode").strip()
    if len(title) > 70:
        title = title[:67].rsplit(" ", 1)[0] + "..."
    n = max(3, min(8, int(dur // 300) or 3)) if dur >= 60 else 1
    chapters = validate_chapters(_spaced(dur, [s[0] for s in sents], n) if dur >= 30 else [], dur,
                                 [s[0] for s in sents])
    return {"title": title, "alternatives": [], "summary": "", "chapters": chapters, "tags": []}


def summarize(cfg, words: list[Word], edit: dict) -> dict:
    sents = edited_sentences(words, edit)
    dur = Timeline(edit["keep"]).duration
    if not sents:
        out = fallback(words, edit)
        out["warning"] = "no transcript"
        return out
    try:
        speaker = lambda s: display_name(cfg, s)  # noqa: E731
        text = "\n".join(f"[{int(round(t)) // 60:02d}:{int(round(t)) % 60:02d}] {speaker(sp) or sp}: {tx}"
                         for t, sp, tx in sents)
        n_ch = "3-8" if dur >= 600 else "3-5"
        prompt = PROMPT.format(brief=brief(cfg), n_alt=3, chapters=n_ch, minutes=dur / 60, transcript=text)
        r = llm.parse_json(llm.ask(cfg, prompt, max_tokens=3000))
        if not isinstance(r, dict):
            raise ValueError("reply is not a JSON object")
        banned = cfg.show.banned_words
        title = scrub(str(r.get("title") or "").strip(), banned)
        if not title:
            raise ValueError("reply has no title")
        alts = [a for a in (scrub(str(a).strip(), banned) for a in (r.get("alternatives") or [])) if a][:4]
        tags = [str(t).strip().lstrip("#").replace(" ", "") for t in (r.get("tags") or []) if str(t).strip()][:8]
        return {"title": title, "alternatives": alts, "summary": str(r.get("summary") or "").strip(),
                "chapters": validate_chapters(r.get("chapters"), dur, [s[0] for s in sents]), "tags": tags}
    except (Exception, SystemExit) as e:  # no key, network, bad reply: the pipeline still finishes
        out = fallback(words, edit)
        out["warning"] = f"LLM summary failed: {e}"
        return out


def from_script(script: dict, words: list[Word], edit: dict) -> dict:
    """Episode metadata from an approved script (task 11): no LLM call. Chapters go source -> edited time."""
    sents = edited_sentences(words, edit)
    dur = Timeline(edit["keep"]).duration
    tl = Timeline(edit["keep"])
    base = fallback(words, edit) if not str(script.get("title") or "").strip() else None
    # a chapter that starts inside a stretch the reviewer cut (the pre-show "Intro") would land on top of
    # the next one: drop it so the next chapter's title is the one at that point
    cut = [(float(t["start"]), float(t["end"])) for t in script.get("tangents") or []
           if isinstance(t, dict) and t.get("decision", "cut") == "cut"]
    chapters = [{"at": tl.to_edited(float(c["at"])), "title": c.get("title", "")}
                for c in script.get("chapters") or [] if isinstance(c, dict) and "at" in c
                and not any(a <= float(c["at"]) < b for a, b in cut)]
    out = {"title": (base or script)["title"].strip(),
           "alternatives": [str(a).strip() for a in script.get("alternatives") or [] if str(a).strip()][:4],
           "summary": str(script.get("summary") or "").strip(),
           "chapters": validate_chapters(chapters, dur, [s[0] for s in sents]),
           "tags": [str(t).strip().lstrip("#").replace(" ", "") for t in script.get("tags") or [] if str(t).strip()][:8]}
    if script.get("warning"):
        out["warning"] = script["warning"]
    return out


def description(meta: dict) -> str:
    """Summary, blank line, `0:00 Intro` chapter lines, blank line, hashtags."""
    parts = []
    if meta.get("summary"):
        parts.append(meta["summary"].strip())
    if meta.get("chapters"):
        parts.append("\n".join(f"{stamp(c['at'])} {c['title']}" for c in meta["chapters"]))
    tags = ["#" + t.lstrip("#").replace(" ", "") for t in meta.get("tags") or [] if t.strip()]
    if tags:
        parts.append(" ".join(tags))
    return "\n\n".join(parts)
