"""Layouts, branding, plan/captions independence, and real renders on synthetic footage."""
import json
import shutil
import subprocess
from pathlib import Path

import pytest
import yaml

from podclip import captions, cli, shots
from podclip.config import Brand
from podclip.shots import Shot, apply_layout
from podclip.transcript import Word, save

SCRATCH = Path("/tmp/claude-0/s/762899270632/scratchpad")
needs_ffmpeg = pytest.mark.skipif(not shutil.which("ffmpeg"), reason="ffmpeg not installed")


def S(a, b, *spk, layout=None):
    return Shot(a, b, layout or ("single" if len(spk) == 1 else "dual"), list(spk))


# --- apply_layout ----------------------------------------------------------
def test_active_speaker_unchanged():
    sl = [S(0, 5, "a"), S(5, 12, "b")]
    assert apply_layout(sl, "active_speaker", 0, 12, ["a", "b"]) == sl


def test_split_picks_two_most_talking():
    sl = [S(0, 2, "a"), S(2, 9, "c"), S(9, 12, "b"), S(12, 20, "a")]
    out = apply_layout(sl, "split", 0, 20, ["a", "b", "c"])
    assert len(out) == 1 and out[0].layout == "dual"
    assert (out[0].start, out[0].end) == (0, 20)
    assert out[0].speakers == ["a", "c"]  # a: 10 s, c: 7 s, first on screen on top


def test_split_one_speaker_is_single():
    out = apply_layout([S(0, 5, "a")], "split", 0, 5, ["a"])
    assert out == [Shot(0, 5, "single", ["a"])]


def test_split_without_talk_falls_back_to_configured():
    out = apply_layout([], "split", 0, 5, ["a", "b", "c"])
    assert out[0].speakers == ["a", "b"]


def test_wide():
    out = apply_layout([S(0, 5, "a")], "wide", 0, 5, ["a", "b"])
    assert out == [Shot(0, 5, "wide", [])]


# --- brand ASS -------------------------------------------------------------
def events(ass):
    """Text events (the box under each one is its own event, see test_brand_box_centred)."""
    return [l for l in ass.splitlines() if l.startswith("Dialogue") and ",HookBox," not in l]


def test_brand_hook_and_end():
    b = Brand(end_text="Follow @tanktiff for more")
    ev = events(captions.brand({"hook": "Stop chasing PRs."}, b, 1080, 1920, 30.0))
    assert len(ev) == 2
    assert ",0:00:00.00,0:00:02.50,Hook," in ev[0] and "STOP CHASING PRS." in ev[0] and "\\fad(200,200)" in ev[0]
    assert ",0:00:28.00,0:00:30.00,Hook," in ev[1] and "FOLLOW @TANKTIFF" in ev[1]


def test_brand_no_hook_or_disabled():
    assert events(captions.brand({}, Brand(), 1080, 1920, 30)) == []
    assert events(captions.brand({"hook": "Hi"}, Brand(hook_title=False), 1080, 1920, 30)) == []


def test_brand_wrap_and_truncate():
    assert len(captions.wrap("Stop chasing PRs every single session", 19)) == 2
    long = "word " * 30
    lines = captions.wrap(long, 19)
    assert len(lines) == 2 and lines[-1].endswith("…") and all(len(l) <= 19 for l in lines)
    ev = events(captions.brand({"hook": long}, Brand(), 1080, 1920, 30))[0]
    assert ev.count("\\N") == 1 and "…" in ev


