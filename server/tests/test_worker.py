import json
import subprocess
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

from tankclip import worker
from tankclip.worker import fake_clips, fake_transcript, session_config


def test_session_config_boxes_and_values():
    ep = {"id": "e1", "swap_speakers": 0}
    env = {"CLIP_COUNT": "2", "CLIP_MIN": "15", "CLIP_MAX": "45", "WHISPER_MODEL": "small"}
    c = session_config(ep, 1920, 1080, env)
    assert c["speakers"]["left"]["box"] == [96, 108, 768, 864]
    assert c["speakers"]["right"]["box"] == [1056, 108, 768, 864]
    assert c["speaker_map"] == {"SPEAKER_00": "left", "SPEAKER_01": "right"}
    assert c["selection"] == {"count": 2, "min_len": 15.0, "max_len": 45.0}
    assert c["transcription"] == {"model": "small", "min_speakers": 1, "max_speakers": 2}
    assert c["sources"] == {"wide": "source.mp4"} and c["audio_source"] == "wide"


def test_session_config_swap_and_custom_box(tmp_path):
    c = session_config({"swap_speakers": 1}, 1000, 500, {"BOX_LEFT": "0,0,0.5,1"})
    assert c["speaker_map"] == {"SPEAKER_00": "right", "SPEAKER_01": "left"}
    assert c["speakers"]["left"]["box"] == [0, 0, 500, 500]


def test_session_config_loads_in_podclip(tmp_path):
    import yaml
    from podclip import config
    p = tmp_path / "session.yaml"
    p.write_text(yaml.safe_dump(session_config({"swap_speakers": 0}, 1920, 1080, {})))
    cfg = config.load(p)
    assert cfg.speaker_of("SPEAKER_01") == "right"


def test_fake_transcript_alternates():
    w = fake_transcript(30)
    assert w[0].start == 0 and w[-1].end <= 30
    assert {x.speaker for x in w} == {"SPEAKER_00", "SPEAKER_01"}
    assert w[0].speaker != next(x for x in w if x.start >= 6).speaker
    assert w[11].text.endswith(".")


def test_fake_clips():
    cs = fake_clips(90, 3)
    assert [c["id"] for c in cs] == ["clip01", "clip02", "clip03"]
    assert all(c["end"] - c["start"] == 20 and 0 <= c["start"] and c["end"] <= 90 for c in cs)
    assert cs[0]["end"] <= cs[1]["start"]
    assert len(fake_clips(45, 3)) == 2
    short = fake_clips(12, 3)
    assert len(short) == 1 and short[0]["end"] == 12


class Stub:
    def __init__(self, source: bytes):
        self.episode = {"id": "ep1", "title": "T", "size_bytes": len(source), "swap_speakers": 0}
        self.queue = [{"episode": self.episode}]
        self.source = source
        self.events = []
        self.clips = {}
        self.auth = set()
        stub = self

        class H(BaseHTTPRequestHandler):
            def log_message(self, *a): pass

            def reply(self, code, body=b"", ctype="application/json"):
                self.send_response(code)
                self.send_header("Content-Type", ctype)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def body(self):
                return self.rfile.read(int(self.headers.get("Content-Length", 0)))

            def route(self):
                stub.auth.add(self.headers.get("Authorization"))
                path = self.path
                if path == "/api/worker/claim":
                    return self.reply(200, json.dumps(stub.queue.pop(0)).encode()) if stub.queue else self.reply(204)
                parts = path.split("/")  # '', api, worker, episodes, id, what[, key]
                if parts[3] == "clips":  # /api/worker/clips/<id>/rendered|fail
                    data = self.body()
                    stub.events.append((f"clip_{parts[5]}", json.loads(data) if data else {}))
                    stub.events[-1][1]["_id"] = parts[4]
                    return self.reply(200, b'{"ok":true}')
                what = parts[5]
                if what == "source":
                    return self.reply(200, stub.source, "video/mp4")
                data = self.body()
                if what == "clips":
                    stub.clips[parts[6]] = data
                    return self.reply(200, b'{"video_key":"x"}')
                stub.events.append((what, json.loads(data)))
                self.reply(200, b'{"ok":true}')

            do_GET = do_POST = do_PUT = route

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.url = f"http://127.0.0.1:{self.httpd.server_port}"
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def stages(self):
        return [b["stage"] for w, b in self.events if w == "stage"]


@pytest.fixture
def stub_env(tmp_path, monkeypatch):
    monkeypatch.setenv("NO_PROXY", "127.0.0.1")
    monkeypatch.setenv("no_proxy", "127.0.0.1")
    src = tmp_path / "gen.mp4"
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30",
                    "-f", "lavfi", "-i", "sine=frequency=440", "-t", "30", "-c:v", "libx264",
                    "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", str(src)], check=True)
    stub = Stub(src.read_bytes())
    env = {"API_URL": stub.url, "WORKER_TOKEN": "tok", "DATA_DIR": str(tmp_path / "data"),
           "FAKE_PIPELINE": "1", "CLIP_COUNT": "1"}
    yield stub, env
    stub.httpd.shutdown()


