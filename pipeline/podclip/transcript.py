"""Word-level transcript with speaker labels, and WhisperX transcription."""
from __future__ import annotations

import json
import os
import re
from dataclasses import asdict, dataclass
from pathlib import Path


@dataclass
class Word:
    start: float
    end: float
    text: str
    speaker: str | None  # raw diarization label, e.g. SPEAKER_00


@dataclass
class Sentence:
    start: float
    end: float
    speaker: str | None
    text: str


def save(words: list[Word], path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"words": [asdict(w) for w in words]}, indent=1))


def load(path: Path) -> list[Word]:
    return [Word(**w) for w in json.loads(Path(path).read_text())["words"]]


_END = re.compile(r"[.?!…]['\")\]]*$")


def sentences(words: list[Word], max_gap: float = 1.2) -> list[Sentence]:
    """Group words into sentences: break on terminal punctuation, speaker change or a long pause."""
    out: list[Sentence] = []
    cur: list[Word] = []

    def flush():
        if cur:
            out.append(Sentence(cur[0].start, cur[-1].end, cur[0].speaker,
                                " ".join(w.text for w in cur)))
            cur.clear()

    for w in words:
        if cur and (w.speaker != cur[-1].speaker or w.start - cur[-1].end > max_gap):
            flush()
        cur.append(w)
        if _END.search(w.text):
            flush()
    flush()
    return out


FILLERS = frozenset({"um", "uh", "er", "erm", "ah", "hmm", "mm", "umm", "uhm", "mhm"})


def is_filler(text: str) -> bool:
    """Standalone hesitation word, ignoring case and punctuation ("Um," -> True)."""
    return re.sub(r"[^a-z]", "", text.lower()) in FILLERS


def stats(words: list[Word]) -> dict:
    """What a real transcript looks like: speakers, fillers, untimed gaps. For verifying WhisperX."""
    speakers: dict = {}
    for w in words:
        s = speakers.setdefault(str(w.speaker), {"words": 0, "seconds": 0.0})
        s["words"] += 1
        s["seconds"] = round(s["seconds"] + (w.end - w.start), 1)
    fillers = [w for w in words if is_filler(w.text)]
    counts: dict = {}
    for w in fillers:
        k = re.sub(r"[^a-z]", "", w.text.lower())
        counts[k] = counts.get(k, 0) + 1
    minutes = (words[-1].end - words[0].start) / 60 if words else 0
    return {"words": len(words), "minutes": round(minutes, 1), "speakers": speakers,
            "fillers": len(fillers), "filler_counts": counts,
            "fillers_per_min": round(len(fillers) / minutes, 1) if minutes else 0,
            "filler_examples": [f"[{w.start:.1f}] {w.text}" for w in fillers[:10]],
            "no_speaker": sum(1 for w in words if w.speaker is None)}


def from_whisperx(result: dict) -> list[Word]:
    """Normalize a WhisperX result: fill missing word times and speakers."""
    words: list[Word] = []
    last_speaker = None
    for seg in result.get("segments", []):
        seg_words = seg.get("words") or [{"word": seg.get("text", ""), "start": seg["start"],
                                          "end": seg["end"]}]
        n = len(seg_words)
        for i, w in enumerate(seg_words):
            text = (w.get("word") or w.get("text") or "").strip()
            if not text:
                continue
            start, end = w.get("start"), w.get("end")
            if start is None or end is None:  # numbers/symbols often come back unaligned
                span = (seg["end"] - seg["start"]) / max(n, 1)
                start = words[-1].end if words else seg["start"] + i * span
                end = start + span
            speaker = w.get("speaker") or seg.get("speaker") or last_speaker
            last_speaker = speaker
            words.append(Word(round(float(start), 3), round(float(end), 3), text, speaker))
    words.sort(key=lambda w: w.start)
    return words


def transcribe(cfg) -> list[Word]:
    """Run WhisperX (ASR + word alignment + pyannote diarization) on the audio source."""
    try:
        import whisperx  # heavy optional dependency
    except ImportError as e:
        raise SystemExit("WhisperX isn't installed: pip install 'podclip[transcribe]'") from e

    t = cfg.transcription
    src = cfg.sources[cfg.audio]
    audio = whisperx.load_audio(str(cfg.path(src.path)))
    # Whisper drops "um"/"uh" unless the prompt shows them; the full-episode edit needs them.
    from .glossary import prompt_terms
    prompt = " ".join(p for p in (t.initial_prompt, prompt_terms(getattr(getattr(cfg, "show", None), "glossary", None) or {})) if p)
    asr_options = {"initial_prompt": prompt} if prompt else None
    model = whisperx.load_model(t.model, t.device, compute_type=t.compute_type, language=t.language,
                                asr_options=asr_options)
    result = model.transcribe(audio, batch_size=t.batch_size)
    lang = result["language"]
    align_model, meta = whisperx.load_align_model(language_code=lang, device=t.device)
    result = whisperx.align(result["segments"], align_model, meta, audio, t.device,
                            return_char_alignments=False)

    token = os.environ.get(t.hf_token_env)
    if not token:
        raise SystemExit(f"Set ${t.hf_token_env} to a Hugging Face token with access to "
                         "its pyannote diarization model (accept the terms on Hugging Face)")
    # The diarization class has moved between WhisperX releases; 3.4+ only has it in
    # whisperx.diarize, which the package imports lazily, so import the module itself.
    try:
        from whisperx.diarize import DiarizationPipeline as Pipeline
    except ImportError:
        Pipeline = whisperx.DiarizationPipeline
    try:
        diarizer = Pipeline(use_auth_token=token, device=t.device)
    except TypeError:
        diarizer = Pipeline(token=token, device=t.device)
    diar = diarizer(audio, min_speakers=t.min_speakers, max_speakers=t.max_speakers)
    result = whisperx.assign_word_speakers(diar, result)

    words = from_whisperx(result)
    # Source offset: the transcript timeline is the audio source's timeline minus its offset.
    if src.offset:
        for w in words:
            w.start = round(w.start - src.offset, 3)
            w.end = round(w.end - src.offset, 3)
    return words
