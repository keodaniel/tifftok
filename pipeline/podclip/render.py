"""Turn a clip plan (shot list) into one ffmpeg command: crop, cut, captions, loudness."""
from __future__ import annotations

import json
import subprocess
import wave
from array import array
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


# Instagram Reels UI (px at 1080x1920; the ffmpeg skill's `reels.safe`): top bar, right-hand
# buttons, left edge and the caption/username block at the bottom cover these bands.
REELS_SAFE = {"top": 250, "bottom": 422, "left": 65, "right": 184}


FONTS = Path(__file__).parent / "fonts"  # bundled caption fonts (Anton, OFL); installed fonts still work


def _filter_path(p: Path) -> str:
    """A path as one ffmpeg filter option value (escape the characters the filter parser splits on)."""
    s = str(p.resolve())
    for ch in "\\:',;[]":
        s = s.replace(ch, "\\" + ch)
    return s


def logo_position(corner: str, margin: int, scale: float = 1.0) -> tuple[str, str]:
    """ffmpeg overlay x, y for the logo: `margin` px from the corner's edges, never inside the Reels UI."""
    s = REELS_SAFE
    mx = max(margin, s["right"] if corner[1] == "r" else s["left"])
    my = max(margin, s["top"] if corner[0] == "t" else s["bottom"])
    mx, my = round(mx * scale), round(my * scale)
    x = f"W-w-{mx}" if corner[1] == "r" else str(mx)
    y = str(my) if corner[0] == "t" else f"H-h-{my}"
    return x, y


def logo_bottom(cfg: Config) -> int:
    """Bottom edge (px at 1080 wide) of a top-corner logo, so text placed at the top can start below it; 0 if none."""
    b = cfg.brand
    if not b.logo or b.logo_corner[0] != "t":
        return 0
    path = cfg.path(b.logo).resolve()
    if not path.is_file():
        return 0  # render stops with the missing path
    w, h = probe(str(path))
    _, y = logo_position(b.logo_corner, b.logo_margin)
    return int(y) + round(b.logo_width * h / w)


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


JOIN_FADE = 0.02  # seconds of audio fade at each join of a multi-piece Reel


