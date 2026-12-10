"""Pick self-contained clips from the transcript with an LLM, then snap them to sentence boundaries.

Uses plain HTTP (no SDK): Anthropic's Messages API, or any OpenAI-compatible endpoint (Ollama, vLLM...).
"""
from __future__ import annotations

import json
import os
import re
import urllib.request

from .config import Config
from .transcript import Sentence, Word, sentences

PROMPT = """You are a short-form video editor. Below is a diarized podcast transcript, one sentence per line:
[start_seconds] SPEAKER: text

Choose the {count} best moments for Instagram Reels. Each clip must:
- be {min_len:.0f}-{max_len:.0f} seconds long;
- make sense to someone who hasn't heard the rest of the episode;
- open with a hook in the first sentence (a bold claim, a question, a surprising fact, a story beat);
- end on a complete thought, not mid-argument.
Clips must not overlap. {instructions}

Reply with only a JSON array, no prose:
[{{"start": <seconds>, "end": <seconds>, "title": "<short title>", "hook": "<why it works>"}}]

TRANSCRIPT
{transcript}
"""


def _post(url: str, body: dict, headers: dict) -> dict:
    req = urllib.request.Request(url, json.dumps(body).encode(), headers={"content-type": "application/json", **headers})
    with urllib.request.urlopen(req, timeout=600) as r:
        return json.loads(r.read())


def ask(cfg: Config, prompt: str) -> str:
    s = cfg.selection
    key = os.environ.get(s.api_key_env, "")
    if s.provider == "anthropic":
        if not key:
            raise SystemExit(f"Set ${s.api_key_env}")
        r = _post((s.base_url or "https://api.anthropic.com") + "/v1/messages",
                  {"model": s.model, "max_tokens": 4000, "messages": [{"role": "user", "content": prompt}]},
                  {"x-api-key": key, "anthropic-version": "2023-06-01"})
        return "".join(b.get("text", "") for b in r["content"])
    if s.provider == "openai":
        r = _post((s.base_url or "https://api.openai.com/v1").rstrip("/") + "/chat/completions",
                  {"model": s.model, "messages": [{"role": "user", "content": prompt}]},
                  {"authorization": f"Bearer {key}"} if key else {})
        return r["choices"][0]["message"]["content"]
    raise SystemExit(f"unknown selection.provider '{s.provider}'")


def transcript_text(sents: list[Sentence], cfg: Config) -> str:
    return "\n".join(f"[{s.start:.1f}] {cfg.speaker_of(s.speaker) or s.speaker}: {s.text}" for s in sents)


def parse(reply: str) -> list[dict]:
    m = re.search(r"\[.*\]", reply, re.S)
    if not m:
        raise ValueError(f"no JSON array in model reply:\n{reply[:500]}")
    return json.loads(m.group(0))


def snap(raw: list[dict], sents: list[Sentence], min_len: float, max_len: float) -> list[dict]:
    """Move each clip's ends to the nearest sentence boundaries; drop bad or overlapping clips."""
    clips: list[dict] = []
    for c in raw:
        try:
            a, b = float(c["start"]), float(c["end"])
        except (KeyError, TypeError, ValueError):
            continue
        start = min(sents, key=lambda s: abs(s.start - a)).start
        end = min((s for s in sents if s.end > start), key=lambda s: abs(s.end - b), default=None)
        if end is None:
            continue
        end = end.end
        if not (min_len * 0.8 <= end - start <= max_len * 1.25):
            continue
        if any(start < k["end"] and end > k["start"] for k in clips):
            continue
        clips.append({"start": round(max(0, start - 0.15), 3), "end": round(end + 0.35, 3),
                      "title": str(c.get("title", "")), "hook": str(c.get("hook", ""))})
    clips.sort(key=lambda k: k["start"])
    for i, k in enumerate(clips, 1):
        k["id"] = f"clip{i:02d}"
    return clips


def select(cfg: Config, words: list[Word]) -> list[dict]:
    s = cfg.selection
    sents = sentences(words)
    prompt = PROMPT.format(count=s.count, min_len=s.min_len, max_len=s.max_len,
                           instructions=s.instructions, transcript=transcript_text(sents, cfg))
    return snap(parse(ask(cfg, prompt)), sents, s.min_len, s.max_len)
