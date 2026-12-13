import { useState } from 'react';
import { deleteEpisode, type ReprocessMode } from '../api';
import { confirmText, modesFor, needsConfirm, REPROCESS_MODES } from '../reprocess';
import '../styles/project.css';

export default function ProjectMenu({ id, title, clipCount, busy, actions, scriptApproved, audio = false, onRename, onSwap, onRun, onClose }: {
  id: string;
  title: string;
  /** Check framing, swap, re-render and the like (only when the episode is ready or failed). */
  actions: boolean;
  /** Show "Open the script" (task 11) once the episode's script is approved. */
  scriptApproved?: boolean;
  audio?: boolean;
  onRename: () => void;
  clipCount: number;
  busy: boolean;
  onSwap: () => Promise<void>;
  onRun: (mode: ReprocessMode) => Promise<void>;
  onClose: () => void;
}) {
  const [pending, setPending] = useState<ReprocessMode | null>(null);
  const [working, setWorking] = useState(false);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const [delErr, setDelErr] = useState<string | null>(null);

  const doDelete = async () => {
    setWorking(true);
    setDelErr(null);
    try {
      await deleteEpisode(id);
      window.location.hash = '#/';
    } catch (e) {
      setDelErr(e instanceof Error ? e.message : String(e));
      setWorking(false);
    }
  };

  const run = async (fn: () => Promise<void>) => {
    setWorking(true);
    try {
      await fn();
    } finally {
      setWorking(false);
      onClose();
    }
  };
  const pickMode = (mode: ReprocessMode) => {
    if (needsConfirm(mode, clipCount)) setPending(mode);
    else run(() => onRun(mode));
  };
  const find = (m: ReprocessMode) => REPROCESS_MODES.find((x) => x.mode === m);
  const disabled = busy || working;

  return (
    <div className="sheet-wrap">
      <div className="sheet-backdrop" onClick={onClose} />
      <div className="sheet" role="dialog" aria-modal="true" aria-label="Project options">
        {confirmDelete ? (
          <>
            <h2>{`Delete ${title}?`}</h2>
            <p className="muted">This removes the video, all clips and the full episode. It can't be undone.</p>
            {delErr && <p className="pj-err" role="alert">{delErr}</p>}
            <div className="btn-row">
              <button className="btn" onClick={() => { setConfirmDelete(false); setDelErr(null); }} disabled={working}>Cancel</button>
              <button className="btn pj-danger" onClick={doDelete} disabled={working}>{working ? 'Deleting…' : 'Delete'}</button>
            </div>
          </>
        ) : pending ? (
          <>
            <h2>{`Replace ${clipCount} ${clipCount === 1 ? 'clip' : 'clips'}?`}</h2>
            <p className="muted">{find(pending)?.note}</p>
            <div className="btn-row">
              <button className="btn" onClick={() => setPending(null)} disabled={working}>Cancel</button>
              <button className="btn pj-danger" onClick={() => run(() => onRun(pending))} disabled={working}>
                {working ? 'Starting…' : `${find(pending)?.label} and replace`}
              </button>
            </div>
            <p className="muted small">{confirmText(clipCount).replace('Tap again to replace', 'This replaces')}.</p>
          </>
        ) : (
          <>
            <h2>Project options</h2>
            <ul className="pj-menu">
              <li>
                <button className="pj-row" onClick={() => { onClose(); onRename(); }}>Rename</button>
              </li>
              {scriptApproved && (
                <li>
                  <a className="pj-row" href={`#/e/${id}/script`} onClick={onClose}>
                    Open the script<span className="muted">Off-topic cuts and Reel ideas.</span>
                  </a>
                </li>
              )}
              {actions && <li><a className="pj-row" href={`#/e/${id}/setup`} onClick={onClose}>Check framing</a></li>}
              {actions && <li>
                <button className="pj-row" disabled={disabled} onClick={() => run(onSwap)}>
                  Swap speakers<span className="muted">Wrong person on screen. Clips re-render.</span>
                </button>
              </li>}
              {actions && modesFor(audio).map((m) => (
                <li key={m.mode}>
                  <button className="pj-row" disabled={disabled} onClick={() => pickMode(m.mode)}>
                    {m.mode === 'render' ? 'Re-render clips' : m.label}
                    <span className="muted">{m.note}</span>
                  </button>
                </li>
              ))}
              <li>
                <button className="pj-row pj-row-danger" disabled={working} onClick={() => setConfirmDelete(true)}>Delete episode</button>
              </li>
            </ul>
            <div className="btn-row"><button className="btn" onClick={onClose}>Close</button></div>
          </>
        )}
      </div>
    </div>
  );
}
