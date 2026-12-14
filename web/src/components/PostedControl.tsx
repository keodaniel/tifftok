import { useState } from 'react';
import { markPosted, unmarkPosted, type Clip } from '../api';
import { postedLabel } from '../memory';
import '../styles/memory.css';

/** "Mark as posted" button, or the "Posted · Dec 14" chip with Undo. Reports the clip the API returned. */
export default function PostedControl({ clip, onChange }: { clip: Pick<Clip, 'id' | 'posted_at'>; onChange: (c: Clip) => void }) {
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState<string | null>(null);
  const run = async (fn: () => Promise<Clip>) => {
    setBusy(true);
    setErr(null);
    try {
      onChange(await fn());
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };
  return (
    <div className="posted-row">
      {clip.posted_at ? (
        <span className="posted-chip">
          <span aria-hidden="true">✓</span> {postedLabel(clip.posted_at)}
          <button type="button" className="posted-undo" disabled={busy} onClick={() => run(() => unmarkPosted(clip.id))}>Undo</button>
        </span>
      ) : (
        <button type="button" className="posted-btn" disabled={busy} onClick={() => run(() => markPosted(clip.id))}>
          {busy ? 'Saving…' : 'Mark as posted'}
        </button>
      )}
      {err && <p className="posted-err" role="alert">{err}</p>}
    </div>
  );
}
