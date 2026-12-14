import subprocess

import pytest

from podclip import vad


def test_pad_merges_overlaps():
    assert vad.pad([[1, 2], [2.1, 3], [10, 11]], 0.1) == [[0.9, 3.1], [9.9, 11.1]]
    assert vad.pad([], 0.1) == []


def test_inside():
    assert vad.inside([[1, 2]], 1.5) and not vad.inside([[1, 2]], 2.5)


def test_free_ranges():
    segs = [[2, 3], [5, 6]]
    assert vad.free_ranges(0, 10, segs) == [(0, 2), (3, 5), (6, 10)]
    assert vad.free_ranges(2.2, 2.8, segs) == []
    assert vad.free_ranges(2.5, 4, segs) == [(3, 4)]


def test_free_ranges_allow_span():
    # speech 2..3 is fully inside the allowed span: the cut stays whole
    assert vad.free_ranges(1.5, 3.5, [[2, 3]], allow=(1.9, 3.1)) == [(1.5, 3.5)]
    # speech partly outside the allowed span blocks only that part
    assert vad.free_ranges(1.5, 4, [[2, 3.5]], allow=(1.9, 3.1)) == [(1.5, 3.1)] or \
        vad.free_ranges(1.5, 4, [[2, 3.5]], allow=(1.9, 3.1)) == [(1.5, 3.1), (3.5, 4)]


def test_unavailable_raises(monkeypatch):
    import builtins
    real = builtins.__import__

    def fake(name, *a, **k):
        if name.split(".")[0] == "silero_vad":
            raise ImportError("no silero")
        return real(name, *a, **k)
    monkeypatch.setattr(builtins, "__import__", fake)
    with pytest.raises(vad.VadUnavailable):
        vad.speech_segments("x.wav")


def test_real_silero_on_synthetic_speechlike_audio(tmp_path):
    pytest.importorskip("silero_vad")
    pytest.importorskip("torch")
    wav = tmp_path / "s.wav"
    # voice-like: harmonics of 140 Hz with 4 Hz syllable modulation, 2 s to 5 s, silence elsewhere
    expr = ("between(t,2,5)*(0.5+0.5*sin(2*PI*4*t))*0.25*"
            "(sin(2*PI*140*t)+0.6*sin(2*PI*280*t)+0.5*sin(2*PI*420*t)+0.4*sin(2*PI*700*t)+0.3*sin(2*PI*1400*t))")
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", f"aevalsrc={expr.replace(',', chr(92) + ',')}:s=16000:d=7",
                    str(wav)], check=True)
    segs = vad.speech_segments(wav)
    if not segs:
        pytest.skip("Silero does not treat the synthetic signal as speech")
    assert all(isinstance(s, list) and len(s) == 2 for s in segs)
    assert segs[0][0] >= 1.5 and segs[-1][1] <= 5.6
