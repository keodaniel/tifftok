"""Word-by-word highlighted captions as an ASS subtitle file (burned in by ffmpeg's ass filter)."""
from __future__ import annotations

import re
from dataclasses import replace

from .config import Brand, Captions
from .transcript import Word


def _ass_color(rgb: str) -> str:
    rgb = rgb.lstrip("#")
    return f"&H00{rgb[4:6]}{rgb[2:4]}{rgb[0:2]}".upper()


def _ts(t: float) -> str:
    t = max(0.0, t)
    cs = int(round(t * 100))
    return f"{cs // 360000}:{cs // 6000 % 60:02d}:{cs // 100 % 60:02d}.{cs % 100:02d}"


def _clean(text: str, upper: bool) -> str:
    text = text.replace("\\", "/").replace("{", "(").replace("}", ")")
    return text.upper() if upper else text


_BREAK = re.compile(r"[.?!,;:…]['\")\]]*$")


def lines(words: list[Word], c: Captions, max_gap: float = 0.8) -> list[list[Word]]:
    out: list[list[Word]] = []
    cur: list[Word] = []
    for w in words:
        if cur:
            chars = sum(len(x.text) + 1 for x in cur) + len(w.text)
            if (len(cur) >= c.max_words or chars > c.max_chars
                    or w.start - cur[-1].end > max_gap or w.speaker != cur[-1].speaker):
                out.append(cur)
                cur = []
        cur.append(w)
        if _BREAK.search(w.text):
            out.append(cur)
            cur = []
    if cur:
        out.append(cur)
    return out


def apply_overrides(words: list[Word], overrides: dict | None) -> list[Word]:
    """Word i takes overrides[str(i)] as its text; "" drops it. Bad keys/values are ignored."""
    if not overrides:
        return list(words)
    out = []
    for i, w in enumerate(words):
        t = overrides.get(str(i))
        if t is None or not isinstance(t, str):
            out.append(w)
        elif t.strip():
            out.append(replace(w, text=t.strip()))
    return out


def build(words: list[Word], cs: float, ce: float, c: Captions, width: int, height: int,
          overrides: dict | None = None) -> str:
    ws = [w for w in apply_overrides(words, overrides) if w.end > cs and w.start < ce]
    hi = _ass_color(c.highlight)
    hi_tag = "&H" + hi[4:] + "&"  # override tags use &HBBGGRR&
    head = f"""[Script Info]
ScriptType: v4.00+
PlayResX: {width}
PlayResY: {height}
WrapStyle: 0
ScaledBorderAndShadow: yes

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,{c.font},{c.size},{_ass_color(c.color)},{hi},&H00000000,&H80000000,{-1 if c.bold else 0},0,0,0,100,100,0,0,1,{c.outline},0,2,60,60,{c.margin_v},1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
"""
    events = []
    groups = lines(ws, c)
    for gi, g in enumerate(groups):
        line_end = g[-1].end + 0.25
        if gi + 1 < len(groups):
            line_end = min(line_end, groups[gi + 1][0].start)
        line_end = min(line_end, ce)
        for k, w in enumerate(g):
            s = max(w.start, cs) if k else max(g[0].start, cs)
            e = g[k + 1].start if k + 1 < len(g) else line_end
            if e <= s:
                continue
            text = " ".join(
                (f"{{\\c{hi_tag}}}{_clean(x.text, c.uppercase)}{{\\r}}" if j == k else _clean(x.text, c.uppercase))
                for j, x in enumerate(g))
            events.append(f"Dialogue: 0,{_ts(s - cs)},{_ts(e - cs)},Default,,0,0,0,,{text}")
    return head + "\n".join(events) + "\n"


def wrap(text: str, max_chars: int, max_lines: int = 2) -> list[str]:
    """Greedy word wrap to at most `max_lines` lines; what doesn't fit is cut and ends with an ellipsis."""
    words = text.split()
    lines: list[str] = []
    cur = ""
    for i, w in enumerate(words):
        trial = f"{cur} {w}".strip()
        if len(trial) <= max_chars or not cur:
            cur = trial
            continue
        lines.append(cur)
        cur = w
        if len(lines) == max_lines:
            break
    else:
        if cur:
            lines.append(cur)
        cur = ""
    if cur or len(lines) > max_lines:  # ran out of lines with words left over
        lines = lines[:max_lines]
        last = lines[-1].rstrip(".,;:!?-")
        if len(last) + 1 > max_chars:
            last = last[: max_chars - 1].rstrip()
        lines[-1] = last + "\u2026"
    return lines


