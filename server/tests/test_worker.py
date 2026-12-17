import json
import subprocess
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

from clipworker import worker
from podclip import transcript
from clipworker.worker import fake_clips, fake_edit, fake_transcript, session_config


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
        self.posters = {}
        self.uploads = []
        self.poster_ctype = None
        self.poster_fail = False
        self.auth = set()
        self.setup = {"status": "none", "source": None, "setup": None, "swap_speakers": 0}
        self.setup_files = {}
        self.edit_parts = {}
        self.edit_srt = b""
        self.edit_audio = b""
        self.mouth = None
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
                if what == "edit":  # /api/worker/episodes/<id>/edit/<stage|fail|upload|srt|done>[/<n>|/complete]
                    data = self.body()
                    sub = parts[6].split("?")[0]
                    if sub == "upload" and len(parts) == 7:
                        stub.events.append(("edit_upload_start", {}))
                        return self.reply(200, b'{"uploadId":"U1"}')
                    if sub == "upload" and parts[7].split("?")[0] != "complete":
                        n = int(parts[7].split("?")[0])
                        stub.edit_parts[n] = data
                        stub.events.append(("edit_part", {"n": n, "query": self.path.split("?")[1], "size": len(data)}))
                        return self.reply(200, json.dumps({"etag": f"etag{n}"}).encode())
                    if sub == "audio":
                        stub.edit_audio = data
                        stub.events.append(("edit_audio", {"ctype": self.headers.get("Content-Type")}))
                        return self.reply(200, b'{"ok":true}')
                    if sub == "srt":
                        stub.edit_srt = data
                        stub.events.append(("edit_srt", {}))
                        return self.reply(200, b'{"ok":true}')
                    stub.events.append((f"edit_{parts[7] if sub == 'upload' else sub}", json.loads(data)))
                    return self.reply(200, b'{"ok":true}')
                if what == "setup":
                    if len(parts) > 7 and parts[6] == "files":
                        stub.setup_files[parts[7]] = self.body()
                        stub.events.append(("setup_file", {"name": parts[7]}))
                        return self.reply(200, b'{"ok":true}')
                    if self.command == "GET":
                        return self.reply(200, json.dumps(stub.setup).encode())
                    b = json.loads(self.body())
                    status = b["status"]
                    if stub.setup["status"] == "confirmed" and status == "proposed":
                        status = "confirmed"
                    stub.setup.update(status=status, source=b["source"], setup=b["setup"])
                    stub.events.append(("setup", b))
                    return self.reply(200, b'{"ok":true}')
                if what == "wait_setup":
                    stub.events.append(("wait_setup", {}))
                    status = "queued" if stub.setup["status"] == "confirmed" else "waiting_setup"
                    return self.reply(200, json.dumps({"ok": True, "status": status}).encode())
                if what == "reprocessed":
                    stub.events.append(("reprocessed", {}))
                    return self.reply(200, b'{"ok":true}')
                if what == "source":
                    return self.reply(200, stub.source, "audio/mp4" if stub.episode.get("source_kind") == "audio" else "video/mp4")
                if what == "mouth":
                    if stub.mouth is None:
                        return self.reply(404, b'{"error":"none"}')
                    return self.reply(200, json.dumps(stub.mouth).encode())
                data = self.body()
                if what == "clips" and len(parts) > 7 and parts[7] == "poster":
                    stub.uploads.append("poster")
                    stub.poster_ctype = self.headers.get("Content-Type")
                    if stub.poster_fail:
                        return self.reply(500, b'{"error":"boom"}')
                    stub.posters[parts[6]] = data
                    return self.reply(200, b'{"ok":true}')
                if what == "clips":
                    stub.uploads.append("video")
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

    def confirm(self, **ep_over):
        """Tiff confirms: setup status flips and the API queues the episode again."""
        self.setup["status"] = "confirmed"
        self.setup["source"] = "user"
        self.episode.update(setup_status="confirmed", **ep_over)
        self.queue.append({"episode": self.episode})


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
           "FAKE_PIPELINE": "1", "CLIP_COUNT": "1", "SCRIPT_REVIEW": "0"}
    yield stub, env
    stub.httpd.shutdown()


def auto_confirm(stub):
    """The last confirmed episode framed the same hosts: this episode's setup confirms itself."""
    stub.episode["last_setup"] = worker.fake_setup(640, 360, {})


def test_job_flow(stub_env, tmp_path):
    stub, env = stub_env
    auto_confirm(stub)
    assert worker.run_once(env) is True
    assert stub.stages() == ["downloading", "checking", "setup", "transcribing", "voices", "selecting",
                             "rendering", "uploading"]
    assert list(stub.clips) == ["clip01"]
    out = tmp_path / "up.mp4"
    out.write_bytes(stub.clips["clip01"])
    res = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                          "stream=width,height", "-of", "csv=p=0", str(out)], capture_output=True, text=True, check=True)
    assert res.stdout.strip() == "1080,1920"
    done = [b for w, b in stub.events if w == "done"]
    assert len(done) == 1 and done[0]["clips"][0]["key"] == "clip01"
    c0 = done[0]["clips"][0]
    assert c0["caption"] == "Test caption 1. #test" and c0["category"] == "advice"
    assert c0["score"] == 90 and c0["layout"] == "active_speaker" and c0["reason"]
    assert c0["subtitle_overrides"] == {}
    assert len(c0["skip"]) == 1 and c0["cold_open"] is None  # fake clip 1 carries a skip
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


def test_brand_no_logo_by_default():
    assert "logo" not in worker.brand_config({})
    assert "logo" not in worker.brand_config({"BRAND_LOGO": ""})
    assert "logo" not in worker.brand_config({"BRAND_LOGO": "none"})
    assert worker.brand_config({"BRAND_LOGO": "/brand/logo.png"})["logo"] == "/brand/logo.png"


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
    auto_confirm(stub)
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


def test_clip_job_applies_skip_and_cold_open(stub_env, tmp_path):
    stub, env = stub_env
    auto_confirm(stub)
    assert worker.run_once(env) is True
    stub.events.clear()
    co = {"start": 14.0, "end": 16.0, "mode": "repeat"}
    clip_job(stub, skip=[[10.0, 12.0]], cold_open=co)
    assert worker.run_once(env) is True
    assert [w for w, _ in stub.events] == ["clip_rendered"]
    d = tmp_path / "data" / "ep1"
    entry = json.loads((d / "work" / "clips.json").read_text())[0]
    assert entry["skip"] == [[10.0, 12.0]] and entry["cold_open"] == co
    clip_job(stub)  # absent fields reset to none
    assert worker.run_once(env) is True
    entry = json.loads((d / "work" / "clips.json").read_text())[0]
    assert entry["skip"] == [] and entry["cold_open"] is None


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


