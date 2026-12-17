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
  podclip script     session.yaml   one LLM pass -> work/script.json (tangents to cut, Reels, title, chapters)
                                    (--feedback TEXT revises the existing script; --clips writes clips.json from
                                    the approved script's Reels marked make)
  podclip run        session.yaml   all of the above, skipping steps whose output exists

Full episode in landscape (task 07; needs transcript.json, uses a confirmed setup.json for close-ups):
  podclip levels         session.yaml   noise floor, speech level, RMS per gap -> work/levels.json
  podclip vad            session.yaml   Silero voice check -> work/vad.json (speech segments; needs the vad extra)
  podclip tighten        session.yaml   fillers + pauses + retakes -> work/edit.json (--profile light|balanced|tight;
                                        cut ids listed in work/edit_overrides.json {"restored": [...]} stay)
  podclip episode-plan   session.yaml   landscape shots -> work/episode/shots.json, out/episode.srt
  podclip episode-render session.yaml   audio master + changed chunks only -> out/episode.mp4
  podclip summarize      session.yaml   title, alternatives, summary, chapters -> out/episode.json, episode.txt
  podclip episode        session.yaml   all five, skipping a stage whose output is newer than its inputs
"""
from __future__ import annotations

import argparse
import json
import sys
from collections import defaultdict
from dataclasses import replace
from pathlib import Path

from . import captions, config, episode, faces, glossary, probe, reel, render, shots, summarize, tighten, transcript, vad as vadlib
from . import script as scriptlib
from . import edit as editlib
from .select import select


def _words(cfg):
    p = cfg.work / "transcript.json"
    if not p.exists():
        sys.exit(f"{p} not found: run `podclip transcribe` first")
    glossary.refresh(cfg.work, cfg.show.glossary)
    return transcript.load(p)


def cmd_transcribe(cfg, a):
    words = transcript.transcribe(cfg)
    transcript.save(words, cfg.work / "transcript.raw.json")
    glossary.refresh(cfg.work, cfg.show.glossary)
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


def cmd_script(cfg, a):
    p = scriptlib.path(cfg)
    if a.clips:
        sc = scriptlib.load(cfg)
        if not sc or sc.get("status") != "approved":
            sys.exit(f"{p} is not an approved script: nothing to make")
        clips = scriptlib.clips_from_script(sc)
        if not clips:
            sys.exit("the approved script has no Reels marked make")
        (cfg.work / "clips.json").write_text(json.dumps(clips, indent=2))
        for c in clips:
            print(f"{c['id']}  {c['start']:8.1f}-{c['end']:8.1f}  ({c['end'] - c['start']:4.1f}s)  {c['title']}")
        print(f"-> {cfg.work / 'clips.json'}")
        return
    words = _words(cfg)
    previous = scriptlib.load(cfg) if a.feedback else None
    sc = scriptlib.write(cfg, words, scriptlib.speaker_names(cfg, words), previous, a.feedback)
    p.write_text(json.dumps(sc, indent=1))
    if sc.get("warning"):
        print(f"Note: {sc['warning']}")
    cut = sum(t["end"] - t["start"] for t in sc["tangents"])
    print(f"{sc['title']!r}: {len(sc['tangents'])} tangents ({cut:.0f}s), {len(sc['reels'])} Reels, "
          f"{len(sc['chapters'])} chapters -> {p}")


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
    default = next(iter(cfg.speakers))
    out = []
    for a, b in reel.pieces(c):  # playback order; a clip without skip or cold open is one piece
        sl = shots.plan(named, a, b, cfg.rules, default)
        out += shots.apply_layout(sl, layout, a, b, list(cfg.speakers))
    return out


def _write_ass(cfg, raw, c, d):
    o = cfg.output
    (d / f"{c['id']}.ass").write_text(captions.build(
        raw, c["start"], c["end"], cfg.captions, o.width, o.height, c.get("subtitle_overrides"),
        pieces=reel.pieces(c)))
    (d / f"{c['id']}.brand.ass").write_text(
        captions.brand(c, cfg.brand, o.width, o.height, reel.duration(c), render.logo_bottom(cfg)))


def cmd_plan(cfg, a):
    raw = _words(cfg)
    named = _named(cfg, raw)
    d = cfg.work / "plans"
    d.mkdir(parents=True, exist_ok=True)
    for c in _clips(cfg, a.clip):
        c = reel.normalise(c, raw)
        p = d / f"{c['id']}.json"
        if p.exists() and not getattr(a, "force", False):
            note = "kept existing plan (--force to rewrite)"
        else:
            sl = _shots(cfg, named, c, c["layout"])
            p.write_text(json.dumps({**c, "pieces": reel.pieces(c), "shots": [s.to_dict() for s in sl]}, indent=2))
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
NOT_FOUND_EXIT = 2  # setup could not find both hosts: the server asks the user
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


# --- full episode (task 07) -------------------------------------------------------------
def _ep_paths(cfg):
    w, o = cfg.work, cfg.out
    return {"transcript": w / "transcript.json", "levels": w / "levels.json", "vad": w / "vad.json", "edit": w / "edit.json",
            "overrides": w / "edit_overrides.json", "shots": w / "episode" / "shots.json",
            "chunks": w / "episode", "audio": w / "episode" / "audio.wav", "srt": o / "episode.srt",
            "script": w / "script.json", "video": o / "episode.mp4", "meta": o / "episode.json", "text": o / "episode.txt"}


def _need(cfg, name: str) -> Path:
    p = _ep_paths(cfg)[name]
    if not p.exists():
        prev = {"levels": "levels", "vad": "vad", "edit": "tighten", "shots": "episode-plan"}.get(name, "transcribe")
        sys.exit(f"{p} not found: run `podclip {prev}` first")
    return p


def _stale(out: Path, *inputs: Path) -> bool:
    """True if `out` is missing or older than any existing input."""
    if not out.exists():
        return True
    t = out.stat().st_mtime
    return any(i.exists() and i.stat().st_mtime > t for i in inputs)


def cmd_levels(cfg, a):
    words = _words(cfg)
    lv = probe.levels(cfg.path(cfg.sources[cfg.audio].path), words)
    p = _ep_paths(cfg)["levels"]
    p.write_text(json.dumps(lv, indent=1))
    print(f"noise floor {lv['floor_db']:.1f} dB, speech {lv['speech_db']:.1f} dB, {len(lv['gaps'])} gaps -> {p}")


def cmd_vad(cfg, a):
    p = _ep_paths(cfg)["vad"]
    try:
        segs = vadlib.speech_segments(cfg.path(cfg.sources[cfg.audio].path))
        out = {"model": "silero-vad", "segments": segs}
        print(f"{len(segs)} speech segments -> {p}")
    except vadlib.VadUnavailable as e:
        out = {"model": None, "segments": None, "warning": str(e)}
        print(f"warning: voice check unavailable, tighten runs without it: {e}", file=sys.stderr)
    p.write_text(json.dumps(out, indent=1))


def cmd_tighten(cfg, a):
    P = _ep_paths(cfg)
    words = _words(cfg)
    lv = json.loads(_need(cfg, "levels").read_text())
    profile = getattr(a, "profile", None) or cfg.edit.profile
    sc = scriptlib.load_approved(cfg)
    segs = None
    if P["vad"].exists():
        segs = json.loads(P["vad"].read_text()).get("segments")
    e = tighten.tighten(words, lv, profile, editlib.load_overrides(P["overrides"]),
                        tangents=scriptlib.cut_tangents(sc) if sc else None, vad=segs,
                        auto_apply=cfg.edit.auto_apply, retakes=cfg.edit.retakes,
                        added=editlib.load_added(P["overrides"]))
    editlib.save(e, P["edit"])
    kinds = defaultdict(int)
    for c in e["cuts"]:
        if not c["restored"]:
            kinds[c["kind"]] += 1
    saved = e["source_duration"] - e["duration"]
    print(f"{profile}: {e['source_duration']:.0f}s -> {e['duration']:.0f}s (-{saved:.0f}s, "
          + ", ".join(f"{n} {k}s" for k, n in sorted(kinds.items())) + f", {len(e['hidden'])} hidden fillers)")
    for f in e["flags"]:
        print(f"  flag {f['at']:.1f}s: {f['why']}")


def _setup_for_episode(cfg):
    setup = config.load_setup(cfg)
    if not setup or setup.get("status") != "confirmed":
        print("No confirmed speaker setup: the whole episode stays wide.")
        return None
    return setup


def cmd_episode_plan(cfg, a):
    P = _ep_paths(cfg)
    words = _words(cfg)
    e = editlib.load(_need(cfg, "edit"))
    fw, fh = render.probe(str(cfg.path(cfg.sources[cfg.audio].path)))
    sh = episode.plan(e, words, _setup_for_episode(cfg), fw, fh, cfg.rules)
    ch = episode.chunks(sh, cfg.edit.chunk_seconds)
    warn = episode.warning(fw, fh)
    if warn:
        print(f"Note: {warn}")
    P["shots"].parent.mkdir(parents=True, exist_ok=True)
    P["shots"].write_text(json.dumps({"shots": sh, "chunks": ch, "warning": warn}, indent=1))
    P["srt"].parent.mkdir(parents=True, exist_ok=True)
    P["srt"].write_text(captions.srt(words, e))
    print(f"{len(sh)} shots in {len(ch)} chunks -> {P['shots']}, {P['srt']}")


def cmd_episode_render(cfg, a):
    P = _ep_paths(cfg)
    e = editlib.load(_need(cfg, "edit"))
    plan = json.loads(_need(cfg, "shots").read_text())
    todo = episode.sync_chunks(plan["chunks"], P["chunks"])
    if _stale(P["audio"], P["edit"]):
        print("audio master (loudness over the whole edit)")
        render.episode_audio(cfg, e, P["audio"])
    for i, c in enumerate(todo, 1):
        print(f"chunk {i}/{len(todo)}: {c['name']} ({len(c['shots'])} shots)", flush=True)
        render.episode_chunk(cfg, c, P["chunks"] / f"{c['name']}.mp4")
    if todo or _stale(P["video"], P["audio"], P["shots"]):
        files = [P["chunks"] / f"{c['name']}.mp4" for c in plan["chunks"]]
        render.episode_join(cfg, files, P["audio"], P["video"])
    print(f"{len(plan['chunks']) - len(todo)} chunks reused, {len(todo)} rendered -> {P['video']}")


def cmd_summarize(cfg, a):
    P = _ep_paths(cfg)
    e = editlib.load(_need(cfg, "edit"))
    sc = scriptlib.load_approved(cfg)
    words = _words(cfg)
    meta = summarize.from_script(sc, words, e) if sc else summarize.summarize(cfg, words, e)
    P["meta"].parent.mkdir(parents=True, exist_ok=True)
    P["meta"].write_text(json.dumps(meta, indent=1))
    P["text"].write_text(summarize.description(meta) + "\n")
    if meta.get("warning"):
        print(f"Note: {meta['warning']}")
    print(f"{meta.get('title', '')!r}, {len(meta.get('chapters', []))} chapters -> {P['meta']}")


def cmd_episode(cfg, a):
    P = _ep_paths(cfg)
    _need(cfg, "transcript")
    if _stale(P["levels"], P["transcript"]):
        cmd_levels(cfg, a)
    if _stale(P["vad"], P["levels"]):
        cmd_vad(cfg, a)
    profile = getattr(a, "profile", None)
    old = editlib.load(P["edit"]).get("profile") if P["edit"].exists() else None
    sc_in = P["script"] if scriptlib.load_approved(cfg) else P["script"].with_name("script.none")
    if _stale(P["edit"], P["levels"], P["vad"], P["overrides"], sc_in) or (profile and profile != old):
        cmd_tighten(cfg, a)
    setup = cfg.work / "setup.json"
    if _stale(P["shots"], P["edit"], setup) or _stale(P["srt"], P["edit"]):
        cmd_episode_plan(cfg, a)
    cmd_episode_render(cfg, a)
    if _stale(P["meta"], P["edit"], sc_in):
        cmd_summarize(cfg, a)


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
    p = sub.add_parser("script", help="one LLM pass -> work/script.json for review")
    p.add_argument("config")
    p.add_argument("--feedback", help="the reviewer's notes: revise the existing script")
    p.add_argument("--clips", action="store_true", help="write clips.json from the approved script's Reels")
    for name in ("levels", "vad", "tighten", "episode-plan", "episode-render", "summarize", "episode"):
        p = sub.add_parser(name)
        p.add_argument("config")
        if name in ("tighten", "episode"):
            p.add_argument("--profile", choices=tighten.PROFILES, help="pause profile (default: edit.profile)")
    p = sub.add_parser("stats", help="summarize a transcript.json (speakers, fillers)")
    p.add_argument("transcript")
    a = ap.parse_args(argv)
    if a.cmd == "stats":
        print(json.dumps(transcript.stats(transcript.load(a.transcript)), indent=1))
        return
    cfg = config.load(a.config)
    cfg.work.mkdir(parents=True, exist_ok=True)
    globals()[f"cmd_{a.cmd.replace('-', '_')}"](cfg, a)


if __name__ == "__main__":
    main()