def test_brand_box_centred():
    """The box comes from an upright invisible copy; the italic text has no outline and is nudged left."""
    ass = captions.brand({"hook": "The squat fix that changed everything"}, Brand(), 1080, 1920, 30)
    lines = [l for l in ass.splitlines() if l.startswith("Dialogue")]
    assert len(lines) == 2 and ",HookBox,,0,0,0," in lines[0] and lines[0].startswith("Dialogue: 0,")
    assert lines[1].startswith("Dialogue: 1,") and ",Hook,,55,65,0," in lines[1]
    styles = {l.split(",")[0]: l.split(",") for l in ass.splitlines() if l.startswith("Style:")}
    assert styles["Style: HookBox"][8] == "0" and styles["Style: HookBox"][15] == "4"  # upright, box
    assert styles["Style: Hook"][8] == "-1" and styles["Style: Hook"][16] == "0"  # italic, no outline
    plain = [l for l in captions.brand({"hook": "Hi"}, Brand(hook_box=""), 1080, 1920, 30).splitlines()
             if l.startswith("Dialogue")]
    assert len(plain) == 1 and ",Hook,,60,60,0," in plain[0]


def test_brand_short_clip():
    b = Brand(end_text="Follow us")
    ev = events(captions.brand({"hook": "Hello there"}, b, 1080, 1920, 3.0))
    assert len(ev) == 1 and ",Hook," in ev[0] and ",0:00:00.00,0:00:02.50," in ev[0]  # end text skipped
    ev = events(captions.brand({"hook": "Hello"}, b, 1080, 1920, 4.0))
    assert len(ev) == 2 and ",0:00:02.50,0:00:04.00,Hook," in ev[1]  # starts after the hook ends


# --- session fixture -------------------------------------------------------
def ff(*a):
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", *a], check=True)


@pytest.fixture(scope="module")
def media(tmp_path_factory):
    d = tmp_path_factory.mktemp("media")
    ff("-f", "lavfi", "-i", "testsrc2=s=1920x1080:r=30:d=12", "-f", "lavfi", "-i", "sine=f=440:d=12",
       "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", str(d / "src.mp4"))
    ff("-f", "lavfi", "-i", "color=c=red@0.8:s=300x120,format=rgba", "-frames:v", "1", str(d / "logo.png"))
    return d


def session(tmp_path, media, clips, brand=None):
    words = []
    for i in range(24):  # a talks 0-6 and 9-12, b talks 6-9
        spk = "SPEAKER_01" if 6 <= i * 0.5 < 9 else "SPEAKER_00"
        words.append(Word(i * 0.5, i * 0.5 + 0.4, f"word{i}", spk))
    (tmp_path / "work").mkdir(exist_ok=True)
    save(words, tmp_path / "work" / "transcript.json")
    (tmp_path / "work" / "clips.json").write_text(json.dumps(clips))
    cfg = {"sources": {"wide": str(media / "src.mp4")},
           "speakers": {"host": {"source": "wide", "box": [100, 100, 700, 800]},
                        "guest": {"source": "wide", "box": [1100, 100, 700, 800]}},
           "speaker_map": {"SPEAKER_00": "host", "SPEAKER_01": "guest"},
           "work_dir": "work", "out_dir": "out"}
    if brand:
        cfg["brand"] = brand
    p = tmp_path / "s.yaml"
    p.write_text(yaml.safe_dump(cfg))
    return str(p)


def test_plan_keeps_edited_plan_and_rewrites_ass(tmp_path, media):
    cfg = session(tmp_path, media, [{"start": 0, "end": 12, "title": "t", "hook": "Big hook"}])
    cli.main(["plan", cfg])
    plans = tmp_path / "work" / "plans"
    plan = json.loads((plans / "clip01.json").read_text())
    assert plan["layout"] == "active_speaker" and plan["hook"] == "Big hook" and plan["shots"]
    plan["shots"] = [{"start": 0, "end": 12, "layout": "single", "speakers": ["guest"]}]
    (plans / "clip01.json").write_text(json.dumps(plan))
    (plans / "clip01.ass").write_text("stale")
    (plans / "clip01.brand.ass").write_text("stale")
    cli.main(["plan", cfg])
    assert json.loads((plans / "clip01.json").read_text())["shots"] == plan["shots"]
    assert "Dialogue" in (plans / "clip01.ass").read_text()
    assert "BIG HOOK" in (plans / "clip01.brand.ass").read_text()
    (plans / "clip01.ass").write_text("stale")
    cli.main(["captions", cfg])
    assert "Dialogue" in (plans / "clip01.ass").read_text()
    assert json.loads((plans / "clip01.json").read_text())["shots"] == plan["shots"]
    cli.main(["plan", cfg, "--force"])
    assert json.loads((plans / "clip01.json").read_text())["shots"] != plan["shots"]


