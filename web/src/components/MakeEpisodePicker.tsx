import { useEffect, useState } from 'react';
import { listEpisodes, startEdit, type EpisodeSummary } from '../api';
import { editStatusWord } from '../fullEpisode';

/** Bottom sheet listing uploaded episodes to make a full episode from. */
export default function MakeEpisodePicker({ onClose }: { onClose: () => void }) {
  const [eps, setEps] = useState<EpisodeSummary[] | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const [busyId, setBusyId] = useState<string | null>(null);

  useEffect(() => {
    listEpisodes()
      .then((l) => setEps(l.filter((e) => e.status !== 'uploading')))
      .catch((e) => setErr(e instanceof Error ? e.message : String(e)));
  }, []);

  const pick = async (e: EpisodeSummary) => {
    const s = e.edit_status ?? 'none';
    const go = () => {
      onClose();
      window.location.hash = `#/e/${e.id}/full`;
    };
    if (s === 'ready' || s === 'queued' || s === 'processing') return go();
    setBusyId(e.id);
    try {
      await startEdit(e.id);
      go();
    } catch (x) {
      setErr(x instanceof Error ? x.message : String(x));
      setBusyId(null);
    }
  };

  return (
    <div className="sheet-wrap" role="dialog" aria-modal="true" aria-labelledby="pick-h">
      <div className="sheet-backdrop" onClick={onClose} />
      <div className="sheet pick-sheet">
        <h2 id="pick-h">Make a full episode</h2>
        <p className="small muted">Pick an uploaded video. Fillers and long pauses are removed; takes about an hour.</p>
        {err && <p className="small error-text" role="alert">{err}</p>}
        {!eps && !err && <p className="muted">Loading…</p>}
        {eps && eps.length === 0 && <p className="muted">No uploaded videos yet.</p>}
        {eps && (
          <ul className="list pick-list">
            {eps.map((e) => {
              const word = editStatusWord(e.edit_status);
              const disabled = busyId !== null || e.status === 'failed';
              return (
                <li key={e.id}>
                  <button className="row pick-row" disabled={disabled} onClick={() => pick(e)}>
                    <span className="pick-text">
                      <span className="pick-title">{e.title}</span>
                      <span className="small muted">
                        {new Date(e.created_at).toLocaleDateString()}
                        {e.status !== 'ready' && e.status !== 'failed' ? ' · clips still processing' : ''}
                        {e.status === 'failed' ? ' · processing failed' : ''}
                        {word ? ` · Full episode: ${word}` : ''}
                      </span>
                    </span>
                    <span className="chev" aria-hidden="true">{busyId === e.id ? '…' : '›'}</span>
                  </button>
                </li>
              );
            })}
          </ul>
        )}
        <button className="btn btn-block" onClick={onClose}>Cancel</button>
      </div>
    </div>
  );
}
