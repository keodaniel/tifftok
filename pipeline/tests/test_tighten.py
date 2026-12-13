import subprocess

import pytest

from podclip import edit as E
from podclip import probe, tighten
from podclip.transcript import Word


def W(text, start, end):
    return Word(start, end, text, "SPEAKER_00")


def lv(gaps=(), floor=-60.0, speech=-30.0, duration=60.0):
    return {"floor_db": floor, "speech_db": speech, "duration": duration,
            "gaps": [{"start": a, "end": b, "rms_db": r} for a, b, r in gaps]}


def talk(spec, t=2.0):
    """spec: list of (text, gap_before) -> words of 0.3 s each starting at t."""
    out = []
    for text, gap in spec:
        t += gap
        out.append(W(text, t, t + 0.3))
        t += 0.3
    return out


def test_filler_at_clause_edge_cut_mid_sentence_hidden():
    ws = talk([("So", 0), ("I", 0.05), ("went,", 0.05), ("um", 0.3), ("home", 0.05),
               ("and", 0.05), ("uh", 0.0), ("saw", 0.05), ("it.", 0.05)], t=3.0)
    e = tighten.tighten(ws, lv())
    kinds = [(c["kind"], c["text"]) for c in e["cuts"]]
    assert ("filler", "um") in kinds
    assert not any(c["text"] == "uh" for c in e["cuts"])
    assert [h["text"] for h in e["hidden"]] == ["uh"]
    um = next(c for c in e["cuts"] if c["text"] == "um")
    um_w = ws[3]
    assert um["start"] <= um_w.start and um["end"] >= um_w.end
    # never into a neighbouring word
    assert um["start"] >= ws[2].end and um["end"] <= ws[4].start


def test_two_fillers_in_a_row_cut():
    ws = talk([("We", 0), ("said", 0.05), ("um", 0.05), ("uh", 0.0), ("this", 0.05), ("thing", 0.05)], t=3.0)
    e = tighten.tighten(ws, lv())
    assert [c["text"] for c in e["cuts"] if c["kind"] == "filler"] == ["um uh"]
    assert e["hidden"] == []


@pytest.mark.parametrize("profile,gap,remain", [
    ("light", 2.0, None), ("balanced", 2.0, 0.5), ("tight", 2.0, 0.32),
    ("light", 5.0, 1.0), ("balanced", 5.0, 0.7), ("tight", 5.0, 0.32),
    ("light", 0.5, None), ("balanced", 0.5, None), ("tight", 0.5, 0.32),
    ("tight", 0.4, None), ("balanced", 0.6, None),
])
def test_pause_table(profile, gap, remain):
    ws = talk([("alpha", 0), ("beta", 0.05), ("gamma", gap), ("delta", 0.05)], t=3.0)
    e = tighten.tighten(ws, lv(), profile)
    pauses = [c for c in e["cuts"] if c["kind"] == "pause"]
    if remain is None:
        assert pauses == []
        assert e["duration"] == pytest.approx(e["source_duration"])
    else:
        (p,) = pauses
        assert (p["end"] - p["start"]) == pytest.approx(gap - remain, abs=0.01)
        assert p["start"] >= ws[1].end + tighten.TAIL - 1e-6
        assert p["end"] <= ws[2].start - tighten.HEAD + 1e-6
        assert e["duration"] == pytest.approx(sum(b - a for a, b in e["keep"]))


def test_loud_gap_kept_whole():
    ws = talk([("ha", 0), ("what", 0.05), ("no", 3.0), ("way", 0.05)], t=3.0)
    gap = (ws[1].end, ws[2].start)
    e = tighten.tighten(ws, lv([(*gap, -40.0)]))          # floor -60 + 10 = -50 -> loud
    assert [c for c in e["cuts"] if c["kind"] == "pause"] == []
    e2 = tighten.tighten(ws, lv([(*gap, -55.0)]))
    assert len([c for c in e2["cuts"] if c["kind"] == "pause"]) == 1


def test_short_piece_merged_by_keeping_gap():
    # two pauses with only 0.8 s of speech between them -> that piece is < 1.2 s
    ws = [W("one", 3.0, 3.4), W("two", 6.0, 6.4), W("three", 9.0, 9.4)]
    e = tighten.tighten(ws, lv(duration=20.0))
    assert all(b - a >= tighten.MIN_PIECE for a, b in e["keep"])
    assert len(e["cuts"]) < 2


