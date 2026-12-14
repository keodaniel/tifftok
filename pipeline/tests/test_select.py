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
    p = select.PROMPT.format(count=5, min_len=30, max_len=90, instructions="", transcript="[0.0] a: hi.",
                             brief="", categories="advice|opinion", people="the hosts")
    for k in ("category", "score", "layout", "caption", "reason", "advice|opinion", "split", "wide", "8 words"):
        assert k in p
    assert "[0.0] a: hi." in p and "{" in p and "{{" not in p


def _show_cfg():
    from podclip.config import Show, Speaker
    cfg = Config(sources={}, speakers={"a": Speaker(source="s"), "b": Speaker(source="s")},
                 speaker_map={"SPEAKER_00": "a", "SPEAKER_01": "b"})
    cfg.show = Show(name="Lift Talk", about="Strength training chat", tone="dry", categories=["tip", "rant"],
                    hashtags=["lifting"], keep="PR attempts", cut="sponsor reads",
                    hosts=[{"name": "Ann", "seat": "left"}, {"name": "Bo", "seat": "right"}])
    return cfg


def test_prompt_includes_show_brief_categories_and_host_names(monkeypatch):
    cfg, seen = _show_cfg(), {}
    monkeypatch.setattr(select, "ask", lambda c, p: seen.setdefault("p", p) and "[]")
    select.select(cfg, [Word(i * 0.5, i * 0.5 + 0.4, "end." if i % 20 == 19 else f"w{i}", "SPEAKER_00") for i in range(40)])
    p = seen["p"]
    for k in ("Show: Lift Talk", "About: Strength training chat", "Tone: dry", "Always keep: PR attempts",
              "Always cut: sponsor reads", "#lifting", "Hosts: Ann, Bo", "tip|rant|other", "2 people", "Ann:"):
        assert k in p, k
    assert "coaching" not in p


def test_unset_show_has_no_brief_and_unknown_category_becomes_other():
    from podclip.brief import brief, categories
    cfg = Config(sources={}, speakers={})
    assert brief(cfg) == "" and categories(cfg) == ("advice", "opinion", "story", "funny", "other")
    raw = [{"start": 0, "end": 30, "category": "coaching"}, {"start": 40, "end": 70, "category": "tip"}]
    cs = select.snap(raw, sents(), 20, 60, categories(_show_cfg()))
    assert [c["category"] for c in cs] == ["other", "tip"]


def test_config_loads_show_section(tmp_path):
    from podclip import config
    f = tmp_path / "s.yaml"
    f.write_text("sources: {a: x.mp4}\nspeakers: {l: {source: a}}\nshow:\n  name: N\n  keep: k\n"
                 "  hosts: [{name: A, seat: left}]\n")
    cfg = config.load(f)
    assert cfg.show.name == "N" and cfg.show.keep == "k" and cfg.show.hosts == [{"name": "A", "seat": "left"}]
    assert cfg.show.categories[-1] == "other"


def test_snap_carries_payoff_and_clamped_scores():
    raw = [{"start": 0, "end": 30, "payoff": " You stop overtraining ",
            "scores": {"standalone": 9, "hook": 0, "relevance": "3", "quotability": "x", "extra": 5}},
           {"start": 40, "end": 70, "payoff": "", "scores": "bad"}]
    a, b = select.snap(raw, sents(), 20, 60)
    assert a["payoff"] == "You stop overtraining"
    assert a["scores"] == {"standalone": 5, "hook": 1, "relevance": 3}
    assert "payoff" not in b and "scores" not in b


def _opener_sents(first):
    ws = [Word(i * 0.5, i * 0.5 + 0.4, "end." if i % 20 == 19 else f"w{i}", "a") for i in range(200)]
    ws[40] = Word(ws[40].start, ws[40].end, first, "a")        # first word of the sentence starting at 20 s
    return sentences(ws)


def test_snap_widens_start_when_opening_on_a_back_pointing_word():
    ss = _opener_sents("So,")
    plain = select.snap([{"start": 20, "end": 45}], _opener_sents("Stop"), 20, 60)[0]
    c = select.snap([{"start": 20, "end": 45}], ss, 20, 60)[0]
    prev = max(s.start for s in ss if s.start < plain["start"])
    assert abs(c["start"] - (prev - 0.15)) < 1e-6 and c["end"] == plain["end"]   # one sentence earlier (snap pads 0.15)
    # too long once widened (beyond max_len * 1.25): stays put
    c = select.snap([{"start": 20, "end": 45}], ss, 20, 25)[0]
    assert c["start"] == 19.85
    # a clean opener is untouched
    assert select.snap([{"start": 20, "end": 45}], _opener_sents("Stop"), 20, 60)[0]["start"] == 19.85


def test_prompt_has_picking_rules_payoff_and_scores():
    p = select.PROMPT.format(count=5, min_len=30, max_len=90, instructions="", transcript="x",
                             brief="", categories="advice|opinion", people="the hosts")
    for s in ("payoff", "scores", "points back", "question that prompted", "spread"):
        assert s in p
