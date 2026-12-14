import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { clipPosterUrl, clipVideoUrl, getEpisode, setDecision, type Clip, type Decision } from '../api';
import { CATEGORY_NAMES, mmss } from '../format';
import { nextId, prevId, indexOfClip, swipeDirection } from '../viewer';
import PostedControl from './PostedControl';
import '../styles/viewer.css';

// Remembered across clips for the whole session (iOS needs a tap to unmute once).
let sessionMuted = true;

export default function ClipViewer({ episodeId, clipId }: { episodeId: string; clipId: string }) {
  const [clips, setClips] = useState<Clip[] | null>(null);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [toast, setToast] = useState<string | null>(null);
  const [muted, setMuted] = useState(sessionMuted);
  const [paused, setPaused] = useState(false);
  const [sheet, setSheet] = useState(false);
  const [copied, setCopied] = useState(false);
  const [saving, setSaving] = useState(false);
  const [audio, setAudio] = useState(false);
  const videoRef = useRef<HTMLVideoElement>(null);
  const barRef = useRef<HTMLDivElement>(null);
  const start = useRef<{ x: number; y: number; id: number } | null>(null);

  const load = useCallback(async () => {
    try {
      const r = await getEpisode(episodeId);
      setClips(r.clips);
      setAudio(r.episode.source_kind === 'audio');
      setLoadError(null);
    } catch (e) {
      setLoadError(e instanceof Error ? e.message : String(e));
    }
  }, [episodeId]);

  useEffect(() => {
    load();
  }, [load]);

  const rendering = !!clips?.some((c) => c.render_status === 'queued' || c.render_status === 'rendering');
  useEffect(() => {
    if (!rendering) return;
    const t = setInterval(load, 5000);
    return () => clearInterval(t);
  }, [rendering, load]);

  useEffect(() => {
    if (!toast) return;
    const t = setTimeout(() => setToast(null), 4000);
    return () => clearTimeout(t);
  }, [toast]);

  const ids = useMemo(() => (clips ?? []).map((c) => c.id), [clips]);
  const index = indexOfClip(ids, clipId);
  const clip = index >= 0 ? clips![index] : null;
  const next = nextId(ids, clipId);
  const prev = prevId(ids, clipId);

  const go = useCallback(
    (id: string | null) => {
      if (id) window.location.replace(`#/e/${episodeId}/v/${id}`);
    },
    [episodeId],
  );

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'ArrowDown') go(next);
      else if (e.key === 'ArrowUp') go(prev);
      else if (e.key === 'Escape') {
        if (sheet) setSheet(false);
        else window.location.hash = `#/e/${episodeId}`;
      }
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [go, next, prev, sheet, episodeId]);

  // New clip: reset play state and sheet.
  useEffect(() => {
    setPaused(false);
    setSheet(false);
    if (barRef.current) barRef.current.style.width = '0%';
  }, [clipId]);

  const setDec = (id: string, d: Decision) =>
    setClips((cs) => cs && cs.map((c) => (c.id === id ? { ...c, decision: d } : c)));

  const choose = async (d: 'approved' | 'rejected') => {
    if (!clip) return;
    const prevD = clip.decision;
    const nextD: Decision = prevD === d ? null : d;
    setDec(clip.id, nextD);
    try {
      await setDecision(clip.id, nextD);
    } catch (e) {
      setDec(clip.id, prevD);
      setToast(e instanceof Error ? e.message : String(e));
    }
  };

  const save = async () => {
    if (!clip) return;
    setSaving(true);
    try {
      const res = await fetch(clipVideoUrl(clip.id));
      if (!res.ok) throw new Error(`Download failed (${res.status})`);
      const blob = await res.blob();
      const name = `${(clip.title || clip.key).replace(/[^\w\- ]+/g, '').trim() || clip.key}.mp4`;
      const file = new File([blob], name, { type: 'video/mp4' });
      if (navigator.canShare?.({ files: [file] })) {
        try {
          await navigator.share({ files: [file], title: clip.title });
        } catch (e) {
          if (!(e instanceof DOMException && e.name === 'AbortError')) throw e;
        }
      } else {
        const url = URL.createObjectURL(blob);
        const a = document.createElement('a');
        a.href = url;
        a.download = name;
        document.body.appendChild(a);
        a.click();
        a.remove();
        setTimeout(() => URL.revokeObjectURL(url), 10_000);
      }
    } catch (e) {
      setToast(e instanceof Error ? e.message : String(e));
    } finally {
      setSaving(false);
    }
  };

  const copy = async () => {
    if (!clip) return;
    try {
      await navigator.clipboard.writeText(clip.caption);
      setCopied(true);
      setTimeout(() => setCopied(false), 2000);
    } catch {
      setToast('Could not copy. Press and hold the caption to copy it.');
    }
  };

  const togglePlay = () => {
    const v = videoRef.current;
    if (!v) return;
    if (v.paused) {
      v.play().catch(() => {});
    } else {
      v.pause();
    }
  };

  const toggleMute = () => {
    sessionMuted = !muted;
    setMuted(sessionMuted);
    const v = videoRef.current;
    if (v) {
      v.muted = sessionMuted;
      if (!sessionMuted) v.play().catch(() => {});
    }
  };

  const onDown = (e: React.PointerEvent) => {
    start.current = { x: e.clientX, y: e.clientY, id: e.pointerId };
  };
  const onUp = (e: React.PointerEvent) => {
    const s = start.current;
    start.current = null;
    if (!s || s.id !== e.pointerId) return;
    const dx = e.clientX - s.x;
    const dy = e.clientY - s.y;
    const dir = swipeDirection(dx, dy);
    if (dir === 'next') go(next);
    else if (dir === 'prev') go(prev);
    else if (Math.hypot(dx, dy) < 10) togglePlay();
  };

  const busy = clip?.render_status === 'queued' || clip?.render_status === 'rendering';

  let body;
  if (!clips) {
    body = (
      <div className="vw-center" role="status">
        {loadError ? <span className="vw-err">{loadError}</span> : <span className="vw-spin" aria-label="Loading" />}
      </div>
    );
  } else if (!clip) {
    body = (
      <div className="vw-center">
        <p>That clip is not here any more.</p>
        <a className="btn" href={`#/e/${episodeId}`}>Back to clips</a>
      </div>
    );
  } else {
    body = (
      <>
        <div
          className="vw-stage"
          onPointerDown={onDown}
          onPointerUp={onUp}
          onPointerCancel={() => (start.current = null)}
        >
          {audio ? (
            <div className="vw-iphone muted">Rendered on iPhone. Open the episode in the iPhone app to play and export this clip.</div>
          ) : (
          <video
            key={`${clip.id}-${clip.version}`}
            ref={videoRef}
            src={clipVideoUrl(clip.id, clip.version)}
            poster={clip.has_poster ? clipPosterUrl(clip.id, clip.version) : undefined}
            playsInline
            autoPlay
            muted={muted}
            loop
            aria-label={clip.title || 'Clip video'}
            onPlay={() => setPaused(false)}
            onPause={() => setPaused(true)}
            onTimeUpdate={(e) => {
              const v = e.currentTarget;
              if (barRef.current && v.duration) barRef.current.style.width = `${(v.currentTime / v.duration) * 100}%`;
            }}
          />
          )}
          {paused && !busy && <div className="vw-play" aria-hidden="true">▶</div>}
          {busy && (
            <div className="vw-busy" role="status">
              <span className="vw-spin" /> Re-rendering…
            </div>
          )}
        </div>

        <div className="vw-info">
          <div className="vw-tags">
            {clip.score != null && (
              <span className="vw-badge vw-score" aria-label={`Score ${clip.score} out of 100`}>{clip.score}</span>
            )}
            {clip.category && <span className="vw-badge">{CATEGORY_NAMES[clip.category] ?? clip.category}</span>}
            <span className="vw-badge">{mmss(clip.end_s - clip.start_s)}</span>
          </div>
          <h2 className="vw-title">{clip.title || clip.key}</h2>
          {clip.hook && <p className="vw-hook">{clip.hook}</p>}
          <PostedControl clip={clip} onChange={(c) => setClips((cs) => cs && cs.map((x) => (x.id === c.id ? { ...x, ...c } : x)))} />
          {clip.render_status === 'failed' && (
            <p className="vw-err">Re-render failed{clip.render_error ? `: ${clip.render_error}` : ''}</p>
          )}
        </div>

        <div className="vw-rail" role="group" aria-label="Clip actions">
          <button className="vw-act" aria-pressed={clip.decision === 'approved'} data-kind="keep" onClick={() => choose('approved')}>
            <span className="vw-ic" aria-hidden="true">✓</span>
            <span>Keep</span>
          </button>
          <button className="vw-act" aria-pressed={clip.decision === 'rejected'} data-kind="skip" onClick={() => choose('rejected')}>
            <span className="vw-ic" aria-hidden="true">✕</span>
            <span>Skip</span>
          </button>
          <button className="vw-act" onClick={save} disabled={saving}>
            <span className="vw-ic" aria-hidden="true">{saving ? <span className="vw-spin" /> : '⬇'}</span>
            <span>{saving ? 'Preparing…' : 'Save'}</span>
          </button>
          {clip.caption && (
            <button className="vw-act" onClick={() => setSheet(true)}>
              <span className="vw-ic" aria-hidden="true">💬</span>
              <span>Caption</span>
            </button>
          )}
          <a className="vw-act" href={`#/e/${episodeId}/c/${clip.id}`}>
            <span className="vw-ic" aria-hidden="true">✎</span>
            <span>Edit</span>
          </a>
        </div>

        <div className="vw-progress" aria-hidden="true">
          <div ref={barRef} className="vw-progress-bar" />
        </div>

        {sheet && (
          <div className="vw-sheet-wrap" onClick={() => setSheet(false)}>
            <div className="vw-sheet" role="dialog" aria-label="Caption" onClick={(e) => e.stopPropagation()}>
              <p className="vw-caption">{clip.caption}</p>
              <div className="vw-sheet-row">
                <button className="btn btn-primary" onClick={copy}>{copied ? 'Copied' : 'Copy'}</button>
                <button className="btn" onClick={() => setSheet(false)}>Close</button>
              </div>
            </div>
          </div>
        )}
      </>
    );
  }

  return (
    <div className="vw">
      {body}
      <a className="vw-top vw-close" href={`#/e/${episodeId}`} aria-label="Close">✕</a>
      {clips && clip && (
        <div className="vw-top vw-nav">
          <button className="vw-nav-btn" onClick={() => go(prev)} disabled={!prev} aria-label="Previous clip">▲</button>
          <span className="vw-pos" aria-live="polite">{index + 1} / {clips.length}</span>
          <button className="vw-nav-btn" onClick={() => go(next)} disabled={!next} aria-label="Next clip">▼</button>
        </div>
      )}
      {clip && (
        <button className="vw-top vw-mute" onClick={toggleMute} aria-label={muted ? 'Unmute' : 'Mute'}>
          {muted ? '🔇' : '🔊'}
        </button>
      )}
      {toast && <div className="vw-toast" role="alert">{toast}</div>}
    </div>
  );
}
