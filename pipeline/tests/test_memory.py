from podclip import select
from podclip.brief import brief, posted_block
from podclip.config import Config, Show
from podclip.memory import clean_pick, drop_posted, scrub
from podclip.transcript import Word


def test_scrub_word_hashtag_and_phrase():
    assert scrub("Why the grind is overrated #grind", ["grind"]) == "Why the is overrated"
    assert scrub("Total game changer, honestly", ["game changer"]) == "Total, honestly"
    assert scrub("Grinding is fine", ["grind"]) == "Grinding is fine"  # whole word only


def test_scrub_tidies_spaces_and_punctuation():
    assert scrub("A  bad  idea ,", ["bad"]) == "A idea,"
    assert scrub("bad: the plan", ["bad"]) == "the plan"
    assert scrub("keep it", []) == "keep it"


def test_clean_pick_and_empty_hook_falls_back_to_title():
    p = clean_pick({"title": "Real talk", "hook": "Grind", "caption": "All #grind"}, ["grind"])
    assert p == {"title": "Real talk", "hook": "Real talk", "caption": "All"}


def test_drop_posted():
    posted = [{"title": "Why You Stopped Progressing!", "start": 0, "end": 0, "this_episode": False},
              {"title": "Other", "start": 100, "end": 140, "this_episode": True},
              {"title": "Elsewhere", "start": 200, "end": 240, "this_episode": False}]
    picks = [{"title": "why you stopped progressing", "start": 500, "end": 540},
             {"title": "Fresh", "start": 120, "end": 160},
             {"title": "Fresh2", "start": 210, "end": 250},
             {"title": "Fresh3", "start": 300, "end": 340}]
    kept, dropped = drop_posted(picks, posted)
    assert [p["title"] for p in dropped] == ["why you stopped progressing", "Fresh"]
    assert [p["title"] for p in kept] == ["Fresh2", "Fresh3"]


def test_brief_lines_only_when_set():
    assert brief(Config(sources={}, speakers={})) == ""
    cfg = Config(sources={}, speakers={})
    cfg.show = Show(name="X", audience="Busy people", avoid="politics", banned_words=["grind", "hustle"],
                    title_examples=["One", "Two"])
    b = brief(cfg)
    assert "Audience: Busy people" in b and "Avoid: politics" in b
    assert "Never use these words: grind, hustle" in b and "Titles this show liked: One | Two" in b
    assert "Audience" not in brief(Config(sources={}, speakers={}, show=Show(name="X")))


def test_posted_block():
    cfg = Config(sources={}, speakers={})
    assert posted_block(cfg) == ""
    cfg.show = Show(posted=[{"title": f"T{i}", "start": 0, "end": 1, "this_episode": False} for i in range(40)])
    blk = posted_block(cfg)
    assert "ALREADY POSTED" in blk and "- T0" in blk and "- T29" in blk and "T30" not in blk


def test_select_prompt_has_posted_and_post_checks(monkeypatch, capsys):
    cfg = Config(sources={}, speakers={})
    cfg.show = Show(banned_words=["grind"], posted=[{"title": "Old moment", "start": 0, "end": 0, "this_episode": False}])
    cfg.selection.min_len, cfg.selection.max_len = 20, 60
    seen = {}
    reply = ('[{"start": 0, "end": 30, "title": "Old moment", "hook": "h"},'
             ' {"start": 40, "end": 70, "title": "The grind", "hook": "grind"}]')
    monkeypatch.setattr(select, "ask", lambda c, p: seen.setdefault("p", p) and reply)
    words = [Word(i * 0.5, i * 0.5 + 0.4, "end." if i % 20 == 19 else f"w{i}", "SPEAKER_00") for i in range(200)]
    out = select.select(cfg, words)
    assert "ALREADY POSTED" in seen["p"] and "- Old moment" in seen["p"]
    assert [c["title"] for c in out] == ["The"] and out[0]["hook"] == "The"
    assert "Old moment" in capsys.readouterr().err


def test_script_write_applies_memory(monkeypatch):
    from podclip import script as S
    from podclip.transcript import sentences
    cfg = Config(sources={}, speakers={})
    cfg.selection.min_len, cfg.selection.max_len = 20, 60
    cfg.show = Show(banned_words=["grind"], posted=[{"title": "Old moment", "start": 0, "end": 0, "this_episode": False}])
    words = [Word(i * 0.5, i * 0.5 + 0.4, "end." if i % 4 == 3 else f"w{i}", "A") for i in range(400)]
    sents = sentences(words)
    import json
    reply = json.dumps({"title": "The grind", "alternatives": ["grind", "Fine"],
                        "reels": [{"from": 0, "to": 30, "title": "Old moment", "score": 90},
                                  {"from": 40, "to": 70, "title": "New one", "hook": "grind", "score": 80}]})
    seen = {}
    monkeypatch.setattr(S.llm, "ask", lambda c, p, **k: seen.setdefault("p", p) and reply)
    out = S.write(cfg, words)
    assert "ALREADY POSTED" in seen["p"]
    assert out["title"] == "The" and out["alternatives"] == ["Fine"]
    assert [r["title"] for r in out["reels"]] == ["New one"] and out["reels"][0]["hook"] == "New one"
