import { useEffect, useState } from 'react';
import { getEdit, startEdit, type EditInfo, type Status } from '../api';
import { stageLabel, stageStep } from '../fullEpisode';

/** "Full episode" card on the episode page. */
export default function FullEpisodeCard({ id, episodeStatus }: { id: string; episodeStatus?: Status }) {
  const [info, setInfo] = useState<EditInfo | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [tick, setTick] = useState(0);

  useEffect(() => {
    let alive = true;
    let timer: number | undefined;
    const load = async () => {
      window.clearTimeout(timer);
      let again = false;
      try {
        const d = await getEdit(id);
        if (!alive) return;
        setInfo(d);
        again = d.status === 'queued' || d.status === 'processing';
      } catch (e) {
        if (alive) setErr(e instanceof Error ? e.message : String(e));
      }
      if (alive && again) timer = window.setTimeout(load, 10_000);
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

  const start = async () => {
    setBusy(true);
    try {
      await startEdit(id);
      setErr(null);
      window.location.hash = `#/e/${id}/full`;
      setTick((t) => t + 1);
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  if (!info && !err) return null;
  const status = info?.status ?? 'none';
  const waitingForClips = episodeStatus === 'uploading' || episodeStatus === 'queued' || episodeStatus === 'processing' || episodeStatus === 'waiting_setup';
  const { step, total } = stageStep(info?.stage ?? null);

  return (
    <section className="card full-card" aria-labelledby="full-h">
      <h2 id="full-h" className="flush">Full episode</h2>
      {status === 'none' && (
        <>
          <p className="small muted">
            Removes fillers and long pauses, keeps the landscape 1920×1080 picture, and writes a title and chapters. Takes about an hour on the home computer.
          </p>
          {waitingForClips && <p className="small">Starts after the clips are done.</p>}
          <button className="btn btn-primary" onClick={start} disabled={busy || episodeStatus === 'failed'}>
            {busy ? 'Starting…' : 'Make the full episode'}
          </button>
          {episodeStatus === 'failed' && <p className="small muted">Run the clips again first. This one failed.</p>}
        </>
      )}
      {(status === 'queued' || status === 'processing') && (
        <>
          <p className="status-line">
            <span className="spinner" aria-hidden="true" />
            <span>{stageLabel(status, info?.stage ?? null)}{step > 0 ? ` (${step}/${total})` : ''}</span>
          </p>
          {waitingForClips && <p className="small muted">Starts after the clips are done.</p>}
          <a className="btn" href={`#/e/${id}/full`}>Open</a>
        </>
      )}
      {status === 'ready' && (
        <>
          <p className="hook">{info?.meta?.title || 'Ready'}</p>
          <a className="btn btn-primary" href={`#/e/${id}/full`}>Open</a>
        </>
      )}
      {status === 'failed' && (
        <>
          <p className="error-text">{info?.error || 'The full episode failed.'}</p>
          <button className="btn btn-primary" onClick={start} disabled={busy}>{busy ? 'Starting…' : 'Try again'}</button>
        </>
      )}
      {err && <p className="small error-text" role="alert">{err}</p>}
    </section>
  );
}
