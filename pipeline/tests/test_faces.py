"""Speaker setup: host anchors and boxes, voice matching, setup.json, previews, detector smoke test."""
import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest
import yaml

from podclip import cli, config, faces

needs_ffmpeg = pytest.mark.skipif(not shutil.which("ffmpeg"), reason="ffmpeg not installed")
W = 1920


def face(cx, y=300, w=200, h=250):
    return [cx - w // 2, y, w, h]


# --- host_anchors ------------------------------------------------------------------
def test_anchors_two_clusters():
    frames = [[face(500 + i), face(1400 - i)] for i in range(20)]
    a = faces.host_anchors(frames, W)
    assert abs(a["left"] - 510) < 15 and abs(a["right"] - 1390) < 15


def test_anchors_one_cluster_is_none():
    assert faces.host_anchors([[face(900 + i)] for i in range(20)], W) is None
    assert faces.host_anchors([], W) is None
    assert faces.host_anchors([[], []], W) is None


def test_anchors_too_close_is_none():
    assert faces.host_anchors([[face(800), face(1000)] for _ in range(20)], W) is None  # 200 px < 0.2 * W


def test_anchors_ignore_noise():
    frames = [[face(500), face(1400)] for _ in range(20)]
    frames[3].append(face(1000))
    frames[11].append(face(150))
    a = faces.host_anchors(frames, W)
    assert abs(a["left"] - 500) < 5 and abs(a["right"] - 1400) < 5
    # a single stray detection is not a second host
    assert faces.host_anchors([[face(500)] for _ in range(20)] + [[face(1400)]], W) is None


def test_host_faces_seen():
    frames = [[face(500), face(1400)] for _ in range(6)] + [[face(500)] for _ in range(4)]
    f = faces.host_faces({"left": 500, "right": 1400}, frames, W)
    assert f["left"]["seen"] == 1.0 and f["right"]["seen"] == 0.6
    assert f["left"]["face"] == face(500)


# --- host_boxes --------------------------------------------------------------------
def test_boxes_nine_sixteen_and_clamped():
    frame = (3840, 2160)
    fc = {"left": [100, 600, 320, 380], "right": [3600, 640, 300, 360]}  # near the edges
    b = faces.host_boxes({"left": 260, "right": 3750}, fc, frame)
    for side, (x, y, w, h) in b.items():
        assert x >= 0 and y >= 0 and x + w <= frame[0] and y + h <= frame[1]
        assert abs(w / h - 9 / 16) < 0.01 and h <= 0.8 * frame[1] and h >= 0.5 * frame[1]
        assert x % 2 == y % 2 == w % 2 == h % 2 == 0
    assert b["left"][0] == 0 and b["right"][0] + b["right"][2] <= 3840


def test_boxes_centred_on_anchor_with_headroom():
    b = faces.host_boxes({"left": 900, "right": 2900}, {"left": [800, 700, 200, 250], "right": None}, (3840, 2160))
    x, y, w, h = b["left"]
    assert abs(x + w / 2 - 900) <= 2 and y < 700  # headroom above the face
    assert b["right"][3] == int(0.8 * 2160) // 2 * 2  # no face: default height


# --- match_voices ------------------------------------------------------------------
def mouth_for(turns, hot, cold=0.1, fps=5):
    """Mouth samples: in each turn the seat in `hot[label]` moves a lot, the other little."""
    out = []
    for s, e, label in turns:
        for i in range(int((e - s) * fps)):
            m = {"t": s + i / fps, "left": cold, "right": cold}
            m[hot[label]] = 1.0
            out.append(m)
    return out


TURNS = [(0, 10, "A"), (10, 18, "B"), (18, 30, "A"), (30, 36, "B")]


def test_match_voices_right_answer():
    v, c = faces.match_voices(TURNS, mouth_for(TURNS, {"A": "left", "B": "right"}))
    assert v == {"A": "left", "B": "right"} and c > 0.9


def test_match_voices_swapped_labels():
    v, c = faces.match_voices(TURNS, mouth_for(TURNS, {"A": "right", "B": "left"}))
    assert v == {"A": "right", "B": "left"} and c > 0.9


def test_match_voices_uses_loudness():
    # mouth noise during quiet seconds must not outvote the real speaker
    turns = [(0, 10, "A"), (10, 20, "B")]
    mouth = mouth_for(turns, {"A": "left", "B": "right"})
    for m in mouth:
        if m["t"] % 10 >= 5:  # second half of each turn: the other mouth jitters wildly while audio is silent
            m["left" if m["t"] >= 10 else "right"] = 5.0
    loud = [1.0 if (i / faces.RATE) % 10 < 5 else 0.0 for i in range(100)]
    v, _ = faces.match_voices(turns, mouth, loud)
    assert v == {"A": "left", "B": "right"}


def test_match_voices_equal_mouths_low_confidence():
    mouth = [{"t": i / 5, "left": 0.5, "right": 0.5} for i in range(200)]
    v, c = faces.match_voices(TURNS, mouth)
    assert c < 0.1 and set(v.values()) == {"left", "right"}


def test_match_voices_empty():
    assert faces.match_voices([], []) == ({}, 0.0)


# --- same_setup --------------------------------------------------------------------
def setup_of(l, r, frame=(3840, 2160)):
    return {"frame": list(frame), "hosts": {"left": {"box": l}, "right": {"box": r}}}


def test_same_setup():
    a = setup_of([192, 216, 1536, 1728], [2112, 216, 1536, 1728])
    assert faces.same_setup(a, setup_of([192 + 150, 216, 1536, 1728], [2112, 216 - 100, 1536, 1728]))
    assert not faces.same_setup(a, setup_of([192 + 300, 216, 1536, 1728], [2112, 216, 1536, 1728]))  # > 5% of 3840
    assert not faces.same_setup(a, setup_of([192, 216, 1536, 1728], [2112, 216, 1536, 1728], (1920, 1080)))
    assert faces.same_setup(a, a) and not faces.same_setup(a, {})


# --- renders and config on synthetic footage ------------------------------------------------
def ff(*a):
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", *a], check=True)


@pytest.fixture(scope="module")
def media(tmp_path_factory):
    d = tmp_path_factory.mktemp("media")
    ff("-f", "lavfi", "-i", "testsrc2=s=1920x1080:r=30:d=10", "-f", "lavfi", "-i", "sine=f=440:d=10",
       "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", str(d / "src.mp4"))
    ff("-f", "lavfi", "-i", "color=c=red@0.8:s=300x120,format=rgba", "-frames:v", "1", str(d / "logo.png"))
    return d


def session(tmp_path, media, names=("left", "right"), logo=True):
    cfg = {"sources": {"wide": str(media / "src.mp4")},
           "speakers": {names[0]: {"source": "wide", "box": [100, 100, 600, 900]},
                        names[1]: {"source": "wide", "box": [1200, 100, 600, 900]}},
           "speaker_map": {"SPEAKER_00": names[0], "SPEAKER_01": names[1]},
           "work_dir": "work", "out_dir": "out"}
    if logo:
        cfg["brand"] = {"logo": str(media / "logo.png")}
    p = tmp_path / "s.yaml"
    p.write_text(yaml.safe_dump(cfg, sort_keys=False))
    return str(p)


def jpeg_size(p):
    out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=width,height,codec_name",
                          "-of", "csv=p=0", str(p)], check=True, capture_output=True, text=True).stdout
    codec, w, h = out.strip().split(",")
    return codec, int(w), int(h)