_NARROW = {"anton": 0.46, "bebas neue": 0.42, "oswald": 0.5}  # condensed fonts fit more letters per line


def _letter_em(font: str) -> float:
    return _NARROW.get(font.strip().lower(), 0.62)


def brand(clip: dict, b: Brand, width: int, height: int, duration: float, logo_bottom: int = 0) -> str:
    """Hook title over the first `hook_seconds` and optional end text over the last `end_seconds`.

    `logo_bottom` (px at 1080 wide) is the bottom of a top-corner logo: the hook (and its 18 px box) starts below it."""
    hook = str(clip.get("hook") or "").strip()
    margin_v = max(b.hook_margin_v, round((logo_bottom + 40) * height / 1920) if logo_bottom else 0)
    box = bool(b.hook_box)
    bold = -1 if b.hook_bold else 0
    italic = -1 if b.hook_italic else 0
    if box:
        # libass sizes a BorderStyle 4 box from the upright glyphs but draws faux-italic text sheared to the
        # right, and outlines the sheared glyphs in the box colour: the text sat off-centre and poked out of
        # the box. So the box comes from an upright, invisible copy (layer 0) and the text (layer 1) has no
        # outline, nudged left by half its slant.
        hook_style = (f"Style: Hook,{b.hook_font},{b.hook_size},{_ass_color(b.hook_color)},&H00FFFFFF,"
                      f"&H00000000,&H00000000,{bold},{italic},0,0,100,100,0,0,1,0,0,8,60,60,{margin_v},1")
        box_style = (f"Style: HookBox,{b.hook_font},{b.hook_size},&HFF000000,&HFF000000,"
                     f"{_ass_color(b.hook_box)},{_ass_color(b.hook_box)},"
                     f"{bold},0,0,0,100,100,0,0,4,18,0,8,60,60,{margin_v},1")
    else:
        hook_style = (f"Style: Hook,{b.hook_font},{b.hook_size},{_ass_color(b.hook_color)},&H00FFFFFF,"
                      f"&H00000000,&H80000000,{bold},{italic},0,0,100,100,0,0,1,6,0,8,60,60,{margin_v},1")
        box_style = ""
    nudge = round(b.hook_size * 0.05) if box and b.hook_italic else 0
    styles = "\n".join(x for x in (hook_style, box_style) if x)
    head = f"""[Script Info]
ScriptType: v4.00+
PlayResX: {width}
PlayResY: {height}
WrapStyle: 2
ScaledBorderAndShadow: yes

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
{styles}

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
"""
    # average em per uppercase letter, inside 60 px side margins and the box padding
    max_chars = max(8, int((width - 120 - (36 if box else 0)) / (b.hook_size * _letter_em(b.hook_font))))

    def event(text: str, start: float, end: float) -> str:
        t = "\\N".join(_clean(x, True) for x in wrap(text, max_chars))
        head = f"{{\\fad(200,200)}}{t}"
        text_ev = f"Dialogue: 1,{_ts(start)},{_ts(end)},Hook,,{60 - nudge},{60 + nudge},0,,{head}"
        if not box_style:
            return text_ev
        return f"Dialogue: 0,{_ts(start)},{_ts(end)},HookBox,,0,0,0,,{head}\n" + text_ev

    events = []
    hook_end = 0.0
    if b.hook_title and hook:
        hook_end = min(b.hook_seconds, duration)
        events.append(event(hook, 0.0, hook_end))
    if b.end_text.strip():
        start = max(duration - b.end_seconds, hook_end)
        if duration - start >= 1.0:  # a clip too short for both: the hook wins
            events.append(event(b.end_text.strip(), start, duration))
    return head + "\n".join(events) + "\n"
