"""Full-episode picture plan, SRT, and a real chunked render on synthetic footage."""
import json
import re
import shutil
import subprocess
from pathlib import Path

import pytest

from podclip import captions, edit as editlib, episode, render
from podclip.config import Config, Rules, Source, Speaker
from podclip.transcript import Word

needs_ffmpeg = pytest.mark.skipif(not shutil.which("ffmpeg"), reason="ffmpeg not installed")
R = Rules()
SETUP = {"frame": [3840, 2160], "voices": {"SPEAKER_00": "left", "SPEAKER_01": "right"},
         "hosts": {"left": {"box": [400, 200, 800, 1400], "face": [700, 400, 300, 360]},
                   "right": {"box": [2600, 200, 800, 1400], "face": [2900, 400, 300, 360]}}}


def words_for(spans, spk):
    """One word per 0.5 s across each (start, end) source span, all by `spk`."""
    out = []
    for a, b in spans:
        t = a
        while t + 0.4 <= b:
            out.append(Word(t, t + 0.4, "word", spk))
            t += 0.5
    return out


def mk_edit(keep, hidden=()):
    return {"keep": keep, "duration": editlib.duration(keep), "cuts": [], "hidden": list(hidden), "flags": []}


def runs(shots):
    out = []
    for s in shots:
        if out and out[-1]["framing"] == s["framing"] and abs(out[-1]["end"] - s["start"]) < 1e-6:
            out[-1] = {**out[-1], "end": s["end"]}
        else:
            out.append(dict(s))
    return out


def test_no_setup_all_wide_and_split_at_joins():
    ed = mk_edit([[0, 5], [6, 11], [12, 20]])
    sh = episode.plan(ed, [], None, 3840, 2160, R)
    assert {s["framing"] for s in sh} == {"wide"}
    assert [(s["start"], s["end"]) for s in sh] == [(0, 5), (5, 10), (10, 18)]
    assert [(s["src_start"], s["src_end"]) for s in sh] == [(0, 5), (6, 11), (12, 20)]


def test_jump_cuts_switch_framing_and_rules_hold():
    # one speaker for 60 s, a join every 8 s (jump cuts)
    keep = [[i * 9.0, i * 9.0 + 8.0] for i in range(8)]
    ed = mk_edit(keep)
    w = words_for(keep, "SPEAKER_00")
    sh = episode.plan(ed, w, SETUP, 3840, 2160, R)
    rs = runs(sh)
    assert rs[0]["framing"] == "wide"
    joins = editlib.Timeline(keep).offsets[1:]
    # first close only after the 1.5 s hold
    assert next(s for s in rs if s["framing"] != "wide")["start"] >= 1.5
    for j in joins:  # framing differs on both sides of every join (hold/min-shot permitting)
        before = next(s for s in sh if abs(s["end"] - j) < 1e-3)
        after = next(s for s in sh if abs(s["start"] - j) < 1e-3)
        assert before["framing"] != after["framing"], j
    assert all(r["end"] - r["start"] >= 1.5 - 1e-6 for r in rs)
    assert all(r["end"] - r["start"] <= episode.MAX_CLOSE + 1e-6 for r in rs if r["framing"] != "wide")
    assert "close_left" in {s["framing"] for s in sh}
    c = next(s for s in sh if s["framing"] == "close_left")["crop"]
    assert c[2:] == [1920, 1080] and 0 <= c[0] and c[0] + 1920 <= 3840


def test_no_shot_spans_a_join_and_edited_time_is_contiguous():
    keep = [[0, 10], [12, 30], [31, 50]]
    ed = mk_edit(keep)
    sh = episode.plan(ed, words_for(keep, "SPEAKER_00"), SETUP, 3840, 2160, R)
    joins = editlib.Timeline(keep).offsets[1:]
    for s in sh:
        assert not any(s["start"] + 1e-6 < j < s["end"] - 1e-6 for j in joins)
        k = editlib.Timeline(keep).piece_index(s["src_start"] + 1e-4)
        assert keep[k][0] - 1e-3 <= s["src_start"] and s["src_end"] <= keep[k][1] + 1e-3
    assert sh[0]["start"] == 0 and abs(sh[-1]["end"] - 10 - 18 - 19) < 1e-6
    assert all(abs(a["end"] - b["start"]) < 1e-6 for a, b in zip(sh, sh[1:]))