def test_plan_applies_clip_layout(tmp_path, media):
    cfg = session(tmp_path, media, [{"start": 0, "end": 12, "title": "t", "layout": "wide"},
                                    {"start": 0, "end": 12, "title": "u", "layout": "bogus"}])
    cli.main(["plan", cfg])
    plans = tmp_path / "work" / "plans"
    assert json.loads((plans / "clip01.json").read_text())["shots"][0]["layout"] == "wide"
    assert json.loads((plans / "clip02.json").read_text())["layout"] == "active_speaker"


# --- real renders ----------------------------------------------------------
def probe_out(path):
    out = subprocess.run(["ffprobe", "-v", "error", "-show_entries",
                          "stream=codec_name,codec_type,width,height,avg_frame_rate", "-of", "json", str(path)],
                         check=True, capture_output=True, text=True).stdout
    return {s["codec_type"]: s for s in json.loads(out)["streams"]}


def frame(video, png, at=1):
    SCRATCH.mkdir(parents=True, exist_ok=True)
    ff("-ss", str(at), "-i", str(video), "-frames:v", "1", str(SCRATCH / png))


@needs_ffmpeg
@pytest.mark.parametrize("layout", ["active_speaker", "split", "wide"])
def test_render_layouts(tmp_path, media, layout):
    brand = {"logo": str(media / "logo.png"), "end_text": "Follow @tanktiff"}
    cfg = session(tmp_path, media, [{"start": 0, "end": 12, "title": "t", "hook": "Stop chasing PRs"}], brand)
    cli.main(["plan", cfg])
    cli.main(["render", cfg, "--layout", layout, "--preview"] if layout == "split"
             else ["render", cfg, "--layout", layout])
    out = tmp_path / "out" / f"clip01.{layout}{'_preview' if layout == 'split' else ''}.mp4"
    st = probe_out(out)
    v, a = st["video"], st["audio"]
    assert (v["width"], v["height"]) == ((540, 960) if layout == "split" else (1080, 1920))
    assert v["avg_frame_rate"] == "30/1" and v["codec_name"] == "h264" and a["codec_name"] == "aac"
    if layout in ("split", "wide"):
        frame(out, f"frame-{layout}.png")


@needs_ffmpeg
def test_render_default_and_missing_logo(tmp_path, media):
    cfg = session(tmp_path, media, [{"start": 0, "end": 6, "title": "t"}], {"logo": str(media / "nope.png")})
    cli.main(["plan", cfg])
    with pytest.raises(FileNotFoundError, match="nope.png"):
        cli.main(["render", cfg, "--preview"])


def test_hook_starts_below_top_logo():
    def margin(ass):
        return int(next(l for l in ass.splitlines() if l.startswith("Style: Hook")).split(",")[-2])
    b = Brand()
    assert margin(captions.brand({"hook": "x"}, b, 1080, 1920, 10.0)) == 300
    assert margin(captions.brand({"hook": "x"}, b, 1080, 1920, 10.0, logo_bottom=430)) == 470
    assert margin(captions.brand({"hook": "x"}, b, 1080, 1920, 10.0, logo_bottom=100)) == 300


@needs_ffmpeg
def test_logo_bottom(tmp_path, media):
    from podclip import config, render
    cfg = config.load(Path(session(tmp_path, media, [], brand={"logo": str(media / "logo.png")})))
    assert render.logo_bottom(cfg) == 250 + 104  # 300x120 logo at 260 wide, top band 250
    cfg.brand.logo_corner = "bl"
    assert render.logo_bottom(cfg) == 0