# --- speaker setup flow -------------------------------------------------------

def test_pure_setup_helpers():
    a = worker.fake_setup(1920, 1080, {})
    b = json.loads(json.dumps(a))
    assert worker.decide_setup_status(a, b) == ("confirmed", "previous")
    assert worker.decide_setup_status(a, None) == ("proposed", "auto")
    b["hosts"]["left"]["box"][0] += 500  # moved far more than 5% of the width
    assert worker.decide_setup_status(a, b) == ("proposed", "auto")
    assert worker.decide_setup_status({**a, "found": False}, a) == ("needs_review", "auto")
    assert worker.voices_status(0.9, "proposed", 0.6) == "proposed"
    assert worker.voices_status(0.9, "confirmed", 0.6) == "confirmed"
    assert worker.voices_status(0.5, "confirmed", 0.6) == "needs_review"
    assert worker.voices_status(None, "proposed", 0.6) == "needs_review"
    assert worker.swap_voices({"SPEAKER_00": "left", "SPEAKER_01": "right"}) == {"SPEAKER_00": "right", "SPEAKER_01": "left"}
    assert worker.swap_voices(None) == {}
    reply = {"status": "confirmed", "source": "user", "swap_speakers": 1,
             "setup": {"voices": {"SPEAKER_00": "left"}, "status": "proposed", "source": "auto"}}
    c = worker.confirmed_setup(reply)
    assert c["voices"] == {"SPEAKER_00": "right"} and c["status"] == "confirmed" and c["source"] == "user"
    assert reply["setup"]["voices"] == {"SPEAKER_00": "left"}  # input untouched
    assert worker.setup_files({"previews": {"a": "previews/Active_Left.jpg"},
                               "samples": {"SPEAKER_00": "previews/voice_SPEAKER_00.m4a"}}) == {
        "active_left.jpg": "previews/Active_Left.jpg", "voice_speaker_00.m4a": "previews/voice_SPEAKER_00.m4a"}


def test_first_run_waits_for_setup_then_finishes(stub_env, tmp_path):
    stub, env = stub_env
    assert worker.run_once(env) is True
    assert stub.stages()[-1] == "waiting_setup"
    names = [w for w, _ in stub.events]
    assert names.count("wait_setup") == 1 and "done" not in names and "fail" not in names
    assert stub.setup["status"] == "proposed" and stub.setup["source"] == "auto"
    assert "active_left.jpg" in stub.setup_files and stub.setup_files["wide.jpg"][:2] == b"\xff\xd8"
    assert stub.setup["setup"]["voices"] == {"SPEAKER_00": "left", "SPEAKER_01": "right"}
    assert not stub.clips
    tr = tmp_path / "data" / "ep1" / "work" / "transcript.json"
    mtime = tr.stat().st_mtime_ns

    stub.confirm()
    stub.events.clear()
    assert worker.run_once(env) is True
    names = [w for w, _ in stub.events]
    assert "done" in names and "wait_setup" not in names and "setup" not in names  # nothing uploaded twice
    assert tr.stat().st_mtime_ns == mtime
    assert "transcribing" in stub.stages() and "voices" not in stub.stages()
    assert list(stub.clips) == ["clip01"]
    saved = json.loads((tmp_path / "data" / "ep1" / "work" / "setup.json").read_text())
    assert saved["status"] == "confirmed" and saved["voices"] == {"SPEAKER_00": "left", "SPEAKER_01": "right"}


def test_auto_confirm_goes_straight_through(stub_env):
    stub, env = stub_env
    auto_confirm(stub)
    assert worker.run_once(env) is True
    names = [w for w, _ in stub.events]
    assert "done" in names and "wait_setup" not in names
    first_put = next(b for w, b in stub.events if w == "setup")
    assert first_put["status"] == "confirmed" and first_put["source"] == "previous"
    assert stub.setup["status"] == "confirmed"


def test_low_voice_confidence_needs_review(stub_env):
    stub, env = stub_env
    env["FAKE_VOICE_CONFIDENCE"] = "0.4"
    assert worker.run_once(env) is True
    puts = [b for w, b in stub.events if w == "setup"]
    assert [p["status"] for p in puts] == ["proposed", "needs_review"]
    assert stub.setup["status"] == "needs_review"
    assert [w for w, _ in stub.events].count("wait_setup") == 1


def test_low_voice_confidence_respects_voice_min(stub_env):
    stub, env = stub_env
    env.update(FAKE_VOICE_CONFIDENCE="0.4", VOICE_MIN="0.3")
    assert worker.run_once(env) is True
    assert stub.setup["status"] == "proposed"


def test_swap_speakers_exchanges_voices(stub_env, tmp_path):
    stub, env = stub_env
    assert worker.run_once(env) is True
    stub.setup["swap_speakers"] = 1
    stub.confirm(swap_speakers=1)
    assert worker.run_once(env) is True
    saved = json.loads((tmp_path / "data" / "ep1" / "work" / "setup.json").read_text())
    assert saved["voices"] == {"SPEAKER_00": "right", "SPEAKER_01": "left"} and saved["status"] == "confirmed"
    assert [w for w, _ in stub.events].count("done") == 1


def test_clip_rerender_writes_confirmed_setup(stub_env, tmp_path):
    stub, env = stub_env
    auto_confirm(stub)
    assert worker.run_once(env) is True
    stub.setup["swap_speakers"] = 1
    clip_job(stub)
    assert worker.run_once(env) is True
    saved = json.loads((tmp_path / "data" / "ep1" / "work" / "setup.json").read_text())
    assert saved["voices"]["SPEAKER_00"] == "right"


def test_setup_preview_claim_uploads_stills(stub_env, tmp_path):
    stub, env = stub_env
    setup = worker.fake_setup(640, 360, {})
    setup["hosts"]["left"]["box"] = [20, 30, 200, 300]
    setup["voices"] = {"SPEAKER_00": "left", "SPEAKER_01": "right"}
    stub.queue[:] = [{"setup_preview": {"id": "ep1", "title": "T", "size_bytes": len(stub.source),
                                         "swap_speakers": 0, "setup": setup}}]
    stub.setup.update(status="proposed", source="user")
    assert worker.run_once(env) is True
    assert {"active_left.jpg", "active_right.jpg", "split.jpg", "wide.jpg", "land_wide.jpg"} <= set(stub.setup_files)
    put = [b for w, b in stub.events if w == "setup"]
    assert len(put) == 1 and put[0]["status"] == "proposed" and put[0]["source"] == "auto"
    assert put[0]["setup"]["hosts"]["left"]["box"] == [20, 30, 200, 300]
    assert put[0]["setup"]["previews"]["wide"] == "previews/wide.jpg"
    assert not [1 for w, _ in stub.events if w in ("fail", "done")]
    assert worker.run_once(env) is False