@needs_ffmpeg
def test_preview_one_jpeg_per_layout(tmp_path, media):
    cfg = session(tmp_path, media)
    cli.main(["preview", cfg, "--at", "4"])
    d = tmp_path / "work" / "previews"
    for name in ("active_left", "active_right", "split", "wide"):
        assert jpeg_size(d / f"{name}.jpg") == ("mjpeg", 1080, 1920)
    assert jpeg_size(d / "land_wide.jpg") == ("mjpeg", 1920, 1080)


@needs_ffmpeg
def test_preview_uses_setup_boxes_and_records_paths(tmp_path, media):
    cfg = session(tmp_path, media, names=("host", "guest"), logo=False)  # other names: first/second seat
    (tmp_path / "work").mkdir()
    setup = {"frame": [1920, 1080], "status": "proposed", "voices": {}, "previews": {},
             "hosts": {"left": {"box": [10, 10, 500, 800]}, "right": {"box": [1300, 10, 500, 800]}}}
    (tmp_path / "work" / "setup.json").write_text(json.dumps(setup))
    cli.main(["preview", cfg])  # default time: the middle
    got = json.loads((tmp_path / "work" / "setup.json").read_text())
    assert got["previews"]["split"] == "previews/split.jpg"
    assert set(got["previews"]) == {"active_left", "active_right", "split", "wide", "land_wide"}
    assert all((tmp_path / "work" / p).is_file() for p in got["previews"].values())


