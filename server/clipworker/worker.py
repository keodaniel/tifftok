"""OptiPlex worker: claim an episode from the API, process it with podclip, upload the clips.

  python -m clipworker.worker [--once]

Stdlib HTTP only. Configuration comes from environment variables (see .env.example).
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import threading
import time
import traceback
import urllib.error
import urllib.request
from pathlib import Path

import yaml
from podclip import edit as editlib
from podclip import faces, glossary, reel, render, transcript
from podclip.config import Rules
from podclip.shots import turns as shots_turns
from podclip.probe import MAX_SECONDS, frame_size, probe, problems

CHUNK = 1 << 20
UA = "clipworker/0.2"
EDIT_PART_SIZE = 50 << 20
STOP = threading.Event()


class JobError(Exception):
    """A failure whose message is already written for the user."""


# --- pure helpers -----------------------------------------------------------

def parse_box(text: str, frame_w: int, frame_h: int) -> list[int]:
    """'0.05,0.1,0.4,0.8' (fractions of width/height) -> [x, y, w, h] in pixels."""
    try:
        fx, fy, fw, fh = (float(p) for p in text.split(","))
    except ValueError:
        raise JobError(f"Bad box setting '{text}': expected four numbers like 0.05,0.1,0.4,0.8")
    x, y = round(fx * frame_w), round(fy * frame_h)
    w, h = round(fw * frame_w), round(fh * frame_h)
    return [x, y, max(2, min(w, frame_w - x)), max(2, min(h, frame_h - y))]


def _num(show_clips: dict, key: str, fallback, cast):
    """The show's clip setting, else the env fallback."""
    v = show_clips.get(key)
    return cast(v if v is not None else fallback)


def with_show(job: dict, ep: dict | None = None) -> dict:
    """`ep` (default: the job) carrying the show of the job, else of its episode; unchanged without a show."""
    ep = job if ep is None else ep
    for src in (job, ep, job.get("episode")):
        if isinstance(src, dict) and isinstance(src.get("show"), dict):
            return {**ep, "show": src["show"]}
    return ep


def session_config(ep: dict, frame_w: int, frame_h: int, env) -> dict:
    left = parse_box(env.get("BOX_LEFT", "0.05,0.1,0.4,0.8"), frame_w, frame_h)
    right = parse_box(env.get("BOX_RIGHT", "0.55,0.1,0.4,0.8"), frame_w, frame_h)
    a, b = ("right", "left") if ep.get("swap_speakers") else ("left", "right")
    show = ep.get("show") if isinstance(ep.get("show"), dict) else None
    clips = (show or {}).get("clips") or {}
    hosts = [h for h in (show or {}).get("hosts") or [] if isinstance(h, dict)]
    cfg = {
        "sources": {"wide": "source.mp4"},
        "speakers": {"left": {"source": "wide", "box": left}, "right": {"source": "wide", "box": right}},
        "audio_source": "wide",
        "speaker_map": {"SPEAKER_00": a, "SPEAKER_01": b},
        "work_dir": "work",
        "out_dir": "out",
        "selection": {"count": _num(clips, "count", env.get("CLIP_COUNT", 3), int),
                      "min_len": _num(clips, "min_len", env.get("CLIP_MIN", 20), float),
                      "max_len": _num(clips, "max_len", env.get("CLIP_MAX", 60), float)},
        "transcription": {"model": env.get("WHISPER_MODEL", "medium"), "min_speakers": 1,
                          "max_speakers": max(2, len(hosts)) if show else 2,
                          **({"initial_prompt": env["WHISPER_PROMPT"]} if "WHISPER_PROMPT" in env else {})},
    }
    brand = brand_config(env)
    if show:
        sb = show.get("brand") or {}
        captions = {k: sb[f"caption_{k}"] for k in ("font", "color", "highlight", "uppercase")
                    if sb.get(f"caption_{k}") is not None}
        if captions:
            cfg["captions"] = captions
        for k in ("hook_title", "hook_font", "hook_color", "hook_box"):
            if sb.get(k) is not None:
                brand[k] = sb[k]
        if sb.get("end_text"):  # an empty end text leaves BRAND_END_TEXT in charge
            brand["end_text"] = sb["end_text"]
        ai = show.get("ai") or {}
        cfg["show"] = {"name": show.get("name") or "", "about": ai.get("about") or "", "tone": ai.get("tone") or "",
                       **({"categories": ai["categories"]} if ai.get("categories") else {}),
                       "hashtags": list(ai.get("hashtags") or []), "keep": ai.get("keep") or "",
                       "cut": ai.get("cut") or "",
                       "hosts": [{"name": h.get("name") or "", "seat": h.get("seat")} for h in hosts]}
        for k in ("audience", "avoid"):
            if ai.get(k):
                cfg["show"][k] = ai[k]
        for k in ("banned_words", "title_examples"):
            if ai.get(k):
                cfg["show"][k] = list(ai[k])
        if isinstance(show.get("glossary"), dict) and show["glossary"]:
            cfg["show"]["glossary"] = dict(show["glossary"])
        eid = ep.get("id") or ep.get("episode_id")
        posted = [{"title": p.get("title") or "", "start": p.get("start"), "end": p.get("end"),
                   "this_episode": bool(eid) and p.get("episode_id") == eid}
                  for p in show.get("posted") or [] if isinstance(p, dict)]
        if posted:
            cfg["show"]["posted"] = posted
    if brand:
        cfg["brand"] = brand
    return cfg


def refresh_glossary(work: Path, cfg: dict):
    """transcript.json = the glossary applied to Whisper's words (a no-op for a show without a glossary)."""
    glossary.refresh(work, (cfg.get("show") or {}).get("glossary") or {})


def brand_config(env) -> dict:
    """BRAND_* env -> session.yaml `brand:` (only keys that are set; hook_title defaults to true).

    No logo unless BRAND_LOGO names one."""
    brand: dict = {}
    logo = str(env.get("BRAND_LOGO") or "").strip()
    if logo and logo.lower() not in ("none", "off", "0", "false"):
        brand["logo"] = logo
    if env.get("BRAND_LOGO_CORNER"):
        brand["logo_corner"] = env["BRAND_LOGO_CORNER"]
    brand["hook_title"] = str(env.get("BRAND_HOOK", "1")).strip().lower() not in ("0", "false", "no", "off", "")
    if env.get("BRAND_END_TEXT"):
        brand["end_text"] = env["BRAND_END_TEXT"]
    return brand


def fake_transcript(duration: float, turn: float = 6.0) -> list[transcript.Word]:
    """Synthetic words over the whole duration, speakers alternating every `turn` seconds."""
    words: list[transcript.Word] = []
    t, i = 0.0, 0
    while t < duration - 0.5:
        end = min(t + turn, duration)
        n = max(1, int((end - t) / 0.5))
        step = (end - t) / n
        spk = f"SPEAKER_0{i % 2}"
        for k in range(n):
            text = f"word{k}" + ("." if k == n - 1 else "")
            words.append(transcript.Word(round(t + k * step, 3), round(t + (k + 1) * step - 0.05, 3), text, spk))
        t, i = end, i + 1
    return words


FAKE_LAYOUTS = ("active_speaker", "split", "wide")
FAKE_CATEGORIES = ("advice", "opinion", "funny")


