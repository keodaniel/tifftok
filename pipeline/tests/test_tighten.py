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


# --- task 18: voice check, retakes, tiers -----------------------------------------------
QUIET = -58.0  # rms_db of a quiet gap with floor -60


def pause_ws(gap=2.0):
    """Two words with a `gap` pause between them; first ends at 5.3."""
    return [W("so", 5.0, 5.3), W("then", 5.3 + gap, 5.6 + gap)]


def pcut(e):
    return next(c for c in e["cuts"] if c["kind"] == "pause")


def test_pause_trimmed_around_speech_whisper_missed():
    ws = pause_ws(2.0)
    base = tighten.tighten(ws, lv([(5.3, 7.3, QUIET)]), vad=[])
    c0 = pcut(base)
    mid = (c0["start"] + c0["end"]) / 2
    e = tighten.tighten(ws, lv([(5.3, 7.3, QUIET)]), vad=[[mid - 0.2, mid + 0.2]])
    c = pcut(e)
    assert c["end"] - c["start"] < c0["end"] - c0["start"]
    assert not (c["start"] < mid + 0.3 and c["end"] > mid - 0.3)  # clear of the speech plus padding
    assert e["vad"] == {"used": True, "trimmed": 1, "dropped": 0}
    assert (c["tier"], c["why"]) == ("review", "Trimmed to stay clear of speech")


def test_pause_dropped_when_all_speech():
    ws = pause_ws(2.0)
    e = tighten.tighten(ws, lv([(5.3, 7.3, QUIET)]), vad=[[5.3, 7.3]])
    assert not [c for c in e["cuts"] if c["kind"] == "pause"]
    assert e["vad"] == {"used": True, "trimmed": 0, "dropped": 1}


def test_filler_allowed_over_its_own_span():
    ws = [W("so", 5.0, 5.3), W("um", 5.5, 5.8), W("then", 6.2, 6.5)]
    e = tighten.tighten(ws, lv(), vad=[[5.5, 5.8]])
    f = next(c for c in e["cuts"] if c["kind"] == "filler")
    assert f["start"] <= 5.5 and f["end"] >= 5.8
    assert e["vad"]["trimmed"] == 0 and e["vad"]["dropped"] == 0


def test_no_vad_summary_and_reasons():
    e = tighten.tighten(pause_ws(2.0), lv([(5.3, 7.3, QUIET)]))
    assert e["vad"] == {"used": False, "trimmed": 0, "dropped": 0}
    assert (pcut(e)["tier"], pcut(e)["why"]) == ("review", "Voice check couldn't run")
    f = tighten.tighten([W("so", 5.0, 5.3), W("um", 5.6, 5.9), W("then", 6.4, 6.7)], lv())
    c = next(c for c in f["cuts"] if c["kind"] == "filler")
    assert (c["tier"], c["why"]) == ("review", "Voice check couldn't run")


def test_pause_tiers():
    ws = pause_ws(2.0)
    e = tighten.tighten(ws, lv([(5.3, 7.3, QUIET)]), vad=[[5.0, 5.3], [7.3, 7.6]])
    assert (pcut(e)["tier"], pcut(e)["why"]) == ("auto", "")
    e = tighten.tighten(ws, lv([(5.3, 7.3, -52.0)]), vad=[])  # floor + 8 dB: quiet noise, not loud
    assert (pcut(e)["tier"], pcut(e)["why"]) == ("review", "Something quiet in the gap, maybe a laugh or a breath")
    e = tighten.tighten(pause_ws(6.0), lv([(5.3, 11.3, QUIET)]), vad=[])
    assert (pcut(e)["tier"], pcut(e)["why"]) == ("review", "Long silence, maybe on purpose")


def test_filler_tiers():
    def run(word, gb=0.4, ga=0.4):
        ws = [W("so", 5.0, 5.3), W(word, 5.3 + gb, 5.6 + gb), W("then", 5.6 + gb + ga, 5.9 + gb + ga)]
        e = tighten.tighten(ws, lv(), vad=[])
        return next(c for c in e["cuts"] if c["kind"] == "filler")
    c = run("um")
    assert (c["tier"], c["why"]) == ("auto", "")
    assert run("um", ga=0.05)["why"] == "Tight against the next word" and run("um", ga=0.05)["tier"] == "review"
    h = run("hmm")
    assert (h["tier"], h["why"]) == ("review", '"hmm" can be a reaction')


RESTART = [W(t, 10 + 0.35 * n, 10.3 + 0.35 * n)
           for n, t in enumerate("so we went to the- we went to the market today and more words".split())]


def test_retake_cut_is_review_with_why_and_stable_id():
    e = tighten.tighten(RESTART, lv(), vad=[])
    r = [c for c in e["cuts"] if c["kind"] == "retake"]
    assert len(r) == 1 and r[0]["tier"] == "review" and r[0]["why"].startswith("Sounds like a restart")
    assert r[0]["id"] == E.cut_id("retake", RESTART[1].start)
    assert r[0]["start"] >= RESTART[0].end and r[0]["end"] <= RESTART[5].start
    assert tighten.tighten(RESTART, lv(), vad=[])["cuts"][0]["id"] == r[0]["id"]
    off = tighten.tighten(RESTART, lv(), retakes=False)
    assert not [c for c in off["cuts"] if c["kind"] == "retake"]


