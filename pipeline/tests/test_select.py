from podclip import select
from podclip.config import Config
from podclip.transcript import Word, sentences


def sents():
    ws = [Word(i * 0.5, i * 0.5 + 0.4, "end." if i % 20 == 19 else f"w{i}", "a") for i in range(200)]
    return sentences(ws)


def test_parse_extracts_array_from_prose():
    r = 'Sure!\n```json\n[{"start": 1, "end": 2}]\n```'
    assert select.parse(r) == [{"start": 1, "end": 2}]


def test_snap_keeps_and_normalises_fields():
    raw = [{"start": 0, "end": 30, "title": " T ", "hook": "H", "category": "Funny", "score": 120.4,
            "layout": "split", "caption": "C #x", "reason": "R"},
           {"start": 40, "end": 70, "title": "U", "hook": "Hook2", "category": "weird", "score": "abc",
            "layout": "diagonal"},
           {"start": 80, "end": 100, "score": -5, "layout": "wide", "category": "story"}]
    cs = select.snap(raw, sents(), 20, 60)
    assert [c["id"] for c in cs] == ["clip01", "clip02", "clip03"]
    a, b, c = cs
    assert (a["title"], a["category"], a["score"], a["layout"], a["caption"], a["reason"]) == \
        ("T", "funny", 100, "split", "C #x", "R")
    assert (b["category"], b["score"], b["layout"], b["caption"], b["reason"]) == \
        ("other", 50, "active_speaker", "Hook2", "")
    assert (c["score"], c["layout"], c["category"], c["hook"], c["caption"]) == (0, "wide", "story", "", "")


def test_snap_minimal_clip_gets_defaults_and_orders_by_start():
    cs = select.snap([{"start": 40, "end": 70, "title": "b"}, {"start": 0, "end": 30, "title": "a"}], sents(), 20, 60)
    assert [c["title"] for c in cs] == ["a", "b"] and cs[0]["id"] == "clip01"
    assert cs[0]["score"] == 50 and cs[0]["layout"] == "active_speaker" and cs[0]["category"] == "other"


def test_prompt_formats_and_lists_fields():
    p = select.PROMPT.format(count=5, min_len=30, max_len=90, instructions="", transcript="[0.0] a: hi.")
    for k in ("category", "score", "layout", "caption", "reason", "coaching|opinion", "split", "wide", "8 words"):
        assert k in p
    assert "[0.0] a: hi." in p and "{" in p and "{{" not in p