def test_speaker_change_holds_wide_then_closes_on_speaker():
    keep = [[0, 30]]
    w = words_for([(0, 14)], "SPEAKER_00") + words_for([(15, 30)], "SPEAKER_01")
    sh = episode.plan(mk_edit(keep), w, SETUP, 3840, 2160, R)
    at = lambda t: next(s for s in sh if s["start"] <= t < s["end"])["framing"]
    assert at(0.5) == "wide" and at(5) == "close_left"
    assert at(15.5) == "wide" and at(20) == "close_right"


def test_unknown_speaker_stays_wide():
    keep = [[0, 30]]
    sh = episode.plan(mk_edit(keep), words_for(keep, "SPEAKER_09"), SETUP, 3840, 2160, R)
    assert {s["framing"] for s in sh} == {"wide"}


def test_1080p_punch_warning_and_crop():
    assert episode.warning(3840, 2160) is None
    assert "1920x1080" in episode.warning(1920, 1080)
    c = episode.close_crop([700, 400, 300, 360], 1920, 1080)
    assert c[2] == 1476 and c[3] <= 1080


def test_chunks_stable_when_unrelated_cut_changes():
    keep = [[i * 12.0, i * 12.0 + 10.0] for i in range(30)]
    w = words_for(keep, "SPEAKER_00")
    sh = episode.plan(mk_edit(keep), w, SETUP, 3840, 2160, R)
    a = episode.chunks(sh, 100.0)
    assert len(a) >= 3
    # restore the cut between pieces 4 and 5 (piece 4 grows by 2 s)
    keep2 = [list(k) for k in keep]
    keep2[4][1] += 2.0
    sh2 = episode.plan(mk_edit(keep2), words_for(keep2, "SPEAKER_00"), SETUP, 3840, 2160, R)
    b = episode.chunks(sh2, 100.0)
    na, nb = [c["name"] for c in a], [c["name"] for c in b]
    assert len(na) == len(nb) and len(set(na) ^ set(nb)) == 2  # exactly one chunk changed
    assert na[-1] == nb[-1] and na[0] != nb[0]


def test_sync_chunks_returns_missing_and_removes_stale(tmp_path):
    ch = [{"name": "chunk_aaa", "shots": []}, {"name": "chunk_bbb", "shots": []}]
    (tmp_path / "chunk_aaa.mp4").write_bytes(b"x")
    (tmp_path / "chunk_old.mp4").write_bytes(b"x")
    assert [c["name"] for c in episode.sync_chunks(ch, tmp_path)] == ["chunk_bbb"]
    assert not (tmp_path / "chunk_old.mp4").exists() and (tmp_path / "chunk_aaa.mp4").exists()


def test_srt_edited_time_drops_hidden_and_cut_words():
    w = [Word(0.0, 0.4, "Hello", "A"), Word(0.5, 0.9, "there.", "A"),
         Word(2.0, 2.3, "um", "A"),            # cut
         Word(5.0, 5.3, "uh", "A"),            # hidden (kept in sound)
         Word(5.4, 5.8, "Second", "A"), Word(5.9, 6.3, "sentence.", "A")]
    ed = mk_edit([[0, 1.0], [4.0, 7.0]], hidden=[{"start": 4.95, "end": 5.35, "text": "uh"}])
    s = captions.srt(w, ed)
    cues = s.strip().split("\n\n")
    assert len(cues) == 2
    assert cues[0].splitlines()[1].startswith("00:00:00,000 -->") and cues[0].endswith("Hello there.")
    assert "uh" not in s and "um" not in s
    # 5.4 source -> 1.0 + 1.4 = 2.4 edited
    assert cues[1].splitlines()[1].startswith("00:00:02,400 -->") and cues[1].endswith("Second sentence.")
    assert all(len(l) <= 42 for l in s.splitlines() if "-->" not in l)


