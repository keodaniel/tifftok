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
          overrides: dict | None = None, pieces: list[list[float]] | None = None) -> str:
    """ASS captions. `pieces` (source ranges in playback order, task 19) places each piece's words at
    output time; None or [[cs, ce]] is the plain clip."""
    all_words = apply_overrides(words, overrides)
    multi = bool(pieces) and [[float(a), float(b)] for a, b in pieces] != [[cs, ce]]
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

    def emit(ws: list[Word], a: float, b: float, offset: float) -> None:
        groups = lines(ws, c)
        for gi, g in enumerate(groups):
            line_end = g[-1].end + 0.25
            if gi + 1 < len(groups):
                line_end = min(line_end, groups[gi + 1][0].start)
            line_end = min(line_end, b)
            for k, w in enumerate(g):
                s = max(w.start, a) if k else max(g[0].start, a)
                e = g[k + 1].start if k + 1 < len(g) else line_end
                if e <= s:
                    continue
                text = " ".join(
                    (f"{{\\c{hi_tag}}}{_clean(x.text, c.uppercase)}{{\\r}}" if j == k else _clean(x.text, c.uppercase))
                    for j, x in enumerate(g))
                events.append(f"Dialogue: 0,{_ts(s - a + offset)},{_ts(e - a + offset)},Default,,0,0,0,,{text}")

    if not multi:
        emit([w for w in all_words if w.end > cs and w.start < ce], cs, ce, 0.0)
    else:
        offset = 0.0
        for a, b in pieces:
            a, b = float(a), float(b)
            emit([w for w in all_words if a <= (w.start + w.end) / 2 < b], a, b, offset)
            offset += b - a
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


_NARROW = {"anton": 0.36, "bebas neue": 0.42, "oswald": 0.5}  # condensed fonts fit more letters per line


def _letter_em(font: str) -> float:
    return _NARROW.get(font.strip().lower(), 0.62)


# libass sizes a BorderStyle 4 box on the font's line height, which for Anton puts more room above
# all-caps text than below it (measured: 48 vs 36 px at 96 px); the text is drawn this many ems higher.
_BOX_NUDGE = {"anton": 0.0625}


def brand(clip: dict, b: Brand, width: int, height: int, duration: float, logo_bottom: int = 0) -> str:
    """Hook title over the first `hook_seconds` and optional end text over the last `end_seconds`.

    `logo_bottom` (px at 1080 wide) is the bottom of a top-corner logo: the hook (and its 18 px box) starts below it."""
    hook = str(clip.get("hook") or "").strip()
    margin_v = max(b.hook_margin_v, round((logo_bottom + 40) * height / 1920) if logo_bottom else 0)
    box = bool(b.hook_box)
    hook_style = (f"Style: Hook,{b.hook_font},{b.hook_size},{_ass_color(b.hook_color)},&H00FFFFFF,"
                  f"{_ass_color(b.hook_box) if box else '&H00000000'},"
                  f"{_ass_color(b.hook_box) if box else '&H80000000'},"
                  f"{-1 if b.hook_bold else 0},{-1 if b.hook_italic else 0},0,0,100,100,0,0,{4 if box else 1},{18 if box else 6},0,8,60,60,{margin_v},1")
    # with a box: the box (text invisible) and the text (no box) are separate events, so the text can be
    # nudged up to the box's visual centre
    nudge = round(b.hook_size * _BOX_NUDGE.get(b.hook_font.strip().lower(), 0.0)) if box else 0
    text_style = (f"Style: HookText,{b.hook_font},{b.hook_size},{_ass_color(b.hook_color)},&H00FFFFFF,"
                  f"&H00000000,&H00000000,{-1 if b.hook_bold else 0},{-1 if b.hook_italic else 0},"
                  f"0,0,100,100,0,0,1,0,0,8,60,60,{margin_v - nudge},1")
    styles = [hook_style, hook_style.replace("Style: Hook", "Style: End")]
    if box:
        styles += [text_style, text_style.replace("Style: HookText", "Style: EndText")]
    head = f"""[Script Info]
ScriptType: v4.00+
PlayResX: {width}
PlayResY: {height}
WrapStyle: 2
ScaledBorderAndShadow: yes

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
{chr(10).join(styles)}

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
"""
    # average em per uppercase letter, inside 60 px side margins and the box padding
    max_chars = max(8, int((width - 120 - (36 if box else 0)) / (b.hook_size * _letter_em(b.hook_font))))

    def event(style: str, text: str, start: float, end: float) -> str:
        t = "\\N".join(_clean(x, True) for x in wrap(text, max_chars))
        line = f"Dialogue: 1,{_ts(start)},{_ts(end)},{style},,0,0,0,,{{\\fad(200,200)}}"
        if not box:
            return line + t
        return (line + "{\\1a&HFF&}" + t + "\n"  # box only
                + f"Dialogue: 2,{_ts(start)},{_ts(end)},{style}Text,,0,0,0,,{{\\fad(200,200)}}{t}")

    events = []
    hook_end = 0.0
    if b.hook_title and hook:
        hook_end = min(b.hook_seconds, duration)
        events.append(event("Hook", hook, 0.0, hook_end))
    if b.end_text.strip():
        start = max(duration - b.end_seconds, hook_end)
        if duration - start >= 1.0:  # a clip too short for both: the hook wins
            events.append(event("End", b.end_text.strip(), start, duration))
    return head + "\n".join(events) + "\n"