def test_reset_work_modes(tmp_path):
    d = tmp_path / "ep"
    work = d / "work"
    work.mkdir(parents=True)
    (d / "source.mp4").write_bytes(b"x")
    (work / "transcript.json").write_text("[]")
    (work / "clips.json").write_text("[]")
    worker.reset_work(work, "render")
    assert (work / "clips.json").exists()
    worker.reset_work(work, "clips")
    assert not (work / "clips.json").exists() and (work / "transcript.json").exists()
    worker.reset_work(work, "clips")  # nothing to delete: fine
    worker.reset_work(work, "full")
    assert not work.exists() and (d / "source.mp4").exists()
    worker.reset_work(work, "full")
    with pytest.raises(worker.JobError):
        worker.reset_work(work, "bogus")


def done_bodies(stub):
    return [b for w, b in stub.events if w == "done"]


def test_plain_requeue_sends_no_replace(stub_env):
    stub, env = stub_env
    auto_confirm(stub)
    assert worker.run_once(env) is True
    assert "reprocessed" not in [w for w, _ in stub.events]
    assert "replace" not in done_bodies(stub)[0]


def test_reprocess_clips_keeps_transcript(stub_env, tmp_path):
    stub, env = stub_env
    auto_confirm(stub)
    assert worker.run_once(env) is True
    work = tmp_path / "data" / "ep1" / "work"
    tr = work / "transcript.json"
    mtime = tr.stat().st_mtime_ns
    (work / "clips.json").write_text(json.dumps([{"id": "old", "start": 0, "end": 5}]))
    stub.events.clear()
    stub.clips.clear()
    stub.episode["reprocess"] = "clips"
    stub.queue.append({"episode": stub.episode})
    assert worker.run_once(env) is True
    names = [w for w, _ in stub.events]
    assert names.count("reprocessed") == 1
    assert tr.stat().st_mtime_ns == mtime
    assert list(stub.clips) == ["clip01"]  # reselected, not the stale "old"
    assert done_bodies(stub)[0]["replace"] is True
    assert not (tmp_path / "data" / "ep1" / "replace_clips").exists()


def test_reprocess_full_redoes_everything(stub_env, tmp_path):
    stub, env = stub_env
    auto_confirm(stub)
    assert worker.run_once(env) is True
    d = tmp_path / "data" / "ep1"
    old = (d / "work" / "transcript.json").stat().st_mtime_ns
    # The API resets setup for a full reprocess.
    stub.setup.update(status="none", source=None, setup=None)
    stub.episode.pop("setup_status", None)
    stub.episode["reprocess"] = "full"
    stub.queue.append({"episode": stub.episode})
    stub.events.clear()
    assert worker.run_once(env) is True
    names = [w for w, _ in stub.events]
    assert "reprocessed" in names and "setup" in names and "transcript" in names
    assert (d / "work" / "transcript.json").stat().st_mtime_ns != old
    assert done_bodies(stub)[0]["replace"] is True
    assert (d / "source.mp4").exists() and not (d / "replace_clips").exists()


def test_reprocess_full_replace_survives_setup_wait(stub_env, tmp_path):
    stub, env = stub_env
    stub.episode["reprocess"] = "full"
    assert worker.run_once(env) is True
    assert stub.stages()[-1] == "waiting_setup" and not done_bodies(stub)
    assert (tmp_path / "data" / "ep1" / "replace_clips").exists()
    stub.episode.pop("reprocess")  # acked: the re-claim after Tiff confirms carries none
    stub.confirm()
    stub.events.clear()
    assert worker.run_once(env) is True
    assert "reprocessed" not in [w for w, _ in stub.events]
    assert done_bodies(stub)[0]["replace"] is True


def edit_job(stub, **over):
    job = {"id": "ep1", "title": "T", "size_bytes": len(stub.source), "swap_speakers": 0, "profile": "tight",
           "restored": [], "generation": 1, "setup": worker.fake_setup(640, 360, {})}
    job.update(over)
    stub.queue.append({"edit": job})
    return job


def edit_events(stub):
    return [(w, b) for w, b in stub.events if w.startswith("edit_")]


def test_edit_job_fake_flow(stub_env, tmp_path, monkeypatch):
    stub, env = stub_env
    monkeypatch.setattr(worker, "EDIT_PART_SIZE", 100_000)
    stub.queue.clear()
    from podclip import edit as editlib
    rid = editlib.cut_id("pause", 5.0)
    edit_job(stub, restored=[rid])
    assert worker.run_once(env) is True
    ev = edit_events(stub)
    names = [w for w, _ in ev]
    assert [b["stage"] for w, b in ev if w == "edit_stage"] == [
        "downloading", "transcribing", "cutting", "rendering", "writing", "uploading"]
    assert names.index("edit_upload_start") < names.index("edit_part") < names.index("edit_complete") \
        < names.index("edit_srt") < names.index("edit_audio") < names.index("edit_done")
    assert next(b for w, b in ev if w == "edit_audio")["ctype"] == "audio/mp4" and len(stub.edit_audio) > 1000
    parts = [b for w, b in ev if w == "edit_part"]
    assert [p["n"] for p in parts] == list(range(1, len(parts) + 1)) and len(parts) > 1
    assert all(p["query"] == "uploadId=U1" for p in parts)
    assert b"".join(stub.edit_parts[n] for n in sorted(stub.edit_parts)) == \
        (tmp_path / "data" / "ep1" / "out" / "episode.mp4").read_bytes()
    complete = next(b for w, b in ev if w == "edit_complete")
    assert complete == {"uploadId": "U1", "parts": [{"partNumber": n, "etag": f"etag{n}"} for n in range(1, len(parts) + 1)]}
    assert b"Test caption" in stub.edit_srt
    done = next(b for w, b in ev if w == "edit_done")
    assert done["meta"]["title"] and len(done["meta"]["chapters"]) == 3 and done["meta"]["alternatives"]
    assert "keep" not in done["edit"] and done["edit"]["profile"] == "tight"
    cut = next(c for c in done["edit"]["cuts"] if c["id"] == rid)
    assert cut["restored"] is True and {c["kind"] for c in done["edit"]["cuts"]} == {"pause", "filler", "retake"}
    d = tmp_path / "data" / "ep1"
    assert json.loads((d / "work" / "edit_overrides.json").read_text()) == {"restored": [rid], "added": []}
    assert json.loads((d / "work" / "setup.json").read_text())["status"] == "confirmed"
    import yaml
    assert yaml.safe_load((d / "session.yaml").read_text())["edit"] == {"profile": "tight"}
    assert not [1 for w, _ in stub.events if w in ("fail", "edit_fail")]


