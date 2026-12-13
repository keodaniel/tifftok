"""OptiPlex worker: claim an episode from the API, process it with podclip, upload the clips.

  python -m tankclip.worker [--once]

Stdlib HTTP only. Configuration comes from environment variables (see .env.example).
"""
from __future__ import annotations

import argparse
import json
import os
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
from podclip import transcript
from podclip.probe import MAX_SECONDS, frame_size, probe, problems

CHUNK = 1 << 20
UA = "tankclip-worker/0.1"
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


def session_config(ep: dict, frame_w: int, frame_h: int, env) -> dict:
    left = parse_box(env.get("BOX_LEFT", "0.05,0.1,0.4,0.8"), frame_w, frame_h)
    right = parse_box(env.get("BOX_RIGHT", "0.55,0.1,0.4,0.8"), frame_w, frame_h)
    a, b = ("right", "left") if ep.get("swap_speakers") else ("left", "right")
    cfg = {
        "sources": {"wide": "source.mp4"},
        "speakers": {"left": {"source": "wide", "box": left}, "right": {"source": "wide", "box": right}},
        "audio_source": "wide",
        "speaker_map": {"SPEAKER_00": a, "SPEAKER_01": b},
        "work_dir": "work",
        "out_dir": "out",
        "selection": {"count": int(env.get("CLIP_COUNT", 3)), "min_len": float(env.get("CLIP_MIN", 20)),
                      "max_len": float(env.get("CLIP_MAX", 60))},
        "transcription": {"model": env.get("WHISPER_MODEL", "medium"), "min_speakers": 1, "max_speakers": 2,
                          **({"initial_prompt": env["WHISPER_PROMPT"]} if "WHISPER_PROMPT" in env else {})},
    }
    brand = brand_config(env)
    if brand:
        cfg["brand"] = brand
    return cfg


def brand_config(env) -> dict:
    """BRAND_* env -> session.yaml `brand:` (only keys that are set; hook_title defaults to true)."""
    brand: dict = {}
    if env.get("BRAND_LOGO"):
        brand["logo"] = env["BRAND_LOGO"]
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
FAKE_CATEGORIES = ("coaching", "opinion", "funny")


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
    return clips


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

    def rendered(self, cid):
        self.json("POST", f"/api/worker/clips/{cid}/rendered")

    def fail_clip(self, cid, msg):
        self.json("POST", f"/api/worker/clips/{cid}/fail", {"error": msg[:2000]})

    def stage(self, eid, stage):
        print(f"[{eid}] stage: {stage}", flush=True)
        self.json("POST", f"/api/worker/episodes/{eid}/stage", {"stage": stage})

    def fail(self, eid, msg):
        self.json("POST", f"/api/worker/episodes/{eid}/fail", {"error": msg[:2000]})

    def done(self, eid, clips):
        self.json("POST", f"/api/worker/episodes/{eid}/done", {"clips": clips})

    def download(self, eid, dest: Path):
        part = dest.with_name(dest.name + ".part")
        n = 0
        with self.request("GET", f"/api/worker/episodes/{eid}/source", timeout=300) as r, open(part, "wb") as f:
            while chunk := r.read(CHUNK):
                f.write(chunk)
                n += len(chunk)
        part.rename(dest)
        return n

    def upload_clip(self, eid, key, path: Path):
        with open(path, "rb") as f:
            with self.request("PUT", f"/api/worker/episodes/{eid}/clips/{key}", f,
                              {"Content-Type": "video/mp4", "Content-Length": str(path.stat().st_size)},
                              timeout=600) as r:
                r.read()


# --- job --------------------------------------------------------------------

def podclip_run(stage: str, session: Path, *extra: str):
    p = subprocess.run([sys.executable, "-m", "podclip", stage, str(session), *extra],
                       stderr=subprocess.PIPE, text=True)
    if p.stderr:
        sys.stderr.write(p.stderr)
    if p.returncode:
        tail = "\n".join(p.stderr.strip().splitlines()[-15:])
        raise JobError(f"podclip {stage} failed (exit {p.returncode}):\n{tail}")


