import '../styles/library.css';
import { useEffect, useRef, useState } from 'react';
import { deleteEpisode, listEpisodes, type EpisodeSummary } from '../api';
import { isBusy, sizeLabel, statusWord } from '../format';
import { needsReview } from '../setup';
import { editStatusWord } from '../fullEpisode';
import { useUpload } from '../uploadStore';
import { isStalledUpload } from '../project';

export function rowStatus(e: EpisodeSummary): string {
  const base = e.status === 'waiting_setup' ? 'Needs your check' : statusWord(e.status, e.stage, e.clip_count);
  const full = e.edit_status && e.edit_status !== 'none' ? editStatusWord(e.edit_status) : '';
  return full ? `${base} · Full episode: ${full}` : base;
}

function Thumb({ title }: { title: string }) {
  const letter = Array.from(title.trim())[0]?.toUpperCase() ?? '';
  return <span className="lib-thumb" aria-hidden="true">{letter || '▶'}</span>;
}

function StalledSheet({ ep, onClose, onDeleted }: { ep: EpisodeSummary; onClose: () => void; onDeleted: () => void }) {
  const [confirm, setConfirm] = useState(false);
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState<string | null>(null);
  const del = async () => {
    setBusy(true);
    setErr(null);
    try {
      await deleteEpisode(ep.id);
      onDeleted();
      onClose();
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
      setBusy(false);
    }
  };
  return (
    <div className="sheet-wrap">
      <div className="sheet-backdrop" onClick={onClose} />
      <div className="sheet" role="dialog" aria-modal="true" aria-label="Upload stopped">
        {confirm ? (
          <>
            <h2>{`Delete ${ep.title}?`}</h2>
            <p className="muted">This removes the video, all clips and the full episode. It can't be undone.</p>
            {err && <p className="pj-err" role="alert">{err}</p>}
            <div className="btn-row">
              <button className="btn" onClick={() => setConfirm(false)} disabled={busy}>Cancel</button>
              <button className="btn pj-danger" onClick={del} disabled={busy}>{busy ? 'Deleting…' : 'Delete'}</button>
            </div>
          </>
        ) : (
          <>
            <h2>Upload stopped</h2>
            <p className="muted">Resume: pick the same video from New episode.</p>
            <ul className="pj-menu">
              <li><button className="pj-row pj-row-danger" onClick={() => setConfirm(true)}>Delete</button></li>
            </ul>
            <div className="btn-row"><button className="btn" onClick={onClose}>Close</button></div>
          </>
        )}
      </div>
    </div>
  );
}

export default function EpisodeList() {
  const [eps, setEps] = useState<EpisodeSummary[] | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const upload = useUpload();
  const reload = useRef<() => void>(() => {});
  const [stalledSheet, setStalledSheet] = useState<EpisodeSummary | null>(null);

  useEffect(() => {
    let alive = true;
    let timer: number | undefined;
    const load = async () => {
      window.clearTimeout(timer);
      let busy = false;
      try {
        const list = await listEpisodes();
        if (!alive) return;
        setEps(list);
        setErr(null);
        busy = list.some((e) => isBusy(e.status) || e.edit_status === 'queued' || e.edit_status === 'processing');
      } catch (e) {
        if (!alive) return;
        setErr(e instanceof Error ? e.message : String(e));
        busy = true; // keep trying
      }
      if (alive && busy) timer = window.setTimeout(load, 10_000);
    };
    reload.current = load;
    const onVis = () => {
      if (document.visibilityState === 'visible') load();
    };
    load();
    document.addEventListener('visibilitychange', onVis);
    window.addEventListener('pageshow', onVis);
    return () => {
      alive = false;
      window.clearTimeout(timer);
      document.removeEventListener('visibilitychange', onVis);
      window.removeEventListener('pageshow', onVis);
    };
  }, []);

  // Refetch when an upload starts (so its episode shows) and when it finishes.
  const phase = upload.kind === 'done' ? `done:${upload.id}` : upload.kind === 'uploading' ? `up:${upload.id ?? ''}` : '';
  useEffect(() => {
    if (phase) reload.current();
  }, [phase]);

  const uploading = upload.kind === 'uploading' ? upload : null;
  // The store's row stands in for the server's "uploading" episode.
  const now = Date.now();
  const rows = (eps ?? []).filter(
    (e) => !(uploading && e.status === 'uploading' && !isStalledUpload(e, now, uploading.id)),
  );
  const empty = eps !== null && rows.length === 0 && !uploading;

  return (
    <section aria-labelledby="eps-h">
      <h2 id="eps-h" className="sr-only">Episodes</h2>
      {err && <p className="small muted" role="status">{err}</p>}
      {empty && (
        <div className="lib-empty">
          <strong>No episodes yet</strong>
          Tap New episode and pick a recording. We'll find the best moments for you.
        </div>
      )}
      <ul className="lib-list">
        {uploading && (
          <li>
            <a className="lib-row" href="#/">
              <span className="lib-main">
                <span className="lib-title">{uploading.title}</span>
                <span className="lib-sub">
                  Uploading {Math.floor((uploading.sent / Math.max(1, uploading.total)) * 100)}% · {sizeLabel(uploading.sent, uploading.total)}
                </span>
                <span className="lib-bar" aria-hidden="true">
                  <div style={{ width: `${Math.floor((uploading.sent / Math.max(1, uploading.total)) * 100)}%` }} />
                </span>
              </span>
            </a>
          </li>
        )}
        {rows.map((e) => {
          const check = needsReview(e.setup_status);
          if (isStalledUpload(e, now, uploading?.id)) {
            return (
              <li key={e.id}>
                <div className="lib-row">
                  <Thumb title={e.title} />
                  <span className="lib-main">
                    <span className="lib-title">{e.title}</span>
                    <span className="lib-sub is-stalled">Upload stopped</span>
                  </span>
                  <button className="lib-more" aria-label={`Options for ${e.title}`} aria-haspopup="dialog" onClick={() => setStalledSheet(e)}>⋯</button>
                </div>
              </li>
            );
          }
          return (
            <li key={e.id}>
              <a className="lib-row" href={`#/e/${e.id}`}>
                <Thumb title={e.title} />
                <span className="lib-main">
                  <span className="lib-title">{e.title}</span>
                  <span className={`lib-sub is-${e.status}`}>{rowStatus(e)}</span>
                </span>
                {check && <span className="badge badge-check">Check framing</span>}
                <span className="chev" aria-hidden="true">›</span>
              </a>
            </li>
          );
        })}
      </ul>
      {stalledSheet && (
        <StalledSheet ep={stalledSheet} onClose={() => setStalledSheet(null)} onDeleted={() => reload.current()} />
      )}
    </section>
  );
}
