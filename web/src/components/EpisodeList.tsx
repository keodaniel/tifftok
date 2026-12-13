import { useEffect, useState } from 'react';
import { listEpisodes, type EpisodeSummary } from '../api';
import { isBusy, statusWord } from '../format';
import { needsTiff } from '../setup';
import { editStatusWord } from '../fullEpisode';

export default function EpisodeList() {
  const [eps, setEps] = useState<EpisodeSummary[] | null>(null);
  const [err, setErr] = useState<string | null>(null);

  useEffect(() => {
    let alive = true;
    let timer: number | undefined;
    const load = async () => {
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
    const onVis = () => {
      if (document.visibilityState === 'visible') {
        window.clearTimeout(timer);
        load();
      }
    };
    load();
    document.addEventListener('visibilitychange', onVis);
    return () => {
      alive = false;
      window.clearTimeout(timer);
      document.removeEventListener('visibilitychange', onVis);
    };
  }, []);

  return (
    <section aria-labelledby="eps-h">
      <h2 id="eps-h">Episodes</h2>
      {err && <p className="small muted" role="status">{err}</p>}
      {eps && eps.length === 0 && <p className="muted">No videos yet. Upload one to get started.</p>}
      {eps && eps.length > 0 && (
        <ul className="list">
          {eps.map((e) => (
            <li key={e.id}>
              <a className="row" href={`#/e/${e.id}`}>
                <span className="row-main">
                  <span className="row-title">{e.title}</span>
                  {e.edit_status && e.edit_status !== 'none' && (
                    <span className={`small full-line is-${e.edit_status}`}>
                      Full episode: {editStatusWord(e.edit_status)}
                    </span>
                  )}
                </span>
                {needsTiff(e.setup_status) && <span className="badge badge-check">Check framing</span>}
                <span className={`status status-${e.status}`}>
                  {statusWord(e.status, e.stage, e.clip_count)}
                </span>
                <span className="chev" aria-hidden="true">›</span>
              </a>
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}