def test_edit_job_reuses_transcript_and_skips_same_overrides(stub_env, tmp_path):
    stub, env = stub_env
    stub.queue.clear()
    d = tmp_path / "data" / "ep1"
    (d / "work").mkdir(parents=True)
    worker.transcript.save(worker.fake_transcript(30), d / "work" / "transcript.json")
    (d / "work" / "edit_overrides.json").write_text('{"restored": ["cabc"]}')
    before = (d / "work" / "edit_overrides.json").stat().st_mtime_ns
    edit_job(stub, restored=["cabc"])
    assert worker.run_once(env) is True
    stages = [b["stage"] for w, b in edit_events(stub) if w == "edit_stage"]
    assert "transcribing" not in stages and stages[0] == "downloading"
    assert (d / "work" / "edit_overrides.json").stat().st_mtime_ns == before
    assert any(w == "edit_done" for w, _ in stub.events)


def test_edit_job_failure_calls_edit_fail(stub_env, monkeypatch):
    stub, env = stub_env
    stub.queue.clear()
    edit_job(stub)

    def boom(*a, **k):
        raise worker.JobError("cutting exploded")
    monkeypatch.setattr(worker, "fake_edit", boom)
    assert worker.run_once(env) is True
    fails = [b for w, b in stub.events if w == "edit_fail"]
    assert fails == [{"error": "cutting exploded"}]
    assert not [1 for w, _ in stub.events if w in ("edit_done", "fail")]


# --- audio-only episodes (task 12) ---------------------------------------------------------

@pytest.fixture
def audio_env(tmp_path, monkeypatch):
    monkeypatch.setenv("NO_PROXY", "127.0.0.1")
    monkeypatch.setenv("no_proxy", "127.0.0.1")
    src = tmp_path / "gen.m4a"
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440", "-t", "60",
                    "-c:a", "aac", str(src)], check=True)
    stub = Stub(src.read_bytes())
    stub.episode.update(source_kind="audio", asset={"duration": 60, "width": 3840, "height": 2160, "fps": 30},
                        setup={"frame": [3840, 2160],
                               "hosts": {"left": {"box": [100, 200, 1400, 1700], "face": [500, 400, 300, 300]},
                                         "right": {"box": [2300, 200, 1400, 1700], "face": None}}})
    env = {"API_URL": stub.url, "WORKER_TOKEN": "tok", "DATA_DIR": str(tmp_path / "data"),
           "FAKE_PIPELINE": "1", "CLIP_COUNT": "2", "SCRIPT_REVIEW": "0"}
    yield stub, env
    stub.httpd.shutdown()


def mouth_track(duration, left_label_side="left", step=0.2):
    """fake_transcript alternates SPEAKER_00 (0-6 s), SPEAKER_01 (6-12 s)...; SPEAKER_00 moves the left mouth."""
    samples = []
    t = 0.0
    while t < duration:
        first = int(t // 6) % 2 == 0
        left_on = first if left_label_side == "left" else not first
        samples.append({"t": round(t, 3), "left": 0.2 if left_on else 0.01, "right": 0.01 if left_on else 0.2})
        t += step
    return {"rate": 5, "samples": samples}


def test_build_bundle_shape():
    words = fake_transcript(20)
    ep = {"id": "e1", "title": "Ep", "asset": {"duration": 20}}
    setup = {"frame": [3840, 2160], "hosts": {"left": {"box": [1, 2, 3, 4], "face": None, "seen": 1.0}},
             "voices": {"SPEAKER_00": "left"}, "voice_confidence": 0.7, "status": "confirmed", "previews": {}}
    plan = {"id": "clip01", "start": 1.0, "end": 21.0, "title": "T", "hook": "H", "score": 80,
            "shots": [{"start": 1.0, "end": 21.0, "layout": "single", "speakers": ["left"]}]}
    edit = fake_edit(20, "balanced", None)
    b = worker.build_bundle(ep, words, setup, [plan], edit, {"title": "X"}, {"integrated_lufs": -19.2, "true_peak_db": -3.1})
    assert set(b) == {"version", "episode", "transcript", "setup", "clips", "edit", "meta", "loudness"}
    assert b["version"] == 1
    assert b["episode"] == {"id": "e1", "title": "Ep", "source": "audio", "duration": edit["source_duration"]}
    assert b["transcript"][0] == [words[0].start, words[0].end, "word0", "SPEAKER_00"]
    assert set(b["setup"]) == {"frame", "hosts", "voices", "voice_confidence"}
    assert b["setup"]["hosts"]["left"] == {"box": [1, 2, 3, 4], "face": None}
    c = b["clips"][0]
    assert c["shots"] and c["category"] == "other" and c["layout"] == "active_speaker" and c["caption"] == "H"
    assert set(worker.CLIP_KEYS) <= set(c)
    assert b["edit"]["keep"] and b["edit"]["profile"] == "balanced"
    json.dumps(b)


def test_build_bundle_v2_fields():
    words = fake_transcript(40)
    ep = {"id": "e1", "title": "Ep", "asset": {"duration": 40}}
    setup = {"frame": [3840, 2160], "hosts": {}, "voices": {}, "voice_confidence": None, "status": "confirmed",
             "previews": {}}
    shots = [{"start": 1.0, "end": 31.0, "layout": "single", "speakers": ["left"]}]
    old = {"id": "a", "start": 1.0, "end": 21.0, "shots": shots}
    new = {"id": "b", "start": 1.0, "end": 31.0, "skip": [[10.0, 14.0]], "scores": {"hook": 5},
           "cold_open": {"start": 20.0, "end": 24.0, "mode": "move"}, "shots": shots}
    b = worker.build_bundle(ep, words, setup, [old, new], fake_edit(40, "balanced", None), {"title": "X"}, {})
    a, n = b["clips"]
    assert (a["skip"], a["cold_open"], a["scores"], a["pieces"]) == ([], None, None, [[1.0, 21.0]])
    assert n["skip"] == [[10.0, 14.0]] and n["cold_open"]["mode"] == "move" and n["scores"] == {"hook": 5}
    assert n["pieces"] == [[20.0, 24.0], [1.0, 10.0], [14.0, 20.0], [24.0, 31.0]]
    assert b["version"] == 1
    json.dumps(b)


def test_clip_result_and_script_keep_v2_fields():
    r = worker.clip_result({"id": "x", "start": 1, "end": 9})
    assert r["skip"] == [] and r["cold_open"] is None
    co = {"start": 3.0, "end": 5.0, "mode": "repeat"}
    r = worker.clip_result({"id": "x", "start": 1, "end": 9, "skip": [[6.0, 8.0]], "cold_open": co})
    assert r["skip"] == [[6.0, 8.0]] and r["cold_open"] == co
    out = worker.clips_from_script({"reels": [{"id": "r1", "decision": "make", "start": 1, "end": 9, "skip": [[6.0, 8.0]],
                                               "cold_open": co, "payoff": "P", "scores": {"hook": 4}}]})
    assert out[0]["skip"] == [[6.0, 8.0]] and out[0]["payoff"] == "P" and out[0]["scores"] == {"hook": 4}


def test_audio_voices_from_mouth_track():
    words = fake_transcript(60)
    turns = [(t.start, t.end, t.speaker) for t in worker.shots_turns(words, 0, float("inf"), 0.6)]
    voices, conf = worker.audio_voices(turns, mouth_track(60), None)
    assert voices == {"SPEAKER_00": "left", "SPEAKER_01": "right"} and conf > 0.9
    voices, _ = worker.audio_voices(turns, mouth_track(60, "right"), None)
    assert voices == {"SPEAKER_00": "right", "SPEAKER_01": "left"}
    assert worker.audio_voices(turns, None, None) == ({}, None)


def test_audio_boxes_fallback_scaling():
    frame, boxes = worker.audio_boxes({"asset": {"width": 1000, "height": 500}}, {})
    assert frame == [1000, 500] and boxes["left"] == [50, 50, 400, 400]
    frame, boxes = worker.audio_boxes({}, {})
    assert frame == [3840, 2160]


def test_audio_episode_end_to_end(audio_env, tmp_path):
    stub, env = audio_env
    stub.mouth = mouth_track(60)
    assert worker.run_once(env) is True
    assert stub.stages() == ["downloading", "transcribing", "voices", "selecting", "planning", "cutting",
                             "writing", "uploading"]
    assert not stub.clips
    assert not [1 for w, _ in stub.events if w == "fail"], stub.events
    names = [w for w, _ in stub.events]
    assert names.index("bundle") < names.index("done") and names.index("transcript") < names.index("done")
    bundle = next(b for w, b in stub.events if w == "bundle")
    assert bundle["version"] == 1 and bundle["setup"]["voices"] == {"SPEAKER_00": "left", "SPEAKER_01": "right"}
    assert bundle["clips"] and all(c["shots"] for c in bundle["clips"])
    assert bundle["edit"]["keep"] and bundle["meta"]["chapters"] and bundle["loudness"]["integrated_lufs"] is None
    assert bundle["setup"]["hosts"]["left"]["box"] == [100, 200, 1400, 1700]
    done = [b for w, b in stub.events if w == "done"]
    assert len(done) == 1 and [c["key"] for c in done[0]["clips"]] == ["clip01", "clip02"]
    put = [b for w, b in stub.events if w == "setup"]
    assert put and put[-1]["setup"]["voices"]["SPEAKER_00"] == "left"
    assert stub.setup["status"] == "proposed"
    assert worker.run_once(env) is False


def test_audio_episode_without_mouth_track_needs_review(audio_env):
    stub, env = audio_env
    stub.mouth = None
    assert worker.run_once(env) is True
    bundle = next(b for w, b in stub.events if w == "bundle")
    assert bundle["setup"]["voices"] == {}
    assert stub.setup["status"] == "needs_review"
    assert [1 for w, _ in stub.events if w == "done"]


def test_loudness_stats_real_audio(tmp_path):
    f = tmp_path / "a.m4a"
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440", "-t", "3",
                    "-c:a", "aac", str(f)], check=True)
    r = worker.loudness_stats(f)
    assert isinstance(r["integrated_lufs"], float) and isinstance(r["true_peak_db"], float)
    assert worker.loudness_stats(tmp_path / "missing.m4a") == {"integrated_lufs": None, "true_peak_db": None}


