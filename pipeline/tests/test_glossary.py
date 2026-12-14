import json

from podclip import glossary
from podclip.transcript import Word, load, save


def W(text, a, b, sp="S0"):
    return Word(a, b, text, sp)


def texts(ws):
    return [w.text for w in ws]


def test_multi_word_key_keeps_punctuation_and_case_insensitive():
    ws = [W("Hi", 0, 1), W("JO", 1, 1.5), W("Smith,", 1.5, 2), W("said", 2, 3)]
    out = glossary.apply(ws, {"jo smith": "Jo Smyth"})
    assert texts(out) == ["Hi", "Jo", "Smyth,", "said"]
    assert [(w.start, w.end) for w in out] == [(0, 1), (1, 1.5), (1.5, 2), (2, 3)]


def test_single_word_leading_and_trailing_punctuation():
    out = glossary.apply([W('("jo,', 0, 1)], {"jo": "Joe"})
    assert texts(out) == ['("Joe,']


def test_longest_key_wins_and_outside_words_untouched():
    ws = [W("jo", 0, 1), W("smith", 1, 2), W("jo", 2, 3)]
    out = glossary.apply(ws, {"jo": "Joe", "jo smith": "Jo Smyth"})
    assert texts(out) == ["Jo", "Smyth", "Joe"]
    assert out[2] is ws[2] or out[2].text == "Joe"
    keep = [W("x", 0, 1)]
    assert glossary.apply(keep, {"jo": "Joe"})[0] is keep[0]


def test_fewer_words_last_spans_to_end():
    ws = [W("jo", 0, 1, "A"), W("smith", 1, 2, "B"), W("ok", 2, 3)]
    out = glossary.apply(ws, {"jo smith": "Smyth"})
    assert texts(out) == ["Smyth", "ok"]
    assert (out[0].start, out[0].end, out[0].speaker) == (0, 2, "A")


def test_more_words_split_time_monotonic_inside_span():
    ws = [W("before", 0, 1), W("josmith,", 1, 3), W("after", 3, 4)]
    out = glossary.apply(ws, {"josmith": "Jo Van Smyth"})
    assert texts(out) == ["before", "Jo", "Van", "Smyth,", "after"]
    mid = out[1:4]
    assert mid[0].start == 1 and mid[-1].end == 3
    assert all(a.end <= b.start + 1e-9 for a, b in zip(out, out[1:]))
    assert all(w.start < w.end for w in out)


def test_empty_glossary_is_identity():
    ws = [W("a", 0, 1)]
    assert glossary.apply(ws, {}) == ws


def test_prompt_terms():
    assert glossary.prompt_terms({"a b": "Jo Smyth", "c": "jo smyth", "d": "Zed"}) == "Jo Smyth, Zed."
    assert glossary.prompt_terms({}) == ""
    assert glossary.prompt_terms({str(i): f"N{i}" for i in range(50)}, limit=2) == "N0, N1."


def test_refresh_creates_raw_idempotent_and_picks_up_edits(tmp_path):
    save([W("jo", 0, 1), W("smith", 1, 2)], tmp_path / "transcript.json")
    glossary.refresh(tmp_path, {"jo smith": "Jo Smyth"})
    assert (tmp_path / "transcript.raw.json").exists()
    assert texts(load(tmp_path / "transcript.raw.json")) == ["jo", "smith"]
    assert texts(load(tmp_path / "transcript.json")) == ["Jo", "Smyth"]
    first = (tmp_path / "transcript.json").read_text()
    glossary.refresh(tmp_path, {"jo smith": "Jo Smyth"})
    assert (tmp_path / "transcript.json").read_text() == first
    # edited glossary is applied from the raw words, not from the already-applied text
    glossary.refresh(tmp_path, {"jo smith": "Joe Smythe", "smyth": "Nope"})
    assert texts(load(tmp_path / "transcript.json")) == ["Joe", "Smythe"]
    glossary.refresh(tmp_path, {})
    assert texts(load(tmp_path / "transcript.json")) == ["jo", "smith"]


def test_refresh_noop_without_glossary_and_raw(tmp_path):
    save([W("jo", 0, 1)], tmp_path / "transcript.json")
    before = (tmp_path / "transcript.json").read_text()
    glossary.refresh(tmp_path, {})
    assert not (tmp_path / "transcript.raw.json").exists()
    assert (tmp_path / "transcript.json").read_text() == before
    glossary.refresh(tmp_path / "missing", {"a": "b"})  # no transcript at all: nothing happens
    json.loads(before)
