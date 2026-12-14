import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import '../styles/review.css';
import { editAudioUrl, editVideoUrl, patchEdit, type EditCut, type EditInfo, type Word } from '../api';
import {
  buildQueue, contextWords, decide, initialState, joinPlan, kindLabel, KIND_ORDER, planStep, playbackPlan,
  playheadFraction, queueCounts, reviewProgress, stripLayout, trustPrompt, undo,
  type HistoryEntry, type ReviewFilter, type ReviewKind,
} from '../cutReview';
import { toEdited } from '../fullEpisode';

const SPEEDS = [1, 1.5, 2] as const;
const SWIPE = 90;
const SAVE_DELAY = 800;

interface Props {
  id: string;
  info: EditInfo;
  cuts: EditCut[];
  words: Word[] | null | undefined;
  restored: Set<string>;
  setRestored: (s: Set<string>) => void;
  reviewed: Set<string>;
  setReviewed: (s: Set<string>) => void;
  /** Cuts whose state differs from the rendered video. */
  changed: number;
  rerendering: boolean;
  onRerender: () => void;
  onClose: () => void;
  setErr: (m: string | null) => void;
}

const fmtSec = (s: number) => (s >= 10 ? `${Math.round(s)} s` : `${s.toFixed(1)} s`);

export default function ReviewQueue(p: Props) {
  const { id, info, cuts, words, restored, reviewed, changed } = p;
  const hasAudio = info.audio !== false;
  const duration = info.cuts?.source_duration;
  const editedDuration = info.cuts?.duration;
  const decisions = useMemo(() => ({ reviewed, restored }), [reviewed, restored]);

  const [filter, setFilter] = useState<ReviewFilter>('all');
  const [queue, setQueue] = useState<string[]>(() => buildQueue(cuts, { reviewed, restored }, 'all'));
  const [history, setHistory] = useState<HistoryEntry[]>([]);
  const [lastKind, setLastKind] = useState<ReviewKind | null>(null);
  const [dismissed, setDismissed] = useState<Set<string>>(new Set());
  const [hearCut, setHearCut] = useState(false);
  const [speed, setSpeed] = useState<(typeof SPEEDS)[number]>(1);
  const [playing, setPlaying] = useState(false);
  const [head, setHead] = useState(0);
  const [dx, setDx] = useState(0);
  const [exit, setExit] = useState<'keep' | 'restore' | null>(null);

  const byId = useMemo(() => new Map(cuts.map((c) => [c.id, c])), [cuts]);
  const cut = queue.length ? byId.get(queue[0]) : undefined;
  const counts = queueCounts(cuts, decisions);
  const progress = reviewProgress(cuts, decisions);
  const prompt = lastKind ? trustPrompt(cuts, decisions, lastKind, dismissed) : null;

  const mediaRef = useRef<HTMLMediaElement | null>(null);
  const planRef = useRef<ReturnType<typeof playbackPlan>>([]);
  const rafRef = useRef(0);
  const speedRef = useRef(speed);
  speedRef.current = speed;

  const plan = useMemo(() => {
    if (!cut) return [];
    return hasAudio
      ? playbackPlan(cut, { hearCut, duration })
      : joinPlan(toEdited(cuts, cut.start), editedDuration);
  }, [cut, cuts, hasAudio, hearCut, duration, editedDuration]);
  planRef.current = plan;

  const layout = useMemo(() => (cut ? stripLayout(cut, duration) : { before: 0.4, cut: 0.2, after: 0.4 }), [cut, duration]);

  const stop = useCallback(() => {
    cancelAnimationFrame(rafRef.current);
    mediaRef.current?.pause();
    setPlaying(false);
  }, []);

  const frame = useCallback(() => {
    const el = mediaRef.current;
    const pl = planRef.current;
    if (!el || pl.length === 0) return;
    const step = planStep(pl, el.currentTime, 0.03 * speedRef.current);
    if (step.type === 'end') {
      el.pause();
      setPlaying(false);
      setHead(1);
      return;
    }
    if (step.type === 'seek') el.currentTime = step.to;
    if (el.volume !== step.volume) el.volume = step.volume;
    const t = el.currentTime;
    setHead(headAt(pl, t));
    rafRef.current = requestAnimationFrame(frame);
  }, []);

  /** Playhead along the whole strip for the current plan. */
  const headAt = (pl: typeof plan, t: number) => {
    if (!cut) return 0;
    if (!hasAudio) {
      const s = pl[0];
      return s ? Math.min(1, Math.max(0, (t - s.from) / (s.to - s.from || 1))) : 0;
    }
    return playheadFraction(pl, layout, cut, t);
  };
  const headAtRef = useRef(headAt);
  headAtRef.current = headAt;

  const playFrom = useCallback(() => {
    const el = mediaRef.current;
    const pl = planRef.current;
    if (!el || pl.length === 0) return;
    cancelAnimationFrame(rafRef.current);
    el.playbackRate = speedRef.current;
    el.volume = pl[0].volume;
    el.currentTime = pl[0].from;
    setHead(0);
    setPlaying(true);
    el.play().then(
      () => {
        rafRef.current = requestAnimationFrame(frame);
      },
      () => setPlaying(false),
    );
  }, [frame]);

  // Autoplay each card as it appears; replay when "Hear what's cut" changes.
  useEffect(() => {
    if (!cut) {
      stop();
      return;
    }
    const el = mediaRef.current;
    if (!el) return;
    if (el.readyState === 0) el.load();
    playFrom();
    return () => cancelAnimationFrame(rafRef.current);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [cut?.id, hearCut]);

  useEffect(() => {
    if (mediaRef.current) mediaRef.current.playbackRate = speed;
  }, [speed]);

  // Debounced saving of decisions; flushed on close.
  const latest = useRef({ restored, reviewed });
  latest.current = { restored, reviewed };
  const dirty = useRef(false);
  const timer = useRef<number | undefined>(undefined);
  const flush = useCallback(() => {
    window.clearTimeout(timer.current);
    if (!dirty.current) return Promise.resolve();
    dirty.current = false;
    return patchEdit(id, { restored: [...latest.current.restored], reviewed: [...latest.current.reviewed] }).then(
      () => p.setErr(null),
      (e) => {
        dirty.current = true;
        p.setErr(e instanceof Error ? e.message : String(e));
      },
    );
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [id]);
  const scheduleSave = () => {
    dirty.current = true;
    window.clearTimeout(timer.current);
    timer.current = window.setTimeout(flush, SAVE_DELAY);
  };
  useEffect(() => () => void flush(), [flush]);

  const apply = (ids: string[], action: 'keep' | 'restore') => {
    const next = decide({ ...decisions, history }, ids, action);
    p.setReviewed(next.reviewed as Set<string>);
    p.setRestored(next.restored as Set<string>);
    setHistory(next.history);
    setQueue((q) => q.filter((x) => !ids.includes(x)));
    scheduleSave();
  };

  const choose = (action: 'keep' | 'restore') => {
    if (!cut || exit) return;
    stop();
    setLastKind(cut.kind as ReviewKind);
    setExit(action);
    window.setTimeout(() => {
      apply([cut.id], action);
      setExit(null);
      setDx(0);
    }, 160);
  };

  const goUndo = () => {
    const r = undo({ ...initialState(decisions), history });
    if (!r) return;
    p.setReviewed(r.state.reviewed as Set<string>);
    p.setRestored(r.state.restored as Set<string>);
    setHistory(r.state.history);
    setQueue((q) => [...r.ids, ...q.filter((x) => !r.ids.includes(x))]);
    setLastKind(null);
    scheduleSave();
  };

  const chooseFilter = (f: ReviewFilter) => {
    stop();
    setFilter(f);
    setQueue(buildQueue(cuts, decisions, f));
  };

  const close = () => {
    stop();
    void flush();
    p.onClose();
  };

  // Keyboard
  const keyRef = useRef<(e: KeyboardEvent) => void>(() => undefined);
  keyRef.current = (e) => {
    if (e.metaKey || e.ctrlKey || e.altKey) return;
    const tag = (e.target as HTMLElement | null)?.tagName;
    if (tag === 'INPUT' || tag === 'TEXTAREA') return;
    if (e.key === 'Escape') close();
    else if (!cut) return;
    else if (e.key === 'ArrowLeft') { e.preventDefault(); choose('restore'); }
    else if (e.key === 'ArrowRight') { e.preventDefault(); choose('keep'); }
    else if (e.key === ' ' && tag !== 'BUTTON') { e.preventDefault(); playing ? stop() : playFrom(); }
  };
  useEffect(() => {
    const h = (e: KeyboardEvent) => keyRef.current(e);
    window.addEventListener('keydown', h);
    return () => window.removeEventListener('keydown', h);
  }, []);

  // Swipe
  const start = useRef<{ x: number; id: number } | null>(null);
  const onDown = (e: React.PointerEvent) => {
    if ((e.target as HTMLElement).closest('button')) return;
    start.current = { x: e.clientX, id: e.pointerId };
    (e.currentTarget as HTMLElement).setPointerCapture?.(e.pointerId);
  };
  const onMove = (e: React.PointerEvent) => {
    if (start.current) setDx(e.clientX - start.current.x);
  };
  const onUp = (e: React.PointerEvent) => {
    if (!start.current) return;
    const d = e.clientX - start.current.x;
    start.current = null;
    if (d > SWIPE) choose('keep');
    else if (d < -SWIPE) choose('restore');
    else setDx(0);
  };

  const ctx = useMemo(() => (cut ? contextWords(words, cut) : null), [cut, words]);
  const inAuto = filter === 'auto';
  const kinds = KIND_ORDER.filter((k) => counts.byKind[k] > 0);
  const swipeDir = exit ? (exit === 'keep' ? 1 : -1) : dx > 12 ? 1 : dx < -12 ? -1 : 0;
  const cardStyle = exit
    ? { transform: `translateX(${exit === 'keep' ? 120 : -120}%) rotate(${exit === 'keep' ? 8 : -8}deg)`, opacity: 0, transition: 'transform 0.16s ease-in, opacity 0.16s' }
    : dx
      ? { transform: `translateX(${dx}px) rotate(${dx / 40}deg)`, transition: 'none' }
      : undefined;

  const src = hasAudio ? editAudioUrl(id, info.generation) : editVideoUrl(id, info.generation);

  return (
    <div className="rq" role="dialog" aria-modal="true" aria-label="Review cuts">
      <header className="rq-top">
        <button className="rq-icon" onClick={close} aria-label="Close review">✕</button>
        <div className="rq-prog">
          <p className="rq-prog-text" aria-live="polite">{progress.text}</p>
          <div className="rq-bar" role="progressbar" aria-valuemin={0} aria-valuemax={progress.total} aria-valuenow={progress.checked} aria-label="Cuts checked">
            <span style={{ width: `${progress.total ? (progress.checked / progress.total) * 100 : 100}%` }} />
          </div>
        </div>
        <button className="rq-icon rq-undo" onClick={goUndo} disabled={history.length === 0} aria-label="Undo last decision">
          <span aria-hidden="true">↶</span><span className="rq-undo-t">Undo</span>
        </button>
      </header>

      <div className="rq-chips" role="group" aria-label="Show">
        <button className={`rq-chip${filter === 'all' ? ' is-on' : ''}`} onClick={() => chooseFilter('all')}>
          To check <b>{counts.toCheck}</b>
        </button>
        {kinds.map((k) => (
          <button key={k} className={`rq-chip${filter === k ? ' is-on' : ''}`} onClick={() => chooseFilter(k)}>
            {kindLabel(k, true)} <b>{counts.byKind[k]}</b>
          </button>
        ))}
        {counts.auto > 0 && (
          <button className={`rq-chip rq-chip-auto${inAuto ? ' is-on' : ''}`} onClick={() => chooseFilter('auto')}>
            Applied automatically <b>{counts.auto}</b>
          </button>
        )}
      </div>

      <main className="rq-main">
        {hasAudio ? (
          <audio ref={mediaRef as React.RefObject<HTMLAudioElement>} src={src} preload="auto" />
        ) : null}

        {prompt && (
          <div className="rq-trust" role="status">
            <p>
              Every {kindLabel(prompt.kind).toLowerCase()} you've heard was fine. Trust the rest?
            </p>
            <div className="rq-trust-row">
              <button className="btn btn-primary" onClick={() => { apply(prompt.ids, 'keep'); setLastKind(null); }}>
                {prompt.text}
              </button>
              <button className="rq-link" onClick={() => setDismissed((s) => new Set(s).add(prompt.kind))}>Not now</button>
            </div>
          </div>
        )}

        {cut && ctx ? (
          <div
            className={`rq-card${swipeDir > 0 ? ' is-keep' : swipeDir < 0 ? ' is-restore' : ''}`}
            style={cardStyle}
            onPointerDown={onDown}
            onPointerMove={onMove}
            onPointerUp={onUp}
            onPointerCancel={() => { start.current = null; setDx(0); }}
            data-testid="rq-card"
          >
            <span className="rq-stamp rq-stamp-keep" aria-hidden="true">Keep cut</span>
            <span className="rq-stamp rq-stamp-restore" aria-hidden="true">Restore</span>
            <div className="rq-card-head">
              <span className={`rq-kind rq-kind-${cut.kind}`}>{kindLabel(cut.kind as ReviewKind)}</span>
              <span className="rq-len">{fmtSec(cut.end - cut.start)}</span>
            </div>
            {(cut.why || inAuto) && <p className="rq-why">{cut.why || 'Applied automatically.'}</p>}
            <p className="rq-text" lang="en">
              {ctx.before.length > 0 && <span className="rq-ctx">… {ctx.before.join(' ')} </span>}
              {ctx.cut.length > 0 ? (
                <span className="rq-cutw">{ctx.cut.join(' ')}</span>
              ) : (
                <span className="rq-cutw rq-gap">{cut.kind === 'pause' ? `⏸ ${(cut.end - cut.start).toFixed(1)} s` : cut.text || 'cut'}</span>
              )}
              {ctx.hidden > 0 && <span className="rq-ctx"> … {ctx.hidden} words … </span>}
              {ctx.cutTail.length > 0 && <span className="rq-cutw"> {ctx.cutTail.join(' ')}</span>}
              {ctx.after.length > 0 && <span className="rq-ctx"> {ctx.after.join(' ')} …</span>}
              {!words && ctx.before.length + ctx.after.length === 0 && cut.text && <span className="rq-cutw">{cut.text}</span>}
            </p>

            {hasAudio && (
            <div className="rq-strip" aria-hidden="true">
              <span className="rq-seg rq-seg-before" style={{ flexGrow: layout.before }}>2 s before</span>
              <span className={`rq-seg rq-seg-cut${hearCut ? ' is-heard' : ''}`} style={{ flexGrow: layout.cut }}>cut</span>
              <span className="rq-seg rq-seg-after" style={{ flexGrow: layout.after }}>2 s after</span>
              <span className="rq-head" style={{ left: `${head * 100}%` }} />
            </div>
            )}

            {!hasAudio && (
              <div className="rq-video">
                <video
                  ref={mediaRef as React.RefObject<HTMLVideoElement>}
                  src={src}
                  playsInline
                  preload="auto"
                  aria-label="Edited episode around the join"
                />
              </div>
            )}

            <div className="rq-ctrl">
              <button className="rq-play" onClick={() => (playing ? stop() : playFrom())} aria-label={playing ? 'Pause' : 'Play again'}>
                <span aria-hidden="true">{playing ? '❚❚' : '↻'}</span>
                <span>{playing ? 'Pause' : 'Replay'}</span>
              </button>
              <div className="rq-speed" role="radiogroup" aria-label="Speed">
                {SPEEDS.map((s) => (
                  <button key={s} role="radio" aria-checked={speed === s} onClick={() => setSpeed(s)}>{s}×</button>
                ))}
              </div>
              {hasAudio && (
                <button className={`rq-hear${hearCut ? ' is-on' : ''}`} aria-pressed={hearCut} onClick={() => setHearCut((v) => !v)}>
                  <span className="rq-hear-dot" aria-hidden="true" />
                  Hear what's cut
                </button>
              )}
            </div>
            {!hasAudio && <p className="small muted rq-note">This older edit has no preview audio, so the cut itself can't be heard. You'll hear the join.</p>}
          </div>
        ) : (
          <Done
            filter={filter}
            toCheck={counts.toCheck}
            changed={changed}
            restoredCount={restored.size}
            busy={p.rerendering}
            onAll={() => chooseFilter('all')}
            onRerender={() => { void flush().then(p.onRerender); }}
            onClose={close}
          />
        )}
      </main>

      {cut && (
        <footer className="rq-actions">
          <button className="btn rq-btn rq-restore" onClick={() => choose('restore')}>
            Restore<span className="rq-key" aria-hidden="true">←</span>
          </button>
          <button className="btn btn-primary rq-btn rq-keepbtn" onClick={() => choose('keep')}>
            Keep cut<span className="rq-key" aria-hidden="true">→</span>
          </button>
        </footer>
      )}
    </div>
  );
}

function Done({
  filter, toCheck, changed, restoredCount, busy, onAll, onRerender, onClose,
}: {
  filter: ReviewFilter;
  toCheck: number;
  changed: number;
  restoredCount: number;
  busy: boolean;
  onAll: () => void;
  onRerender: () => void;
  onClose: () => void;
}) {
  const partial = filter !== 'all' && toCheck > 0;
  return (
    <div className="rq-done">
      <div className="rq-done-mark" aria-hidden="true">✓</div>
      {partial ? (
        <>
          <h2>Nothing left here</h2>
          <p className="muted">{toCheck} more {toCheck === 1 ? 'cut' : 'cuts'} to check in other groups.</p>
          <button className="btn btn-primary btn-block" onClick={onAll}>Check the rest</button>
        </>
      ) : (
        <>
          <h2>{changed > 0 ? `${restoredCount} restored` : 'All checked'}</h2>
          <p className="muted">
            {changed > 0
              ? 'Re-render to apply. Only the changed parts are re-rendered, a few minutes.'
              : 'Every cut is as you want it. Nothing to re-render.'}
          </p>
          {changed > 0 ? (
            <button className="btn btn-primary btn-block" onClick={onRerender} disabled={busy}>{busy ? 'Starting…' : 'Re-render'}</button>
          ) : (
            <button className="btn btn-primary btn-block" onClick={onClose}>Done</button>
          )}
          {changed > 0 && <button className="rq-link" onClick={onClose}>Not now</button>}
        </>
      )}
    </div>
  );
}