def process(api: Api, ep: dict, env):
    eid = ep["id"]
    d = Path(env.get("DATA_DIR", "/data")) / eid
    d.mkdir(parents=True, exist_ok=True)
    src = d / "source.mp4"
    session = d / "session.yaml"
    work, out = d / "work", d / "out"

    api.stage(eid, "downloading")
    if not (src.exists() and src.stat().st_size == ep["size_bytes"]):
        got = api.download(eid, src)
        if got != ep["size_bytes"]:
            src.unlink(missing_ok=True)
            raise JobError(f"Downloaded {got} bytes but expected {ep['size_bytes']}")

    api.stage(eid, "checking")
    info = probe(src)
    bad = problems(info, MAX_SECONDS)
    if bad:
        raise JobError(" ".join(bad))
    fw, fh = frame_size(info)
    session.write_text(yaml.safe_dump(session_config(ep, fw, fh, env), sort_keys=False))
    fake = env.get("FAKE_PIPELINE", "0") == "1"
    count = int(env.get("CLIP_COUNT", 3))

    api.stage(eid, "transcribing")
    if not (work / "transcript.json").exists():
        if fake:
            work.mkdir(parents=True, exist_ok=True)
            transcript.save(fake_transcript(info["duration"]), work / "transcript.json")
        else:
            podclip_run("transcribe", session)

    api.stage(eid, "selecting")
    clips_path = work / "clips.json"
    if not clips_path.exists():
        if fake:
            clips_path.write_text(json.dumps(fake_clips(info["duration"], count), indent=2))
        else:
            podclip_run("select", session)
    clips = json.loads(clips_path.read_text())
    if not clips:
        clips_path.unlink()
        raise JobError("No clips found in this video")
    for i, c in enumerate(clips, 1):
        c.setdefault("id", f"clip{i:02d}")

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
        result.append({"key": c["id"], "start": c["start"], "end": c["end"], "title": c.get("title", ""),
                       "hook": c.get("hook", ""), "caption": c.get("caption") or c.get("hook", ""),
                       "category": c.get("category") or "other", "score": c.get("score", 50),
                       "layout": c.get("layout") or "active_speaker", "reason": c.get("reason") or "",
                       "subtitle_overrides": c.get("subtitle_overrides") or {}})
    api.done(eid, result)
    print(f"[{eid}] done: {len(result)} clips", flush=True)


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

    if not (src.exists() and src.stat().st_size == ep["size_bytes"]):
        got = api.download(eid, src)
        if got != ep["size_bytes"]:
            src.unlink(missing_ok=True)
            raise JobError(f"Downloaded {got} bytes but expected {ep['size_bytes']}")
    if not (work / "transcript.json").exists():
        raise JobError("Transcript missing: re-run the episode")
    clips_path = work / "clips.json"
    if not clips_path.exists():
        raise JobError("Clip data missing: re-run the episode")

    info = probe(src)
    fw, fh = frame_size(info)
    session.write_text(yaml.safe_dump(session_config(ep, fw, fh, env), sort_keys=False))

    clips = json.loads(clips_path.read_text())
    entry = next((c for c in clips if c.get("id") == key), None)
    if entry is None:
        entry = {"id": key}
        clips.append(entry)
    entry.update({"start": clip["start"], "end": clip["end"], "layout": clip["layout"],
                  "hook": clip.get("hook") or "", "subtitle_overrides": clip.get("subtitle_overrides") or {}})
    clips_path.write_text(json.dumps(clips, indent=2))

    f = out / f"{key}.mp4"
    f.unlink(missing_ok=True)
    podclip_run("plan", session, "--force", "--clip", key)
    podclip_run("render", session, "--clip", key)
    if not f.exists():
        raise JobError(f"Clip {key} was not rendered")
    api.upload_clip(eid, key, f)
    api.rendered(clip["id"])
    print(f"[{eid}] re-rendered {key}", flush=True)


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
    ep = job["episode"]
    try:
        process(api, ep, env)
    except Exception as e:  # noqa: BLE001 - every failure is reported to the user
        traceback.print_exc()
        try:
            api.fail(ep["id"], describe(e))
        except Exception:
            traceback.print_exc()
    return True


def main(argv=None):
    ap = argparse.ArgumentParser(prog="tankclip.worker")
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