def test_srt_wraps_to_two_lines():
    w = [Word(i * 0.4, i * 0.4 + 0.3, "wordy" + str(i % 10), "A") for i in range(14)]
    s = captions.srt(w, mk_edit([[0, 10]]))
    for cue in s.strip().split("\n\n"):
        body = cue.splitlines()[2:]
        assert 1 <= len(body) <= 2 and all(len(l) <= 42 for l in body)


# --- real render ---------------------------------------------------------------------
def ffprobe(path, *entries):
    out = subprocess.run(["ffprobe", "-v", "error", "-show_streams", "-show_format", "-of", "json", str(path)],
                         capture_output=True, text=True, check=True).stdout
    return json.loads(out)


def lufs(path):
    p = subprocess.run(["ffmpeg", "-hide_banner", "-nostats", "-i", str(path), "-af", "ebur128", "-f", "null", "-"],
                       capture_output=True, text=True)
    return float(re.findall(r"I:\s+(-?[\d.]+) LUFS", p.stderr)[-1])


@needs_ffmpeg
def test_episode_render_end_to_end(tmp_path):
    src = tmp_path / "src.mp4"
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
                    "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=30:duration=60",
                    "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=60",
                    "-c:v", "libx264", "-preset", "ultrafast", "-g", "30", "-c:a", "aac", "-shortest", str(src)],
                   check=True)
    cfg = Config(sources={"a": Source(path=str(src))}, speakers={"left": Speaker("a"), "right": Speaker("a")},
                 base_dir=tmp_path)
    keep = [[i * 3.0, i * 3.0 + 2.0] for i in range(20)]
    setup = {**SETUP, "frame": [1280, 720]}
    setup["hosts"] = {"left": {"box": [0, 0, 600, 700], "face": [200, 200, 150, 180]},
                      "right": {"box": [700, 0, 500, 700], "face": [900, 200, 150, 180]}}
    ed = mk_edit(keep)
    w = words_for(keep, "SPEAKER_00")
    shots = episode.plan(ed, w, setup, 1280, 720, R)
    ch = episode.chunks(shots, 20.0)
    assert len(ch) == 2
    d = tmp_path / "ep"
    todo = episode.sync_chunks(ch, d)
    assert len(todo) == 2
    wav = render.episode_audio(cfg, ed, d / "audio.wav")
    assert lufs(wav) == pytest.approx(-14, abs=1)
    for c in todo:
        render.episode_chunk(cfg, c, d / (c["name"] + ".mp4"))
    out = render.episode_join(cfg, [d / (c["name"] + ".mp4") for c in ch], wav, tmp_path / "episode.mp4")
    info = ffprobe(out)
    v = next(s for s in info["streams"] if s["codec_type"] == "video")
    a = next(s for s in info["streams"] if s["codec_type"] == "audio")
    assert (v["width"], v["height"], v["codec_name"], a["codec_name"]) == (1920, 1080, "h264", "aac")
    assert v["r_frame_rate"] == "30/1" and v["pix_fmt"] == "yuv420p"
    assert abs(float(v["duration"]) - 40.0) <= 1 / 30 + 0.02
    assert abs(float(info["format"]["duration"]) - 40.0) <= 0.08
    assert lufs(out) == pytest.approx(-14, abs=1)
    shutil.copy(out, tmp_path / "keep.mp4")
    # restore half a second of a cut inside piece 3 -> exactly one chunk is re-rendered
    keep2 = [list(k) for k in keep]
    keep2[3][1] += 0.5
    ed2 = mk_edit(keep2)
    ch2 = episode.chunks(episode.plan(ed2, words_for(keep2, "SPEAKER_00"), setup, 1280, 720, R), 20.0)
    todo2 = episode.sync_chunks(ch2, d)
    assert len(todo2) == 1 and todo2[0]["name"] == ch2[0]["name"]  # only the chunk holding that cut