def test_retake_replaces_overlapping_pause_and_filler():
    ws = list(RESTART)
    # add a pause inside the abandoned attempt and a filler too
    ws = [W("so", 10, 10.3), W("we", 10.35, 10.65), W("went", 12.0, 12.3), W("um", 12.6, 12.9),
          W("to", 13.3, 13.6), W("the", 13.65, 13.95), W("we", 14.0, 14.3), W("went", 14.35, 14.65),
          W("to", 14.7, 15.0), W("the", 15.05, 15.35), W("market", 15.4, 15.7), W("today", 15.75, 16.05)]
    e = tighten.tighten(ws, lv([(10.65, 12.0, QUIET)]), vad=[])
    r = next(c for c in e["cuts"] if c["kind"] == "retake")
    inside = [c for c in e["cuts"] if c is not r and c["start"] < r["end"] and c["end"] > r["start"]]
    assert inside == []


def test_tangent_auto_and_replaces_retake():
    t = [{"start": 9.0, "end": 20.0, "topic": "off topic", "decision": "cut"}]
    e = tighten.tighten(RESTART, lv(duration=60), tangents=t, vad=[])
    assert [c["kind"] for c in e["cuts"]] == ["tangent"]
    c = e["cuts"][0]
    assert (c["tier"], c["why"]) == ("auto", "Approved in the script review")


def test_edge_in_speech_makes_tangent_review():
    t = [{"start": 20.0, "end": 30.0, "topic": "x", "decision": "cut"}]
    ws = [W("a", 19.0, 19.3), W("b", 40, 40.3)]
    e = tighten.tighten(ws, lv(duration=60), tangents=t, vad=[[19.0, 21.0]])
    c = e["cuts"][0]
    assert (c["tier"], c["why"]) == ("review", "The join may clip a word")


def test_near_loud_gap_makes_cut_review():
    ws = [W("so", 5.0, 5.3), W("then", 7.3, 7.6), W("and", 9.0, 9.3), W("more", 11.6, 11.9)]
    # second pause (9.3..11.6) is quiet; loud laugh gap sits just before it at 7.6..9.0
    e = tighten.tighten(ws, lv([(5.3, 7.3, QUIET), (7.6, 9.0, -40.0), (9.3, 11.6, QUIET)]),
                        vad=[[5.0, 5.3], [7.3, 7.6], [9.0, 9.3], [11.6, 11.9]])
    pauses = [c for c in e["cuts"] if c["kind"] == "pause"]
    assert pauses and all(c["tier"] == "review" and c["why"] == "Close to a laugh or reaction" for c in pauses)


def test_auto_apply_false_all_review_but_still_applied():
    e = tighten.tighten(pause_ws(2.0), lv([(5.3, 7.3, QUIET)]), vad=[[5.0, 5.3], [7.3, 7.6]], auto_apply=False)
    assert pcut(e)["tier"] == "review"
    assert e["duration"] < e["source_duration"]


def test_manual_cuts_leave_keep_with_fixed_ids():
    ws = talk([("alpha", 0), ("beta", 0.05), ("gamma", 0.05), ("delta", 0.05), ("eps", 4.0), ("zeta", 0.05)], t=3.0)
    base = tighten.tighten(ws, lv())
    added = [{"id": "mzzzz", "start": 3.3, "end": 4.0}, {"id": "maaaa", "start": 20.0, "end": 30.0}]
    e = tighten.tighten(ws, lv(), added=added)
    ids = [c["id"] for c in e["cuts"]]
    assert {"mzzzz", "maaaa"} <= set(ids)
    assert {i for i in ids if i[0] == "c"} <= {c["id"] for c in base["cuts"]}  # automatic ids never change
    m = next(c for c in e["cuts"] if c["id"] == "mzzzz")
    assert m["kind"] == "manual" and m["restored"] is False and m["text"] == "beta gamma"
    assert e["cuts"] == sorted(e["cuts"], key=lambda c: c["start"])
    assert all(b <= 20.0 or a >= 30.0 for a, b in e["keep"])
    assert all(b <= 3.3 or a >= 4.0 for a, b in e["keep"])
    assert e["duration"] < base["duration"] - 5.0


def test_manual_cut_overlapping_auto_cut_keeps_ranges_sane():
    ws = talk([("alpha", 0), ("beta", 0.05), ("gamma", 4.0), ("delta", 0.05)], t=3.0)
    auto = tighten.tighten(ws, lv())["cuts"][0]
    e = tighten.tighten(ws, lv(), added=[{"id": "moverlap", "start": auto["start"] - 1, "end": auto["end"] + 1}])
    assert all(a < b for a, b in e["keep"])
    assert all(e["keep"][i][1] <= e["keep"][i + 1][0] for i in range(len(e["keep"]) - 1))
    assert all(b <= auto["start"] - 1 + 1e-6 or a >= auto["end"] + 1 - 1e-6 for a, b in e["keep"])


def test_overrides_file_with_and_without_added(tmp_path):
    p = tmp_path / "edit_overrides.json"
    assert E.load_added(p) == [] and E.load_overrides(p) == set()
    p.write_text('{"restored": ["c1"]}')
    assert E.load_added(p) == [] and E.load_overrides(p) == {"c1"}
    E.save_overrides(["c1"], p, [{"id": "mabcd", "start": 1, "end": 2.5}])
    assert E.load_added(p) == [{"id": "mabcd", "start": 1.0, "end": 2.5}] and E.load_overrides(p) == {"c1"}
