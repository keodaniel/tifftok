from podclip import reel
from podclip.transcript import Word


def words(n=40, step=1.0, dur=0.6):
    return [Word(i * step, i * step + dur, f"w{i}", "a") for i in range(n)]


def test_old_clip_plays_start_to_end():
    c = {"start": 10.0, "end": 40.0}
    assert reel.keep(c) == [[10.0, 40.0]]
    assert reel.pieces(c) == [[10.0, 40.0]]
    assert reel.duration(c) == reel.body_duration(c) == 30.0


def test_skip_splits_body_and_unsorted_skips_are_sorted():
    c = {"start": 0, "end": 60, "skip": [[40, 45], [10, 20]]}
    assert reel.keep(c) == [[0, 10], [20, 40], [45, 60]]
    assert reel.duration(c) == 45


def test_cold_open_repeat_and_move():
    c = {"start": 0, "end": 60, "skip": [[10, 20]], "cold_open": {"start": 30, "end": 36, "mode": "repeat"}}
    assert reel.pieces(c) == [[30, 36], [0, 10], [20, 60]]
    assert reel.duration(c) == 6 + 50 and reel.body_duration(c) == 50
    m = {**c, "cold_open": {"start": 30, "end": 36, "mode": "move"}}
    assert reel.pieces(m) == [[30, 36], [0, 10], [20, 30], [36, 60]]
    assert reel.duration(m) == 50 and reel.body_duration(m) == 44


def test_tiny_pieces_dropped_and_bad_inputs_ignored():
    c = {"start": 0, "end": 30, "skip": [[0.1, 29.9], ["x", 3], [5, 5], None]}
    assert reel.keep(c) == []                      # the 0.1 s slivers are dropped
    assert reel.pieces({"start": 0, "end": 10, "cold_open": {"start": "a", "end": 3}}) == [[0, 10]]
    assert reel.pieces({"start": 0, "end": 10, "cold_open": {"start": 3, "end": 5, "mode": "weird"}})[0] == [3, 5]


def test_normalise_drops_bad_skips_and_keeps_clip():
    c = {"start": 0, "end": 60, "skip": [[5, 6], [0, 10], [50, 60], [20, 30]]}
    n = reel.normalise(c)
    assert n["skip"] == [[20, 30]] and n["cold_open"] is None
    assert n["start"] == 0 and n["end"] == 60


def test_normalise_merges_overlaps_and_caps_count():
    c = {"start": 0, "end": 100, "skip": [[10, 20], [18, 30], [40, 45], [60, 70]]}
    assert reel.normalise(c)["skip"] == [[10, 30], [40, 45], [60, 70]]
    assert reel.normalise(c, max_skips=reel.MAX_SKIPS)["skip"] == [[10, 30], [40, 45]]


def test_normalise_cold_open_limits():
    base = {"start": 0, "end": 60, "skip": [[10, 20]]}
    ok = reel.normalise({**base, "cold_open": {"start": 30, "end": 36, "mode": "move"}})
    assert ok["cold_open"] == {"start": 30, "end": 36, "mode": "move"}
    for bad in ({"start": 30, "end": 30.5, "mode": "repeat"},      # too short
                {"start": 30, "end": 50, "mode": "repeat"},        # too long
                {"start": 0.5, "end": 5, "mode": "repeat"},        # already the opening
                {"start": 12, "end": 18, "mode": "repeat"},        # inside a skip
                {"start": 55, "end": 70, "mode": "repeat"}):       # past the end
        assert reel.normalise({**base, "cold_open": bad})["cold_open"] is None
    assert reel.normalise({**base, "cold_open": {"start": 30, "end": 36, "mode": "x"}})["cold_open"]["mode"] == "repeat"


def test_normalise_snaps_to_word_gaps():
    ws = words()
    n = reel.normalise({"start": 0, "end": 40, "skip": [[10.1, 19.8]]}, ws)
    a, b = n["skip"][0]
    assert a == 9.8 and b == 19.8       # gap before w10 (9.6..10): midpoint 9.8; after w19 (19.6..20): 19.8
    assert 9.6 <= a <= 10.0 and 19.6 <= b <= 20.0


def test_gap_edge_limits():
    ws = [Word(0, 0.5, "a", "a"), Word(5, 5.5, "b", "a")]
    assert reel.gap_edge(ws, 5.0, "before") == 4.7       # midpoint 2.75 is further than EDGE_PAD: capped
    assert reel.gap_edge(ws, 0.5, "after") == 0.8
    assert reel.gap_edge(ws, 5.5, "after") == 5.65       # last word: half the pad
    assert reel.gap_edge(ws, 0.0, "before") == -0.15     # first word: half the pad
    assert reel.gap_edge([], 3.0, "after") == 3.0


def test_opens_badly():
    ws = [Word(0, 0.4, "So,", "a"), Word(0.5, 0.9, "we", "a"), Word(1, 1.4, "Exactly!", "a"), Word(1.5, 1.9, "go", "a")]
    assert reel.opens_badly(ws, 0.0)
    assert not reel.opens_badly(ws, 0.4)       # first word by midpoint is "we"
    assert reel.opens_badly(ws, 0.95)
    assert not reel.opens_badly(ws, 1.5)
    assert not reel.opens_badly(ws, 99)
    assert not reel.opens_badly([], 0)