def fake_clips(duration: float, count: int, length: float = 20.0) -> list[dict]:
    n = max(1, min(count, int(duration // length)))
    length = min(length, duration)
    step = duration / n
    clips = []
    for i in range(n):
        start = round(min(i * step + (step - length) / 2, duration - length), 3)
        clips.append({"id": f"clip{i + 1:02d}", "start": start, "end": round(start + length, 3),
                      "title": f"Test clip {i + 1}", "hook": f"Test hook {i + 1}",
                      "category": FAKE_CATEGORIES[i % len(FAKE_CATEGORIES)], "score": max(0, 90 - 7 * i),
                      "layout": FAKE_LAYOUTS[i % len(FAKE_LAYOUTS)],
                      "caption": f"Test caption {i + 1}. #test", "reason": f"Fake clip {i + 1} for a dry run"})
    if length >= 16:  # exercise the skip path on the first clip (3 s cut from its middle)
        mid = clips[0]["start"] + length / 2
        clips[0]["skip"] = [[round(mid - 1.5, 3), round(mid + 1.5, 3)]]
    return clips


def script_id(kind: str, start: float) -> str:
    """Stable id like pipeline's script ids: kind letter + 8 hex of sha1(kind, start rounded to 1 s)."""
    return kind[0] + hashlib.sha1(f"{kind}:{round(start)}".encode()).hexdigest()[:8]


def fake_script(duration: float, count: int, previous: dict | None = None, feedback: str | None = None,
                now: str | None = None) -> dict:
    """Synthetic work/script.json (task 11): 2 tangents of 25-60 s (shrunk on short videos), ~6 Reels with
    scores, 3 chapters, metadata. Decisions default per spec and carry over from `previous` by id;
    `feedback` is appended to the feedback list."""
    n = max(1, min(6, int(duration // 20)))
    w = duration / (n + 2)
    tangent_slots = {1, max(2, n)}
    tangents, reels, ri = [], [], 0
    for slot in range(n + 2):
        lo = slot * w
        if slot in tangent_slots:
            length = min(60.0, max(25.0, w * 0.9), w * 0.9)
            start = round(lo + (w - length) / 2, 3)
            tangents.append({"id": script_id("tangent", start), "start": start, "end": round(start + length, 3),
                             "topic": f"Fake tangent {len(tangents) + 1}",
                             "reason": "Off-topic chat for a dry run", "decision": "cut",
                             # task 26: the first is cut without asking, the second is the producer's call
                             "flag": "side_chat" if tangents else "logistics", "ask": bool(tangents)})
        else:
            length = min(30.0, w * 0.8)
            start = round(lo + (w - length) / 2, 3)
            reels.append({"id": script_id("reel", start), "start": start, "end": round(start + length, 3),
                          "title": f"Test reel {ri + 1}", "hook": f"Test hook {ri + 1}",
                          "category": FAKE_CATEGORIES[ri % len(FAKE_CATEGORIES)], "score": max(0, 92 - 7 * ri),
                          "layout": FAKE_LAYOUTS[ri % len(FAKE_LAYOUTS)], "caption": f"Test caption {ri + 1}. #test",
                          "reason": f"Fake Reel {ri + 1} for a dry run", "decision": "skip"})
            ri += 1
    for r in sorted(reels, key=lambda r: -r["score"])[:max(1, count)]:
        r["decision"] = "make"
    old = {x["id"]: x["decision"] for k in ("tangents", "reels") for x in (previous or {}).get(k, [])}
    for x in tangents + reels:
        x["decision"] = old.get(x["id"], x["decision"])
    fb = list((previous or {}).get("feedback") or [])
    if feedback:
        fb.append({"at": now or time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "text": feedback})
    return {"version": 1, "status": "proposed", "title": "Test episode: the fake script",
            "alternatives": ["A different title", "Another title"],
            "summary": "A fake summary of the episode for a dry run.",
            "tags": ["test", "fake"],
            "chapters": [{"at": 0.0, "title": "Intro"}, {"at": round(duration * 0.4, 3), "title": "Middle"},
                         {"at": round(duration * 0.75, 3), "title": "Wrap up"}],
            "tangents": tangents, "reels": reels, "feedback": fb}


V2_KEYS = ("skip", "cold_open", "payoff", "scores")  # reels v2 clip fields (task 19), kept when present


def clip_result(c: dict) -> dict:
    """One clip as sent to the API (done / upload)."""
    return {"key": c["id"], "start": c["start"], "end": c["end"], "title": c.get("title", ""),
            "hook": c.get("hook", ""), "caption": c.get("caption") or c.get("hook", ""),
            "category": c.get("category") or "other", "score": c.get("score", 50),
            "layout": c.get("layout") or "active_speaker", "reason": c.get("reason") or "",
            "subtitle_overrides": c.get("subtitle_overrides") or {},
            "skip": c.get("skip") or [], "cold_open": c.get("cold_open") or None}


def clips_from_script(script: dict) -> list[dict]:
    """Clip entries (clips.json shape) for the Reels marked `make`, in time order; id = the Reel id."""
    out = []
    for r in sorted((r for r in script.get("reels", []) if r.get("decision") == "make"), key=lambda r: r["start"]):
        out.append({"id": r["id"], "start": r["start"], "end": r["end"], "title": r.get("title", ""),
                    "hook": r.get("hook", ""), "category": r.get("category") or "other",
                    "score": r.get("score", 50), "layout": r.get("layout") or "active_speaker",
                    "caption": r.get("caption") or r.get("hook", ""), "reason": r.get("reason") or ""})
        out[-1].update({k: r[k] for k in V2_KEYS if r.get(k) is not None})
    return out


def write_script_if_changed(work: Path, script: dict) -> bool:
    """Write work/script.json only when its content differs, so mtimes don't force re-runs."""
    p = work / "script.json"
    if p.exists():
        try:
            if json.loads(p.read_text()) == script:
                return False
        except ValueError:
            pass
    work.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(script, indent=2))
    return True


# --- API --------------------------------------------------------------------

class Api:
    def __init__(self, env):
        self.base = env["API_URL"].rstrip("/")
        self.headers = {"Authorization": f"Bearer {env['WORKER_TOKEN']}", "User-Agent": UA}
        if env.get("CF_ACCESS_CLIENT_ID") and env.get("CF_ACCESS_CLIENT_SECRET"):
            self.headers["CF-Access-Client-Id"] = env["CF_ACCESS_CLIENT_ID"]
            self.headers["CF-Access-Client-Secret"] = env["CF_ACCESS_CLIENT_SECRET"]

    def request(self, method, path, data=None, headers=None, timeout=60):
        h = dict(self.headers)
        h.update(headers or {})
        req = urllib.request.Request(self.base + path, data=data, method=method, headers=h)
        return urllib.request.urlopen(req, timeout=timeout)

    def json(self, method, path, body=None):
        data = json.dumps(body).encode() if body is not None else b""
        with self.request(method, path, data, {"Content-Type": "application/json"}) as r:
            raw = r.read()
            return None if r.status == 204 or not raw else json.loads(raw)

    def claim(self):
        """The raw claim reply: {"episode": ...}, {"clip": ...} or None."""
        return self.json("POST", "/api/worker/claim")

    def put_transcript(self, eid, words):
        self.json("PUT", f"/api/worker/episodes/{eid}/transcript", {"words": words})

    def put_script(self, eid, script: dict):
        self.json("PUT", f"/api/worker/episodes/{eid}/script", script)

    def rendered(self, cid):
        self.json("POST", f"/api/worker/clips/{cid}/rendered")

    def fail_clip(self, cid, msg):
        self.json("POST", f"/api/worker/clips/{cid}/fail", {"error": msg[:2000]})

    def stage(self, eid, stage):
        print(f"[{eid}] stage: {stage}", flush=True)
        self.json("POST", f"/api/worker/episodes/{eid}/stage", {"stage": stage})

    def fail(self, eid, msg):
        self.json("POST", f"/api/worker/episodes/{eid}/fail", {"error": msg[:2000]})

    def done(self, eid, clips, replace=False):
        self.json("POST", f"/api/worker/episodes/{eid}/done", {"clips": clips, **({"replace": True} if replace else {})})

    def put_bundle(self, eid, bundle):
        self.json("PUT", f"/api/worker/episodes/{eid}/bundle", bundle)

    def get_mouth(self, eid):
        """The phone's mouth track {"rate", "samples"}, or None when it sent none (404)."""
        try:
            return self.json("GET", f"/api/worker/episodes/{eid}/mouth")
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return None
            raise

    def reprocessed(self, eid):
        """Ack: the local files for a reprocess are reset."""
        self.json("POST", f"/api/worker/episodes/{eid}/reprocessed")

    def download(self, eid, dest: Path):
        part = dest.with_name(dest.name + ".part")
        n = 0
        with self.request("GET", f"/api/worker/episodes/{eid}/source", timeout=300) as r, open(part, "wb") as f:
            while chunk := r.read(CHUNK):
                f.write(chunk)
                n += len(chunk)
        part.rename(dest)
        return n

    def put_setup_file(self, eid, name, path: Path):
        ctype = "audio/mp4" if name.endswith(".m4a") else "image/jpeg"
        with open(path, "rb") as f:
            with self.request("PUT", f"/api/worker/episodes/{eid}/setup/files/{name}", f,
                              {"Content-Type": ctype, "Content-Length": str(path.stat().st_size)}) as r:
                r.read()

    def put_setup(self, eid, setup, status, source):
        self.json("PUT", f"/api/worker/episodes/{eid}/setup", {"setup": setup, "status": status, "source": source})

    def get_setup(self, eid):
        """{status, source, setup, swap_speakers}"""
        return self.json("GET", f"/api/worker/episodes/{eid}/setup")

    def wait_setup(self, eid):
        """Release the job until setup is confirmed. {ok, status}; status 'queued' if it was confirmed meanwhile."""
        return self.json("POST", f"/api/worker/episodes/{eid}/wait_setup")

    def upload_clip(self, eid, key, path: Path):
        with open(path, "rb") as f:
            with self.request("PUT", f"/api/worker/episodes/{eid}/clips/{key}", f,
                              {"Content-Type": "video/mp4", "Content-Length": str(path.stat().st_size)},
                              timeout=600) as r:
                r.read()

    def upload_poster(self, eid, key, path: Path):
        with open(path, "rb") as f:
            with self.request("PUT", f"/api/worker/episodes/{eid}/clips/{key}/poster", f,
                              {"Content-Type": "image/jpeg", "Content-Length": str(path.stat().st_size)},
                              timeout=120) as r:
                r.read()

    # --- full episode edit (task 07) ---
    def edit_stage(self, eid, stage):
        print(f"[{eid}] edit stage: {stage}", flush=True)
        self.json("POST", f"/api/worker/episodes/{eid}/edit/stage", {"stage": stage})

    def edit_fail(self, eid, msg):
        self.json("POST", f"/api/worker/episodes/{eid}/edit/fail", {"error": msg[:2000]})

    def edit_upload(self, eid, path: Path, part_size: int | None = None):
        """Multipart upload of the edited video: parts numbered from 1, each PUT returns {etag}."""
        part_size = part_size or EDIT_PART_SIZE
        base = f"/api/worker/episodes/{eid}/edit/upload"
        upload_id = self.json("POST", base)["uploadId"]
        parts = []
        with open(path, "rb") as f:
            n = 0
            while chunk := f.read(part_size):
                n += 1
                with self.request("PUT", f"{base}/{n}?uploadId={upload_id}", chunk,
                                  {"Content-Type": "application/octet-stream",
                                   "Content-Length": str(len(chunk))}, timeout=600) as r:
                    etag = json.loads(r.read())["etag"]
                parts.append({"partNumber": n, "etag": etag})
        if not parts:
            raise JobError(f"{path.name} is empty")
        self.json("POST", f"{base}/complete", {"uploadId": upload_id, "parts": parts})

    def edit_srt(self, eid, path: Path):
        data = path.read_bytes()
        with self.request("PUT", f"/api/worker/episodes/{eid}/edit/srt", data,
                          {"Content-Type": "application/x-subrip", "Content-Length": str(len(data))}) as r:
            r.read()

    def put_edit_audio(self, eid, path: Path):
        """Preview audio of the source timeline for the cut review queue (raw body, audio/mp4)."""
        data = path.read_bytes()
        with self.request("PUT", f"/api/worker/episodes/{eid}/edit/audio", data,
                          {"Content-Type": "audio/mp4", "Content-Length": str(len(data))}, timeout=600) as r:
            r.read()

    def edit_done(self, eid, meta, edit):
        self.json("POST", f"/api/worker/episodes/{eid}/edit/done", {"meta": meta, "edit": edit})


# --- speaker setup helpers --------------------------------------------------

NOT_FOUND_EXIT = 2  # podclip setup: both hosts not found
SETUP_FILE_KEYS = ("previews", "samples")


def send_poster(api, eid, key, video: Path):
    """Poster JPEG next to the clip, uploaded right after the video. Never fails the job."""
    try:
        jpg = video.with_suffix(".jpg")
        render.poster(video, jpg)
        api.upload_poster(eid, key, jpg)
    except Exception as e:  # noqa: BLE001
        print(f"[{eid}] warning: poster for {key} failed: {e}", flush=True)


def _status(v) -> str:
    """A setup status the API may hold; any older 'needs_*' value reads as 'needs_review'."""
    v = "needs_review" if isinstance(v, str) and v.startswith("needs_") else v
    return v if v in ("proposed", "needs_review", "confirmed") else "proposed"


def decide_setup_status(setup: dict, last_setup: dict | None) -> tuple[str, str]:
    """(status, source) for a freshly found setup: hosts not found -> the user; same as the last confirmed
    episode -> confirmed by itself; else proposed."""
    if not setup.get("found", True):
        return "needs_review", "auto"
    if last_setup and faces.same_setup(setup, last_setup):
        return "confirmed", "previous"
    return "proposed", "auto"


def voices_status(confidence, current: str, voice_min: float) -> str:
    """Status after voices are matched: low (or missing) confidence asks the user, else keep what the API has."""
    if confidence is None or confidence < voice_min:
        return "needs_review"
    return _status(current)


def swap_voices(voices: dict | None) -> dict:
    """Exchange left and right in a label -> side mapping."""
    flip = {"left": "right", "right": "left"}
    return {k: flip.get(v, v) for k, v in (voices or {}).items()}


def confirmed_setup(reply: dict) -> dict:
    """work/setup.json content from a GET setup reply: status confirmed, voices swapped when asked."""
    setup = json.loads(json.dumps(reply["setup"]))
    setup["status"] = "confirmed"
    if reply.get("source"):
        setup["source"] = reply["source"]
    if reply.get("swap_speakers"):
        setup["voices"] = swap_voices(setup.get("voices"))
    return setup


def setup_files(setup: dict) -> dict[str, str]:
    """API file name (lower-case basename) -> path relative to work/, for previews and voice samples."""
    out = {}
    for key in SETUP_FILE_KEYS:
        for rel in (setup.get(key) or {}).values():
            out[Path(rel).name.lower()] = rel
    return out


def fake_setup(frame_w: int, frame_h: int, env) -> dict:
    left = parse_box(env.get("BOX_LEFT", "0.05,0.1,0.4,0.8"), frame_w, frame_h)
    right = parse_box(env.get("BOX_RIGHT", "0.55,0.1,0.4,0.8"), frame_w, frame_h)
    return {"frame": [frame_w, frame_h],
            "hosts": {"left": {"box": left, "face": None, "seen": 1.0},
                      "right": {"box": right, "face": None, "seen": 1.0}},
            "voices": {}, "voice_confidence": None, "status": "proposed", "source": "auto",
            "found": True, "previews": {}}


def read_setup(work: Path) -> dict | None:
    p = work / "setup.json"
    return json.loads(p.read_text()) if p.exists() else None


def write_setup(work: Path, setup: dict):
    work.mkdir(parents=True, exist_ok=True)
    (work / "setup.json").write_text(json.dumps(setup, indent=2))


def upload_setup_files(api: Api, eid: str, work: Path, setup: dict):
    for name, rel in setup_files(setup).items():
        f = work / rel
        if f.exists():
            api.put_setup_file(eid, name, f)


# --- job --------------------------------------------------------------------

class _NotFound(Exception):
    """podclip setup exited 2: both hosts were not found (setup.json is still written)."""


def podclip_run(stage: str, session: Path, *extra: str, allow_exit: tuple = ()):
    p = subprocess.run([sys.executable, "-m", "podclip", stage, str(session), *extra],
                       stderr=subprocess.PIPE, text=True)
    if p.stderr:
        sys.stderr.write(p.stderr)
    if p.returncode in allow_exit:
        raise _NotFound()
    if p.returncode:
        tail = "\n".join(p.stderr.strip().splitlines()[-15:])
        raise JobError(f"podclip {stage} failed (exit {p.returncode}):\n{tail}")


def ensure_source(api: Api, eid: str, src: Path, size: int):
    if not (src.exists() and src.stat().st_size == size):
        got = api.download(eid, src)
        if got != size:
            src.unlink(missing_ok=True)
            raise JobError(f"Downloaded {got} bytes but expected {size}")


def phase_setup(api: Api, ep: dict, env, session: Path, work: Path, info: dict, fake: bool):
    """Find the hosts, upload previews, decide the status. Skips what is already done."""
    eid = ep["id"]
    api.stage(eid, "setup")
    setup = read_setup(work)
    if setup is None:
        if fake:
            fw, fh = frame_size(info)
            write_setup(work, fake_setup(fw, fh, env))
            podclip_run("preview", session)
        else:
            try:
                podclip_run("setup", session, allow_exit=(NOT_FOUND_EXIT,))
            except _NotFound:
                pass
        setup = read_setup(work)
        if setup is None:
            raise JobError("podclip setup wrote no setup.json")
    if (ep.get("setup_status") or "none") == "none":
        status, source = decide_setup_status(setup, ep.get("last_setup"))
        upload_setup_files(api, eid, work, setup)
        setup["status"], setup["source"] = status, source
        api.put_setup(eid, setup, status, source)
        print(f"[{eid}] setup {status} ({source})", flush=True)


def phase_voices(api: Api, ep: dict, env, session: Path, work: Path, fake: bool):
    """After transcription: match voices to hosts, upload samples, ask the user when unsure."""
    eid = ep["id"]
    setup = read_setup(work) or {}
    if not setup.get("voices"):
        api.stage(eid, "voices")
        if fake:
            setup["voices"] = {"SPEAKER_00": "left", "SPEAKER_01": "right"}
            setup["voice_confidence"] = float(env.get("FAKE_VOICE_CONFIDENCE", 0.9))
            write_setup(work, setup)
        else:
            podclip_run("voices", session)
            setup = read_setup(work) or setup
    cur = api.get_setup(eid)
    if (cur.get("setup") or {}).get("voices"):
        return  # already uploaded (resume)
    status = voices_status(setup.get("voice_confidence"), cur.get("status") or "proposed",
                           float(env.get("VOICE_MIN", 0.6)))
    source = cur.get("source") if cur.get("source") in ("auto", "previous") else "auto"
    upload_setup_files(api, eid, work, setup)
    setup["status"] = status
    api.put_setup(eid, setup, status, source)
    print(f"[{eid}] voices {setup.get('voices')} confidence {setup.get('voice_confidence')} -> {status}", flush=True)


def write_confirmed(api: Api, eid: str, work: Path) -> bool:
    """Write work/setup.json from the API's confirmed setup. False if it is not confirmed."""
    reply = api.get_setup(eid)
    if reply.get("status") != "confirmed" or not reply.get("setup"):
        return False
    write_setup(work, confirmed_setup(reply))
    return True


REPROCESS_MODES = ("render", "clips", "full")


def reset_work(work: Path, mode: str):
    """Reprocess reset: render keeps everything, clips drops the selection, full drops all of work/.
    source.mp4 lives in the episode dir, outside work/, and is never touched."""
    if mode == "render":
        return
    if mode == "clips":
        (work / "clips.json").unlink(missing_ok=True)
        (work / "script.json").unlink(missing_ok=True)
    elif mode == "full":
        shutil.rmtree(work, ignore_errors=True)
    else:
        raise JobError(f"Unknown reprocess mode '{mode}'")


def phase_script(api: Api, ep: dict, env, session: Path, work: Path, info: dict, fake: bool, count: int) -> bool:
    """The AI step (task 11). True: an approved script produced work/clips.json, carry on to rendering.
    False: a proposed script was uploaded and the episode waits for review."""
    eid = ep["id"]
    api.stage(eid, "scripting")
    script_path, clips_path = work / "script.json", work / "clips.json"
    given = ep.get("script")
    if isinstance(given, dict) and given.get("status") == "approved":
        changed = write_script_if_changed(work, given)
        if changed or not clips_path.exists():
            clips_path.unlink(missing_ok=True)
            if fake:
                clips_path.write_text(json.dumps(clips_from_script(given), indent=2))
            else:
                podclip_run("script", session, "--clips")
        return True
    draft = ep.get("script_draft") or given  # the API sends the saved draft (with the reviewer's decisions) while revising
    if isinstance(draft, dict) and draft.get("status") == "proposed":
        write_script_if_changed(work, draft)  # the reviewer's saved decisions go into the revision
    feedback = (ep.get("script_feedback") or "").strip()
    current = None
    if script_path.exists():
        try:
            current = json.loads(script_path.read_text())
        except ValueError:
            current = None
    if feedback and current is not None:
        if fake:
            script = fake_script(info["duration"], count, current, feedback)
            script_path.write_text(json.dumps(script, indent=2))
        else:
            podclip_run("script", session, "--feedback", feedback)
    elif current is None or current.get("status") != "proposed":
        if fake:
            work.mkdir(parents=True, exist_ok=True)
            script_path.write_text(json.dumps(fake_script(info["duration"], count, None, feedback or None), indent=2))
        else:
            podclip_run("script", session)
    if not script_path.exists():
        raise JobError("podclip script wrote no script.json")
    api.put_script(eid, json.loads(script_path.read_text()))
    api.stage(eid, "waiting_review")
    print(f"[{eid}] script uploaded, waiting for review", flush=True)
    return False


def process(api: Api, ep: dict, env):
    eid = ep["id"]
    d = Path(env.get("DATA_DIR", "/data")) / eid
    d.mkdir(parents=True, exist_ok=True)
    src = d / "source.mp4"
    session = d / "session.yaml"
    work, out = d / "work", d / "out"
    # Survives the ack and the setup wait: clips/full replace the old clips when done is finally sent.
    marker = d / "replace_clips"

    redo = ep.get("reprocess")
    if redo:
        if redo not in REPROCESS_MODES:
            raise JobError(f"Unknown reprocess mode '{redo}'")
        if redo in ("clips", "full"):
            marker.write_text(redo)
        reset_work(work, redo)
        api.reprocessed(eid)
        print(f"[{eid}] reprocess {redo}: local files reset", flush=True)

    api.stage(eid, "downloading")
    ensure_source(api, eid, src, ep["size_bytes"])

    api.stage(eid, "checking")
    info = probe(src)
    bad = problems(info, MAX_SECONDS)
    if bad:
        raise JobError(" ".join(bad))
    fw, fh = frame_size(info)
    cfg = session_config(with_show(ep), fw, fh, env)
    session.write_text(yaml.safe_dump(cfg, sort_keys=False))
    fake = env.get("FAKE_PIPELINE", "0") == "1"
    count = cfg["selection"]["count"]

    # Phase 1: everything that does not need the confirmed framing.
    phase_setup(api, ep, env, session, work, info, fake)

    api.stage(eid, "transcribing")
    if not (work / "transcript.json").exists():
        if fake:
            work.mkdir(parents=True, exist_ok=True)
            transcript.save(fake_transcript(info["duration"]), work / "transcript.json")
        else:
            podclip_run("transcribe", session)
    refresh_glossary(work, cfg)

    phase_voices(api, ep, env, session, work, fake)

    clips_path = work / "clips.json"
    if env.get("SCRIPT_REVIEW", "1") == "0":
        api.stage(eid, "selecting")
        if not clips_path.exists():
            if fake:
                clips_path.write_text(json.dumps(fake_clips(info["duration"], count), indent=2))
            else:
                podclip_run("select", session)
    else:
        if not phase_script(api, ep, env, session, work, info, fake, count):
            return
    clips = json.loads(clips_path.read_text())
    if not clips:
        clips_path.unlink()
        raise JobError("No clips found in this video")
    for i, c in enumerate(clips, 1):
        c.setdefault("id", f"clip{i:02d}")

    # Phase 2: planning and rendering wait for a confirmed setup.
    if not write_confirmed(api, eid, work):
        api.stage(eid, "waiting_setup")
        res = api.wait_setup(eid)
        print(f"[{eid}] waiting for setup ({(res or {}).get('status')})", flush=True)
        return

    api.stage(eid, "rendering")
    shutil.rmtree(work / "plans", ignore_errors=True)
    shutil.rmtree(out, ignore_errors=True)
    podclip_run("plan", session)
    podclip_run("render", session)

    api.stage(eid, "uploading")
    api.put_transcript(eid, [[w.start, w.end, w.text, w.speaker]
                             for w in transcript.load(work / "transcript.json")])
    result = []
    for c in clips:
        f = out / f"{c['id']}.mp4"
        if not f.exists():
            raise JobError(f"Clip {c['id']} was not rendered")
        api.upload_clip(eid, c["id"], f)
        send_poster(api, eid, c["id"], f)
        result.append(clip_result(c))
    replace = marker.exists()
    api.done(eid, result, replace=replace)
    marker.unlink(missing_ok=True)
    print(f"[{eid}] done: {len(result)} clips", flush=True)


# --- audio-only episodes (task 12): the phone renders, the OptiPlex only analyses -------------

BUNDLE_VERSION = 1
TURN_GAP = Rules().turn_gap
CLIP_KEYS = ("id", "start", "end", "title", "hook", "category", "score", "layout", "caption", "reason",
            "skip", "cold_open", "scores")


def audio_boxes(ep: dict, env) -> tuple[list[int], dict]:
    """(frame [w, h], {"left": box, "right": box}) from the phone's setup, else the configured
    fractions scaled to the asset's frame size (default 3840x2160)."""
    setup = ep.get("setup") or {}
    hosts = setup.get("hosts") or {}
    asset = ep.get("asset") or {}
    frame = setup.get("frame") or [asset.get("width") or 3840, asset.get("height") or 2160]
    fw, fh = int(frame[0]), int(frame[1])
    boxes = {}
    for side, key in (("left", "BOX_LEFT"), ("right", "BOX_RIGHT")):
        box = (hosts.get(side) or {}).get("box")
        boxes[side] = [int(v) for v in box] if box else parse_box(
            env.get(key, "0.05,0.1,0.4,0.8" if side == "left" else "0.55,0.1,0.4,0.8"), fw, fh)
    return [fw, fh], boxes


def audio_session_config(ep: dict, env) -> dict:
    (fw, fh), boxes = audio_boxes(ep, env)
    cfg = session_config(ep, fw, fh, env)
    cfg["sources"] = {"wide": "source.m4a"}
    cfg["speakers"] = {s: {"source": "wide", "box": boxes[s]} for s in ("left", "right")}
    return cfg


def loudness_stats(path: Path) -> dict:
    """Integrated loudness (LUFS) and true peak (dBTP) via ffmpeg ebur128; nulls if it cannot be read."""
    nulls = {"integrated_lufs": None, "true_peak_db": None}
    try:
        p = subprocess.run(["ffmpeg", "-hide_banner", "-nostats", "-i", str(path), "-vn", "-af",
                            "ebur128=peak=true", "-f", "null", "-"], capture_output=True, text=True)
    except OSError:
        return nulls
    if p.returncode:
        return nulls
    tail = p.stderr.rsplit("Summary:", 1)[-1]
    i = re.search(r"\n\s*I:\s*(-?[\d.]+|-?inf)\s*LUFS", tail)
    pk = re.search(r"True peak:\s*\n\s*Peak:\s*(-?[\d.]+|-?inf)\s*dBFS", tail)

    def num(m):
        try:
            v = float(m.group(1)) if m else None
        except ValueError:
            return None
        return v if v is not None and abs(v) != float("inf") else None
    return {"integrated_lufs": num(i), "true_peak_db": num(pk)}


def audio_voices(turns: list[tuple], mouth: dict | None, loud: list[float] | None) -> tuple[dict, float | None]:
    """label -> side and confidence from the phone's mouth track; no track -> ({}, None)."""
    samples = (mouth or {}).get("samples") or []
    if not samples:
        return {}, None
    voices, conf = faces.match_voices(turns, samples, loud)
    return voices, conf


def bundle_setup(setup: dict, frame) -> dict:
    hosts = {}
    for side, h in (setup.get("hosts") or {}).items():
        hosts[side] = {"box": h.get("box"), "face": h.get("face")}
    return {"frame": list(setup.get("frame") or frame), "hosts": hosts,
            "voices": setup.get("voices") or {}, "voice_confidence": setup.get("voice_confidence")}


def build_bundle(ep: dict, words, setup: dict, clips: list[dict], edit: dict, meta: dict, loudness: dict) -> dict:
    """The edit bundle (docs/ios.md, version 1). `clips` are work/plans/<id>.json contents (with shots)."""
    rows = [[w.start, w.end, w.text, w.speaker] for w in words]
    duration = (edit or {}).get("source_duration") or (ep.get("asset") or {}).get("duration") \
        or (rows[-1][1] if rows else 0.0)
    frame = (ep.get("setup") or {}).get("frame") or setup.get("frame") or [3840, 2160]
    out_clips = []
    for c in clips:
        d = {k: c.get(k) for k in CLIP_KEYS}
        d["category"] = d["category"] or "other"
        d["layout"] = d["layout"] or "active_speaker"
        d["title"], d["hook"], d["reason"] = d["title"] or "", d["hook"] or "", d["reason"] or ""
        d["caption"] = d["caption"] or d["hook"]
        d["score"] = 50 if d["score"] is None else d["score"]
        d["skip"], d["cold_open"], d["scores"] = c.get("skip") or [], c.get("cold_open"), c.get("scores")
        d["pieces"] = reel.pieces(c)
        d["shots"] = c.get("shots") or []
        out_clips.append(d)
    return {"version": BUNDLE_VERSION,
            "episode": {"id": ep["id"], "title": ep.get("title") or "", "source": "audio", "duration": duration},
            "transcript": rows,
            "setup": bundle_setup(setup, frame),
            "clips": out_clips,
            "edit": edit,
            "meta": meta,
            "loudness": loudness}


def fake_meta(title: str) -> dict:
    return {"title": f"{title or 'Test episode'}: the full edit",
            "alternatives": ["A different title", "Another title"],
            "summary": "A fake summary of the full episode for a dry run.",
            "chapters": [{"at": 0.0, "title": "Intro"}, {"at": 3.0, "title": "Middle"}, {"at": 7.0, "title": "Wrap up"}],
            "tags": ["test", "fake"]}


def _audio_phase_voices(api: Api, ep: dict, env, src: Path, work: Path, setup: dict, fake: bool):
    """Match voices from the phone's mouth track and put the setup. Skipped on resume."""
    eid = ep["id"]
    cur = api.get_setup(eid)
    have = read_setup(work)
    if (cur.get("setup") or {}).get("voices") and have and have.get("voices"):
        return have  # resume
    mouth = api.get_mouth(eid)
    words = transcript.load(work / "transcript.json")
    by: dict = {}
    for t in shots_turns(words, 0, float("inf"), TURN_GAP):
        by.setdefault(t.speaker, []).append(t)
    longest = {k: sorted(v, key=lambda t: t.start - t.end)[:10] for k, v in by.items()}
    turns = [(t.start, t.end, k) for k, ts in longest.items() for t in ts]
    loud = None
    if mouth and not fake:
        try:
            loud = faces.loudness(src)
        except Exception as e:  # noqa: BLE001 - numpy or ffmpeg missing: unweighted
            print(f"[{eid}] loudness envelope unavailable ({e}); voices unweighted", flush=True)
    voices, conf = audio_voices(turns, mouth, loud)
    setup = dict(setup)
    setup["voices"], setup["voice_confidence"], setup["samples"] = voices, conf, {}
    if voices:
        for label, ts in longest.items():
            t = ts[0]
            start = t.start + max(0.0, (t.end - t.start - 5) / 2)
            rel = f"previews/voice_{str(label).lower()}.m4a"
            try:
                render.audio_sample(str(src), start, 5, work / rel)
                setup["samples"][label] = rel
            except Exception as e:  # noqa: BLE001 - samples are a nicety
                print(f"[{eid}] voice sample for {label} failed: {e}", flush=True)
    status = voices_status(conf, cur.get("status") or "proposed", float(env.get("VOICE_MIN", 0.6)))
    if not voices:
        status = "needs_review"
    # the planner reads work/setup.json only when confirmed; the API keeps the real status
    write_setup(work, {**setup, "status": "confirmed"})
    upload_setup_files(api, eid, work, setup)
    source = cur.get("source") if cur.get("source") in ("auto", "previous") else "auto"
    api_setup = {**setup, "status": status, "source": source}
    api.put_setup(eid, api_setup, status, source)
    print(f"[{eid}] voices {voices} confidence {conf} -> {status}", flush=True)
    return read_setup(work)


def process_audio(api: Api, ep: dict, env):
    eid = ep["id"]
    d = Path(env.get("DATA_DIR", "/data")) / eid
    d.mkdir(parents=True, exist_ok=True)
    src = d / "source.m4a"
    session = d / "session.yaml"
    work, out = d / "work", d / "out"
    marker = d / "replace_clips"
    fake = env.get("FAKE_PIPELINE", "0") == "1"
    count = int(env.get("CLIP_COUNT", 3))

    redo = ep.get("reprocess")
    if redo:
        if redo not in REPROCESS_MODES:
            raise JobError(f"Unknown reprocess mode '{redo}'")
        if redo in ("clips", "full"):
            marker.write_text(redo)
        reset_work(work, redo)
        api.reprocessed(eid)
        print(f"[{eid}] reprocess {redo}: local files reset", flush=True)

    api.stage(eid, "downloading")
    ensure_source(api, eid, src, ep["size_bytes"])
    info = probe(src)
    if not info.get("audio"):
        raise JobError("This file has no audio track.")
    duration = info["duration"]
    if duration <= 0:
        raise JobError("Could not read the length of the audio.")

    frame, _ = audio_boxes(ep, env)
    acfg = audio_session_config(ep, env)
    session.write_text(yaml.safe_dump(acfg, sort_keys=False))
    work.mkdir(parents=True, exist_ok=True)

    api.stage(eid, "transcribing")
    if not (work / "transcript.json").exists():
        if fake:
            transcript.save(fake_transcript(duration), work / "transcript.json")
        else:
            podclip_run("transcribe", session)
    refresh_glossary(work, acfg)

    api.stage(eid, "voices")
    (fw, fh), boxes = audio_boxes(ep, env)
    base = {"frame": [fw, fh],
            "hosts": {s: {"box": boxes[s], "face": ((ep.get("setup") or {}).get("hosts", {}).get(s) or {}).get("face")}
                      for s in ("left", "right")}}
    setup = _audio_phase_voices(api, ep, env, src, work, base, fake)

    clips_path = work / "clips.json"
    review = env.get("SCRIPT_REVIEW", "1") != "0"
    if review:
        # Same flow as video (task 11): propose a script and wait, or carry on with the approved one.
        if not phase_script(api, ep, env, session, work, {"duration": duration}, fake, count):
            return
    else:
        api.stage(eid, "selecting")
        if not clips_path.exists():
            if fake:
                clips_path.write_text(json.dumps(fake_clips(duration, count), indent=2))
            else:
                podclip_run("select", session)
    clips = json.loads(clips_path.read_text())
    if not clips:
        clips_path.unlink()
        raise JobError("No clips found in this recording")
    for i, c in enumerate(clips, 1):
        c.setdefault("id", f"clip{i:02d}")

    api.stage(eid, "planning")
    shutil.rmtree(work / "plans", ignore_errors=True)
    podclip_run("plan", session)

    api.stage(eid, "cutting")
    profile = "balanced"
    approved = ep.get("script") if review and isinstance(ep.get("script"), dict) \
        and ep["script"].get("status") == "approved" else None
    if fake:
        # real tighten reads the approved tangents from work/script.json; the fake takes them directly
        editlib.save(fake_edit(duration, profile, None, (approved or {}).get("tangents")), work / "edit.json")
    else:
        if not (work / "levels.json").exists():
            podclip_run("levels", session)
        if not (work / "vad.json").exists():
            podclip_run("vad", session)
        podclip_run("tighten", session, "--profile", profile)

    api.stage(eid, "writing")
    out.mkdir(parents=True, exist_ok=True)
    if fake:
        meta = fake_meta(ep.get("title") or "")
        if approved:
            meta.update({k: approved[k] for k in ("title", "alternatives", "summary", "chapters", "tags")
                         if approved.get(k)})
        (out / "episode.json").write_text(json.dumps(meta, indent=1))
    else:
        podclip_run("summarize", session)
    loud = {"integrated_lufs": None, "true_peak_db": None} if fake else loudness_stats(src)

    api.stage(eid, "uploading")
    plans = []
    for c in clips:
        p = work / "plans" / f"{c['id']}.json"
        if not p.exists():
            raise JobError(f"Clip {c['id']} has no shot list")
        plan = json.loads(p.read_text())
        plans.append({**{k: c[k] for k in V2_KEYS if k in c}, **plan})
    words = transcript.load(work / "transcript.json")
    meta = json.loads((out / "episode.json").read_text())
    bundle = build_bundle(ep, words, setup or base, plans, editlib.load(work / "edit.json"), meta, loud)
    api.put_bundle(eid, bundle)
    api.put_transcript(eid, bundle["transcript"])
    result = [clip_result(c) for c in clips]
    api.done(eid, result, replace=marker.exists())
    marker.unlink(missing_ok=True)
    print(f"[{eid}] audio done: {len(result)} clips", flush=True)


def process_setup_preview(api: Api, job: dict, env):
    """Adjust moved the boxes: re-render the preview stills with them and upload."""
    eid = job["id"]
    d = Path(env.get("DATA_DIR", "/data")) / eid
    d.mkdir(parents=True, exist_ok=True)
    src, session, work = d / "source.mp4", d / "session.yaml", d / "work"
    print(f"[{eid}] setup preview", flush=True)
    ensure_source(api, eid, src, job["size_bytes"])
    info = probe(src)
    fw, fh = frame_size(info)
    session.write_text(yaml.safe_dump(session_config(with_show(job), fw, fh, env), sort_keys=False))
    setup = json.loads(json.dumps(job.get("setup") or {}))
    if not setup.get("hosts"):
        raise JobError("Setup has no hosts to preview")
    setup["status"], setup["previews"] = "confirmed", {}  # confirmed so config.load applies the boxes
    write_setup(work, setup)
    podclip_run("preview", session)
    setup = read_setup(work)
    cur = api.get_setup(eid)
    status = _status(cur.get("status"))
    upload_setup_files(api, eid, work, setup)
    setup["status"] = status
    api.put_setup(eid, setup, status, "auto")
    print(f"[{eid}] setup preview uploaded ({status})", flush=True)


def process_clip(api: Api, clip: dict, env):
    """Re-render one clip with new start/end/layout/hook/subtitle edits, then replace its video."""
    eid, key = clip["episode_id"], clip["key"]
    ep = clip["episode"]
    d = Path(env.get("DATA_DIR", "/data")) / eid
    d.mkdir(parents=True, exist_ok=True)
    src = d / "source.mp4"
    session = d / "session.yaml"
    work, out = d / "work", d / "out"
    print(f"[{eid}] re-render {key}", flush=True)

    ensure_source(api, eid, src, ep["size_bytes"])
    if not (work / "transcript.json").exists():
        raise JobError("Transcript missing: re-run the episode")
    clips_path = work / "clips.json"
    if not clips_path.exists():
        raise JobError("Clip data missing: re-run the episode")

    info = probe(src)
    fw, fh = frame_size(info)
    cfg = session_config(with_show(clip, ep), fw, fh, env)
    session.write_text(yaml.safe_dump(cfg, sort_keys=False))
    refresh_glossary(work, cfg)
    write_confirmed(api, eid, work)  # re-renders use the confirmed boxes and voices

    clips = json.loads(clips_path.read_text())
    entry = next((c for c in clips if c.get("id") == key), None)
    if entry is None:
        entry = {"id": key}
        script = ep.get("script")
        if not isinstance(script, dict) and (work / "script.json").exists():
            script = json.loads((work / "script.json").read_text())
        reel = next((r for r in (script or {}).get("reels", []) if r.get("id") == key), None) \
            if isinstance(script, dict) else None
        if reel:
            entry.update({k: reel[k] for k in ("title", "hook", "caption", "category", "score", "reason", *V2_KEYS)
                          if reel.get(k) is not None})
        clips.append(entry)
    entry.update({"start": clip["start"], "end": clip["end"], "layout": clip["layout"],
                  "hook": clip.get("hook") or "", "subtitle_overrides": clip.get("subtitle_overrides") or {},
                  "skip": clip.get("skip") or [], "cold_open": clip.get("cold_open") or None})
    clips_path.write_text(json.dumps(clips, indent=2))

    f = out / f"{key}.mp4"
    f.unlink(missing_ok=True)
    podclip_run("plan", session, "--force", "--clip", key)
    podclip_run("render", session, "--clip", key)
    if not f.exists():
        raise JobError(f"Clip {key} was not rendered")
    api.upload_clip(eid, key, f)
    send_poster(api, eid, key, f)
    api.rendered(clip["id"])
    print(f"[{eid}] re-rendered {key}", flush=True)


def fake_edit(duration: float, profile: str, restored, tangents=None, added=None) -> dict:
    """Synthetic edit.json: a pause and a filler cut every ~10 s, honouring `restored`, plus a "tangent"
    cut for each tangent the script cuts (fillers and pauses inside it are dropped)."""
    restored = set(restored or [])
    spans = [(t["start"], t["end"], t.get("topic", "")) for t in (tangents or []) if t.get("decision") == "cut"]
    cuts, t, i = [], 5.0, 0
    while t + 1.0 < duration:
        kind = "pause" if i % 2 == 0 else "filler"
        length = 0.6 if kind == "pause" else 0.25
        if not any(s0 <= t < e0 for s0, e0, _ in spans):
            cuts.append({"id": editlib.cut_id(kind, t), "start": round(t, 3), "end": round(t + length, 3),
                         "kind": kind, "text": "" if kind == "pause" else "um"})
        t += 10.0
        i += 1
    for s0, e0, topic in spans:
        cuts.append({"id": editlib.cut_id("tangent", s0), "start": round(s0, 3), "end": round(e0, 3),
                     "kind": "tangent", "text": topic})
    if duration > 9.0 and not any(s0 < 8.2 and e0 > 7.0 for s0, e0, _ in spans):
        cuts.append({"id": editlib.cut_id("retake", 7.0), "start": 7.0, "end": 8.2, "kind": "retake",
                     "text": "we went to"})
    cuts.sort(key=lambda c: c["start"])
    n = 0
    for c in cuts:
        if c["kind"] == "retake":
            c["tier"], c["why"] = "review", 'Sounds like a restart: "we went to"'
        elif c["kind"] == "tangent":
            c["tier"], c["why"] = "auto", "Approved in the script review"
        elif (n := n + 1) % 3 == 0:
            c["tier"] = "review"
            c["why"] = "Long silence, maybe on purpose" if c["kind"] == "pause" else "Tight against the next word"
        else:
            c["tier"], c["why"] = "auto", ""
    for m in added or []:
        cuts.append({"id": m["id"], "start": round(m["start"], 3), "end": round(min(m["end"], duration), 3),
                     "kind": "manual", "text": "", "tier": "auto", "why": "Cut by you"})
    cuts.sort(key=lambda c: c["start"])
    keep, hidden, pos = [], [], 0.0
    for c in cuts:
        c["restored"] = c["kind"] != "manual" and c["id"] in restored
        if c["restored"] or c["end"] <= pos:
            continue
        keep.append([pos, max(pos, c["start"])])
        pos = c["end"]
        if c["kind"] == "filler":
            hidden.append({"start": c["start"], "end": c["end"], "text": "um"})
    keep.append([pos, round(duration, 3)])
    keep = editlib.normalise(keep)
    return {"profile": profile, "source_duration": round(duration, 3),
            "duration": round(editlib.duration(keep), 3), "keep": keep, "cuts": cuts,
            "hidden": hidden, "flags": [], "vad": {"used": False, "trimmed": 0, "dropped": 0}}


FAKE_EPISODE_SECONDS = 10


def fake_episode_outputs(title: str, out: Path):
    """10 s 1920x1080 testsrc2 + sine video, a small srt and episode.json."""
    out.mkdir(parents=True, exist_ok=True)
    subprocess.run(["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=1920x1080:rate=30",
                    "-f", "lavfi", "-i", "sine=frequency=440", "-t", str(FAKE_EPISODE_SECONDS),
                    "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest",
                    str(out / "episode.mp4")], check=True)
    (out / "episode.srt").write_text(
        "1\n00:00:00,000 --> 00:00:03,000\nTest caption one\n\n"
        "2\n00:00:03,500 --> 00:00:07,000\nTest caption two\n")
    meta = {"title": f"{title or 'Test episode'}: the full edit",
            "alternatives": ["A different title", "Another title"],
            "summary": "A fake summary of the full episode for a dry run.",
            "chapters": [{"at": 0.0, "title": "Intro"}, {"at": 3.0, "title": "Middle"}, {"at": 7.0, "title": "Wrap up"}],
            "tags": ["test", "fake"]}
    (out / "episode.json").write_text(json.dumps(meta, indent=1))


def write_overrides_if_changed(work: Path, restored, added=None) -> bool:
    """Write work/edit_overrides.json only when its content differs, so mtimes don't force re-runs."""
    p = work / "edit_overrides.json"
    want = sorted({str(x) for x in (restored or [])})
    want_added = [{"id": str(m["id"]), "start": m["start"], "end": m["end"]} for m in (added or [])]
    if p.exists():
        try:
            have = json.loads(p.read_text())
            if sorted(have.get("restored", [])) == want and have.get("added", []) == want_added:
                return False
        except ValueError:
            pass
    editlib.save_overrides(want, p, want_added)
    return True


def make_preview_audio(src: Path, out: Path, fake: bool = False):
    """Mono 24 kHz AAC of the source timeline (~22 MB/h). Fake mode falls back to a 10 s sine."""
    out.parent.mkdir(parents=True, exist_ok=True)
    enc = ["-ac", "1", "-ar", "24000", "-c:a", "aac", "-b:a", "48k", "-f", "ipod"]
    if fake and not src.exists():
        cmd = ["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440", "-t", "10", *enc, str(out)]
    else:
        cmd = ["ffmpeg", "-y", "-v", "error", "-i", str(src), "-vn", *enc, str(out)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0 and fake:  # the fake source may carry no audio stream
        cmd = ["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440", "-t", "10", *enc, str(out)]
        r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0 or not out.exists():
        raise JobError(f"Could not make the preview audio: {r.stderr[-300:]}")


def process_edit(api: Api, job: dict, env):
    """Full episode edit: cut pauses and fillers, render the whole episode, write title/chapters, upload."""
    eid = job["id"]
    d = Path(env.get("DATA_DIR", "/data")) / eid
    d.mkdir(parents=True, exist_ok=True)
    src, session = d / "source.mp4", d / "session.yaml"
    work, out = d / "work", d / "out"
    fake = env.get("FAKE_PIPELINE", "0") == "1"
    profile = job.get("profile") or "balanced"

    api.edit_stage(eid, "downloading")
    ensure_source(api, eid, src, job["size_bytes"])
    info = probe(src)
    fw, fh = frame_size(info)
    cfg = session_config(with_show(job), fw, fh, env)
    cfg["edit"] = {"profile": profile}
    session.write_text(yaml.safe_dump(cfg, sort_keys=False))

    cur = read_setup(work)
    if (cur is None or cur.get("status") != "confirmed") and job.get("setup"):
        write_setup(work, confirmed_setup({"setup": job["setup"], "swap_speakers": job.get("swap_speakers")}))

    if not (work / "transcript.json").exists():
        api.edit_stage(eid, "transcribing")
        if fake:
            work.mkdir(parents=True, exist_ok=True)
            transcript.save(fake_transcript(info["duration"]), work / "transcript.json")
        else:
            podclip_run("transcribe", session)
    refresh_glossary(work, cfg)

    write_overrides_if_changed(work, job.get("restored"), job.get("added"))
    script = job.get("script")
    if isinstance(script, dict) and script.get("status") == "approved":
        write_script_if_changed(work, script)  # tighten reads approved tangents from it

    api.edit_stage(eid, "cutting")
    if fake:
        editlib.save(fake_edit(info["duration"], profile, job.get("restored"),
                               (job.get("script") or {}).get("tangents"), job.get("added")), work / "edit.json")
    else:
        if not (work / "levels.json").exists():
            podclip_run("levels", session)
        if not (work / "vad.json").exists():
            podclip_run("vad", session)
        podclip_run("tighten", session, "--profile", profile)

    api.edit_stage(eid, "rendering")
    if fake:
        fake_episode_outputs(job.get("title") or "", out)
    else:
        podclip_run("episode-plan", session)
        podclip_run("episode-render", session)

    api.edit_stage(eid, "writing")
    if not fake:
        podclip_run("summarize", session)

    api.edit_stage(eid, "uploading")
    video, srt, meta_path = out / "episode.mp4", out / "episode.srt", out / "episode.json"
    for f in (video, srt, meta_path, work / "edit.json"):
        if not f.exists():
            raise JobError(f"{f.name} was not produced")
    api.edit_upload(eid, video)
    api.edit_srt(eid, srt)
    preview = work / "preview.m4a"
    make_preview_audio(src, preview, fake)
    api.put_edit_audio(eid, preview)
    edit = {k: v for k, v in editlib.load(work / "edit.json").items() if k != "keep"}
    api.edit_done(eid, json.loads(meta_path.read_text()), edit)
    print(f"[{eid}] edit done", flush=True)


def describe(e: Exception) -> str:
    if isinstance(e, urllib.error.HTTPError):
        try:
            body = e.read().decode(errors="replace")[:500]
        except Exception:
            body = ""
        return f"HTTP {e.code} from {e.url}: {body}"
    if isinstance(e, JobError):
        return str(e)
    return f"{type(e).__name__}: {e}"


def run_once(env=None) -> bool:
    """Claim and process at most one episode. True if a job was claimed."""
    env = os.environ if env is None else env
    api = Api(env)
    job = api.claim()
    if not job:
        return False
    if job.get("clip"):
        clip = job["clip"]
        try:
            process_clip(api, clip, env)
        except Exception as e:  # noqa: BLE001
            traceback.print_exc()
            try:
                api.fail_clip(clip["id"], describe(e))
            except Exception:
                traceback.print_exc()
        return True
    if job.get("setup_preview"):
        sp = job["setup_preview"]
        try:
            process_setup_preview(api, sp, env)
        except Exception:  # noqa: BLE001 - the stills simply stay as they were
            traceback.print_exc()
        return True
    if job.get("edit"):
        ed = job["edit"]
        try:
            process_edit(api, ed, env)
        except Exception as e:  # noqa: BLE001
            traceback.print_exc()
            try:
                api.edit_fail(ed["id"], describe(e))
            except Exception:
                traceback.print_exc()
        return True
    ep = job["episode"]
    try:
        (process_audio if ep.get("source_kind") == "audio" else process)(api, ep, env)
    except Exception as e:  # noqa: BLE001 - every failure is reported to the user
        traceback.print_exc()
        try:
            api.fail(ep["id"], describe(e))
        except Exception:
            traceback.print_exc()
    return True


def main(argv=None):
    ap = argparse.ArgumentParser(prog="clipworker.worker")
    ap.add_argument("--once", action="store_true", help="process at most one job, then exit")
    a = ap.parse_args(argv)
    signal.signal(signal.SIGTERM, lambda *_: STOP.set())
    signal.signal(signal.SIGINT, lambda *_: STOP.set())
    poll = float(os.environ.get("POLL_SECONDS", 15))
    while not STOP.is_set():
        try:
            had = run_once()
        except Exception as e:  # noqa: BLE001 - API down etc.: keep polling
            print(f"poll failed: {describe(e)}", file=sys.stderr, flush=True)
            had = False
        if a.once:
            break
        if not had:
            STOP.wait(poll)


if __name__ == "__main__":
    main()