def test_setup_json_applies_only_when_confirmed(tmp_path, media):
    path = session(tmp_path, media)
    (tmp_path / "work").mkdir()
    setup = {"hosts": {"left": {"box": [1, 2, 300, 400]}, "right": {"box": [5, 6, 700, 800]}},
             "voices": {"SPEAKER_00": "right", "SPEAKER_01": "left"}, "status": "proposed"}
    sp = tmp_path / "work" / "setup.json"
    sp.write_text(json.dumps(setup))
    cfg = config.load(path)
    assert cfg.speakers["left"].box == [100, 100, 600, 900] and cfg.speaker_map["SPEAKER_00"] == "left"
    sp.write_text(json.dumps({**setup, "status": "confirmed"}))
    cfg = config.load(path)
    assert cfg.speakers["left"].box == [1, 2, 300, 400] and cfg.speakers["right"].box == [5, 6, 700, 800]
    assert cfg.speaker_map == {"SPEAKER_00": "right", "SPEAKER_01": "left"}
    assert cfg.speaker_of("SPEAKER_00") == "right"


def test_setup_json_maps_to_first_and_second_speaker(tmp_path, media):
    path = session(tmp_path, media, names=("host", "guest"))
    (tmp_path / "work").mkdir()
    (tmp_path / "work" / "setup.json").write_text(json.dumps({
        "status": "confirmed", "voices": {"SPEAKER_00": "right", "SPEAKER_01": "left"},
        "hosts": {"left": {"box": [1, 2, 3, 4]}, "right": {"box": [5, 6, 7, 8]}}}))
    cfg = config.load(path)
    assert cfg.speakers["host"].box == [1, 2, 3, 4] and cfg.speakers["guest"].box == [5, 6, 7, 8]
    assert cfg.speaker_map == {"SPEAKER_00": "guest", "SPEAKER_01": "host"}


def test_setup_json_without_voices_keeps_speaker_map(tmp_path, media):
    path = session(tmp_path, media)
    (tmp_path / "work").mkdir()
    (tmp_path / "work" / "setup.json").write_text(json.dumps({
        "status": "confirmed", "voices": {}, "hosts": {"left": {"box": [1, 2, 3, 4]}}}))
    cfg = config.load(path)
    assert cfg.speaker_map == {"SPEAKER_00": "left", "SPEAKER_01": "right"}
    assert cfg.speakers["right"].box == [1200, 100, 600, 900]


@needs_ffmpeg
def test_setup_command_on_synthetic_footage(tmp_path, media):
    pytest.importorskip("cv2")
    pytest.importorskip("numpy")
    cfg = session(tmp_path, media, logo=False)
    try:
        cli.main(["setup", cfg, "--samples", "6"])
        code = 0
    except SystemExit as e:
        code = e.code
    got = json.loads((tmp_path / "work" / "setup.json").read_text())
    assert code == (0 if got["found"] else 2)  # no faces in testsrc2: the fallback path
    assert got["status"] == "proposed" and got["source"] == "auto" and got["voices"] == {}
    assert got["voice_confidence"] is None and got["frame"] == [1920, 1080]
    if not got["found"]:
        assert got["hosts"]["left"]["box"] == [100, 100, 600, 900]  # the configured box
    assert (tmp_path / "work" / got["previews"]["wide"]).is_file()


# --- detector smoke test (real photo) ---------------------------------------------
def test_yunet_finds_faces_in_photo():
    cv2 = pytest.importorskip("cv2")
    model = faces.model_path()
    photo = os.environ.get("PODCLIP_FACE_PHOTO")
    if not (model and photo and Path(photo).is_file()):
        pytest.skip("needs the YuNet model and PODCLIP_FACE_PHOTO (a photo with faces)")
    found = faces.detect(cv2.imread(photo))
    assert found and all(len(f) == 4 for f in found)


def test_still_without_output_is_an_error(tmp_path, monkeypatch):
    """ffmpeg can exit 0 without writing the image (no frame reached the output): that must fail loudly,
    not leave setup.json pointing at a missing preview."""
    from podclip import render

    class Done:
        returncode, stderr = 0, "Output file is empty, nothing was encoded\n"

    monkeypatch.setattr(render.subprocess, "run", lambda *a, **k: Done())
    with pytest.raises(RuntimeError, match="wrote no wide.jpg"):
        render._run_still(["ffmpeg", "-loglevel", "error", "x"], tmp_path / "wide.jpg")
