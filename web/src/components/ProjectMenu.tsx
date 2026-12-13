import { useState } from 'react';
import type { ReprocessMode } from '../api';
import { confirmText, needsConfirm, REPROCESS_MODES } from '../reprocess';
import '../styles/project.css';

export default function ProjectMenu({ id, clipCount, busy, scriptApproved, onSwap, onRun, onClose }: {
  id: string;
  clipCount: number;
  busy: boolean;
  scriptApproved?: boolean;
  onSwap: () => Promise<void>;
  onRun: (mode: ReprocessMode) => Promise<void>;
  onClose: () => void;
}) {
  const [pending, setPending] = useState<ReprocessMode | null>(null);
  const [working, setWorking] = useState(false);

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
        {pending ? (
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
              {scriptApproved && (
                <li>
                  <a className="pj-row" href={`#/e/${id}/script`} onClick={onClose}>
                    Open the script<span className="muted">Off-topic cuts and Reel ideas.</span>
                  </a>
                </li>
              )}
              <li><a className="pj-row" href={`#/e/${id}/setup`} onClick={onClose}>Check framing</a></li>
              <li>
                <button className="pj-row" disabled={disabled} onClick={() => run(onSwap)}>
                  Swap speakers<span className="muted">Wrong person on screen. Clips re-render.</span>
                </button>
              </li>
              {REPROCESS_MODES.map((m) => (
                <li key={m.mode}>
                  <button className="pj-row" disabled={disabled} onClick={() => pickMode(m.mode)}>
                    {m.mode === 'render' ? 'Re-render clips' : m.label}
                    <span className="muted">{m.note}</span>
                  </button>
                </li>
              ))}
            </ul>
            <div className="btn-row"><button className="btn" onClick={onClose}>Close</button></div>
          </>
        )}
      </div>
    </div>
  );
}
