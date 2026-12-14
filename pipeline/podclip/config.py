"""Config loading. One YAML file describes a recording session."""
from __future__ import annotations

import dataclasses
import json
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import yaml


@dataclass
class Source:
    path: str
    offset: float = 0.0  # source_time = master_time + offset (master = audio source timeline)


@dataclass
class Speaker:
    source: str
    box: list[int] | None = None  # [x, y, w, h] in source pixels; None = whole frame


@dataclass
class Rules:
    min_shot: float = 1.5         # never hold a shot shorter than this
    backchannel_max: float = 0.8  # turns shorter than this...
    backchannel_words: int = 2    # ...with at most this many words don't trigger a cut
    lead: float = 0.2             # cut this long before the new speaker starts
    turn_gap: float = 0.6         # same-speaker words closer than this are one turn
    dual_window: float = 5.0      # this many speaker changes inside this window...
    dual_switches: int = 3        # ...switches to the split-screen layout
    dual_min: float = 3.0         # minimum length of a split-screen section


@dataclass
class Captions:
    enabled: bool = True
    font: str = "Anton"         # bundled (podclip/fonts, OFL); any installed font works too
    bold: bool = False          # Anton is already heavy; True for fonts like DejaVu Sans
    size: int = 112
    max_words: int = 4
    max_chars: int = 18         # Anton is narrow: 18 letters at 112 px fit inside the side margins
    uppercase: bool = True
    color: str = "FFFFFF"       # RGB hex
    highlight: str = "FFD60A"   # RGB hex, the word being spoken
    outline: int = 7
    margin_v: int = 560         # px from bottom; keeps clear of Instagram's UI


@dataclass
class Brand:
    logo: str = ""              # PNG path (transparent); "" = no logo
    logo_corner: str = "tl"     # tl | tr | bl | br
    logo_width: int = 260       # px at 1080 wide (scaled with preview)
    logo_margin: int = 65       # px from the edges; never less than the Reels UI bands (render.REELS_SAFE)
    logo_opacity: float = 0.9
    hook_title: bool = True     # show the clip's hook over the first hook_seconds
    hook_seconds: float = 2.5
    hook_font: str = "Anton"
    hook_bold: bool = False
    hook_italic: bool = False   # libass sizes the box on upright glyphs: italic text overhangs its right edge
    hook_size: int = 96
    hook_color: str = "FFFFFF"
    hook_box: str = "1C1C1E"    # colour of the box behind the hook; "" = outline only
    hook_margin_v: int = 300    # px from the top (pushed below a top-corner logo)
    end_text: str = ""          # e.g. "Follow us for more"; shown over the last end_seconds
    end_seconds: float = 2.0


@dataclass
class Output:
    width: int = 1080
    height: int = 1920
    fps: int = 30
    crf: int = 20
    preset: str = "veryfast"
    loudness: float = -14.0     # LUFS


@dataclass
class Selection:
    provider: str = "anthropic"          # anthropic | openai (any OpenAI-compatible API, e.g. Ollama)
    model: str = "claude-sonnet-5-5"
    base_url: str = ""                   # e.g. http://localhost:11434/v1 for Ollama
    api_key_env: str = "ANTHROPIC_API_KEY"
    count: int = 5
    min_len: float = 25.0
    max_len: float = 60.0
    instructions: str = ""               # extra guidance, e.g. "favor practical takeaways"


@dataclass
class Transcription:
    model: str = "large-v3"
    device: str = "cpu"                  # cpu | cuda
    compute_type: str = "int8"           # int8 on CPU, float16 on GPU
    batch_size: int = 8
    language: str | None = None
    min_speakers: int | None = None
    max_speakers: int | None = None
    hf_token_env: str = "HF_TOKEN"       # pyannote diarization needs a Hugging Face token
    # Seeds Whisper so it writes hesitations instead of cleaning them up ("" turns it off).
    initial_prompt: str = "Um, uh, so, like, you know, I mean, um, yeah."


@dataclass
class Edit:
    """Full episode in landscape (task 07)."""
    enabled: bool = True
    profile: str = "balanced"           # light | balanced | tight (pause table in docs/spec.md)
    chunk_seconds: float = 300.0        # video rendered in chunks of about this length
    auto_apply: bool = True             # false: every cut is queued for review (task 18)
    retakes: bool = True                # cut restarted sentences as kind "retake" (task 18)


DEFAULT_CATEGORIES = ["advice", "opinion", "story", "funny", "other"]


@dataclass
class Show:
    """What the podcast is, for prompts. Everything is optional; empty means no brief."""
    name: str = ""
    about: str = ""
    tone: str = ""
    categories: list[str] = field(default_factory=lambda: list(DEFAULT_CATEGORIES))
    hashtags: list[str] = field(default_factory=list)
    keep: str = ""                       # always keep this kind of moment
    cut: str = ""                        # always cut this kind of moment
    hosts: list[dict] = field(default_factory=list)  # [{"name": ..., "seat": "left" | "right" | None}]
    audience: str = ""                   # who listens and what they want
    banned_words: list[str] = field(default_factory=list)   # never in titles, hooks or captions
    title_examples: list[str] = field(default_factory=list)  # titles the show liked
    avoid: str = ""                      # topics or phrasings to stay away from
    glossary: dict[str, str] = field(default_factory=dict)  # heard -> written
    posted: list[dict] = field(default_factory=list)        # [{title, start, end, this_episode}]