# --- SubRip for the full episode (task 07) -------------------------------------------
SRT_CHARS = 42      # per line
SRT_LINES = 2
SRT_MAX_DUR = 6.0


def _srt_ts(t: float) -> str:
    ms = int(round(max(0.0, t) * 1000))
    return f"{ms // 3600000:02d}:{ms // 60000 % 60:02d}:{ms // 1000 % 60:02d},{ms % 1000:03d}"


def _srt_split(text: str, width: int = SRT_CHARS) -> list[str] | None:
    """`text` as 1 or 2 lines of at most `width` chars (balanced), or None if it does not fit."""
    if len(text) <= width:
        return [text]
    ws = text.split(" ")
    best = None
    for i in range(1, len(ws)):
        a, b = " ".join(ws[:i]), " ".join(ws[i:])
        if len(a) <= width and len(b) <= width and (best is None or abs(len(a) - len(b)) < best[0]):
            best = (abs(len(a) - len(b)), [a, b])
    return best[1] if best else None


def srt(words: list[Word], edit: dict) -> str:
    """SubRip in edited time. Words inside cut ranges and `hidden` fillers (kept in sound only) are dropped."""
    from .edit import Timeline  # local: edit.py is independent of captions
    tl = Timeline(edit["keep"])
    hidden = edit.get("hidden") or []
    kept: list[Word] = []
    for w in words:
        mid = (w.start + w.end) / 2
        if tl.piece_index(mid) is None or not w.text.strip():
            continue
        if any(h["start"] - 0.05 <= mid <= h["end"] + 0.05 for h in hidden):
            continue
        kept.append(Word(tl.to_edited(w.start), max(tl.to_edited(w.end), tl.to_edited(w.start)),
                         w.text.strip(), w.speaker))
    cues: list[list[Word]] = []
    cur: list[Word] = []
    for w in kept:
        if cur:
            text = " ".join(x.text for x in cur) + " " + w.text
            if (_srt_split(text) is None or w.start - cur[-1].end > 0.8 or w.speaker != cur[-1].speaker
                    or w.end - cur[0].start > SRT_MAX_DUR):
                cues.append(cur)
                cur = []
        cur.append(w)
        if _BREAK.search(w.text) and w.text[-1:] in ".?!…":
            cues.append(cur)
            cur = []
    if cur:
        cues.append(cur)
    out = []
    for i, c in enumerate(cues):
        end = c[-1].end + 0.2
        if i + 1 < len(cues):
            end = min(end, cues[i + 1][0].start)
        end = max(end, c[0].start + 0.3)
        text = "\n".join(_srt_split(" ".join(x.text for x in c)) or [" ".join(x.text for x in c)])
        out.append(f"{i + 1}\n{_srt_ts(c[0].start)} --> {_srt_ts(end)}\n{text}\n")
    return "\n".join(out)
