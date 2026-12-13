import subprocess

from podclip import render


def make(path, secs):
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", f"testsrc2=size=1080x1920:rate=30:duration={secs}",
                    "-c:v", "libx264", "-pix_fmt", "yuv420p", str(path)], check=True)


def dims(path):
    r = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=codec_name,width,height", "-of", "csv=p=0",
                        str(path)], capture_output=True, text=True, check=True)
    return r.stdout.strip()


def test_poster_long_clip(tmp_path):
    make(tmp_path / "c.mp4", 4)
    out = render.poster(tmp_path / "c.mp4", tmp_path / "o" / "c.jpg")
    assert out.read_bytes()[:3] == b"\xff\xd8\xff"
    assert dims(out) == "mjpeg,540,960"


def test_poster_short_clip_uses_middle(tmp_path, monkeypatch):
    make(tmp_path / "s.mp4", 1.2)
    seen = []
    real = render._run_still
    monkeypatch.setattr(render, "_run_still", lambda cmd, out: (seen.append(cmd), real(cmd, out))[1])
    out = render.poster(tmp_path / "s.mp4", tmp_path / "s.jpg")
    assert dims(out) == "mjpeg,540,960"
    assert float(seen[0][seen[0].index("-ss") + 1]) < 1.0  # the middle (~0.6 s), not 1.0 s
    render.poster(tmp_path / "s.mp4", tmp_path / "s2.jpg", at=0.2)
    assert seen[1][seen[1].index("-ss") + 1] == "0.200"