# --- task 11: script review -------------------------------------------------

def script_env(env):
    return {**env, "SCRIPT_REVIEW": "1"}


def put_scripts(stub):
    return [b for w, b in stub.events if w == "script"]


def test_fake_script_shape():
    s = worker.fake_script(300, 3)
    assert s["status"] == "proposed" and s["version"] == 1
    assert len(s["tangents"]) == 2 and all(25 <= t["end"] - t["start"] <= 60 for t in s["tangents"])
    assert all(t["decision"] == "cut" and t["id"].startswith("t") and len(t["id"]) == 9 for t in s["tangents"])
    assert len(s["reels"]) == 6 and [r["decision"] for r in s["reels"]].count("make") == 3
    assert all(r["id"].startswith("r") and "score" in r for r in s["reels"])
    spans = sorted((x["start"], x["end"]) for x in s["tangents"] + s["reels"])
    assert all(a[1] <= b[0] for a, b in zip(spans, spans[1:])) and spans[-1][1] <= 300
    assert len(s["chapters"]) == 3 and s["chapters"][0]["at"] == 0
    assert s["title"] and s["alternatives"] and s["summary"] and s["tags"] and s["feedback"] == []


def test_fake_script_feedback_keeps_decisions():
    s = worker.fake_script(300, 3)
    s["tangents"][0]["decision"] = "keep"
    s["reels"][0]["decision"] = "skip"
    s2 = worker.fake_script(300, 3, s, "keep the dog story", now="2026-12-13T21:00:00Z")
    assert s2["tangents"][0]["decision"] == "keep" and s2["reels"][0]["decision"] == "skip"
    assert s2["feedback"] == [{"at": "2026-12-13T21:00:00Z", "text": "keep the dog story"}]


def test_first_claim_writes_and_uploads_script_then_stops(stub_env, tmp_path):
    stub, env = stub_env
    env = script_env(env)
    auto_confirm(stub)
    assert worker.run_once(env) is True
    assert stub.stages() == ["downloading", "checking", "setup", "transcribing", "voices", "scripting",
                             "waiting_review"]
    sent = put_scripts(stub)
    assert len(sent) == 1 and sent[0]["status"] == "proposed" and sent[0]["tangents"] and sent[0]["reels"]
    assert sent[0] == json.loads((tmp_path / "data" / "ep1" / "work" / "script.json").read_text())
    assert not stub.clips and not (tmp_path / "data" / "ep1" / "work" / "clips.json").exists()
    assert not [1 for w, _ in stub.events if w in ("fail", "done", "wait_setup")]


def test_setup_gate_comes_after_review(stub_env):
    stub, env = stub_env
    env = script_env(env)
    assert worker.run_once(env) is True  # setup not confirmed: still stops for review first
    assert stub.stages()[-1] == "waiting_review" and not [1 for w, _ in stub.events if w == "wait_setup"]


def test_feedback_claim_appends_feedback(stub_env):
    stub, env = stub_env
    env = script_env(env)
    assert worker.run_once(env) is True
    first = put_scripts(stub)[0]
    stub.episode.update(script_feedback="more reels about deloads")
    stub.queue.append({"episode": stub.episode})
    assert worker.run_once(env) is True
    second = put_scripts(stub)[1]
    assert [f["text"] for f in second["feedback"]] == ["more reels about deloads"]
    assert [t["id"] for t in second["tangents"]] == [t["id"] for t in first["tangents"]]
    assert stub.stages().count("waiting_review") == 2 and "transcribing" in stub.stages()


