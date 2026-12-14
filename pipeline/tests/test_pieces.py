"""Task 19 subtask B: multi-piece Reels (skip, cold open) through shots, captions and the render command."""
import json
import re
import subprocess

import pytest
import yaml

from podclip import captions, cli, config, reel, render, shots
from podclip.config import Captions
from podclip.transcript import Word, save

CLIP = {"start": 0.0, "end": 12.0, "skip": [[3.75, 6.25]],
        "cold_open": {"start": 8.0, "end": 10.0, "mode": "repeat"}}


def words():
    out = []
    for i in range(24):  # 0.5 s apart; a talks 0-6 and 9-12, b talks 6-9
        spk = "SPEAKER_01" if 6 <= i * 0.5 < 9 else "SPEAKER_00"
        out.append(Word(i * 0.5, i * 0.5 + 0.4, f"w{i}", spk))
    return out


def ff(*a):
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", *a], check=True)


def make_session(tmp_path, clips):
    """A session over a synthetic 12 s source with `clips`; returns the session.yaml path."""
    media = tmp_path / "media"
    media.mkdir(exist_ok=True)
    ff("-f", "lavfi", "-i", "testsrc2=s=1920x1080:r=30:d=12", "-f", "lavfi", "-i", "sine=f=220:d=12",
       "-af", "volume=0.3", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest",
       str(media / "src.mp4"))
    (tmp_path / "work").mkdir(exist_ok=True)
    save(words(), tmp_path / "work" / "transcript.json")
    (tmp_path / "work" / "clips.json").write_text(json.dumps(clips))
    cfg = {"sources": {"wide": str(media / "src.mp4")},
           "speakers": {"host": {"source": "wide", "box": [100, 100, 700, 800]},
                        "guest": {"source": "wide", "box": [1100, 100, 700, 800]}},
           "speaker_map": {"SPEAKER_00": "host", "SPEAKER_01": "guest"},
           "work_dir": "work", "out_dir": "out"}
    p = tmp_path / "s.yaml"
    p.write_text(yaml.safe_dump(cfg))
    return str(p)


def cap(pieces=None, ws=None, cs=0.0, ce=12.0):
    c = Captions()
    return captions.build(ws or words(), cs, ce, c, 1080, 1920, pieces=pieces)


def events(ass):
    out = []
    for ln in ass.splitlines():
        if ln.startswith("Dialogue:"):
            f = ln.split(",", 9)
            h, m, s = f[1].split(":")
            h2, m2, s2 = f[2].split(":")
            out.append((int(h) * 3600 + int(m) * 60 + float(s), int(h2) * 3600 + int(m2) * 60 + float(s2), f[9]))
    return out


# --- shots -------------------------------------------------------------------
def test_shots_cover_reel_duration(tmp_path):
    cfg = config.load(make_session(tmp_path, [CLIP]))
    named = cli._named(cfg, words())
    sl = cli._shots(cfg, named, CLIP, "active_speaker")
    assert sum(s.end - s.start for s in sl) == pytest.approx(reel.duration(CLIP), abs=0.01)
    assert sl[0].start == pytest.approx(8.0) and sl[-1].end == pytest.approx(12.0)


def test_old_clip_shots_unchanged(tmp_path):
    cfg = config.load(make_session(tmp_path, [CLIP]))
    named = cli._named(cfg, words())
    old = {"start": 0.0, "end": 12.0}
    want = shots.apply_layout(shots.plan(named, 0.0, 12.0, cfg.rules, "host"), "active_speaker", 0.0, 12.0,
                              list(cfg.speakers))
    assert cli._shots(cfg, named, old, "active_speaker") == want


# --- captions ----------------------------------------------------------------
def test_captions_unchanged_without_pieces():
    base = cap()
    assert cap(pieces=None) == base
    assert cap(pieces=[[0.0, 12.0]]) == base


def test_captions_two_pieces_with_repeat_cold_open():
    pcs = [[8.0, 10.0], [0.0, 3.75], [6.25, 12.0]]
    ev = events(cap(pieces=pcs))
    text = " ".join(e[2] for e in ev).lower()
    # word w16 (8.0-8.4) is at 0 in the cold open and at 2.0 + 8.0 - 6.25 = 3.75 + 2.0 in the body: twice
    firsts = [e for e in ev if "{\\c" in e[2] and re.search(r"\}w16\{", e[2].lower())]
    assert len(firsts) == 2
    assert firsts[0][0] == pytest.approx(0.0, abs=0.01)
    assert firsts[1][0] == pytest.approx(2.0 + 3.75 + (8.0 - 6.25), abs=0.01)
    # w8 (4.0-4.4) is in the skip: absent; w7 (3.5) kept
    assert not re.search(r"\}w8\{", text) and re.search(r"\}w7\{", text)
    # no event across a join: joins at 2.0 and 5.75
    for s, e, _ in ev:
        for j in (2.0, 5.75):
            assert not (s < j - 0.01 and e > j + 0.01)


# --- render command ----------------------------------------------------------
def plan_for(tmp_path, clip, with_pieces=True):
    cfg = config.load(make_session(tmp_path, [clip]))
    named = cli._named(cfg, words())
    p = {**clip, "layout": "active_speaker", "shots": [s.to_dict() for s in cli._shots(cfg, named, clip, "active_speaker")]}
    if with_pieces:
        p["pieces"] = reel.pieces(clip)
    return cfg, p


def test_command_three_pieces(tmp_path):
    clip = {"start": 0.0, "end": 12.0, "skip": [[3.75, 6.25]], "cold_open": {"start": 8.0, "end": 10.0, "mode": "repeat"}}
    cfg, plan = plan_for(tmp_path, clip)
    cmd = render.command(cfg, plan, [], tmp_path / "o.mp4")
    g = cmd[cmd.index("-filter_complex") + 1]
    assert g.count("atrim=") == 3
    assert g.count("afade=t=in") == 2 and g.count("afade=t=out") == 2
    assert "concat=n=3:v=0:a=1" in g
    assert g.index("concat=n=3:v=0:a=1") < g.index("loudnorm")
    first = [c for c in g.split(";") if "[ap0]" in c and "atrim" in c][0]
    last = [c for c in g.split(";") if "[ap2]" in c and "atrim" in c][0]
    assert "afade=t=in" not in first and "afade=t=out" in first
    assert "afade=t=out" not in last and "afade=t=in" in last
    assert cmd[cmd.index("-t", cmd.index("-c:a")) + 1] == f"{reel.duration(clip):.3f}"


def test_command_without_pieces_is_old(tmp_path):
    clip = {"start": 0.0, "end": 12.0}
    cfg, plan = plan_for(tmp_path, clip, with_pieces=False)
    new = render.command(cfg, plan, [], tmp_path / "o.mp4")
    g = new[new.index("-filter_complex") + 1]
    assert "afade" not in g and g.count("atrim=") == 1 and "atrim=0:12.000,asetpts=PTS-STARTPTS,loudnorm" in g
    plan["pieces"] = [[0.0, 12.0]]
    assert render.command(cfg, plan, [], tmp_path / "o.mp4") == new


def test_plan_and_render_multi_piece(tmp_path):
    s = make_session(tmp_path, [CLIP])
    cli.main(["plan", s])
    plan = json.loads((tmp_path / "work" / "plans" / "clip01.json").read_text())
    assert plan["pieces"] == reel.pieces(reel.normalise(CLIP, words()))
    cli.main(["render", s])
    out = tmp_path / "out" / "clip01.mp4"
    d = float(subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(out)],
                             check=True, capture_output=True, text=True).stdout)
    assert d == pytest.approx(reel.duration(plan), abs=0.1)
