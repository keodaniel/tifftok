import { useEffect, useState } from 'react';
import { getPushKey } from '../api';
import { APP_NAME } from '../brand';
import { cardState, currentState, currentSupport, sendTest, subscribe, unsubscribe, type PushState } from '../push';

function dismissed(): boolean {
  try {
    return localStorage.getItem('tt-a2hs-dismissed') === '1';
  } catch {
    return false;
  }
}

export default function NotifyCard() {
  const [support] = useState(currentSupport);
  const [key, setKey] = useState<string | null>(null);
  const [state, setState] = useState<PushState | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [note, setNote] = useState('');

  useEffect(() => {
    if (support === 'unsupported') return;
    let live = true;
    getPushKey().then((k) => live && setKey(k), () => live && setKey(''));
    if (support === 'ok') currentState().then((s) => live && setState(s));
    return () => {
      live = false;
    };
  }, [support]);

  const card = cardState({ support, key, state, installHintDismissed: dismissed() });
  if (card === 'hidden') return null;

  const run = (fn: () => Promise<PushState | void>, done = '') => async () => {
    setBusy(true);
    setError('');
    setNote('');
    try {
      const s = await fn();
      if (s) setState(s);
      setNote(done);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <aside className="notify-card" aria-label="Notifications">
      {card === 'needs-home-screen' && <p>Add to Home Screen to get a notification when clips are ready.</p>}
      {card === 'blocked' && <p>Notifications are blocked. Allow them in Settings → Notifications → {APP_NAME}.</p>}
      {card === 'off' && (
        <>
          <p>Get a notification when clips are ready</p>
          <div className="notify-actions">
            <button type="button" className="btn btn-primary" disabled={busy} onClick={run(subscribe)}>
              Turn on
            </button>
          </div>
        </>
      )}
      {card === 'on' && (
        <>
          <p><strong>Notifications are on</strong></p>
          <div className="notify-actions">
            <button type="button" className="btn" disabled={busy} onClick={run(sendTest, 'Test sent.')}>
              Send test
            </button>
            <button type="button" className="btn" disabled={busy} onClick={run(unsubscribe)}>
              Turn off
            </button>
          </div>
        </>
      )}
      {error && <p className="small muted notify-msg" role="alert">{error}</p>}
      {!error && note && <p className="small muted notify-msg" role="status">{note}</p>}
    </aside>
  );
}