def test_feedback_runs_podclip_script_feedback(stub_env, monkeypatch):
    stub, env = stub_env
    env = script_env({**env, "FAKE_PIPELINE": "0"})
    calls = []
    work = None

    def fake_run(stage, session, *extra, allow_exit=()):
        nonlocal work
        calls.append((stage, extra))
        work = session.parent / "work"
        if stage == "setup":
            worker.write_setup(work, worker.fake_setup(640, 360, {}))
        elif stage == "transcribe":
            worker.transcript.save(worker.fake_transcript(30), work / "transcript.json")
        elif stage == "voices":
            s = worker.read_setup(work)
            s.update(voices={"SPEAKER_00": "left", "SPEAKER_01": "right"}, voice_confidence=0.9)
            worker.write_setup(work, s)
        elif stage == "script":
            sc = worker.fake_script(30, 1)
            (work / "script.json").write_text(json.dumps(sc))
    monkeypatch.setattr(worker, "podclip_run", fake_run)
    assert worker.run_once(env) is True
    assert ("script", ()) in calls
    stub.episode.update(script_feedback="keep the dog")
    stub.queue.append({"episode": stub.episode})
    assert worker.run_once(env) is True
    assert ("script", ("--feedback", "keep the dog")) in calls
    assert [c for c in calls if c[0] == "script"] == [("script", ()), ("script", ("--feedback", "keep the dog"))]
    assert len(put_scripts(stub)) == 2


def test_approved_script_renders_make_reels(stub_env, tmp_path):
    stub, env = stub_env
    env = script_env({**env, "CLIP_COUNT": "3"})
    auto_confirm(stub)
    assert worker.run_once(env) is True
    script = put_scripts(stub)[0]
    assert len(script["reels"]) == 1
    script["status"] = "approved"
    stub.episode["script"] = script
    stub.queue.append({"episode": stub.episode})
    assert worker.run_once(env) is True
    rid = script["reels"][0]["id"]
    assert list(stub.clips) == [rid]
    clips = json.loads((tmp_path / "data" / "ep1" / "work" / "clips.json").read_text())
    assert [c["id"] for c in clips] == [rid] and clips[0]["title"] == "Test reel 1"
    done = [b for w, b in stub.events if w == "done"]
    assert len(done) == 1 and done[0]["clips"][0]["key"] == rid and done[0]["clips"][0]["caption"]
    assert stub.stages()[-3:] == ["scripting", "rendering", "uploading"] or "rendering" in stub.stages()


def test_approved_script_skips_reels_and_runs_clips_cli(stub_env, monkeypatch, tmp_path):
    stub, env = stub_env
    env = script_env({**env, "FAKE_PIPELINE": "0"})
    calls = []
    sc = worker.fake_script(30, 1)
    sc["status"] = "approved"
    stub.episode["script"] = sc
    stub.queue.clear()
    stub.queue.append({"episode": stub.episode})
    work = tmp_path / "data" / "ep1" / "work"
    work.mkdir(parents=True)
    worker.transcript.save(worker.fake_transcript(30), work / "transcript.json")
    worker.write_setup(work, {**worker.fake_setup(640, 360, {}), "voices": {"SPEAKER_00": "left"},
                              "voice_confidence": 0.9})

    def fake_run(stage, session, *extra, allow_exit=()):
        calls.append((stage, extra))
        if stage == "script":
            (work / "clips.json").write_text(json.dumps(worker.clips_from_script(sc)))
        raise worker.JobError("stop here")
    monkeypatch.setattr(worker, "podclip_run", fake_run)
    assert worker.run_once(env) is True
    assert calls[0] == ("script", ("--clips",))
    assert json.loads((work / "script.json").read_text())["status"] == "approved"


def test_script_review_off_keeps_old_flow(stub_env):
    stub, env = stub_env
    auto_confirm(stub)
    assert worker.run_once({**env, "SCRIPT_REVIEW": "0"}) is True
    assert "selecting" in stub.stages() and not put_scripts(stub) and list(stub.clips) == ["clip01"]


def test_reprocess_clips_deletes_script(tmp_path):
    work = tmp_path / "work"
    work.mkdir()
    (work / "script.json").write_text("{}")
    (work / "clips.json").write_text("[]")
    worker.reset_work(work, "clips")
    assert not (work / "script.json").exists()


def test_edit_job_writes_approved_script_and_tangent_cuts(stub_env, tmp_path):
    stub, env = stub_env
    stub.queue.clear()
    sc = worker.fake_script(30, 1)
    sc["status"] = "approved"
    sc["tangents"][0]["decision"] = "keep"
    edit_job(stub, script=sc)
    assert worker.run_once(env) is True
    d = tmp_path / "data" / "ep1" / "work"
    assert json.loads((d / "script.json").read_text())["status"] == "approved"
    done = next(b for w, b in edit_events(stub) if w == "edit_done")
    tangents = [c for c in done["edit"]["cuts"] if c["kind"] == "tangent"]
    cut = [t for t in sc["tangents"] if t["decision"] == "cut"]
    assert [c["text"] for c in tangents] == [t["topic"] for t in cut] and tangents
    before = (d / "script.json").stat().st_mtime_ns
    edit_job(stub, script=sc)
    assert worker.run_once(env) is True
    assert (d / "script.json").stat().st_mtime_ns == before


def test_clip_job_for_new_reel_takes_metadata_from_script(stub_env, tmp_path):
    stub, env = stub_env
    env = script_env(env)
    auto_confirm(stub)
    assert worker.run_once(env) is True
    script = put_scripts(stub)[0]
    script["status"] = "approved"
    script["reels"][0]["decision"] = "skip"
    reel = script["reels"][0]
    clips_path = tmp_path / "data" / "ep1" / "work" / "clips.json"
    clips_path.write_text("[]")
    stub.episode["script"] = script
    clip_job(stub, key=reel["id"], start=reel["start"], end=reel["end"], layout="split")
    assert worker.run_once(env) is True
    entry = json.loads(clips_path.read_text())[0]
    assert entry["id"] == reel["id"] and entry["title"] == reel["title"] and entry["caption"] == reel["caption"]
    assert reel["id"] in stub.clips
def test_posters_uploaded_after_video(stub_env):
    stub, env = stub_env
    auto_confirm(stub)
    assert worker.run_once(env) is True
    assert stub.uploads == ["video", "poster"]
    assert stub.posters["clip01"][:3] == b"\xff\xd8\xff"
    assert stub.poster_ctype == "image/jpeg"
    stub.uploads.clear()
    clip_job(stub)
    assert worker.run_once(env) is True
    assert stub.uploads == ["video", "poster"]


