import json

from podclip import llm, summarize
from podclip.config import Config
from podclip.transcript import Word


def make_words(n_sent=60, per=5, step=0.4):
    """Sentences of 5 words, 0.4 s per word, 0.6 s gap between sentences -> sentence i starts at i*2.6."""
    ws, t = [], 0.0
    for i in range(n_sent):
        for j in range(per):
            ws.append(Word(t, t + 0.3, f"s{i}w{j}" + ("." if j == per - 1 else ""), "SPEAKER_00"))
            t += 0.4
        t += 0.6
    return ws


def edit_for(ws, cuts=()):
    end = ws[-1].end
    keep, pos = [], 0.0
    for c in sorted(cuts, key=lambda c: c["start"]):
        keep.append([pos, c["start"]])
        pos = c["end"]
    keep.append([pos, end])
    return {"keep": keep, "cuts": list(cuts)}


def test_validate_chapters_rules():
    starts = [i * 2.6 for i in range(60)]
    raw = [{"at": 3.0, "title": " Hello "}, {"at": 50.2, "title": "A"}, {"at": 53, "title": "too close"},
           {"at": 90, "title": "B"}, {"at": 500, "title": "beyond"}, {"at": 120, "title": ""}]
    out = summarize.validate_chapters(raw, 156.0, starts)
    ats = [c["at"] for c in out]
    assert ats[0] == 0.0 and out[0]["title"] == "Hello"
    assert ats == sorted(ats) and all(b - a >= 10 for a, b in zip(ats, ats[1:]))
    assert all(a in starts or a == 0 for a in ats) and all(a < 156 for a in ats)
    assert [c["title"] for c in out] == ["Hello", "A", "B"]
    assert len(out) >= 3


def test_validate_chapters_fallback_and_short():
    starts = [i * 2.6 for i in range(60)]
    out = summarize.validate_chapters([{"at": 5, "title": "x"}], 156.0, starts)
    assert len(out) >= 3 and out[0] == {"at": 0.0, "title": "Intro"} and out[1]["title"].startswith("Part")
    assert all(b["at"] - a["at"] >= 10 for a, b in zip(out, out[1:]))
    assert summarize.validate_chapters([], 20.0, [0, 5]) == [{"at": 0.0, "title": "Intro"}]
    assert summarize.validate_chapters(None, 20.0, [0, 5])[0]["at"] == 0.0


def test_prompt_excludes_cut_words_and_uses_edited_time(monkeypatch):
    ws = make_words()
    # cut sentence 10 (source 26.0-28.0) entirely: 2.0 s removed
    cut = {"id": "c1", "start": 25.9, "end": 28.5, "kind": "pause", "text": "", "restored": False}
    restored = {"id": "c2", "start": 60.0, "end": 62.0, "kind": "pause", "text": "", "restored": True}
    edit = edit_for(ws, [cut])
    edit["cuts"].append(restored)
    seen = {}

    def fake(cfg, prompt, max_tokens=4000):
        seen["p"] = prompt
        return "```json\n" + json.dumps({"title": " T ", "alternatives": ["a", "b"], "summary": "S.",
                                         "chapters": [{"at": 0, "title": "Intro"}, {"at": 40, "title": "X"},
                                                      {"at": 80, "title": "Y"}], "tags": ["#Lift", "x y"]}) + "\n```"
    monkeypatch.setattr(llm, "ask", fake)
    meta = summarize.summarize(Config(sources={}, speakers={}), ws, edit)
    p = seen["p"]
    assert "s10w0" not in p and "s9w0" in p and "s11w0" in p
    # sentence 11 starts at source 28.6, edited 28.6 - 2.6 = 26.0 -> [00:26]
    assert "[00:26] " in p and "s11w0" in p.split("[00:26]")[1].split("\n")[0]
    assert meta["title"] == "T" and meta["alternatives"] == ["a", "b"] and meta["tags"] == ["Lift", "xy"]
    assert "warning" not in meta
    ats = [c["at"] for c in meta["chapters"]]
    assert ats[0] == 0 and len(ats) >= 3 and all(b - a >= 10 for a, b in zip(ats, ats[1:]))
    assert ats[-1] < edit["keep"][-1][1]


def test_description_format():
    meta = {"summary": "Para.", "chapters": [{"at": 0, "title": "Intro"}, {"at": 75, "title": "Mid"},
                                             {"at": 3725, "title": "End"}], "tags": ["strength", "#coaching"]}
    assert summarize.description(meta) == "Para.\n\n0:00 Intro\n1:15 Mid\n1:02:05 End\n\n#strength #coaching"
    assert summarize.stamp(3600) == "1:00:00" and summarize.stamp(59.9) == "0:59"


def test_fallback_when_llm_raises(monkeypatch):
    ws = make_words()

    def boom(cfg, prompt, max_tokens=4000):
        raise OSError("network down")
    monkeypatch.setattr(llm, "ask", boom)
    meta = summarize.summarize(Config(sources={}, speakers={}), ws, edit_for(ws))
    assert "warning" in meta and meta["alternatives"] == [] and meta["summary"] == ""
    assert meta["title"].startswith("s0w0") and len(meta["chapters"]) >= 3 and meta["chapters"][0]["at"] == 0


def test_fallback_when_no_api_key(monkeypatch):
    monkeypatch.delenv("ANTHROPIC_API_KEY", raising=False)
    ws = make_words()
    meta = summarize.summarize(Config(sources={}, speakers={}), ws, edit_for(ws))
    assert "warning" in meta and meta["chapters"]


def test_parse_json_tolerant():
    assert llm.parse_json('Sure {"a": [1]} ok') == {"a": [1]}
    assert llm.parse_json("```json\n[1, 2]\n```") == [1, 2]
