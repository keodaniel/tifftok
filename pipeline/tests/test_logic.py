from podclip import captions, shots
from podclip.config import Captions, Rules
from podclip.config import Brand
from podclip.render import REELS_SAFE, fit, logo_position
from podclip.select import snap
from podclip.transcript import Word, from_whisperx, sentences

R = Rules()


def talk(spk, start, end, n=None):
    """Evenly spaced words for one speaker."""
    n = n or max(1, int((end - start) * 2.5))
    step = (end - start) / n
    return [Word(start + i * step, start + (i + 1) * step - 0.05, f"w{i}", spk) for i in range(n)]


def check_cover(sl, cs, ce):
    assert sl[0].start == cs and sl[-1].end == ce
    for a, b in zip(sl, sl[1:]):
        assert a.end == b.start
        assert not a.same_view(b)


def test_alternating_long_turns_cut_with_lead():
    w = talk("a", 0, 8) + talk("b", 8.3, 16) + talk("a", 16.2, 24)
    sl = shots.plan(w, 0, 24, R, "a")
    check_cover(sl, 0, 24)
    assert [s.speakers for s in sl] == [["a"], ["b"], ["a"]]
    assert abs(sl[1].start - (8.3 - R.lead)) < 1e-6


def test_backchannel_does_not_cut():
    w = talk("a", 0, 6) + [Word(6.2, 6.5, "yeah", "b")] + talk("a", 6.7, 14)
    sl = shots.plan(w, 0, 14, R, "a")
    assert len(sl) == 1 and sl[0].speakers == ["a"]


def test_rapid_exchange_goes_dual_then_back():
    w = talk("a", 0, 6)
    t = 6.2
    for i in range(6):  # six ~1.2s turns, alternating
        w += talk("b" if i % 2 == 0 else "a", t, t + 1.1, 3)
        t += 1.3
    w += talk("a", t, t + 8)
    sl = shots.plan(w, 0, t + 8, R, "a")
    check_cover(sl, 0, round(t + 8, 3))
    duals = [s for s in sl if s.layout == "dual"]
    assert len(duals) == 1 and duals[0].speakers == ["a", "b"]
    assert sl[-1].layout == "single" and sl[-1].speakers == ["a"]


def test_min_shot_enforced():
    w = talk("a", 0, 5) + talk("b", 5.1, 6.0, 4) + talk("a", 6.1, 12)
    sl = shots.plan(w, 0, 12, R, "a")
    check_cover(sl, 0, 12)
    assert all(s.dur >= R.min_shot for s in sl)


def test_no_words_uses_default():
    sl = shots.plan([], 10, 20, R, "host")
    assert len(sl) == 1 and sl[0].speakers == ["host"]


def test_fit_aspect_and_bounds():
    w, h, x, y = fit([800, 200, 400, 400], 9 / 16, 1920, 1080)
    assert abs(w / h - 9 / 16) < 0.01 and x + w <= 1920 and y + h <= 1080 and h <= 1080
    w, h, x, y = fit(None, 9 / 16, 1920, 1080)
    assert h == 1080 and x == (1920 - w) // 2 // 2 * 2 or abs(x - (1920 - w) / 2) <= 2
    w, h, x, y = fit([1800, 0, 120, 120], 1.125, 1920, 1080)  # near the right edge
    assert x + w <= 1920


def test_captions_highlight_each_word():
    w = [Word(0.0, 0.3, "Hello", "a"), Word(0.35, 0.7, "world.", "a"), Word(1.0, 1.3, "Next", "b")]
    ass = captions.build(w, 0, 2, Captions(highlight="FFD400"), 1080, 1920)
    events = [l for l in ass.splitlines() if l.startswith("Dialogue")]
    assert len(events) == 3
    assert "{\\c&H00D4FF&}HELLO{\\r} WORLD." in events[0]
    assert "HELLO {\\c&H00D4FF&}WORLD.{\\r}" in events[1]


def test_sentences_and_snap():
    w = talk("a", 0, 10)
    w[9].text = "end."
    w += talk("a", 10.2, 40)
    w[-1].text = "done."
    sents = sentences(w)
    assert sents[0].end == w[9].end
    clips = snap([{"start": 1.5, "end": 38, "title": "t"}, {"start": 5, "end": 6}], sents, 25, 60)
    assert len(clips) == 1 and clips[0]["start"] == 0 and clips[0]["id"] == "clip01"


def test_whisperx_normalize_fills_gaps():
    r = {"segments": [{"start": 0, "end": 2, "speaker": "S0",
                       "words": [{"word": "I", "start": 0, "end": 0.2, "speaker": "S0"},
                                 {"word": "2024"}, {"word": "ok", "start": 1.5, "end": 2}]}]}
    ws = from_whisperx(r)
    assert [x.text for x in ws] == ["I", "2024", "ok"]
    assert all(x.speaker == "S0" for x in ws) and ws[1].start >= ws[0].end


def test_logo_default_clear_of_reels_ui():
    b = Brand()
    assert b.logo_corner == "tl"
    x, y = logo_position(b.logo_corner, b.logo_margin)
    assert int(x) >= REELS_SAFE["left"] and int(y) >= REELS_SAFE["top"]
    assert int(x) + b.logo_width <= 1080 - REELS_SAFE["right"]


def test_logo_corners_never_inside_reels_ui():
    assert logo_position("tl", 0) == ("65", "250")
    assert logo_position("tr", 48) == ("W-w-184", "250")
    assert logo_position("bl", 48) == ("65", "H-h-422")
    assert logo_position("br", 300) == ("W-w-300", "H-h-422")
    assert logo_position("tl", 65, 0.5) == ("32", "125")  # preview scale


def test_default_style_is_neutral():
    """Bundled Anton font, yellow highlight and dark hook box; the font file ships with the package."""
    from podclip import render
    from podclip.config import Brand
    ass = captions.build([Word(0.0, 0.3, "Hi", "a")], 0, 1, Captions(), 1080, 1920)
    assert "Style: Default,Anton,112,&H00FFFFFF,&H000AD6FF," in ass
    hook = captions.brand({"hook": "Big lift"}, Brand(), 1080, 1920, 10)
    style = next(l for l in hook.splitlines() if l.startswith("Style: Hook"))
    assert style.startswith("Style: Hook,Anton,96,&H00FFFFFF,") and "&H001E1C1C" in style
    assert ",0,0,0,0,100,100,0,0,4," in style  # not faux-bold, upright (italic overhangs the box), one box
    assert (render.FONTS / "Anton-Regular.ttf").is_file()


def test_hook_normal_position_without_logo():
    from podclip.config import Brand
    hook = captions.brand({"hook": "Big lift"}, Brand(), 1080, 1920, 10)
    style = next(l for l in hook.splitlines() if l.startswith("Style: Hook"))
    assert style.endswith(",8,60,60,300,1")  # top centre, hook_margin_v