def test_poster_failure_does_not_fail_job(stub_env, monkeypatch):
    stub, env = stub_env
    auto_confirm(stub)
    stub.poster_fail = True
    assert worker.run_once(env) is True
    assert [1 for w, _ in stub.events if w == "done"] and not [1 for w, _ in stub.events if w == "fail"]
    stub.poster_fail = False
    stub.events.clear()
    stub.uploads.clear()
    monkeypatch.setattr(worker.render, "poster", lambda *a, **k: (_ for _ in ()).throw(RuntimeError("ffmpeg died")))
    clip_job(stub)
    assert worker.run_once(env) is True
    assert stub.uploads == ["video"] and "clip_rendered" in [w for w, _ in stub.events]


SHOW = {"id": "s1", "name": "Lift Talk",
        "hosts": [{"name": "Ann", "seat": "left"}, {"name": "Bo", "seat": "right"},
                  {"name": "Cy", "seat": None}],
        "brand": {"caption_font": "Inter", "caption_color": "EEEEEE", "caption_highlight": "00FF00",
                  "caption_uppercase": False, "hook_title": False, "hook_font": "Inter", "hook_color": "111111",
                  "hook_box": "FFFFFF", "end_text": "Follow us"},
        "ai": {"about": "Lifting", "tone": "dry", "categories": ["tip", "other"], "hashtags": ["lift"],
               "keep": "PRs", "cut": "ads"},
        "clips": {"count": 7, "min_len": 15, "max_len": 45, "layout": "wide"}}


def test_session_config_with_show_maps_everything(tmp_path):
    env = {"CLIP_COUNT": "3", "BRAND_END_TEXT": "env text", "BRAND_LOGO": "/brand/logo.png"}
    c = session_config({"show": SHOW}, 1920, 1080, env)
    assert c["captions"] == {"font": "Inter", "color": "EEEEEE", "highlight": "00FF00", "uppercase": False}
    assert c["brand"] == {"logo": "/brand/logo.png", "hook_title": False, "hook_font": "Inter",
                          "hook_color": "111111", "hook_box": "FFFFFF", "end_text": "Follow us"}
    assert c["selection"] == {"count": 7, "min_len": 15.0, "max_len": 45.0}
    assert c["transcription"]["max_speakers"] == 3
    assert c["show"] == {"name": "Lift Talk", "about": "Lifting", "tone": "dry", "categories": ["tip", "other"],
                         "hashtags": ["lift"], "keep": "PRs", "cut": "ads",
                         "hosts": [{"name": "Ann", "seat": "left"}, {"name": "Bo", "seat": "right"},
                                   {"name": "Cy", "seat": None}]}
    import yaml
    from podclip import config
    p = tmp_path / "s.yaml"
    p.write_text(yaml.safe_dump(c))
    cfg = config.load(p)
    assert cfg.captions.highlight == "00FF00" and cfg.show.categories == ["tip", "other"]


def test_session_config_show_falls_back_to_env_and_min_two_speakers():
    show = {"name": "X", "hosts": [{"name": "A", "seat": "left"}], "brand": {"end_text": ""}}
    c = session_config({"show": show}, 1920, 1080, {"CLIP_COUNT": "4", "BRAND_END_TEXT": "env text"})
    assert c["selection"]["count"] == 4 and c["transcription"]["max_speakers"] == 2
    assert c["brand"]["end_text"] == "env text" and "captions" not in c


def test_session_config_without_show_is_unchanged():
    c = session_config({}, 1920, 1080, {})
    assert "show" not in c and "captions" not in c and c["transcription"]["max_speakers"] == 2
    assert c["selection"] == {"count": 3, "min_len": 20.0, "max_len": 60.0}


def test_with_show_finds_the_show_for_each_job_type():
    clip = {"episode": {"id": "e", "show": SHOW}}
    assert worker.with_show(clip, clip["episode"])["show"] is SHOW
    assert worker.with_show({"id": "e", "show": SHOW})["show"] is SHOW
    assert "show" not in worker.with_show({"id": "e"})
    assert worker.with_show({"episode": {"id": "e"}, "show": SHOW}, {"id": "e"})["show"] is SHOW


def test_setup_status_reads_old_and_new_names():
    assert worker._status("needs_review") == "needs_review" and worker._status("needs_old") == "needs_review"
    assert worker._status("weird") == "proposed" and worker._status("confirmed") == "confirmed"


# --- audio + script review (task 17 part B) ---------------------------------

def test_audio_script_review_proposes_then_builds_from_approved(audio_env, tmp_path):
    stub, env = audio_env
    env = script_env({**env, "CLIP_COUNT": "3"})
    stub.mouth = mouth_track(60)
    assert worker.run_once(env) is True
    assert stub.stages() == ["downloading", "transcribing", "voices", "scripting", "waiting_review"]
    sent = put_scripts(stub)
    assert len(sent) == 1 and sent[0]["status"] == "proposed"
    assert not [1 for w, _ in stub.events if w in ("bundle", "done", "fail")]

    script = json.loads(json.dumps(sent[0]))
    script["status"] = "approved"
    cut = [t for t in script["tangents"]]
    cut[0]["decision"] = "cut"
    for t in cut[1:]:
        t["decision"] = "keep"
    makes = [r for r in script["reels"] if r["decision"] == "make"]
    assert makes
    stub.episode["script"] = script
    stub.queue.append({"episode": stub.episode})
    assert worker.run_once(env) is True
    assert not [1 for w, _ in stub.events if w == "fail"], stub.events
    bundle = next(b for w, b in stub.events if w == "bundle")
    assert [c["id"] for c in bundle["clips"]] == [r["id"] for r in sorted(makes, key=lambda r: r["start"])]
    assert [c["title"] for c in bundle["clips"]] == [r["title"] for r in sorted(makes, key=lambda r: r["start"])]
    tangents = [c for c in bundle["edit"]["cuts"] if c["kind"] == "tangent"]
    assert [c["id"] for c in tangents] == [editlib_cut_id("tangent", cut[0]["start"])]
    assert len([1 for w, _ in stub.events if w == "done"]) == 1


def editlib_cut_id(kind, start):
    from podclip import edit as editlib
    return editlib.cut_id(kind, start)


def test_audio_script_feedback_revises(audio_env):
    stub, env = audio_env
    env = script_env(env)
    stub.mouth = mouth_track(60)
    assert worker.run_once(env) is True
    stub.episode.update(script_feedback="more about deloads")
    stub.queue.append({"episode": stub.episode})
    assert worker.run_once(env) is True
    second = put_scripts(stub)[1]
    assert [f["text"] for f in second["feedback"]] == ["more about deloads"]
    assert stub.stages().count("waiting_review") == 2
    assert not [1 for w, _ in stub.events if w in ("bundle", "done", "fail")]


