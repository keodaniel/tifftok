"""`podclip episode` end to end on synthetic footage: levels -> tighten -> plan -> render -> summarize."""
import json
import subprocess

import yaml

from podclip import cli
from podclip.transcript import Word, save


def ff(*a):
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", *a], check=True)


def probe(path):
    out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=codec_type,codec_name,width,height,r_frame_rate"
                          ":format=duration", "-of", "json", str(path)], capture_output=True, text=True, check=True).stdout
    return json.loads(out)


def test_episode_cli(tmp_path, monkeypatch):
    # 20 s: a tone burst per word (0.35 s every 0.5 s), near-silent gaps, a 2.2 s pause at 5.9-8.1 s
    ff("-f", "lavfi", "-i", "testsrc2=s=1280x720:r=30:d=20",
       "-f", "lavfi", "-i", "sine=f=300:d=20,volume='if(between(t,5.9,8.1)+gte(mod(t,0.5),0.35),0,1)':eval=frame",
       "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", str(tmp_path / "src.mp4"))
    words = []
    t = 0.0
    while t < 19.5:
        if 5.9 < t < 8.1:
            t = 8.1
        spk = "SPEAKER_00" if t < 12 else "SPEAKER_01"
        words.append(Word(round(t, 2), round(t + 0.35, 2), "uh" if abs(t - 3.0) < 0.2 else "word.", spk))
        t += 0.5
    (tmp_path / "work").mkdir()
    save(words, tmp_path / "work" / "transcript.json")
    (tmp_path / "work" / "setup.json").write_text(json.dumps({
        "status": "confirmed", "voices": {"SPEAKER_00": "left", "SPEAKER_01": "right"},
        "hosts": {"left": {"box": [100, 100, 400, 500], "face": [200, 150, 150, 150]},
                  "right": {"box": [700, 100, 400, 500], "face": [900, 150, 150, 150]}}}))
    cfg = {"sources": {"wide": str(tmp_path / "src.mp4")},
           "speakers": {"left": {"source": "wide"}, "right": {"source": "wide"}},
           "work_dir": "work", "out_dir": "out", "selection": {"api_key_env": "NO_SUCH_KEY_FOR_TEST"}}
    s = tmp_path / "s.yaml"
    s.write_text(yaml.safe_dump(cfg))
    monkeypatch.delenv("NO_SUCH_KEY_FOR_TEST", raising=False)

    cli.main(["episode", str(s)])
    e = json.loads((tmp_path / "work" / "edit.json").read_text())
    assert e["duration"] < e["source_duration"] - 1.0  # the 2 s pause was shortened
    assert any(c["kind"] == "pause" for c in e["cuts"])
    info = probe(tmp_path / "out" / "episode.mp4")
    v = next(x for x in info["streams"] if x["codec_type"] == "video")
    assert (v["width"], v["height"], v["codec_name"], v["r_frame_rate"]) == (1920, 1080, "h264", "30/1")
    assert any(x["codec_type"] == "audio" and x["codec_name"] == "aac" for x in info["streams"])
    assert abs(float(info["format"]["duration"]) - e["duration"]) < 0.1
    meta = json.loads((tmp_path / "out" / "episode.json").read_text())
    assert meta["chapters"] and meta["chapters"][0]["at"] == 0 and "warning" in meta  # no key: fallback
    assert (tmp_path / "out" / "episode.srt").read_text().strip()

    # restoring a cut re-runs tighten and re-renders; a second run with nothing changed renders no chunk
    pause = next(c for c in e["cuts"] if c["kind"] == "pause")
    (tmp_path / "work" / "edit_overrides.json").write_text(json.dumps({"restored": [pause["id"]]}))
    cli.main(["episode", str(s)])
    e2 = json.loads((tmp_path / "work" / "edit.json").read_text())
    assert e2["duration"] > e["duration"] and any(c["restored"] for c in e2["cuts"])
    chunks = sorted(p.stat().st_mtime for p in (tmp_path / "work" / "episode").glob("chunk_*.mp4"))
    cli.main(["episode", str(s)])
    assert sorted(p.stat().st_mtime for p in (tmp_path / "work" / "episode").glob("chunk_*.mp4")) == chunks
