from podclip import retakes
from podclip.transcript import Word


def seq(spec, t=1.0, speaker="A"):
    """spec: list of words; each 0.3 s with 0.05 s gaps."""
    out = []
    for text in spec:
        sp = speaker
        if isinstance(text, tuple):
            text, sp = text
        out.append(Word(t, t + 0.3, text, sp))
        t += 0.35
    return out


def test_restart_is_found():
    ws = seq("so we went to the- we went to the market today".split())
    r = retakes.find(ws)
    assert len(r) == 1
    assert r[0]["start"] == ws[1].start
    assert r[0]["end"] == ws[5].start
    assert "we went to" in r[0]["text"]


def test_emphasis_repeat_kept():
    ws = seq(["It", "was", "good.", "It", "was", "good.", "Really", "good", "stuff"])
    assert retakes.find(ws) == []


def test_retake_phrase():
    ws = seq("we met in paris. and then we went to the beach scratch that we went to rome".split())
    r = retakes.find(ws)
    assert any(x["text"] == "scratch that" for x in r)
    p = next(x for x in r if x["text"] == "scratch that")
    assert p["start"] == ws[4].start  # "and": start of the abandoned sentence
    assert p["end"] == ws[13].start   # first word after the phrase


def test_phrase_case_and_punctuation_insensitive():
    ws = seq(["Okay,", "Let", "me", "Start", "over!", "Hello", "there"])
    assert [x["text"] for x in retakes.find(ws)] == ["let me start over"]


def test_different_speakers_not_matched():
    ws = seq(["we", "went", "to", "the"]) + seq([("we", "B"), ("went", "B"), ("to", "B"), ("the", "B")], t=3.0)
    assert retakes.find(ws) == []


def test_too_far_apart_not_matched():
    ws = seq(["we", "went", "to"] + [f"w{n}" for n in range(13)] + ["we", "went", "to", "y"])
    assert retakes.find(ws) == []


def test_fillers_ignored_and_single_word_stutter_left_alone():
    ws = seq("we um went uh to the we went to the shop".split())
    assert len(retakes.find(ws)) == 1
    assert retakes.find(seq("I- I think the, the dog barked".split())) == []


def test_two_thoughts_with_the_same_opening_are_not_a_restart():
    # no hesitation and no cut-off mark: "I think" twice is two thoughts
    assert retakes.find(seq("I think it's great and I think we should go".split())) == []
    # a finished sentence is not abandoned
    assert retakes.find(seq("We went there. We went back the next day too".split())) == []


def test_restart_after_a_pause_is_found():
    ws = seq("so we went to the".split()) + seq("we went to the market".split(), t=3.0)
    assert len(retakes.find(ws)) == 1
