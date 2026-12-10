"""Turn a clip plan (shot list) into one ffmpeg command: crop, cut, captions, loudness."""
from __future__ import annotations

import json
import subprocess
from functools import lru_cache
from pathlib import Path

from .config import Config


@lru_cache(maxsize=None)
def probe(path: str) -> tuple[int, int]:
    out = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
         "stream=width,height:stream_side_data=rotation", "-of", "json", path],
        check=True, capture_output=True, text=True).stdout
    st = json.loads(out)["streams"][0]
    w, h = st["width"], st["height"]
    rot = next((abs(int(d.get("rotation", 0))) for d in st.get("side_data_list", [])), 0)
    return (h, w) if rot in (90, 270) else (w, h)  # phone footage is often stored rotated


def _even(v: float) -> int:
    return max(2, int(round(v / 2)) * 2)


def fit(box: list[int] | None, aspect: float, fw: int, fh: int) -> tuple[int, int, int, int]:
    """Grow `box` around its center to the target aspect (w/h), shrinking only if it leaves the frame."""
    x, y, w, h = box if box else (0, 0, fw, fh)
    cx, cy = x + w / 2, y + h / 2
    if w / h > aspect:
        h = w / aspect
    else:
        w = h * aspect
    if w > fw:
        w, h = fw, fw / aspect
    if h > fh:
        h, w = fh, fh * aspect
    w, h = _even(w), _even(h)
    w, h = min(w, fw - fw % 2), min(h, fh - fh % 2)
    x = min(max(0, cx - w / 2), fw - w)
    y = min(max(0, cy - h / 2), fh - h)
    return w, h, _even(x) if x > 1 else 0, _even(y) if y > 1 else 0


def command(cfg: Config, plan: dict, captions: Path | None, out: Path, preview: bool = False) -> list[str]:
    o = cfg.output
    cs, ce = plan["start"], plan["end"]
    dur = ce - cs
    W, H = (o.width, o.height) if not preview else (_even(o.width / 2), _even(o.height / 2))

    # One input per source used, each seeked to the clip start (with that source's sync offset).
    order: list[str] = []
    for sh in plan["shots"]:
        for spk in sh["speakers"]:
            src = cfg.speakers[spk].source
            if src not in order:
                order.append(src)
    if cfg.audio not in order:
        order.append(cfg.audio)
    args = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-stats", "-y"]
    for src in order:
        s = cfg.sources[src]
        start = cs + s.offset
        if start < 0:
            raise ValueError(f"source '{src}' starts after this clip (offset {s.offset})")
        args += ["-ss", f"{start:.3f}", "-t", f"{dur + 0.5:.3f}", "-i", str(cfg.path(s.path))]
    idx = {src: i for i, src in enumerate(order)}

    def view(spk: str, a: float, b: float, w: int, h: int) -> str:
        sp = cfg.speakers[spk]
        path = str(cfg.path(cfg.sources[sp.source].path))
        cw, ch, cx, cy = fit(sp.box, w / h, *probe(path))
        return (f"[{idx[sp.source]}:v]trim=start={a:.3f}:end={b:.3f},setpts=PTS-STARTPTS,"
                f"crop={cw}:{ch}:{cx}:{cy},scale={w}:{h}:flags=lanczos,setsar=1,fps={o.fps}")

    chains, labels = [], []
    for i, sh in enumerate(plan["shots"]):
        a, b = sh["start"] - cs, sh["end"] - cs
        if sh["layout"] == "dual":
            top, bot = sh["speakers"]
            hh = _even(H / 2)
            chains.append(f"{view(top, a, b, W, hh)}[t{i}]")
            chains.append(f"{view(bot, a, b, W, H - hh)}[b{i}]")
            chains.append(f"[t{i}][b{i}]vstack=inputs=2[v{i}]")
        else:
            chains.append(f"{view(sh['speakers'][0], a, b, W, H)}[v{i}]")
        labels.append(f"[v{i}]")
    n = len(labels)
    chains.append(f"{''.join(labels)}concat=n={n}:v=1:a=0[vc]")
    vout = "[vc]"
    if captions:
        # run ffmpeg from the captions' folder so the filter needs no path escaping
        chains.append(f"[vc]ass={captions.name}[vs]")
        vout = "[vs]"
    chains.append(f"[{idx[cfg.audio]}:a]atrim=0:{dur:.3f},asetpts=PTS-STARTPTS,"
                  f"loudnorm=I={o.loudness}:TP=-1.5:LRA=11,aresample=48000[aout]")

    args += ["-filter_complex", ";".join(chains), "-map", vout, "-map", "[aout]",
             "-c:v", "libx264", "-preset", "ultrafast" if preview else o.preset,
             "-crf", str(28 if preview else o.crf), "-pix_fmt", "yuv420p", "-r", str(o.fps),
             "-c:a", "aac", "-b:a", "160k", "-t", f"{dur:.3f}", "-movflags", "+faststart",
             str(out.resolve())]
    return args


def render(cfg: Config, plan_path: Path, out: Path, preview: bool = False) -> Path:
    plan = json.loads(plan_path.read_text())
    ass = plan_path.with_suffix(".ass")
    captions = ass if (cfg.captions.enabled and ass.exists()) else None
    out.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(command(cfg, plan, captions, out, preview), check=True, cwd=plan_path.parent)
    return out