def test_job_flow(stub_env, tmp_path):
    stub, env = stub_env
    assert worker.run_once(env) is True
    assert stub.stages() == ["downloading", "checking", "transcribing", "selecting", "rendering", "uploading"]
    assert list(stub.clips) == ["clip01"]
    out = tmp_path / "up.mp4"
    out.write_bytes(stub.clips["clip01"])
    res = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                          "stream=width,height", "-of", "csv=p=0", str(out)], capture_output=True, text=True, check=True)
    assert res.stdout.strip() == "1080,1920"
    done = [b for w, b in stub.events if w == "done"]
    assert len(done) == 1 and done[0]["clips"][0]["key"] == "clip01"
    c0 = done[0]["clips"][0]
    assert c0["caption"] == "Test caption 1. #test" and c0["category"] == "coaching"
    assert c0["score"] == 90 and c0["layout"] == "active_speaker" and c0["reason"]
    assert c0["subtitle_overrides"] == {}
    assert not [1 for w, _ in stub.events if w == "fail"]
    names = [w for w, _ in stub.events]
    assert names.index("transcript") < names.index("done")
    tr = next(b for w, b in stub.events if w == "transcript")["words"]
    assert tr and len(tr[0]) == 4 and tr[0][0] == 0 and tr[0][2] == "word0" and tr[0][3] == "SPEAKER_00"
    assert stub.auth == {"Bearer tok"}
    assert worker.run_once(env) is False


def test_check_failure_reports_fail(stub_env, monkeypatch):
    stub, env = stub_env
    monkeypatch.setattr(worker, "problems", lambda info, max_seconds=None: ["This video uses HEVC. Most Compatible"])
    assert worker.run_once(env) is True
    fails = [b for w, b in stub.events if w == "fail"]
    assert len(fails) == 1 and "Most Compatible" in fails[0]["error"]
    assert stub.stages() == ["downloading", "checking"]
    assert not stub.clips and not [1 for w, _ in stub.events if w == "done"]


def test_fake_clips_cycle_layouts_and_fields():
    cs = fake_clips(120, 4)
    assert [c["layout"] for c in cs] == ["active_speaker", "split", "wide", "active_speaker"]
    assert all(c["caption"] and c["reason"] and 0 <= c["score"] <= 100 and c["category"] for c in cs)


def test_brand_config():
    assert worker.brand_config({}) == {"hook_title": True}
    b = worker.brand_config({"BRAND_LOGO": "/brand/logo.png", "BRAND_LOGO_CORNER": "bl", "BRAND_HOOK": "0",
                             "BRAND_END_TEXT": "Follow"})
    assert b == {"logo": "/brand/logo.png", "logo_corner": "bl", "hook_title": False, "end_text": "Follow"}
    assert session_config({}, 1920, 1080, {"BRAND_HOOK": "1"})["brand"] == {"hook_title": True}


def clip_job(stub, **over):
    clip = {"id": "c-db-id", "episode_id": "ep1", "key": "clip01", "start": 8.0, "end": 20.0,
            "layout": "wide", "hook": "New hook", "subtitle_overrides": {"17": "", "18": "fixed"},
            "episode": stub.episode}
    clip.update(over)
    stub.queue.append({"clip": clip})


def duration(path):
    r = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(path)],
                       capture_output=True, text=True, check=True)
    return float(r.stdout)


def test_clip_job_rerenders(stub_env, tmp_path):
    stub, env = stub_env
    assert worker.run_once(env) is True  # episode first, so source + transcript exist
    stub.events.clear()
    stub.clips.clear()
    clip_job(stub)
    assert worker.run_once(env) is True
    assert [w for w, _ in stub.events] == ["clip_rendered"]
    assert stub.events[0][1]["_id"] == "c-db-id"
    out = tmp_path / "new.mp4"
    out.write_bytes(stub.clips["clip01"])
    assert abs(duration(out) - 12.0) < 0.2
    d = tmp_path / "data" / "ep1"
    entry = json.loads((d / "work" / "clips.json").read_text())[0]
    assert (entry["start"], entry["end"], entry["layout"], entry["hook"]) == (8.0, 20.0, "wide", "New hook")
    assert entry["subtitle_overrides"] == {"17": "", "18": "fixed"}
    assert entry["caption"] == "Test caption 1. #test"  # other fields kept
    assert "FIXED" in (d / "work" / "plans" / "clip01.ass").read_text()
    assert worker.run_once(env) is False


def test_clip_job_transcript_missing_fails(stub_env, tmp_path):
    stub, env = stub_env
    clip_job(stub)
    stub.queue.reverse()  # only the clip job claim matters; drop the episode
    stub.queue[:] = [q for q in stub.queue if "clip" in q]
    assert worker.run_once(env) is True
    fails = [b for w, b in stub.events if w == "clip_fail"]
    assert len(fails) == 1 and fails[0]["_id"] == "c-db-id"
    assert "Transcript missing: re-run the episode" in fails[0]["error"]
    assert not stub.clips and not [1 for w, _ in stub.events if w == "clip_rendered"]
