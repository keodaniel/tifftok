import json

import pytest
import yaml

from podclip import cli, edit as E, llm, script as S, summarize, tighten
from podclip.config import Config, Speaker
from podclip.transcript import Word, save, sentences


def make_words(n=200, per=5, step=0.5, gap=0.6):
    """Sentences of `per` words, 0.5 s per word, `gap` s between: sentence i starts at i*(per*step+gap)."""
    ws, t = [], 0.0
    for i in range(n):
        for j in range(per):
            ws.append(Word(round(t, 3), round(t + 0.4, 3), f"s{i}w{j}" + ("." if j == per - 1 else ""),
                           "SPEAKER_00" if i < n // 2 else "SPEAKER_01"))
            t += step
        t += gap
    return ws


def cfg_for(**sel):
    cfg = Config(sources={}, speakers={"Wes": Speaker(source="w"), "Tiff": Speaker(source="w")},
                 speaker_map={"SPEAKER_00": "Wes", "SPEAKER_01": "Tiff"})
    cfg.selection.min_len, cfg.selection.max_len, cfg.selection.count = 25.0, 60.0, 2
    for k, v in sel.items():
        setattr(cfg.selection, k, v)
    return cfg


WORDS = make_words()                   # sentence i starts at 3.1*i, lasts 2.4 s; ~620 s
SENTS = sentences(WORDS)
DUR = WORDS[-1].end


def reply(**kw):
    r = {"title": "Why you stopped progressing", "alternatives": ["A", "B", "C"], "summary": "Sum.",
         "tags": ["#lifting"], "chapters": [{"from": 0, "title": "Intro"}, {"from": 60, "title": "Plateaus"},
                                             {"from": 120, "title": "Deloads"}],
         "tangents": [{"from": 20, "to": 30, "topic": "Wes's dog", "reason": "unrelated"}],
         "reels": [{"from": 50, "to": 65, "title": "R1", "hook": "Stop it", "category": "coaching", "score": 90,
                    "layout": "wide", "caption": "cap", "reason": "good"},
                   {"from": 100, "to": 115, "title": "R2", "score": 70},
                   {"from": 140, "to": 155, "title": "R3", "score": 40}]}
    r.update(kw)
    return json.dumps(r)


def test_prompt_has_indices_names_and_rules():
    p = S.build_prompt(SENTS, cfg_for(), {"SPEAKER_00": "Wes", "SPEAKER_01": "Tiff"})
    assert "[0] [0:00] Wes: s0w0 s0w1" in p
    assert "[150] [7:45] Tiff:" in p
    assert "tangents" in p and "opening" in p and "closing" in p and "25-60 seconds" in p
    assert "never in the first or last" not in p and "side_chat" in p and "pre-show chatter" in p
    assert "PREVIOUS SCRIPT" not in p
    assert "SPEAKER_00" not in p
    # unnamed label falls back to the raw label
    assert "SPEAKER_00: s0w0" in S.build_prompt(SENTS, cfg_for())


def test_prompt_with_previous_and_feedback():
    prev = S.validate(S.parse(reply(), SENTS, cfg_for()), SENTS, DUR, cfg_for())
    prev["tangents"][0]["decision"] = "keep"
    p = S.build_prompt(SENTS, cfg_for(), None, prev, "more deload reels")
    assert "more deload reels" in p and "tangent [20-30]" in p and ": keep" in p and "reel [50-65]" in p


def test_parse_maps_indices_to_times_and_ids():
    sc = S.parse(reply(), SENTS, cfg_for())
    t = sc["tangents"][0]
    assert t["start"] == SENTS[20].start and t["end"] == SENTS[30].end
    assert t["id"] == S.make_id("tangent", SENTS[20].start) and t["id"].startswith("t") and len(t["id"]) == 9
    assert sc["reels"][0]["id"].startswith("r") and sc["reels"][0]["layout"] == "wide"
    assert sc["tags"] == ["lifting"] and sc["chapters"][1]["at"] == SENTS[60].start
    # out-of-range and swapped indices are clamped
    sc = S.parse(reply(tangents=[{"from": 30, "to": 9999}]), SENTS, cfg_for())
    assert sc["tangents"][0]["end"] == SENTS[-1].end and sc["tangents"][0]["start"] == SENTS[30].start
    with pytest.raises(ValueError):
        S.parse('{"summary": "x"}', SENTS, cfg_for())


def test_validate_rules_and_defaults():
    cfg = cfg_for()
    tangents = [{"from": 20, "to": 30}, {"from": 40, "to": 41},        # second: 2 sentences < 10 s
                {"from": 1, "to": 15},                                   # near the start is fine now
                {"from": 25, "to": 35},                                  # overlaps the first tangent
                {"from": len(SENTS) - 12, "to": len(SENTS) - 1}]         # so is near the end
    reels = [{"from": 50, "to": 65, "score": 90}, {"from": 60, "to": 75, "score": 50},   # overlaps the first
             {"from": 22, "to": 38, "score": 99},                      # starts in a tangent: shrunk below 25 s
             {"from": 100, "to": 102, "score": 80},                                       # too short
             {"from": 140, "to": 190, "score": 60},                                       # too long: trimmed
             {"from": 80, "to": 95, "score": 30}]
    sc = S.validate(S.parse(reply(tangents=tangents, reels=reels), SENTS, cfg), SENTS, DUR, cfg)
    assert [t["start"] for t in sc["tangents"]] == [SENTS[1].start, SENTS[20].start, SENTS[-12].start]
    assert all(t["decision"] == "cut" for t in sc["tangents"])
    assert all(t["flag"] == "side_chat" and t["ask"] for t in sc["tangents"])     # no flag given: ask
    starts = [r["start"] for r in sc["reels"]]
    assert starts == sorted(starts)
    assert SENTS[50].start in starts and SENTS[60].start not in starts and SENTS[22].start not in starts
    assert SENTS[100].start not in starts
    long = next(r for r in sc["reels"] if r["start"] == SENTS[140].start)
    assert 25 <= long["end"] - long["start"] <= 60
    by = {r["start"]: r for r in sc["reels"]}
    assert by[SENTS[50].start]["decision"] == "make" and by[SENTS[140].start]["decision"] == "make"
    assert by[SENTS[80].start]["decision"] == "skip"           # only the top `count` (2) are made
    assert not any(a["start"] < b["end"] and a["end"] > b["start"] for a in sc["reels"] for b in sc["reels"] if a is not b)
    assert sc["chapters"][0]["at"] == 0.0 and len(sc["chapters"]) >= 3


def test_validate_caps_reels_at_15():
    reels = [{"from": 10 * k, "to": 10 * k + 9, "score": k} for k in range(1, 30)]
    cfg = cfg_for(min_len=20.0)
    sc = S.validate(S.parse(reply(tangents=[], reels=reels), SENTS, cfg), SENTS, DUR, cfg)
    assert len(sc["reels"]) == 15


def test_revise_ids_carries_decisions():
    cfg = cfg_for()
    old = S.validate(S.parse(reply(), SENTS, cfg), SENTS, DUR, cfg)
    old["tangents"][0]["decision"] = "keep"
    old["reels"][0]["decision"] = "skip"
    new = S.validate(S.parse(reply(), SENTS, cfg), SENTS, DUR, cfg)
    S.revise_ids(new, old)
    assert new["tangents"][0]["decision"] == "keep" and new["reels"][0]["decision"] == "skip"
    other = S.validate(S.parse(reply(tangents=[{"from": 70, "to": 80}]), SENTS, cfg), SENTS, DUR, cfg)
    S.revise_ids(other, old)
    assert other["tangents"][0]["decision"] == "cut"           # new stretch keeps its default


def test_write_one_call_and_revision(monkeypatch):
    cfg = cfg_for()
    calls = []

    def fake(c, prompt, max_tokens=4000):
        calls.append((prompt, max_tokens))
        return reply()

    monkeypatch.setattr(llm, "ask", fake)
    sc = S.write(cfg, WORDS, {"SPEAKER_00": "Wes"})
    assert len(calls) == 1 and calls[0][1] == 8000 and sc["status"] == "proposed" and "warning" not in sc
    sc["tangents"][0]["decision"] = "keep"
    rev = S.write(cfg, WORDS, None, sc, "keep the dog story")
    assert len(calls) == 2 and "keep the dog story" in calls[1][0]
    assert rev["tangents"][0]["decision"] == "keep"
    assert [f["text"] for f in rev["feedback"]] == ["keep the dog story"]


def test_write_fallback_without_key(monkeypatch):
    monkeypatch.delenv("NO_SUCH_KEY", raising=False)
    cfg = cfg_for(api_key_env="NO_SUCH_KEY")
    sc = S.write(cfg, WORDS)
    assert "warning" in sc and sc["tangents"] == [] and sc["reels"] == []
    assert sc["title"].startswith("s0w0") and sc["chapters"][0]["at"] == 0.0 and len(sc["chapters"]) >= 3
    # failed revision keeps the previous script and its decisions
    prev = {**sc, "tangents": [{"id": "tx", "start": 40.0, "end": 70.0, "decision": "keep"}]}
    rev = S.write(cfg, WORDS, None, prev, "more")
    assert rev["tangents"][0]["decision"] == "keep" and "warning" in rev and rev["feedback"][0]["text"] == "more"


def test_clips_from_script_shape():
    cfg = cfg_for()
    sc = S.validate(S.parse(reply(), SENTS, cfg), SENTS, DUR, cfg)
    clips = S.clips_from_script(sc)
    assert [c["id"] for c in clips] == [r["id"] for r in sc["reels"] if r["decision"] == "make"]
    assert set(clips[0]) == {"id", "start", "end", "title", "hook", "category", "score", "layout", "caption", "reason"}
    assert S.clips_from_script({"reels": [{"id": "r1", "start": 1, "end": 30, "decision": "skip"}]}) == []



# --- reels v2: skip, cold open, payoff, scores, opener ---------------------------------
def v2(**kw):
    return reply(tangents=[], reels=[dict({"from": 50, "to": 62, "score": 80}, **kw)])


def test_parse_maps_skip_and_cold_open_to_gap_midpoints():
    sc = S.parse(v2(skip=[{"from": 54, "to": 56}], cold_open={"from": 58, "to": 59, "mode": "move"},
                    payoff="You will stop overtraining", scores={"standalone": 9, "hook": 0, "relevance": "3", "bogus": 5}),
                 SENTS, cfg_for())
    r = sc["reels"][0]
    a, b = r["skip"][0]
    assert a == round(max(SENTS[54].start - 0.3, (SENTS[53].end + SENTS[54].start) / 2), 3)
    assert b == round(min(SENTS[56].end + 0.3, (SENTS[56].end + SENTS[57].start) / 2), 3)
    assert SENTS[54].start - a <= reel_pad() and b - SENTS[56].end <= reel_pad()
    assert r["cold_open"] == {"start": round(max(SENTS[58].start - 0.3, (SENTS[57].end + SENTS[58].start) / 2), 3),
                              "end": round(min(SENTS[59].end + 0.3, (SENTS[59].end + SENTS[60].start) / 2), 3), "mode": "move"}
    assert r["payoff"] == "You will stop overtraining"
    assert r["scores"] == {"standalone": 5, "hook": 1, "relevance": 3}


def reel_pad():
    from podclip import reel
    return reel.EDGE_PAD + 1e-9


def test_parse_old_style_reel_has_no_new_keys():
    r = S.parse(v2(), SENTS, cfg_for())["reels"][0]
    assert not {"skip", "cold_open", "payoff", "scores"} & set(r)
    # junk items are ignored, mode defaults to repeat
    r = S.parse(v2(skip=["x", {"from": "a"}], cold_open={"from": 55, "to": 55, "mode": "weird"}), SENTS, cfg_for())["reels"][0]
    assert "skip" not in r and r["cold_open"]["mode"] == "repeat"


def test_validate_keeps_good_skip_and_cold_open_and_drops_bad_ones():
    cfg = cfg_for()
    good = S.parse(v2(skip=[{"from": 54, "to": 56}], cold_open={"from": 58, "to": 59, "mode": "repeat"}), SENTS, cfg)
    r = S.validate(good, SENTS, DUR, cfg)["reels"][0]
    assert len(r["skip"]) == 1 and r["cold_open"]["mode"] == "repeat" and r["start"] == SENTS[50].start
    # bad: skip on the first sentence, skip of one short sentence, cold open inside the skip, 3 skips
    bad = S.parse(v2(skip=[{"from": 50, "to": 51}, {"from": 55, "to": 55}, {"from": 56, "to": 57},
                           {"from": 58, "to": 59}, {"from": 60, "to": 61}],
                    cold_open={"from": 56, "to": 57, "mode": "repeat"}), SENTS, cfg)
    r = S.validate(bad, SENTS, DUR, cfg)["reels"][0]
    assert r["id"] and r["start"] == SENTS[50].start
    assert len(r.get("skip", [])) <= 2
    assert all(k[0] >= SENTS[50].end and k[1] <= SENTS[62].start for k in r.get("skip", []))
    assert "cold_open" not in r
    # a cold open at the very start is dropped, the reel stays
    c = S.parse(v2(cold_open={"from": 50, "to": 50, "mode": "move"}), SENTS, cfg)
    r = S.validate(c, SENTS, DUR, cfg)["reels"][0]
    assert "cold_open" not in r and "skip" not in r


def test_validate_70s_reel_with_15s_skip_survives_on_body_length():
    cfg = cfg_for()                                       # max_len 60
    sc = S.parse(v2(**{"to": 72}, skip=[{"from": 60, "to": 64}]), SENTS, cfg)
    r = S.validate(sc, SENTS, DUR, cfg)["reels"][0]
    from podclip import reel
    assert r["end"] - r["start"] > 60 and reel.body_duration(r) <= 60 and len(r["skip"]) == 1
    assert r["end"] == SENTS[72].end
    # without the skip the same reel is trimmed to max_len
    plain = S.validate(S.parse(v2(**{"to": 72}), SENTS, cfg), SENTS, DUR, cfg)["reels"][0]
    assert plain["end"] - plain["start"] <= 60 and plain["end"] < SENTS[72].end


def test_validate_too_short_body_drops_reel():
    cfg = cfg_for()
    sc = S.parse(v2(**{"to": 60}, skip=[{"from": 52, "to": 58}]), SENTS, cfg)   # 11 sentences ~ 33 s, minus ~18 s
    assert S.validate(sc, SENTS, DUR, cfg)["reels"] == []


def opener_sents(first="So"):
    ws = make_words()
    ws[5 * 50] = Word(ws[5 * 50].start, ws[5 * 50].end, first, ws[5 * 50].speaker)
    return ws, sentences(ws)


def test_validate_widens_start_when_reel_opens_badly():
    cfg = cfg_for()
    ws, ss = opener_sents("So")
    r = S.validate(S.parse(v2(), ss, cfg), ss, ws[-1].end, cfg)["reels"][0]
    assert r["start"] == ss[49].start and r["end"] == ss[62].end
    # no room: leave the start alone
    cfg = cfg_for(max_len=ss[62].end - ss[50].start + 1)
    r = S.validate(S.parse(v2(), ss, cfg), ss, ws[-1].end, cfg)["reels"][0]
    assert r["start"] == ss[50].start
    # a fine opener is left alone
    ws, ss = opener_sents("Stop")
    assert S.validate(S.parse(v2(), ss, cfg_for()), ss, ws[-1].end, cfg_for())["reels"][0]["start"] == ss[50].start


def test_clips_from_script_carries_v2_fields():
    cfg = cfg_for()
    sc = S.validate(S.parse(v2(**{"to": 66}, skip=[{"from": 54, "to": 56}], cold_open={"from": 58, "to": 59, "mode": "move"},
                               payoff="P", scores={"hook": 4}), SENTS, cfg), SENTS, DUR, cfg)
    c = S.clips_from_script(sc)[0]
    r = sc["reels"][0]
    assert c["skip"] == r["skip"] and c["cold_open"] == r["cold_open"] and c["payoff"] == "P" and c["scores"] == {"hook": 4}
    assert c["start"] == round(r["start"] - 0.15, 3) and c["end"] == round(r["end"] + 0.35, 3)


def test_prompt_has_reels_v2_rules():
    p = S.build_prompt(SENTS, cfg_for(), None)
    for s in ('"skip"', '"cold_open"', '"payoff"', '"scores"', "points back", "question that prompted", "spread"):
        assert s in p


# --- tighten ---------------------------------------------------------------------------
def test_tighten_tangent_cut_and_restore():
    ws = make_words(40)
    # a filler and a long pause inside the tangent, and a pause outside
    ws[100] = Word(ws[100].start, ws[100].end, "um", ws[100].speaker)
    for w in ws[120:]:
        w.start += 3.0
        w.end += 3.0
    lv = {"duration": ws[-1].end + 1, "floor_db": -60.0, "speech_db": -30.0, "gaps": []}
    tg = {"start": ws[95].start, "end": ws[134].end, "topic": "dog", "decision": "cut"}
    plain = tighten.tighten(ws, lv)
    assert any(c["kind"] == "filler" for c in plain["cuts"])
    e = tighten.tighten(ws, lv, tangents=[tg])
    tcut = [c for c in e["cuts"] if c["kind"] == "tangent"]
    assert len(tcut) == 1 and tcut[0]["text"] == "dog" and tcut[0]["id"] == E.cut_id("tangent", tg["start"])
    # edges follow word boundaries: tail padding after the last word before, head padding before the next
    assert tcut[0]["start"] == pytest.approx(ws[94].end + tighten.TAIL, abs=1e-3)
    assert tcut[0]["end"] == pytest.approx(ws[135].start - tighten.HEAD, abs=1e-3)
    inner = [c for c in e["cuts"] if c["kind"] != "tangent" and c["start"] < tcut[0]["end"] and c["end"] > tcut[0]["start"]]
    assert inner == []
    assert e["duration"] < plain["duration"] - 10
    r = tighten.tighten(ws, lv, restored={tcut[0]["id"]}, tangents=[tg])
    rc = next(c for c in r["cuts"] if c["kind"] == "tangent")
    assert rc["restored"] is True and r["duration"] > e["duration"] + 10
    # a tangent Tiff chose to keep is ignored
    k = tighten.tighten(ws, lv, tangents=[{**tg, "decision": "keep"}])
    assert not any(c["kind"] == "tangent" for c in k["cuts"])


# --- summarize -------------------------------------------------------------------------
def test_summarize_from_script_no_llm(monkeypatch):
    def boom(*a, **k):
        raise AssertionError("no LLM call")
    monkeypatch.setattr(llm, "ask", boom)
    cfg = cfg_for()
    sc = S.validate(S.parse(reply(), SENTS, cfg), SENTS, DUR, cfg)
    tg = S.cut_tangents(sc)
    lv = {"duration": DUR + 1, "floor_db": -60.0, "speech_db": -30.0, "gaps": []}
    e = tighten.tighten(WORDS, lv, tangents=tg)
    meta = summarize.from_script(sc, WORDS, e)
    assert meta["title"] == sc["title"] and meta["tags"] == ["lifting"] and meta["alternatives"] == ["A", "B", "C"]
    ch = meta["chapters"]
    assert ch[0]["at"] == 0.0 and len(ch) >= 3 and all(b["at"] - a["at"] >= 10 for a, b in zip(ch, ch[1:]))
    # the Plateaus chapter (sentence 60) sits after the cut tangent, so it moved earlier
    plateaus = next(c for c in ch if c["title"] == "Plateaus")
    assert plateaus["at"] < SENTS[60].start


# --- CLI -------------------------------------------------------------------------------
def setup_project(tmp_path, monkeypatch):
    (tmp_path / "work").mkdir()
    save(WORDS, tmp_path / "work" / "transcript.json")
    cfg = {"sources": {"wide": str(tmp_path / "src.mp4")},
           "speakers": {"left": {"source": "wide"}, "right": {"source": "wide"}},
           "speaker_map": {"SPEAKER_00": "left", "SPEAKER_01": "right"},
           "work_dir": "work", "out_dir": "out", "selection": {"api_key_env": "NO_SUCH_KEY_FOR_TEST", "count": 2}}
    s = tmp_path / "s.yaml"
    s.write_text(yaml.safe_dump(cfg))
    monkeypatch.delenv("NO_SUCH_KEY_FOR_TEST", raising=False)
    return s


def test_cli_script_and_clips(tmp_path, monkeypatch, capsys):
    s = setup_project(tmp_path, monkeypatch)
    sp = tmp_path / "work" / "script.json"
    with pytest.raises(SystemExit):                     # no script yet
        cli.main(["script", str(s), "--clips"])
    prompts = []
    monkeypatch.setattr(llm, "ask", lambda c, p, max_tokens=4000: prompts.append(p) or reply())
    cli.main(["script", str(s)])
    sc = json.loads(sp.read_text())
    assert sc["status"] == "proposed" and len(sc["reels"]) == 3 and "left: s0w0" in prompts[0]
    with pytest.raises(SystemExit):                     # not approved yet
        cli.main(["script", str(s), "--clips"])
    sc["tangents"][0]["decision"] = "keep"
    sp.write_text(json.dumps(sc))
    cli.main(["script", str(s), "--feedback", "keep the dog"])
    rev = json.loads(sp.read_text())
    assert rev["tangents"][0]["decision"] == "keep" and rev["feedback"][0]["text"] == "keep the dog"
    assert "keep the dog" in prompts[1]
    rev["status"] = "approved"
    sp.write_text(json.dumps(rev))
    cli.main(["script", str(s), "--clips"])
    clips = json.loads((tmp_path / "work" / "clips.json").read_text())
    assert [c["id"] for c in clips] == [r["id"] for r in rev["reels"] if r["decision"] == "make"] and len(clips) == 2
    for r in rev["reels"]:
        r["decision"] = "skip"
    sp.write_text(json.dumps(rev))
    with pytest.raises(SystemExit):
        cli.main(["script", str(s), "--clips"])


def test_cli_tighten_and_summarize_use_approved_script(tmp_path, monkeypatch):
    s = setup_project(tmp_path, monkeypatch)
    (tmp_path / "work" / "levels.json").write_text(json.dumps(
        {"duration": DUR + 1, "floor_db": -60.0, "speech_db": -30.0, "gaps": []}))
    cfg = cfg_for()
    sc = S.validate(S.parse(reply(), SENTS, cfg), SENTS, DUR, cfg)
    sp = tmp_path / "work" / "script.json"
    sp.write_text(json.dumps(sc))                       # proposed: ignored
    cli.main(["tighten", str(s)])
    assert not any(c["kind"] == "tangent" for c in json.loads((tmp_path / "work" / "edit.json").read_text())["cuts"])
    sc["status"] = "approved"
    sp.write_text(json.dumps(sc))
    cli.main(["tighten", str(s)])
    e = json.loads((tmp_path / "work" / "edit.json").read_text())
    assert any(c["kind"] == "tangent" for c in e["cuts"])
    monkeypatch.setattr(llm, "ask", lambda *a, **k: (_ for _ in ()).throw(AssertionError("no LLM")))
    cli.main(["summarize", str(s)])
    meta = json.loads((tmp_path / "out" / "episode.json").read_text())
    assert meta["title"] == sc["title"]


def test_script_prompt_has_brief_custom_categories_and_host_names():
    from podclip.config import Show
    cfg = cfg_for()
    cfg.show = Show(name="Lift Talk", categories=["tip", "rant"], keep="PRs",
                    hosts=[{"name": "Ann", "seat": "left"}, {"name": "Bo", "seat": "right"}])
    p = S.build_prompt(SENTS, cfg, {"SPEAKER_00": "Ann"})
    assert "Show: Lift Talk" in p and "Always keep: PRs" in p and "tip|rant|other" in p and "2 people talk" in p
    assert "coaching" not in p
    sc = S.parse(reply(), SENTS, cfg)
    assert {r["category"] for r in sc["reels"]} <= {"tip", "rant", "other"}
    assert "ABOUT THE SHOW" not in S.build_prompt(SENTS, cfg_for(), None) and "the hosts talk" in S.build_prompt(SENTS, cfg_for(), None)


# --- task 26: opening/closing trims, flagged tangents, Reels off small talk ---------------
def test_opening_and_closing_become_edge_trims_cut_without_asking():
    cfg = cfg_for()
    r = reply(tangents=[], opening={"at": 6, "topic": "Wes's shoelace"}, closing={"at": len(SENTS) - 4, "topic": "wrap-up"},
              chapters=[{"from": 0, "title": "Intro"}, {"from": 6, "title": "Welcome"}, {"from": 60, "title": "Plateaus"},
                        {"from": 120, "title": "Deloads"}])
    sc = S.validate(S.parse(r, SENTS, cfg), SENTS, DUR, cfg)
    first, last = sc["tangents"][0], sc["tangents"][-1]
    assert first["edge"] == "start" and first["start"] == 0.0 and first["end"] == SENTS[5].end
    assert first["flag"] == "pre_show" and first["ask"] is False and first["decision"] == "cut"
    assert first["topic"] == "Wes's shoelace"
    assert last["edge"] == "end" and last["start"] == SENTS[-3].start and last["end"] == round(DUR, 3)
    assert last["flag"] == "post_show" and last["decision"] == "cut"
    # the edited episode starts at the welcome, and its first chapter is Welcome, not the pre-show Intro
    lv = {"duration": DUR + 1, "floor_db": -60.0, "speech_db": -30.0, "gaps": []}
    e = tighten.tighten(WORDS, lv, tangents=S.cut_tangents(sc))
    tc = [c for c in e["cuts"] if c["kind"] == "tangent"]
    assert tc[0]["start"] == 0.0 and tc[0]["end"] >= SENTS[5].end and tc[-1]["end"] >= DUR - 0.01
    meta = summarize.from_script(sc, WORDS, e)
    assert meta["chapters"][0] == {"at": 0.0, "title": "Welcome"}


def test_edge_trims_null_out_of_range_or_too_long_are_dropped():
    cfg = cfg_for()
    for kw in ({"opening": None, "closing": None}, {"opening": {"at": 0}, "closing": {"at": len(SENTS) - 1}},
               {"opening": {"at": 1}},                                 # one sentence: 2.4 s < 3 s
               {"opening": {"at": len(SENTS) // 2}}):                  # half the recording: a model error
        sc = S.validate(S.parse(reply(tangents=[], **kw), SENTS, cfg), SENTS, DUR, cfg)
        assert not any(t.get("edge") for t in sc["tangents"]), kw
    sc = S.validate(S.parse(reply(tangents=[], opening=8), SENTS, cfg), SENTS, DUR, cfg)   # a bare index works too
    assert sc["tangents"][0]["edge"] == "start"


def test_middle_tangent_flags_decide_ask_and_default():
    cfg = cfg_for()
    tangents = [{"from": 20, "to": 25, "flag": "logistics"}, {"from": 30, "to": 35, "flag": "Side chat"},
                {"from": 40, "to": 45, "flag": "plug", "unsure": True}, {"from": 50, "to": 55, "flag": "restart"},
                {"from": 60, "to": 65, "flag": "weird"}, {"from": 70, "to": 75, "flag": "private"},
                {"from": 80, "to": 81, "flag": "logistics"}]           # 2 sentences < 10 s: dropped
    sc = S.validate(S.parse(reply(tangents=tangents, reels=[]), SENTS, cfg), SENTS, DUR, cfg)
    got = [(t["flag"], t["ask"], t["decision"]) for t in sc["tangents"]]
    assert got == [("logistics", False, "cut"), ("side_chat", True, "cut"), ("plug", True, "keep"),
                   ("restart", False, "cut"), ("side_chat", True, "cut"), ("private", True, "cut")]
    assert sc["tangents"][2]["unsure"] is True


def test_middle_tangent_overlapping_an_edge_trim_is_dropped():
    cfg = cfg_for()
    r = reply(tangents=[{"from": 3, "to": 12, "flag": "side_chat"}, {"from": 20, "to": 30}], opening={"at": 8})
    sc = S.validate(S.parse(r, SENTS, cfg), SENTS, DUR, cfg)
    assert [(t.get("edge"), t["start"]) for t in sc["tangents"]] == [("start", 0.0), (None, SENTS[20].start)]


def test_reel_overlapping_a_tangent_edge_is_shrunk_not_dropped():
    cfg = cfg_for()
    r = reply(tangents=[{"from": 20, "to": 25}], reels=[{"from": 22, "to": 40, "score": 90},
                                                       {"from": 60, "to": 75, "score": 80},
                                                       {"from": 90, "to": 110, "score": 70}])
    sc = S.validate(S.parse(r, SENTS, cfg), SENTS, DUR, cfg)
    starts = [x["start"] for x in sc["reels"]]
    assert SENTS[26].start in starts                       # moved off the tangent
    sc2 = S.validate(S.parse(reply(tangents=[{"from": 95, "to": 100}], reels=[{"from": 90, "to": 110, "score": 70}]),
                             SENTS, cfg), SENTS, DUR, cfg)
    assert sc2["reels"] == []                              # a tangent inside the Reel still drops it


def test_reel_does_not_start_or_end_on_a_bare_reaction():
    sents = sentences(make_words())
    sents[50].text, sents[51].text, sents[64].text, sents[65].text = "Yeah.", "Haha right.", "Okay, okay.", "Mm."
    cfg = cfg_for()
    sc = S.validate(S.parse(reply(tangents=[], reels=[{"from": 50, "to": 65, "score": 90}]), sents, cfg), sents, DUR, cfg)
    assert sc["reels"][0]["start"] == sents[52].start and sc["reels"][0]["end"] == sents[63].end
    assert S.is_backchannel("Right, right.") and S.is_backchannel("I know.") and not S.is_backchannel("No.")
    assert not S.is_backchannel("Yeah, deloads saved my squat.") and not S.is_backchannel("")


def test_revise_prompt_mentions_kept_trims():
    cfg = cfg_for()
    prev = S.validate(S.parse(reply(opening={"at": 6}), SENTS, cfg), SENTS, DUR, cfg)
    prev["tangents"][0]["decision"] = "keep"
    p = S.build_prompt(SENTS, cfg, previous=prev, feedback="keep the intro")
    assert "tangent [0-5]" in p and ": keep" in p and "opening or closing trim they chose to keep" in p
    new = S.validate(S.parse(reply(opening={"at": 6}), SENTS, cfg), SENTS, DUR, cfg)
    S.revise_ids(new, prev)
    assert new["tangents"][0]["edge"] == "start" and new["tangents"][0]["decision"] == "keep"