def command(cfg: Config, plan: dict, captions: list[Path], out: Path, preview: bool = False,
            still: bool = False) -> list[str]:
    """`captions`: ASS files burned in order (captions, then brand); the logo goes on top of them.
    `still`: write one JPEG frame (`out`) instead of a video: same filter graph, no audio."""
    o = cfg.output
    b = cfg.brand
    logo = cfg.path(b.logo).resolve() if b.logo else None
    if logo and not logo.is_file():
        raise FileNotFoundError(f"brand.logo not found: {logo}")
    cs, ce = plan["start"], plan["end"]
    dur = ce - cs  # outer span: what each input is seeked and trimmed to
    pieces = plan.get("pieces")
    multi = bool(pieces) and [[float(a), float(z)] for a, z in pieces] != [[cs, ce]]
    out_dur = sum(z - a for a, z in pieces) if multi else dur  # what plays (task 19)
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
    if logo:
        args += ["-loop", "1", "-t", f"{dur + 0.5:.3f}", "-i", str(logo)]

    def view(spk: str, a: float, b: float, w: int, h: int) -> str:
        sp = cfg.speakers[spk]
        path = str(cfg.path(cfg.sources[sp.source].path))
        cw, ch, cx, cy = fit(sp.box, w / h, *probe(path))
        return (f"[{idx[sp.source]}:v]trim=start={a:.3f}:end={b:.3f},setpts=PTS-STARTPTS,"
                f"crop={cw}:{ch}:{cx}:{cy},scale={w}:{h}:flags=lanczos,setsar=1,fps={o.fps}")

    chains, labels = [], []
    for i, sh in enumerate(plan["shots"]):
        a, z = sh["start"] - cs, sh["end"] - cs
        if sh["layout"] == "dual":
            top, bot = sh["speakers"]
            hh = _even(H / 2)
            chains.append(f"{view(top, a, z, W, hh)}[t{i}]")
            chains.append(f"{view(bot, a, z, W, H - hh)}[b{i}]")
            chains.append(f"[t{i}][b{i}]vstack=inputs=2[v{i}]")
        elif sh["layout"] == "wide":
            # whole frame at full width, centred over a blurred, darkened, cropped copy of itself
            chains.append(
                f"[{idx[cfg.audio]}:v]trim=start={a:.3f}:end={z:.3f},setpts=PTS-STARTPTS,fps={o.fps},"
                f"split=2[wa{i}][wb{i}]")
            chains.append(f"[wa{i}]scale={W}:-2:flags=lanczos,setsar=1[wf{i}]")
            chains.append(
                f"[wb{i}]crop='trunc(min(iw,ih*{W}/{H})/2)*2':'trunc(min(ih,iw*{H}/{W})/2)*2',"
                f"scale={W}:{H},gblur=sigma=30,eq=brightness=-0.15,setsar=1[wg{i}]")
            chains.append(f"[wg{i}][wf{i}]overlay=(W-w)/2:(H-h)/2[v{i}]")
        else:
            chains.append(f"{view(sh['speakers'][0], a, z, W, H)}[v{i}]")
        labels.append(f"[v{i}]")
    n = len(labels)
    chains.append(f"{''.join(labels)}concat=n={n}:v=1:a=0[vc]")
    vout = "[vc]"
    for k, ass in enumerate(captions):
        # run ffmpeg from the captions' folder so the filter needs no path escaping
        chains.append(f"{vout}ass={ass.name}:fontsdir={_filter_path(FONTS)}[vs{k}]")
        vout = f"[vs{k}]"
    if logo:
        sc = W / 1080  # logo sizes are given at 1080 wide
        lw = _even(b.logo_width * sc)
        x, y = logo_position(b.logo_corner, b.logo_margin, sc)
        chains.append(f"[{len(order)}:v]scale={lw}:-1,format=rgba,colorchannelmixer=aa={b.logo_opacity}[lg]")
        chains.append(f"{vout}[lg]overlay={x}:{y}:shortest=1[vl]")
        vout = "[vl]"
    if still:
        args.remove("-stats")
        return args + ["-filter_complex", ";".join(chains), "-map", vout, "-frames:v", "1", "-q:v", "2",
                       str(out.resolve())]
    loud = f"loudnorm=I={o.loudness}:TP=-1.5:LRA=11,aresample=48000[aout]"
    if multi:
        # one atrim per piece (relative to the clip start), 20 ms fades at every join, then one loudnorm
        n_p = len(pieces)
        for k, (a, z) in enumerate(pieces):
            fades = (f",afade=t=in:d={JOIN_FADE}" if k else "") + \
                    (f",afade=t=out:st={z - a - JOIN_FADE:.3f}:d={JOIN_FADE}" if k < n_p - 1 else "")
            chains.append(f"[{idx[cfg.audio]}:a]atrim={a - cs:.3f}:{z - cs:.3f},asetpts=PTS-STARTPTS{fades}[ap{k}]")
        chains.append("".join(f"[ap{k}]" for k in range(n_p)) + f"concat=n={n_p}:v=0:a=1,{loud}")
    else:
        chains.append(f"[{idx[cfg.audio]}:a]atrim=0:{dur:.3f},asetpts=PTS-STARTPTS,{loud}")

    args += ["-filter_complex", ";".join(chains), "-map", vout, "-map", "[aout]",
             "-c:v", "libx264", "-preset", "ultrafast" if preview else o.preset,
             "-crf", str(28 if preview else o.crf), "-pix_fmt", "yuv420p", "-r", str(o.fps),
             "-c:a", "aac", "-b:a", "160k", "-t", f"{out_dur:.3f}", "-movflags", "+faststart",
             str(out.resolve())]
    return args


def render(cfg: Config, plan_path: Path, out: Path, preview: bool = False, plan: dict | None = None) -> Path:
    """Render one clip. `plan` overrides the shots read from plan_path (used for --layout); the
    .ass files are always the ones next to plan_path."""
    plan = plan or json.loads(plan_path.read_text())
    ass = plan_path.with_suffix(".ass")
    brand = plan_path.with_suffix(".brand.ass")
    files = []
    if cfg.captions.enabled and ass.exists():
        files.append(ass)
    if brand.exists() and "Dialogue:" in brand.read_text():
        files.append(brand)
    out.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(command(cfg, plan, files, out, preview), check=True, cwd=plan_path.parent)
    return out