@dataclass
class Config:
    sources: dict[str, Source]
    speakers: dict[str, Speaker]
    speaker_map: dict[str, str] = field(default_factory=dict)  # diarization label -> speaker name
    audio_source: str | None = None
    work_dir: str = "work"
    out_dir: str = "out"
    rules: Rules = field(default_factory=Rules)
    captions: Captions = field(default_factory=Captions)
    output: Output = field(default_factory=Output)
    brand: Brand = field(default_factory=Brand)
    selection: Selection = field(default_factory=Selection)
    transcription: Transcription = field(default_factory=Transcription)
    edit: Edit = field(default_factory=Edit)
    show: Show = field(default_factory=Show)
    base_dir: Path = Path(".")

    # --- resolved paths -------------------------------------------------
    def path(self, p: str) -> Path:
        q = Path(p).expanduser()
        return q if q.is_absolute() else (self.base_dir / q)

    @property
    def work(self) -> Path:
        return self.path(self.work_dir)

    @property
    def out(self) -> Path:
        return self.path(self.out_dir)

    @property
    def audio(self) -> str:
        return self.audio_source or next(iter(self.sources))

    def speaker_of(self, label: str | None) -> str | None:
        """Map a diarization label (SPEAKER_00) to a configured speaker name."""
        if label is None:
            return None
        name = self.speaker_map.get(label, label)
        return name if name in self.speakers else None


def side_names(cfg: Config) -> dict[str, str]:
    """Speaker names for the seats: speakers named left/right, else the first and second configured."""
    if "left" in cfg.speakers and "right" in cfg.speakers:
        return {"left": "left", "right": "right"}
    return dict(zip(("left", "right"), cfg.speakers))


def apply_setup(cfg: Config, setup: dict) -> Config:
    """The config with work/setup.json applied: the hosts' boxes replace the speakers' boxes, and
    `voices` (label -> left/right) replace speaker_map when present."""
    sides = side_names(cfg)
    speakers = dict(cfg.speakers)
    for side, host in (setup.get("hosts") or {}).items():
        name = sides.get(side)
        if name and host.get("box"):
            speakers[name] = dataclasses.replace(speakers[name], box=[int(v) for v in host["box"]])
    speaker_map = cfg.speaker_map
    if setup.get("voices"):
        speaker_map = {label: sides[s] for label, s in setup["voices"].items() if s in sides}
    return dataclasses.replace(cfg, speakers=speakers, speaker_map=speaker_map)


def load_setup(cfg: Config) -> dict | None:
    p = cfg.work / "setup.json"
    if not p.exists():
        return None
    try:
        return json.loads(p.read_text())
    except ValueError as e:
        raise ValueError(f"{p} is not valid JSON: {e}") from e


def _build(cls, data: Any, where: str):
    if data is None:
        return cls()
    if not isinstance(data, dict):
        raise ValueError(f"{where}: expected a mapping")
    names = {f.name for f in dataclasses.fields(cls)}
    unknown = set(data) - names
    if unknown:
        raise ValueError(f"{where}: unknown keys {sorted(unknown)}; allowed: {sorted(names)}")
    return cls(**data)


def load(path: str | Path) -> Config:
    path = Path(path)
    raw = yaml.safe_load(path.read_text()) or {}
    if "sources" not in raw or "speakers" not in raw:
        raise ValueError("config needs 'sources' and 'speakers'")
    sources = {k: (_build(Source, {"path": v} if isinstance(v, str) else v, f"sources.{k}"))
               for k, v in raw.pop("sources").items()}
    speakers = {k: _build(Speaker, v, f"speakers.{k}") for k, v in raw.pop("speakers").items()}
    for name, sp in speakers.items():
        if sp.source not in sources:
            raise ValueError(f"speakers.{name}.source '{sp.source}' is not in sources")
        if sp.box is not None and len(sp.box) != 4:
            raise ValueError(f"speakers.{name}.box must be [x, y, w, h]")
    sections = {"rules": Rules, "captions": Captions, "output": Output, "brand": Brand,
                "selection": Selection, "transcription": Transcription, "edit": Edit, "show": Show}
    kwargs = {k: _build(c, raw.pop(k, None), k) for k, c in sections.items()}
    cfg = Config(sources=sources, speakers=speakers, base_dir=path.parent.resolve(), **kwargs, **raw)
    if cfg.brand.logo_corner not in ("tl", "tr", "bl", "br"):
        raise ValueError("brand.logo_corner must be tl, tr, bl or br")
    if cfg.edit.profile not in ("light", "balanced", "tight"):
        raise ValueError("edit.profile must be light, balanced or tight")
    if cfg.audio not in cfg.sources:
        raise ValueError(f"audio_source '{cfg.audio}' is not in sources")
    setup = load_setup(cfg)
    if setup and setup.get("status") == "confirmed":
        cfg = apply_setup(cfg, setup)
    return cfg
