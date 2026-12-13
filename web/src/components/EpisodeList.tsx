import '../styles/library.css';
import { useEffect, useRef, useState } from 'react';
import { listEpisodes, type EpisodeSummary } from '../api';
import { isBusy, sizeLabel, statusWord } from '../format';
import { needsTiff } from '../setup';
import { editStatusWord } from '../fullEpisode';
import { useUpload } from '../uploadStore';

export function rowStatus(e: EpisodeSummary): string {
  const base = e.status === 'waiting_setup' ? 'Needs your check' : statusWord(e.status, e.stage, e.clip_count);
  const full = e.edit_status && e.edit_status !== 'none' ? editStatusWord(e.edit_status) : '';
  return full ? `${base} · Full episode: ${full}` : base;
}

export default function EpisodeList() {
  const [eps, setEps] = useState<EpisodeSummary[] | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const upload = useUpload();
  const reload = useRef<() => void>(() => {});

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
  const rows = (eps ?? []).filter((e) => !(uploading && e.status === 'uploading'));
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
          const check = needsTiff(e.setup_status);
          return (
            <li key={e.id}>
              <a className="lib-row" href={`#/e/${e.id}`}>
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
    </section>
  );
}
