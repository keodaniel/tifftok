import { useState } from 'react';
import { APP_NAME } from '../brand';

const KEY = 'tt-a2hs-dismissed';

/** iPhone/iPad Safari only, and only when not already opened from the Home Screen. */
export function shouldShowInstallHint(nav: Navigator & { standalone?: boolean }, store: Pick<Storage, 'getItem'>): boolean {
  const ios = /iPhone|iPad|iPod/.test(nav.userAgent) || (nav.platform === 'MacIntel' && nav.maxTouchPoints > 1);
  return ios && nav.standalone !== true && store.getItem(KEY) !== '1';
}

export default function InstallHint() {
  const [show, setShow] = useState(() => {
    try {
      return shouldShowInstallHint(navigator, localStorage);
    } catch {
      return false;
    }
  });
  if (!show) return null;
  const dismiss = () => {
    try {
      localStorage.setItem(KEY, '1');
    } catch {
      /* private mode: just hide */
    }
    setShow(false);
  };
  return (
    <aside className="install-hint" aria-label="Add to Home Screen">
      <p>
        <strong>Add {APP_NAME} to your Home Screen</strong>
        <br />
        Tap <span className="share-glyph" aria-label="the Share button">Share</span>, then <em>Add to Home Screen</em>. It opens full screen, like an app.
      </p>
      <button type="button" className="btn hint-close" onClick={dismiss} aria-label="Dismiss">
        ✕
      </button>
    </aside>
  );
}