def test_restored_cut_stable_ids_across_rerun():
    ws = talk([("alpha", 0), ("beta", 0.05), ("gamma", 4.0), ("delta", 0.05), ("eps", 4.0), ("zeta", 0.05)], t=3.0)
    first = tighten.tighten(ws, lv())
    ids = [c["id"] for c in first["cuts"]]
    assert len(ids) == 2
    again = tighten.tighten(ws, lv(), restored={ids[0]})
    assert [c["id"] for c in again["cuts"]] == ids
    assert [c["restored"] for c in again["cuts"]] == [True, False]
    assert again["duration"] > first["duration"]
    c0 = again["cuts"][0]
    assert any(a <= c0["start"] and c0["end"] <= b for a, b in again["keep"])
    assert tighten.tighten(ws, lv(), restored={ids[0]}) == again


def test_to_edited_round_trip():
    ws = talk([("alpha", 0), ("beta", 0.05), ("gamma", 4.0), ("delta", 0.05), ("um", 0.4), ("eps", 0.4)], t=3.0)
    e = tighten.tighten(ws, lv())
    tl = E.Timeline(e["keep"])
    assert tl.duration == pytest.approx(e["duration"], abs=1e-2)
    assert E.to_edited(e, 0.0) == 0.0
    for a, b in e["keep"]:
        m = (a + b) / 2
        assert tl.to_source(tl.to_edited(m)) == pytest.approx(m, abs=1e-6)
    cut = next(c for c in e["cuts"] if c["kind"] == "pause")
    assert E.to_edited(e, cut["start"]) == pytest.approx(E.to_edited(e, cut["end"]))


def test_low_snr_keeps_pauses_and_flags():
    ws = talk([("alpha", 0), ("beta", 4.0), ("gamma", 4.0)], t=3.0)
    e = tighten.tighten(ws, lv(floor=-40.0, speech=-35.0))
    assert [c for c in e["cuts"] if c["kind"] == "pause"] == []
    assert any("noise floor" in f["why"] for f in e["flags"])


def test_long_short_word_flagged():
    ws = [W("the", 5.0, 6.6), W("cat", 6.7, 7.0)]
    e = tighten.tighten(ws, lv())
    assert e["flags"] == [{"at": 5.0, "why": "word 'the' lasts 1.6 s"}]


def test_source_duration_default_and_unknown_profile():
    ws = [W("hi", 1.0, 1.4)]
    e = tighten.tighten(ws, {"floor_db": -60, "speech_db": -30, "gaps": []})
    assert e["source_duration"] == pytest.approx(2.4)
    with pytest.raises(ValueError):
        tighten.tighten(ws, lv(), "extreme")


def test_summarize_levels_pure():
    win = probe.LEVEL_WINDOW
    windows = [-20.0] * 20 + [-70.0] * 20          # 1 s speech, 1 s silence
    ws = [W("a", 0.0, 1.0), W("b", 1.5, 2.0)]
    r = probe.summarize_levels(windows, ws)
    assert r["floor_db"] == -70.0 and r["speech_db"] == -20.0
    assert r["duration"] == pytest.approx(40 * win)
    (g,) = r["gaps"]
    assert (g["start"], g["end"]) == (1.0, 1.5) and g["rms_db"] == -70.0


def test_levels_on_synthetic_wav(tmp_path):
    wav = tmp_path / "t.wav"
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i",
                    "sine=f=440:d=2,aformat=sample_rates=16000:channel_layouts=mono",
                    "-f", "lavfi", "-i", "anullsrc=r=16000:cl=mono:d=2",
                    "-filter_complex", "[0][1]concat=n=2:v=0:a=1", str(wav)], check=True)
    ws = [W("a", 0.1, 2.0), W("b", 3.0, 3.9)]
    r = probe.levels(wav, ws)
    assert r["speech_db"] > -30 and r["floor_db"] < -80
    assert r["duration"] == pytest.approx(4.0, abs=0.1)
    (g,) = r["gaps"]
    assert g["rms_db"] < -60
