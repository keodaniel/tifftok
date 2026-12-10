"""podclip — turn a podcast recording into vertical clips that follow the speaker.

  podclip transcribe session.yaml   WhisperX -> work/transcript.json
  podclip speakers   session.yaml   show sample lines per diarization label (to fill speaker_map)
  podclip select     session.yaml   LLM picks clips -> work/clips.json (or write it by hand)
  podclip plan       session.yaml   shot lists + captions -> work/plans/<id>.json/.ass (edit freely)
  podclip render     session.yaml   -> out/<id>.mp4      (--preview: half-res, fast)
  podclip check      session.yaml   is the audio source H.264 SDR, short enough, with sound? (exit 1 if not)
  podclip run        session.yaml   all of the above, skipping steps whose output exists
"""
from __future__ import annotations

import argparse
import json
import sys
from collections import defaultdict
from dataclasses import replace
from pathlib import Path

from . import captions, config, probe, render, shots, transcript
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
    return [c for c in clips if not only or c["id"] in only]


def cmd_plan(cfg, a):
    raw = _words(cfg)
    named = [replace(w, speaker=cfg.speaker_of(w.speaker)) for w in raw]
    if not any(w.speaker for w in named):
        sys.exit("No transcript speakers match the config. Run `podclip speakers` and set speaker_map.")
    default = next(iter(cfg.speakers))
    d = cfg.work / "plans"
    d.mkdir(parents=True, exist_ok=True)
    for c in _clips(cfg, a.clip):
        sl = shots.plan(named, c["start"], c["end"], cfg.rules, default)
        plan = {**c, "shots": [s.to_dict() for s in sl]}
        (d / f"{c['id']}.json").write_text(json.dumps(plan, indent=2))
        (d / f"{c['id']}.ass").write_text(
            captions.build(raw, c["start"], c["end"], cfg.captions, cfg.output.width, cfg.output.height))
        duals = sum(s.layout == "dual" for s in sl)
        print(f"{c['id']}: {len(sl)} shots ({duals} split-screen)")


def cmd_render(cfg, a):
    for c in _clips(cfg, a.clip):
        p = cfg.work / "plans" / f"{c['id']}.json"
        if not p.exists():
            sys.exit(f"{p} not found: run `podclip plan` first")
        out = cfg.out / f"{c['id']}{'_preview' if a.preview else ''}.mp4"
        print(f"rendering {out}")
        render.render(cfg, p, out, a.preview)


def cmd_run(cfg, a):
    if not (cfg.work / "transcript.json").exists():
        cmd_transcribe(cfg, a)
    if not (cfg.work / "clips.json").exists():
        cmd_select(cfg, a)
    cmd_plan(cfg, a)
    cmd_render(cfg, a)


def cmd_check(cfg, a):
    path = cfg.path(cfg.sources[cfg.audio].path)
    info = probe.probe(path)
    bad = probe.problems(info)
    if bad:
        print("\n".join(bad))
        sys.exit(1)
    v = info["video"]
    print(f"OK: {v['codec']} {v['width']}x{v['height']}, {info['duration']:.0f}s")


def main(argv=None):
    ap = argparse.ArgumentParser(prog="podclip", description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("check", "transcribe", "speakers", "select", "plan", "render", "run"):
        p = sub.add_parser(name)
        p.add_argument("config")
        p.add_argument("--clip", action="append", help="only this clip id (repeatable)")
        p.add_argument("--preview", action="store_true", help="half resolution, fast encode")
    a = ap.parse_args(argv)
    cfg = config.load(a.config)
    cfg.work.mkdir(parents=True, exist_ok=True)
    globals()[f"cmd_{a.cmd}"](cfg, a)


if __name__ == "__main__":
    main()
