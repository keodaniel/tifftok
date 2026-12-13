"""transcribe() against a stub shaped like WhisperX 3.4+ (lazy package, DiarizationPipeline only in
whisperx.diarize, token= not use_auth_token=), and the transcript stats used to check real runs."""
import sys
import types
from types import SimpleNamespace

from podclip import transcript
from podclip.config import Transcription
from podclip.transcript import Word


def _stub(calls):
    pkg = types.ModuleType("whisperx")
    diarize = types.ModuleType("whisperx.diarize")

    class DiarizationPipeline:
        def __init__(self, model_name=None, token=None, device="cpu", cache_dir=None):
            calls["token"] = token

        def __call__(self, audio, num_speakers=None, min_speakers=None, max_speakers=None):
            return "diar"

    diarize.DiarizationPipeline = DiarizationPipeline

    class Model:
        def transcribe(self, audio, batch_size=8):
            return {"language": "en", "segments": []}

    def load_model(arch, device, device_index=0, compute_type="default", asr_options=None, language=None):
        calls["asr_options"] = asr_options
        return Model()

    pkg.load_audio = lambda p: "audio"
    pkg.load_model = load_model
    pkg.load_align_model = lambda language_code, device: ("m", {})
    pkg.align = lambda segs, m, meta, audio, dev, return_char_alignments=False: {"segments": [
        {"start": 1.0, "end": 2.0, "words": [{"word": "Um,", "start": 1.0, "end": 1.3},
                                              {"word": "hi.", "start": 1.4, "end": 2.0}]}]}

    def assign(diar, result):
        for s in result["segments"]:
            for w in s["words"]:
                w["speaker"] = "SPEAKER_00"
        return result

    pkg.assign_word_speakers = assign
    return pkg, diarize


def _cfg(tmp_path, **t):
    src = SimpleNamespace(path="a.mp4", offset=0.0)
    return SimpleNamespace(transcription=Transcription(**t), sources={"wide": src}, audio="wide",
                           path=lambda p: tmp_path / p)


def test_transcribe_whisperx_3_8_api(tmp_path, monkeypatch):
    calls = {}
    pkg, diarize = _stub(calls)
    monkeypatch.setitem(sys.modules, "whisperx", pkg)
    monkeypatch.setitem(sys.modules, "whisperx.diarize", diarize)
    monkeypatch.setenv("HF_TOKEN", "hf_x")
    words = transcript.transcribe(_cfg(tmp_path))
    assert [w.text for w in words] == ["Um,", "hi."]
    assert words[0].speaker == "SPEAKER_00"
    assert calls["token"] == "hf_x"
    assert "Um" in calls["asr_options"]["initial_prompt"]


def test_transcribe_prompt_off(tmp_path, monkeypatch):
    calls = {}
    pkg, diarize = _stub(calls)
    monkeypatch.setitem(sys.modules, "whisperx", pkg)
    monkeypatch.setitem(sys.modules, "whisperx.diarize", diarize)
    monkeypatch.setenv("HF_TOKEN", "hf_x")
    transcript.transcribe(_cfg(tmp_path, initial_prompt=""))
    assert calls["asr_options"] is None


def test_is_filler():
    assert transcript.is_filler("Um,") and transcript.is_filler("uh...") and transcript.is_filler("Hmm?")
    assert not transcript.is_filler("umbrella") and not transcript.is_filler("so")


def test_stats():
    ws = [Word(0, 0.3, "Um,", "SPEAKER_00"), Word(0.4, 1.0, "hello", "SPEAKER_00"),
          Word(30, 30.2, "uh", "SPEAKER_01"), Word(59.5, 60, "bye.", None)]
    s = transcript.stats(ws)
    assert s["words"] == 4 and s["fillers"] == 2 and s["fillers_per_min"] == 2.0
    assert s["filler_counts"] == {"um": 1, "uh": 1}
    assert s["speakers"]["SPEAKER_00"]["words"] == 2 and s["no_speaker"] == 1