MEMORY_SHOW = {"id": "s1", "name": "Lift Talk",
               "ai": {"audience": "Busy people", "banned_words": ["grind"], "title_examples": ["One"], "avoid": "politics"},
               "glossary": {"jo smith": "Jo Smyth"},
               "posted": [{"title": "Old", "hook": "h", "episode_id": "ep1", "start": 1, "end": 2, "posted_at": "x"},
                          {"title": "Other", "hook": "h", "episode_id": "ep9", "start": 3, "end": 4, "posted_at": "y"}]}


def test_session_config_maps_show_memory(tmp_path):
    c = session_config({"id": "ep1", "show": MEMORY_SHOW}, 1920, 1080, {})
    s = c["show"]
    assert (s["audience"], s["avoid"], s["banned_words"], s["title_examples"]) == \
        ("Busy people", "politics", ["grind"], ["One"])
    assert s["glossary"] == {"jo smith": "Jo Smyth"}
    assert s["posted"] == [{"title": "Old", "start": 1, "end": 2, "this_episode": True},
                           {"title": "Other", "start": 3, "end": 4, "this_episode": False}]
    import yaml
    from podclip import config
    p = tmp_path / "s.yaml"
    p.write_text(yaml.safe_dump(c))
    cfg = config.load(p)
    assert cfg.show.glossary == {"jo smith": "Jo Smyth"} and cfg.show.posted[0]["this_episode"] is True


def test_session_config_show_memory_absent_adds_nothing():
    c = session_config({"id": "ep1", "show": {"name": "X"}}, 1920, 1080, {})
    assert set(c["show"]) == {"name", "about", "tone", "hashtags", "keep", "cut", "hosts"}


def test_refresh_glossary_writes_the_written_form(tmp_path):
    transcript_words = [transcript.Word(0, 1, "Jo", "A"), transcript.Word(1, 2, "smith,", "A")]
    transcript.save(transcript_words, tmp_path / "transcript.json")
    worker.refresh_glossary(tmp_path, session_config({"id": "e", "show": MEMORY_SHOW}, 100, 100, {}))
    assert [w.text for w in transcript.load(tmp_path / "transcript.json")] == ["Jo", "Smyth,"]
    assert (tmp_path / "transcript.raw.json").exists()


def test_refresh_glossary_without_show_is_a_noop(tmp_path):
    transcript.save([transcript.Word(0, 1, "Jo", "A")], tmp_path / "transcript.json")
    worker.refresh_glossary(tmp_path, session_config({}, 100, 100, {}))
    assert not (tmp_path / "transcript.raw.json").exists()


def test_clip_job_refreshes_glossary_from_the_show(stub_env, tmp_path):
    stub, env = stub_env
    auto_confirm(stub)
    assert worker.run_once(env) is True
    d = tmp_path / "data" / "ep1" / "work"
    first = transcript.load(d / "transcript.json")[0].text
    stub.events.clear()
    stub.clips.clear()
    stub.episode["show"] = {**MEMORY_SHOW, "glossary": {first: "Written"}}
    clip_job(stub)
    assert worker.run_once(env) is True
    assert transcript.load(d / "transcript.json")[0].text == "Written"
    assert transcript.load(d / "transcript.raw.json")[0].text == first


def test_fake_edit_manual_cuts_leave_keep():
    base = fake_edit(60, "balanced", None)
    added = [{"id": "mabcd", "start": 20.0, "end": 24.0}]
    edit = fake_edit(60, "balanced", None, None, added)
    m = next(c for c in edit["cuts"] if c["id"] == "mabcd")
    assert m["kind"] == "manual" and m["restored"] is False and (m["start"], m["end"]) == (20.0, 24.0)
    assert edit["duration"] < base["duration"]
    assert all(b <= 20.0 or a >= 24.0 for a, b in edit["keep"])


def test_write_overrides_covers_added(tmp_path):
    work = tmp_path
    assert worker.write_overrides_if_changed(work, ["c1"], [{"id": "mabcd", "start": 1, "end": 2}]) is True
    assert json.loads((work / "edit_overrides.json").read_text()) == {
        "restored": ["c1"], "added": [{"id": "mabcd", "start": 1, "end": 2}]}
    assert worker.write_overrides_if_changed(work, ["c1"], [{"id": "mabcd", "start": 1, "end": 2}]) is False
    assert worker.write_overrides_if_changed(work, ["c1"], [{"id": "mabcd", "start": 1, "end": 3}]) is True
    assert worker.write_overrides_if_changed(work, ["c1"], None) is True
    assert worker.write_overrides_if_changed(work, ["c1"]) is False


def test_fake_edit_tiers_and_retake():
    edit = fake_edit(60, "balanced", None)
    cuts = edit["cuts"]
    assert edit["vad"] == {"used": False, "trimmed": 0, "dropped": 0}
    assert all(c["tier"] in ("auto", "review") and isinstance(c["why"], str) for c in cuts)
    retakes = [c for c in cuts if c["kind"] == "retake"]
    assert len(retakes) == 1 and retakes[0]["tier"] == "review" and retakes[0]["why"].startswith("Sounds like a restart")
    others = [c for c in cuts if c["kind"] != "retake"]
    assert [c["tier"] for c in others[:3]] == ["auto", "auto", "review"]
    assert all(c["why"] == "" for c in others if c["tier"] == "auto")
    assert all(c["why"] for c in cuts if c["tier"] == "review")


def test_edit_job_runs_vad_after_levels(stub_env, tmp_path, monkeypatch):
    stub, env = stub_env
    env = {**env, "FAKE_PIPELINE": "0"}
    stub.queue.clear()
    calls = []

    def fake_run(stage, session, *extra, allow_exit=()):
        calls.append(stage)
        work = session.parent / "work"
        work.mkdir(parents=True, exist_ok=True)
        if stage == "transcribe":
            worker.transcript.save(worker.fake_transcript(30), work / "transcript.json")
        elif stage == "levels":
            (work / "levels.json").write_text("{}")
        elif stage == "vad":
            (work / "vad.json").write_text("{}")
        elif stage == "tighten":
            worker.editlib.save(fake_edit(30, "balanced", None), work / "edit.json")
        elif stage == "episode-render":
            worker.fake_episode_outputs("", session.parent / "out")
    monkeypatch.setattr(worker, "podclip_run", fake_run)
    monkeypatch.setattr(worker, "probe", lambda p: {"duration": 30.0, "streams": [
        {"codec_type": "video", "width": 640, "height": 360}]})
    monkeypatch.setattr(worker, "frame_size", lambda i: (640, 360))
    edit_job(stub)
    assert worker.run_once(env) is True
    assert calls.index("levels") < calls.index("vad") < calls.index("tighten")
    assert "edit_audio" in [w for w, _ in stub.events] and len(stub.edit_audio) > 1000
