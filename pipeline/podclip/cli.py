"""podclip — turn a podcast recording into vertical clips that follow the speaker.

  podclip transcribe session.yaml   WhisperX -> work/transcript.json
  podclip speakers   session.yaml   show sample lines per diarization label (to fill speaker_map)
  podclip select     session.yaml   LLM picks clips -> work/clips.json (or write it by hand)
  podclip plan       session.yaml   shot lists + captions -> work/plans/<id>.json/.ass/.brand.ass
                                    (keeps an existing <id>.json unless --force; always rewrites the .ass files)
  podclip captions   session.yaml   rewrite only the .ass files (captions + hook/end text)
  podclip render     session.yaml   -> out/<id>.mp4      (--preview: half-res, fast;
                                    --layout active_speaker|split|wide, repeatable -> out/<id>.<layout>.mp4)
  podclip check      session.yaml   is the audio source H.264 SDR, short enough, with sound? (exit 1 if not)
  podclip setup      session.yaml   find both hosts' faces -> work/setup.json (+ previews); exit 2 if not found
                                    (--samples N frames to look at, default 40)
  podclip voices     session.yaml   match diarization voices to hosts by mouth movement -> setup.json,
                                    plus a 5 s audio sample per voice (needs transcript.json and setup.json)
  podclip preview    session.yaml   one still per layout -> work/previews/*.jpg (--at SECONDS)
  podclip stats      transcript.json   speakers, fillers ("um", "uh") and word counts of a transcript
  podclip run        session.yaml   all of the above, skipping steps whose output exists
"""
from __future__ import annotations

import argparse
import json
import sys
from collections import defaultdict
from dataclasses import replace
from pathlib import Path

from . import captions, config, faces, probe, render, shots, transcript
from .select import select


def _words(cfg):
    p = cfg.work / "transcript.json"
    if not p.exists():
        sys.exit(f"{p} not found: run `podclip transcribe` first")
    return transcript.load(p)


def cmd_transcribe(cfg, a):
    words = transcript.transcribe(cfg)
    transcript.save(words, cfg.work / "transcript.json")
    print(f"{len(words)} words -> {cfg.work / 'transcript.json'}")