# --- stills and decoding helpers (setup previews, face and voice sampling) ---------
STILL_SECONDS = 1.0  # a still plan is this long: plenty of frames after trim and fps, also on VFR footage


def _run_still(cmd: list[str], out: Path):
    """Run an ffmpeg still command; ffmpeg can exit 0 without writing an image when no frame reaches the
    output, so a missing file is an error that names ffmpeg's warnings."""
    out.unlink(missing_ok=True)
    cmd = [("warning" if a == "error" and i and cmd[i - 1] == "-loglevel" else a) for i, a in enumerate(cmd)]
    p = subprocess.run(cmd, capture_output=True, text=True)
    if p.returncode or not out.is_file() or out.stat().st_size == 0:
        tail = "\n".join(p.stderr.strip().splitlines()[-10:])
        raise RuntimeError(f"ffmpeg wrote no {out.name} (exit {p.returncode}):\n{tail}")
    return out


def still(cfg: Config, layout: str, at: float, out: Path, speakers: list[str]) -> Path:
    """One 1080x1920 JPEG of `layout` (active_speaker | split | wide) at master time `at`,
    through the same filter graph as a render (logo included, no captions)."""
    if layout == "split":
        sh = {"layout": "dual", "speakers": speakers[:2]}
    elif layout == "wide":
        sh = {"layout": "wide", "speakers": []}
    else:
        sh = {"layout": "single", "speakers": speakers[:1]}
    sh = {"start": at, "end": at + STILL_SECONDS, **sh}
    plan = {"start": at, "end": at + STILL_SECONDS, "shots": [sh]}
    out.parent.mkdir(parents=True, exist_ok=True)
    return _run_still(command(cfg, plan, [], out, still=True), out)


POSTER_SIZE = (540, 960)


def poster(video_path, out_path, at: float | None = None) -> Path:
    """A 540x960 JPEG poster of a rendered clip: the frame at `at`, default 1.0 s (the middle if the clip is
    shorter than 2 s)."""
    from .probe import probe as probe_media
    video_path, out = Path(video_path), Path(out_path)
    if at is None:
        dur = probe_media(video_path)["duration"] or 0.0
        at = 1.0 if dur >= 2.0 else dur / 2
    out.parent.mkdir(parents=True, exist_ok=True)
    w, h = POSTER_SIZE
    return _run_still(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-ss", f"{max(0.0, at):.3f}",
                       "-i", str(video_path), "-frames:v", "1", "-vf", f"scale={w}:{h}:flags=lanczos,setsar=1",
                       "-q:v", "3", str(out.resolve())], out)


def land_still(cfg: Config, at: float, out: Path, w: int = 1920, h: int = 1080) -> Path:
    """The whole frame of the audio source's camera as a w x h JPEG (letterboxed if not 16:9)."""
    s = cfg.sources[cfg.audio]
    out.parent.mkdir(parents=True, exist_ok=True)
    vf = (f"scale={w}:{h}:force_original_aspect_ratio=decrease:flags=lanczos,"
          f"pad={w}:{h}:(ow-iw)/2:(oh-ih)/2,setsar=1")
    return _run_still(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-ss", f"{max(0, at + s.offset):.3f}",
                       "-i", str(cfg.path(s.path)), "-frames:v", "1", "-vf", vf, "-q:v", "2", str(out.resolve())], out)


def frames(path: str, start: float, dur: float, fps: float, width: int | None = None):
    """Decode raw BGR frames: (w, h, iterator of bytes), `fps` per second from `start`, scaled to `width`."""
    fw, fh = probe(path)
    w = _even(min(width, fw)) if width else fw - fw % 2
    h = _even(fh * w / fw)
    cmd = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-ss", f"{max(0, start):.3f}", "-t", f"{dur:.3f}",
           "-i", path, "-an", "-vf", f"fps={fps},scale={w}:{h}", "-pix_fmt", "bgr24", "-f", "rawvideo", "-"]

    def it():
        p = subprocess.Popen(cmd, stdout=subprocess.PIPE)
        try:
            n = w * h * 3
            while len(buf := p.stdout.read(n)) == n:
                yield buf
        finally:
            p.stdout.close()
            p.kill()
            p.wait()
    return w, h, it()


