"""Subtitle overrides: word i's text replaced (or dropped) by captions.build, applied by plan/captions."""
import json
import re

import yaml

from podclip import captions, cli
from podclip.config import Captions
from podclip.transcript import Word, save

C = Captions()


def words(n=6):
    return [Word(i * 0.5, i * 0.5 + 0.4, f"word{i}", "SPEAKER_00") for i in range(n)]


def texts(ass):
    out = []
    for ln in ass.splitlines():
        if ln.startswith("Dialogue"):
            out.append(re.sub(r"\{[^}]*\}", "", ln.split(",,0,0,0,,", 1)[1]))
    return out


def build(ov=None, ws=None):
    return captions.build(ws or words(), 0, 3, C, 1080, 1920, ov)


def test_replace_word():
    t = " ".join(texts(build({"2": "fixed"})))
    assert "FIXED" in t.upper() and "WORD2" not in t.upper() and "WORD1" in t.upper()


def test_hide_word():
    t = " ".join(texts(build({"2": ""}))).upper()
    assert "WORD2" not in t and "WORD1" in t and "WORD3" in t


def test_bad_keys_ignored():
    base = build()
    assert build({"99": "x", "abc": "y", "-1": "z", "2.5": "q"}) == base


def test_no_overrides_identical():
    assert build(None) == build({}) == captions.build(words(), 0, 3, C, 1080, 1920)


def test_indices_are_into_full_list():
    # clip covers words 3..5 only; index 4 is still the full-list index
    ws = words(8)
    ass = captions.build(ws, 1.5, 3.0, C, 1080, 1920, {"4": "HIT", "1": "nope"})
    t = " ".join(texts(ass)).upper()
    assert "HIT" in t and "NOPE" not in t and "WORD4" not in t


def make_session(tmp_path, overrides):
    (tmp_path / "work").mkdir()
    save(words(24), tmp_path / "work" / "transcript.json")
    clip = {"start": 0, "end": 12, "title": "t", "hook": "h"}
    if overrides is not None:
        clip["subtitle_overrides"] = overrides
    (tmp_path / "work" / "clips.json").write_text(json.dumps([clip]))
    (tmp_path / "src.mp4").write_bytes(b"")
    cfg = {"sources": {"wide": str(tmp_path / "src.mp4")},
           "speakers": {"host": {"source": "wide", "box": [0, 0, 100, 100]}},
           "speaker_map": {"SPEAKER_00": "host"}, "work_dir": "work", "out_dir": "out"}
    p = tmp_path / "s.yaml"
    p.write_text(yaml.safe_dump(cfg))
    return str(p)


def test_cli_plan_and_captions_apply_overrides(tmp_path):
    cfg = make_session(tmp_path, {"1": "HELLO", "2": ""})
    ass = tmp_path / "work" / "plans" / "clip01.ass"
    cli.main(["plan", cfg])
    t = " ".join(texts(ass.read_text())).upper()
    toks = t.split()
    assert "HELLO" in toks and "WORD1" not in toks and "WORD2" not in toks and "WORD3" in toks
    ass.write_text("stale")
    cli.main(["captions", cfg])
    t = " ".join(texts(ass.read_text())).upper()
    assert "HELLO" in t.split() and "WORD2" not in t.split()


def test_clips_default_overrides(tmp_path):
    cfg = make_session(tmp_path, None)
    from podclip import config
    assert cli._clips(config.load(cfg), None)[0]["subtitle_overrides"] == {}
