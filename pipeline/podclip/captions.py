"""Word-by-word highlighted captions as an ASS subtitle file (burned in by ffmpeg's ass filter)."""
from __future__ import annotations

import re

from .config import Captions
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


def build(words: list[Word], cs: float, ce: float, c: Captions, width: int, height: int) -> str:
    ws = [w for w in words if w.end > cs and w.start < ce]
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
Style: Default,{c.font},{c.size},{_ass_color(c.color)},{hi},&H00000000,&H80000000,-1,0,0,0,100,100,0,0,1,{c.outline},0,2,60,60,{c.margin_v},1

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