def pcm(path: str, rate: int = 8000) -> bytes:
    """The audio as mono signed 16-bit little-endian PCM."""
    return subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-i", path, "-vn", "-ac", "1",
                           "-ar", str(rate), "-f", "s16le", "-"], check=True, capture_output=True).stdout


def audio_sample(path: str, start: float, dur: float, out: Path) -> Path:
    """A mono AAC excerpt (.m4a)."""
    out.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-ss", f"{max(0, start):.3f}",
                    "-t", f"{dur:.3f}", "-i", path, "-vn", "-ac", "1", "-c:a", "aac", "-b:a", "64k", str(out)],
                   check=True)
    return out


# --- full episode (task 07): audio master, video chunks, join ---------------------------------
EP_FPS = 30
EP_FADE = 0.02  # s, fade out/in around each join: the pieces stay sample-exact, so sound never drifts from picture


def _ep_source(cfg: Config):
    s = cfg.sources[cfg.audio]
    return str(cfg.path(s.path)), s.offset


def _run(cmd: list[str], **kw):
    p = subprocess.run(cmd, capture_output=True, text=True, **kw)
    if p.returncode:
        raise RuntimeError("ffmpeg failed:\n" + "\n".join(p.stderr.strip().splitlines()[-12:]))
    return p


def _ep_frame(t: float) -> int:
    """Frame index (30 fps) of a source time: video and audio both cut pieces on this grid, so their
    lengths match exactly and sound never drifts from picture over a long episode."""
    return int(round(t * EP_FPS))


def _fade(buf: bytes, n: int, fade_in: bool) -> bytes:
    """Linear fade over the first (fade_in) or last n frames of 16-bit stereo PCM."""
    a = array("h")
    a.frombytes(buf)
    total = len(a) // 2
    n = min(n, total)
    for k in range(n):
        idx = k if fade_in else total - n + k
        g = (k + 1) / (n + 1) if fade_in else (n - k) / (n + 1)
        a[2 * idx] = int(a[2 * idx] * g)
        a[2 * idx + 1] = int(a[2 * idx + 1] * g)
    return a.tobytes()


def episode_audio(cfg: Config, edit: dict, out_wav: Path) -> Path:
    """All keep pieces joined with 20 ms fades at each join, then two-pass loudnorm over the whole edit
    (one measurement for the episode) -> 48 kHz stereo WAV.

    The source audio is decoded once to `source48.wav` next to `out_wav` (kept for later restores); the
    pieces are copied from it in Python, sample-exact on the 30 fps grid (one input, any number of joins)."""
    src, offset = _ep_source(cfg)
    out_wav = Path(out_wav)
    out_wav.parent.mkdir(parents=True, exist_ok=True)
    full = out_wav.with_name("source48.wav")
    if not full.exists() or full.stat().st_mtime < Path(src).stat().st_mtime:
        tmp = full.with_name("source48.tmp.wav")
        _run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-ss", f"{max(0.0, offset):.4f}", "-i", src,
              "-vn", "-ac", "2", "-ar", "48000", "-c:a", "pcm_s16le", str(tmp)])
        tmp.replace(full)
    raw = out_wav.with_name(out_wav.stem + ".raw.wav")
    spf = 48000 // EP_FPS  # samples per video frame
    fade = int(EP_FADE * 48000)
    keep = edit["keep"]
    with wave.open(str(full), "rb") as r, wave.open(str(raw), "wb") as w:
        w.setnchannels(2)
        w.setsampwidth(2)
        w.setframerate(48000)
        total = r.getnframes()
        for i, (a, b) in enumerate(keep):
            s0, s1 = _ep_frame(a) * spf, _ep_frame(b) * spf
            n = s1 - s0
            if n <= 0:
                continue
            r.setpos(min(s0, total))
            buf = r.readframes(n)
            buf += bytes(4 * n - len(buf))  # past the end of the source: silence, so lengths still match
            f = min(fade, n // 2)
            if i:
                buf = _fade(buf, f, True)
            if i < len(keep) - 1:
                buf = _fade(buf, f, False)
            w.writeframes(buf)
    I, TP = cfg.output.loudness, -1.5
    m = _run(["ffmpeg", "-hide_banner", "-nostats", "-i", str(raw), "-af",
              f"loudnorm=I={I}:TP={TP}:LRA=11:print_format=json", "-f", "null", "-"]).stderr
    j = json.loads(m[m.rindex("{"):m.rindex("}") + 1])
    ln = (f"loudnorm=I={I}:TP={TP}:LRA=11:measured_I={j['input_i']}:measured_TP={j['input_tp']}:"
          f"measured_LRA={j['input_lra']}:measured_thresh={j['input_thresh']}:offset={j['target_offset']}:"
          f"linear=true")
    _run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", str(raw), "-af", ln + ",aresample=48000",
          "-c:a", "pcm_s16le", "-ac", "2", str(out_wav)])
    raw.unlink(missing_ok=True)
    return out_wav


