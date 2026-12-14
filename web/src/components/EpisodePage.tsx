import { useCallback, useEffect, useRef, useState } from 'react';
import { getEpisode, moveEpisode, renameEpisode, reprocessEpisode, swapSpeakers, type Clip, type Episode, type ReprocessMode } from '../api';
import { isBusy, statusWord } from '../format';
import { needsReview } from '../setup';
import { STEP_STAGES, stepIndex } from '../project';
import ClipGrid from './ClipGrid';
import FullEpisodeTab from './FullEpisodeTab';
import ProjectMenu from './ProjectMenu';
import ProjectTabs from './ProjectTabs';
import { useShows } from '../shows';
import { showFailureCard, sourceGone, SOURCE_GONE_BODY, SOURCE_GONE_TITLE } from '../sourceMissing';
import '../styles/project.css';

export default function EpisodePage({ id, tab = 'clips' }: { id: string; tab?: 'clips' | 'full' }) {
  const [data, setData] = useState<{ episode: Episode; clips: Clip[] } | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const [tick, setTick] = useState(0);
  const [menu, setMenu] = useState(false);
  const [editing, setEditing] = useState(false);
  const [draft, setDraft] = useState('');
  const [renameErr, setRenameErr] = useState<string | null>(null);
  const { shows } = useShows();
  const field = useRef<HTMLInputElement>(null);
  const skipBlur = useRef(false);

  useEffect(() => {
    let alive = true;
    let timer: number | undefined;
    const load = async () => {
      window.clearTimeout(timer);
      let busy = true;
      try {
        const d = await getEpisode(id);
        if (!alive) return;
        setData(d);
        setErr(null);
        busy = isBusy(d.episode.status) || d.clips.some((c) => c.render_status === 'queued' || c.render_status === 'rendering');
      } catch (e) {
        if (!alive) return;
        setErr(e instanceof Error ? e.message : String(e));
      }
      if (alive && busy) timer = window.setTimeout(load, 5_000);
    };
    const onVis = () => document.visibilityState === 'visible' && load();
    load();
    document.addEventListener('visibilitychange', onVis);
    return () => {
      alive = false;
      window.clearTimeout(timer);
      document.removeEventListener('visibilitychange', onVis);
    };
  }, [id, tick]);

  const swap = useCallback(async () => {
    try {
      await swapSpeakers(id);
      setErr(null);
      setTick((t) => t + 1);
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    }
  }, [id]);

  const run = useCallback(async (mode: ReprocessMode) => {
    try {
      await reprocessEpisode(id, mode);
      setErr(null);
      setTick((t) => t + 1);
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    }
  }, [id]);

  const move = useCallback(async (showId: string) => {
    try {
      const updated = await moveEpisode(id, showId);
      setData((d) => (d ? { ...d, episode: { ...d.episode, show_id: updated.show_id ?? showId } } : d));
      setErr(null);
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    }
  }, [id]);

  const ep = data?.episode;
  const showName = shows.length > 1 ? shows.find((s) => s.id === ep?.show_id)?.name : undefined;
  const clips = data?.clips ?? [];
  const processing = ep?.status === 'processing' || ep?.status === 'uploading';
  const waitingSetup = ep?.status === 'waiting_setup';
  const canMenu = !!ep && ep.status !== 'uploading';
  const canActions = !!ep && (ep.status === 'ready' || ep.status === 'failed');

  const startRename = () => {
    if (!ep) return;
    setDraft(ep.title);
    setRenameErr(null);
    setEditing(true);
  };
  useEffect(() => {
    if (editing) field.current?.select();
  }, [editing]);
  const saveRename = async () => {
    if (!ep || !editing) return;
    const next = draft.trim();
    if (!next || next === ep.title) {
      setEditing(false);
      setRenameErr(null);
      return;
    }
    const prev = data;
    setData({ episode: { ...ep, title: next }, clips });
    setEditing(false);
    try {
      const updated = await renameEpisode(id, next);
      setData((d) => (d ? { ...d, episode: { ...d.episode, title: updated.title } } : d));
      setRenameErr(null);
    } catch (e) {
      setData(prev);
      setDraft(next);
      setRenameErr(e instanceof Error ? e.message : String(e));
      setEditing(true);
    }
  };
  const cur = ep ? stepIndex(ep.stage) : -1;

  return (
    <>
      <div className="pj-head">
        <a className="pj-back" href="#/">‹ Library</a>
        {canMenu && (
          <button className="pj-more" aria-label="Project options" aria-haspopup="dialog" onClick={() => setMenu(true)}>⋯</button>
        )}
      </div>
      {editing ? (
        <input
          ref={field}
          className="pj-title-input"
          aria-label="Episode title"
          value={draft}
          maxLength={120}
          autoFocus
          enterKeyHint="done"
          onChange={(e) => setDraft(e.target.value)}
          onKeyDown={(e) => {
            if (e.key === 'Enter') { e.preventDefault(); e.currentTarget.blur(); }
            else if (e.key === 'Escape') { skipBlur.current = true; setEditing(false); setRenameErr(null); }
          }}
          onBlur={() => {
            if (skipBlur.current) { skipBlur.current = false; return; }
            saveRename();
          }}
        />
      ) : ep ? (
        <h1 className="pj-title">
          <button className="pj-title-btn" onClick={startRename} aria-label={`Rename ${ep.title}`}>
            <span>{ep.title}</span>
            <svg className="pj-pencil" viewBox="0 0 24 24" width="16" height="16" aria-hidden="true">
              <path d="M4 20h4L19 9l-4-4L4 16v4zM14 6l4 4" fill="none" stroke="currentColor" strokeWidth="2" strokeLinejoin="round" strokeLinecap="round" />
            </svg>
          </button>
        </h1>
      ) : (
        <h1 className="pj-title">{err ? 'Episode' : 'Loading…'}</h1>
      )}
      {showName && <p className="pj-show">{showName}</p>}
      {renameErr && <p className="pj-err" role="alert">{renameErr}</p>}

      {err && <div className="card notice" role="alert"><p>{err}</p></div>}

      {ep && !waitingSetup && (
        <p className={`pj-status is-${ep.status}`} role="status">
          {processing && <span className="spinner" aria-hidden="true" />}
          <span>{statusWord(ep.status, ep.stage, clips.length)}{processing ? '…' : ''}</span>
        </p>
      )}

      {ep && ep.status === 'processing' && cur >= 0 && (
        <div className="pj-steps" role="progressbar" aria-label="Progress" aria-valuemin={1} aria-valuemax={STEP_STAGES.length} aria-valuenow={cur + 1}>
          {STEP_STAGES.map((s, i) => (
            <span key={s} className={`pj-step${i < cur ? ' is-done' : i === cur ? ' is-now' : ''}`} />
          ))}
        </div>
      )}

      {ep && sourceGone(ep) && (
        <div className="card info-card" role="note">
          <strong>{SOURCE_GONE_TITLE}</strong>
          <p>{SOURCE_GONE_BODY}</p>
        </div>
      )}

      {ep && needsReview(ep.setup_status) && (
        <a className="card setup-banner pj-cta" href={`#/e/${id}/setup`}>
          <strong>{waitingSetup ? 'Check who’s where' : 'Check the framing'}</strong>
          <span>
            {waitingSetup
              ? 'Clips render as soon as you confirm.'
              : 'Make sure the right host is on the right side. Tap to review.'}
          </span>
          <span className="btn btn-primary">Check framing</span>
        </a>
      )}

      {ep && (ep.status === 'waiting_review' || ep.script_status === 'proposed') && (
        <a className="card setup-banner pj-cta" href={`#/e/${id}/script`}>
          <strong>Review the script</strong>
          <span>See what the AI would cut and which Reels it found. Nothing renders until you approve.</span>
          <span className="btn btn-primary">Review the script</span>
        </a>
      )}

      {ep && <ProjectTabs id={id} tab={tab} clipCount={clips.length} editStatus={ep.edit_status} />}

      {ep && tab === 'full' && (ep.source_kind === 'audio'
        ? <p className="muted">This episode was uploaded from the iPhone app. Its full episode is edited and exported there.</p>
        : <FullEpisodeTab id={id} episodeStatus={ep.status} showId={ep.show_id} sourceMissing={sourceGone(ep)} />)}

      {ep && tab === 'clips' && (
        <>
          {ep.status === 'queued' && <p className="muted">Waiting for the clip computer to pick this up.</p>}

          {showFailureCard(ep) && (
            <div className="card error-card" role="alert">
              <h2>Something went wrong</h2>
              <p>{ep.error || 'Processing failed.'}</p>
            </div>
          )}

          {ep.status === 'ready' && clips.length === 0 && <p className="muted">No clips were found in this video.</p>}

          {isBusy(ep.status) && clips.length > 0 && (
            <p className="muted">Showing the previous clips until the new ones are ready.</p>
          )}

          {clips.length > 0 && <ClipGrid clips={clips} episodeId={id} audio={ep.source_kind === 'audio'} />}
        </>
      )}

      {menu && ep && (
        <ProjectMenu id={id} title={ep.title} actions={canActions} scriptApproved={ep.script_status === 'approved'} audio={ep.source_kind === 'audio'} sourceMissing={sourceGone(ep)} shows={shows} showId={ep.show_id} onMove={move} onRename={startRename} clipCount={clips.length} busy={false} onSwap={swap} onRun={run} onClose={() => setMenu(false)} />
      )}
    </>
  );
}
