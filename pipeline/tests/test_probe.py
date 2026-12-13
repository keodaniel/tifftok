import shutil
import subprocess

import pytest

from podclip.probe import MAX_SECONDS, frame_size, probe, problems, warnings


def info(**kw):
    v = {"codec": "h264", "width": 1920, "height": 1080, "pix_fmt": "yuv420p",
         "color_transfer": "bt709", "bits": 0, "rotation": 0, "r_frame_rate": 30.0, "avg_frame_rate": 30.0}
    v.update(kw.pop("video", {}))
    d = {"duration": 120.0, "video": v, "audio": {"codec": "aac"}}
    d.update(kw)
    return d


def test_clean():
    assert problems(info()) == []


def test_hevc():
    p = problems(info(video={"codec": "hevc"}))
    assert len(p) == 1 and "Most Compatible" in p[0] and "HEVC" in p[0]


def test_hdr():
    p = problems(info(video={"color_transfer": "arib-std-b67"}))
    assert len(p) == 1 and "HDR Video" in p[0]
    assert problems(info(video={"color_transfer": "smpte2084"}))


def test_10bit():
    p = problems(info(video={"pix_fmt": "yuv420p10le"}))
    assert len(p) == 1 and "Most Compatible" in p[0] and "HDR Video" in p[0]
    assert problems(info(video={"bits": 10}))


def test_no_audio():
    assert "no sound" in problems(info(audio=None))[0]


def test_no_video():
    assert "no video" in problems({"duration": 5, "video": None, "audio": None})[0]


def test_too_long():
    p = problems(info(duration=MAX_SECONDS + 1))
    assert len(p) == 1 and "10 minutes" in p[0]
    assert problems(info(duration=601), max_seconds=900) == []


def test_vfr_warns_not_fails():
    i = info(video={"r_frame_rate": 30.0, "avg_frame_rate": 29.1})
    assert problems(i) == []
    w = warnings(i)
    assert len(w) == 1 and "variable frame rate" in w[0] and "30 fps" in w[0]
    assert warnings(info()) == []
    assert warnings(info(video={"r_frame_rate": 30000 / 1001, "avg_frame_rate": 29.97})) == []
    assert warnings(info(video={"r_frame_rate": 0.0, "avg_frame_rate": 0.0})) == []  # unknown


def test_frame_size_rotation():
    assert frame_size(info(video={"rotation": -90, "width": 1920, "height": 1080})) == (1080, 1920)
    assert frame_size(info()) == (1920, 1080)


needs_ffmpeg = pytest.mark.skipif(not shutil.which("ffmpeg"), reason="ffmpeg missing")


@needs_ffmpeg
def test_real_h264(tmp_path):
    p = tmp_path / "a.mp4"
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30",
                    "-f", "lavfi", "-i", "sine=frequency=440", "-t", "3", "-c:v", "libx264",
                    "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", str(p)], check=True)
    i = probe(p)
    assert i["video"]["codec"] == "h264" and (i["video"]["width"], i["video"]["height"]) == (640, 360)
    assert 2.5 < i["duration"] < 3.5
    assert problems(i) == [] and warnings(i) == []
    assert i["video"]["r_frame_rate"] == 30.0


@needs_ffmpeg
def test_real_vfr(tmp_path):
    """First second at 30 fps, then 15 fps: r_frame_rate 30, average about 20."""
    p = tmp_path / "vfr.mp4"
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=30",
                    "-f", "lavfi", "-i", "sine=frequency=440", "-t", "3",
                    "-vf", "setpts='if(lt(N,30),N,30+(N-30)*2)/(30*TB)'", "-fps_mode", "vfr",
                    "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", str(p)], check=True)
    i = probe(p)
    assert problems(i) == []
    assert any("variable frame rate" in m for m in warnings(i))


@needs_ffmpeg
def test_real_10bit(tmp_path):
    enc = subprocess.run(["ffmpeg", "-hide_banner", "-encoders"], capture_output=True, text=True).stdout
    if "libx265" not in enc:
        pytest.skip("libx265 missing")
    p = tmp_path / "b.mp4"
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=30",
                    "-f", "lavfi", "-i", "sine=frequency=440", "-t", "2", "-c:v", "libx265",
                    "-pix_fmt", "yuv420p10le", "-c:a", "aac", "-shortest", str(p)], check=True)
    pr = problems(probe(p))
    assert any("Most Compatible" in m for m in pr)
