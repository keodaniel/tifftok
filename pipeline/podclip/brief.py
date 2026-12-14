"""The show brief that goes into every LLM prompt: built from `cfg.show`, only the parts that are set."""
from __future__ import annotations

from .config import DEFAULT_CATEGORIES, Config, side_names


def categories(cfg: Config) -> tuple[str, ...]:
    """The show's clip categories, lowercase, `other` always last and present."""
    cats = [str(c).strip().lower() for c in (getattr(getattr(cfg, "show", None), "categories", None) or [])]
    cats = [c for c in dict.fromkeys(cats) if c and c != "other"] or [c for c in DEFAULT_CATEGORIES if c != "other"]
    return (*cats, "other")


def people(cfg: Config) -> str:
    """'3 people' / '2 people' when the show lists hosts, else 'the hosts'."""
    n = len(getattr(getattr(cfg, "show", None), "hosts", None) or [])
    return f"{n} people" if n > 1 else "the hosts"


def host_name(cfg: Config, label: str | None) -> str | None:
    """The show's host name for a diarization label, when its speaker sits in a seat that has a named host."""
    show = getattr(cfg, "show", None)
    if not label or not show or not show.hosts or not hasattr(cfg, "speaker_of"):
        return None
    speaker = cfg.speaker_of(label)
    if speaker is None:
        return None
    seats = {name: seat for seat, name in side_names(cfg).items()}
    seat = seats.get(speaker)
    for h in show.hosts:
        if seat and h.get("seat") == seat and h.get("name"):
            return str(h["name"])
    return None


def display_name(cfg: Config, label: str | None) -> str | None:
    """Name to print in a transcript line: host name by seat, else the configured speaker, else None."""
    return host_name(cfg, label) or (cfg.speaker_of(label) if hasattr(cfg, "speaker_of") else None)


def brief(cfg: Config) -> str:
    """Short block about the show; '' when nothing is set. Ends with a blank line when not empty."""
    show = getattr(cfg, "show", None)
    if show is None:
        return ""
    lines = []
    if show.name:
        lines.append(f"Show: {show.name}")
    if show.about:
        lines.append(f"About: {show.about}")
    if show.tone:
        lines.append(f"Tone: {show.tone}")
    names = [str(h["name"]) for h in show.hosts if h.get("name")]
    if names:
        lines.append("Hosts: " + ", ".join(names))
    if show.keep:
        lines.append(f"Always keep: {show.keep}")
    if show.cut:
        lines.append(f"Always cut: {show.cut}")
    tags = [str(t).lstrip("#") for t in show.hashtags if str(t).strip()]
    if tags:
        lines.append("Hashtags to prefer: " + " ".join("#" + t for t in tags))
    return ("ABOUT THE SHOW\n" + "\n".join(lines) + "\n\n") if lines else ""