def cmd_speakers(cfg, a):
    by = defaultdict(list)
    for s in transcript.sentences(_words(cfg)):
        if len(s.text.split()) >= 6:
            by[s.speaker].append(s)
    for label, ss in sorted(by.items(), key=lambda kv: str(kv[0])):
        talk = sum(s.end - s.start for s in ss)
        mapped = cfg.speaker_map.get(label, "(unmapped)")
        print(f"\n{label} -> {mapped}   ~{talk / 60:.1f} min")
        for s in ss[:: max(1, len(ss) // 4)][:4]:
            print(f"  [{s.start:7.1f}] {s.text[:110]}")
    print("\nAdd a speaker_map to the config, e.g.\nspeaker_map:\n  SPEAKER_00: host\n  SPEAKER_01: guest")


def cmd_select(cfg, a):
    clips = select(cfg, _words(cfg))
    p = cfg.work / "clips.json"
    p.write_text(json.dumps(clips, indent=2))
    for c in clips:
        print(f"{c['id']}  {c['start']:8.1f}-{c['end']:8.1f}  ({c['end'] - c['start']:4.1f}s)  {c['title']}")
    print(f"-> {p}")


def _clips(cfg, only):
    p = cfg.work / "clips.json"
    if not p.exists():
        sys.exit(f"{p} not found: run `podclip select` or write it by hand")
    clips = json.loads(p.read_text())
    for i, c in enumerate(clips, 1):
        c.setdefault("id", f"clip{i:02d}")
    out = []
    for c in clips:
        if only and c["id"] not in only:
            continue
        c.setdefault("hook", "")
        if not isinstance(c.get("subtitle_overrides"), dict):
            c["subtitle_overrides"] = {}
        if c.get("layout") not in shots.LAYOUTS:  # hand-written clips may leave fields out
            c["layout"] = "active_speaker"
        out.append(c)
    return out


def _named(cfg, raw):
    named = [replace(w, speaker=cfg.speaker_of(w.speaker)) for w in raw]
    if not any(w.speaker for w in named):
        sys.exit("No transcript speakers match the config. Run `podclip speakers` and set speaker_map.")
    return named


def _shots(cfg, named, c, layout):
    """Switching plan for the clip, then the layout override applied on top."""
    sl = shots.plan(named, c["start"], c["end"], cfg.rules, next(iter(cfg.speakers)))
    return shots.apply_layout(sl, layout, c["start"], c["end"], list(cfg.speakers))


def _write_ass(cfg, raw, c, d):
    o = cfg.output
    (d / f"{c['id']}.ass").write_text(captions.build(
        raw, c["start"], c["end"], cfg.captions, o.width, o.height, c.get("subtitle_overrides")))
    (d / f"{c['id']}.brand.ass").write_text(
        captions.brand(c, cfg.brand, o.width, o.height, c["end"] - c["start"], render.logo_bottom(cfg)))


def cmd_plan(cfg, a):
    raw = _words(cfg)
    named = _named(cfg, raw)
    d = cfg.work / "plans"
    d.mkdir(parents=True, exist_ok=True)
    for c in _clips(cfg, a.clip):
        p = d / f"{c['id']}.json"
        if p.exists() and not getattr(a, "force", False):
            note = "kept existing plan (--force to rewrite)"
        else:
            sl = _shots(cfg, named, c, c["layout"])
            p.write_text(json.dumps({**c, "shots": [s.to_dict() for s in sl]}, indent=2))
            note = f"{len(sl)} shots ({sum(s.layout == 'dual' for s in sl)} split-screen), layout {c['layout']}"
        _write_ass(cfg, raw, c, d)
        print(f"{c['id']}: {note}")


def cmd_captions(cfg, a):
    raw = _words(cfg)
    d = cfg.work / "plans"
    d.mkdir(parents=True, exist_ok=True)
    for c in _clips(cfg, a.clip):
        _write_ass(cfg, raw, c, d)
        print(f"{c['id']}: captions rewritten")


def cmd_render(cfg, a):
    named = None
    for c in _clips(cfg, a.clip):
        p = cfg.work / "plans" / f"{c['id']}.json"
        if not p.exists():
            sys.exit(f"{p} not found: run `podclip plan` first")
        plan = json.loads(p.read_text())
        base = plan.get("layout", c["layout"])
        suffix = "_preview" if a.preview else ""
        for layout in a.layout or [None]:
            override = None
            if layout and layout != base:  # other framing: rebuild the shots from the transcript
                named = named or _named(cfg, _words(cfg))
                override = {**plan, "layout": layout,
                            "shots": [s.to_dict() for s in _shots(cfg, named, plan, layout)]}
            out = cfg.out / (f"{c['id']}.{layout}{suffix}.mp4" if layout else f"{c['id']}{suffix}.mp4")
            print(f"rendering {out}")
            render.render(cfg, p, out, a.preview, override)


def cmd_run(cfg, a):
    if not (cfg.work / "transcript.json").exists():
        cmd_transcribe(cfg, a)
    if not (cfg.work / "clips.json").exists():
        cmd_select(cfg, a)
    cmd_plan(cfg, a)
    cmd_render(cfg, a)


# --- speaker setup: hosts' faces, voices, preview stills -----------------------------
NOT_FOUND_EXIT = 2  # setup could not find both hosts: the server asks Tiff
DEFAULT_BOXES = {"left": (0.05, 0.1, 0.4, 0.8), "right": (0.55, 0.1, 0.4, 0.8)}  # fractions, as the server's


def _setup_path(cfg):
    return cfg.work / "setup.json"


def _save_setup(cfg, setup):
    _setup_path(cfg).write_text(json.dumps(setup, indent=2))


def _video(cfg):
    return str(cfg.path(cfg.sources[cfg.audio].path))


def _configured_hosts(cfg, frame):
    """The session.yaml boxes (confirmed setup.json already applied by config.load), as hosts."""
    sides = config.side_names(cfg)
    fw, fh = frame
    hosts = {}
    for side, (fx, fy, fwid, fhei) in DEFAULT_BOXES.items():
        sp = cfg.speakers.get(sides.get(side, ""))
        box = list(sp.box) if sp and sp.box else [round(fx * fw), round(fy * fh), round(fwid * fw), round(fhei * fh)]
        hosts[side] = {"box": box, "face": None, "seen": 0.0}
    return hosts


def _both_seen_at(times, frames_boxes, anchors, width):
    """A sampled time at which both hosts' faces were found (the one nearest the middle), else None."""
    ok = [t for t, fs in zip(times, frames_boxes)
          if all(any(abs(faces._cx(f) - anchors[s]) <= 2 * faces.WINDOW * width for f in fs) for s in faces.SIDES)]
    mid = (times[0] + times[-1]) / 2 if times else 0
    return min(ok, key=lambda t: abs(t - mid)) if ok else None


def cmd_setup(cfg, a):
    info = probe.probe(cfg.path(cfg.sources[cfg.audio].path))
    dur = info["duration"]
    frame = probe.frame_size(info)
    n = max(2, a.samples)
    times = [round(dur * (0.05 + 0.9 * i / (n - 1)), 2) for i in range(n)]
    shots_boxes = faces.sample_faces(_video(cfg), times)
    anchors = faces.host_anchors(shots_boxes, frame[0])
    found, hosts, at = False, None, None
    if anchors:
        fs = faces.host_faces(anchors, shots_boxes, frame[0])
        found = all(fs[s]["seen"] >= 0.5 for s in faces.SIDES)
        if found:
            boxes = faces.host_boxes(anchors, {s: fs[s]["face"] for s in faces.SIDES}, frame)
            hosts = {s: {"box": boxes[s], "face": fs[s]["face"], "seen": round(fs[s]["seen"], 3)}
                     for s in faces.SIDES}
            at = _both_seen_at(times, shots_boxes, anchors, frame[0])
    if not found:
        hosts = _configured_hosts(cfg, frame)
    setup = {"frame": list(frame), "hosts": hosts, "voices": {}, "voice_confidence": None,
             "status": "proposed", "source": "auto", "found": found, "previews": {}}
    if at is not None:
        setup["preview_at"] = at
    _save_setup(cfg, setup)
    cmd_preview(cfg, argparse.Namespace(at=None))
    print(f"-> {_setup_path(cfg)}")
    if not found:
        print("Could not find both hosts' faces in at least half of the sampled frames; "
              "setup uses the configured boxes. Someone needs to check the framing.")
        sys.exit(NOT_FOUND_EXIT)
    print("Found both hosts: " + ", ".join(f"{s} seen in {hosts[s]['seen']:.0%}" for s in faces.SIDES))


def cmd_preview(cfg, a):
    path = _setup_path(cfg)
    setup = json.loads(path.read_text()) if path.exists() else {}
    if setup:  # the boxes apply whatever the status
        cfg = config.apply_setup(cfg, {"hosts": setup.get("hosts")})
    sides = config.side_names(cfg)
    if len(sides) < 2:
        sys.exit("preview needs two configured speakers (left and right)")
    at = a.at
    if at is None:
        at = setup.get("preview_at")
    if at is None:
        at = probe.probe(cfg.path(cfg.sources[cfg.audio].path))["duration"] / 2
    d = cfg.work / "previews"
    jobs = {"active_left": ("active_speaker", [sides["left"]]), "active_right": ("active_speaker", [sides["right"]]),
            "split": ("split", [sides["left"], sides["right"]]), "wide": ("wide", [])}
    out = {}
    for name, (layout, spk) in jobs.items():
        render.still(cfg, layout, at, d / f"{name}.jpg", spk)
        out[name] = f"previews/{name}.jpg"
    render.land_still(cfg, at, d / "land_wide.jpg")
    out["land_wide"] = "previews/land_wide.jpg"
    for name, rel in out.items():
        print(f"{name}: {cfg.work / rel}")
    if setup:
        setup["previews"] = out
        _save_setup(cfg, setup)


def cmd_voices(cfg, a):
    raw = _words(cfg)
    if not _setup_path(cfg).exists():
        sys.exit(f"{_setup_path(cfg)} not found: run `podclip setup` first")
    setup = json.loads(_setup_path(cfg).read_text())
    by = defaultdict(list)
    for t in shots.turns(raw, 0, float("inf"), cfg.rules.turn_gap):
        by[t.speaker].append(t)
    if not by:
        sys.exit("No speaker labels in the transcript (diarization missing?)")
    longest = {k: sorted(v, key=lambda t: t.start - t.end)[:10] for k, v in by.items()}
    video = _video(cfg)
    hosts = {s: faces.face_of(setup["hosts"][s]) for s in faces.SIDES}
    mouth = faces.sample_mouth(video, hosts, [(t.start, t.end) for ts in longest.values() for t in ts])
    voices, conf = faces.match_voices([(t.start, t.end, k) for k, ts in longest.items() for t in ts],
                                      mouth, faces.loudness(video))
    setup["voices"], setup["voice_confidence"] = voices, conf
    setup["samples"] = {}
    for label, ts in longest.items():
        t = ts[0]
        start = t.start + max(0.0, (t.end - t.start - 5) / 2)
        rel = f"previews/voice_{str(label).lower()}.m4a"
        render.audio_sample(video, start, 5, cfg.work / rel)
        setup["samples"][label] = rel
    _save_setup(cfg, setup)
    print("  ".join(f"{k} -> {v}" for k, v in sorted(voices.items())) + f"   confidence {conf:.2f}")


def cmd_check(cfg, a):
    path = cfg.path(cfg.sources[cfg.audio].path)
    info = probe.probe(path)
    bad = probe.problems(info)
    if bad:
        print("\n".join(bad))
        sys.exit(1)
    for w in probe.warnings(info):
        print(f"Note: {w}")
    v = info["video"]
    print(f"OK: {v['codec']} {v['width']}x{v['height']}, {info['duration']:.0f}s")


def main(argv=None):
    ap = argparse.ArgumentParser(prog="podclip", description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("check", "transcribe", "speakers", "select", "plan", "captions", "render", "setup", "voices", "preview", "run"):
        p = sub.add_parser(name)
        p.add_argument("config")
        p.add_argument("--clip", action="append", help="only this clip id (repeatable)")
        p.add_argument("--preview", action="store_true", help="half resolution, fast encode")
        if name == "setup":
            p.add_argument("--samples", type=int, default=40, help="frames to look at for faces")
        if name == "preview":
            p.add_argument("--at", type=float, help="master time in seconds (default: both hosts visible, else the middle)")
        if name in ("plan", "run"):
            p.add_argument("--force", action="store_true", help="rewrite existing plans/<id>.json")
        if name in ("render", "run"):
            p.add_argument("--layout", action="append", choices=shots.LAYOUTS,
                           help="render this framing instead of the clip's, to out/<id>.<layout>.mp4 (repeatable)")
    p = sub.add_parser("stats", help="summarize a transcript.json (speakers, fillers)")
    p.add_argument("transcript")
    a = ap.parse_args(argv)
    if a.cmd == "stats":
        print(json.dumps(transcript.stats(transcript.load(a.transcript)), indent=1))
        return
    cfg = config.load(a.config)
    cfg.work.mkdir(parents=True, exist_ok=True)
    globals()[f"cmd_{a.cmd}"](cfg, a)


if __name__ == "__main__":
    main()