def episode_chunk(cfg: Config, chunk: dict, out_mp4: Path) -> Path:
    """Video only, 1920x1080 @ 30 fps: trim + crop + scale + concat of the chunk's shots. Identical encoder
    settings for every chunk so the concat demuxer can stream-copy them. Frame counts come from the source
    ranges alone (not edited time), so a chunk's file depends only on its own shots."""
    src, offset = _ep_source(cfg)
    shots = chunk["shots"]
    base = shots[0]["src_start"]
    last = shots[-1]["src_end"]
    chains, labels = [], []
    for i, sh in enumerate(shots):
        a, z = sh["src_start"] - base, sh["src_end"] - base
        n = max(1, _ep_frame(sh["src_end"]) - _ep_frame(sh["src_start"]))  # same grid as episode_audio
        x, y, w, h = sh["crop"]
        scale = (f"scale={EP_W}:{EP_H}:force_original_aspect_ratio=decrease:flags=lanczos,"
                 f"pad={EP_W}:{EP_H}:(ow-iw)/2:(oh-ih)/2" if sh["framing"] == "wide"
                 else f"scale={EP_W}:{EP_H}:flags=lanczos")
        chains.append(f"[v]trim=start={a:.4f}:end={z + 0.1:.4f},setpts=PTS-STARTPTS,fps={EP_FPS},"
                      f"trim=end_frame={n},crop={w}:{h}:{x}:{y},{scale},setsar=1,setpts=N/{EP_FPS}/TB[s{i}]")
        labels.append(f"[s{i}]")
    split = "".join(f"[v{i}]" for i in range(len(shots)))
    graph = [f"[0:v]split={len(shots)}{split}"] if len(shots) > 1 else ["[0:v]null[v0]"]
    graph += [c.replace("[v]", f"[v{i}]", 1) for i, c in enumerate(chains)]
    graph.append("".join(labels) + f"concat=n={len(shots)}:v=1:a=0[out]")
    out_mp4 = Path(out_mp4)
    out_mp4.parent.mkdir(parents=True, exist_ok=True)
    tmp = out_mp4.with_name(out_mp4.name + ".tmp")
    script = out_mp4.with_suffix(".graph.txt")
    script.write_text(";\n".join(graph))
    _run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
          "-ss", f"{max(0.0, base + offset):.4f}", "-t", f"{last - base + 0.2:.4f}", "-i", src,
          "-filter_complex_script", str(script), "-map", "[out]", "-an",
          "-c:v", "libx264", "-preset", "fast", "-crf", "20", "-pix_fmt", "yuv420p", "-r", str(EP_FPS),
          "-g", "60", "-keyint_min", "60", "-x264-params", "open-gop=0",
          "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-color_range", "tv",
          "-f", "mp4", str(tmp)])
    tmp.replace(out_mp4)
    script.unlink(missing_ok=True)
    return out_mp4


EP_W, EP_H = 1920, 1080


def episode_join(cfg: Config, chunk_files: list[Path], audio_wav: Path, out_mp4: Path) -> Path:
    """Stream-copy the chunks together, add the master audio as AAC 192k, +faststart."""
    out_mp4 = Path(out_mp4)
    out_mp4.parent.mkdir(parents=True, exist_ok=True)
    lst = out_mp4.with_suffix(".chunks.txt")
    lst.write_text("".join(f"file '{Path(f).resolve()}'\n" for f in chunk_files))
    _run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-f", "concat", "-safe", "0", "-i", str(lst),
          "-i", str(audio_wav), "-map", "0:v", "-map", "1:a", "-c:v", "copy", "-c:a", "aac", "-b:a", "192k",
          "-movflags", "+faststart", str(out_mp4)])
    lst.unlink(missing_ok=True)
    return out_mp4
