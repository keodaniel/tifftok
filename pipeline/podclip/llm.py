"""Plain-HTTP LLM calls (no SDK): Anthropic's Messages API, or any OpenAI-compatible endpoint (Ollama, vLLM...)."""
from __future__ import annotations

import json
import os
import urllib.request


def _post(url: str, body: dict, headers: dict) -> dict:
    req = urllib.request.Request(url, json.dumps(body).encode(), headers={"content-type": "application/json", **headers})
    with urllib.request.urlopen(req, timeout=600) as r:
        return json.loads(r.read())


def ask(cfg, prompt: str, max_tokens: int = 4000) -> str:
    s = cfg.selection
    key = os.environ.get(s.api_key_env, "")
    if s.provider == "anthropic":
        if not key:
            raise SystemExit(f"Set ${s.api_key_env}")
        r = _post((s.base_url or "https://api.anthropic.com") + "/v1/messages",
                  {"model": s.model, "max_tokens": max_tokens, "messages": [{"role": "user", "content": prompt}]},
                  {"x-api-key": key, "anthropic-version": "2023-06-01"})
        return "".join(b.get("text", "") for b in r["content"])
    if s.provider == "openai":
        r = _post((s.base_url or "https://api.openai.com/v1").rstrip("/") + "/chat/completions",
                  {"model": s.model, "max_tokens": max_tokens, "messages": [{"role": "user", "content": prompt}]},
                  {"authorization": f"Bearer {key}"} if key else {})
        return r["choices"][0]["message"]["content"]
    raise SystemExit(f"unknown selection.provider '{s.provider}'")


def parse_json(text: str):
    """First JSON object or array in `text`, tolerating code fences and prose around it."""
    dec = json.JSONDecoder()
    for i, ch in enumerate(text):
        if ch in "[{":
            try:
                return dec.raw_decode(text, i)[0]
            except ValueError:
                continue
    raise ValueError(f"no JSON in model reply:\n{text[:500]}")
