import { useState } from 'react';

// Instagram Reels safe zones, as a share of the video box (matches the iPhone overlay).
export const SAFE = { top: 13, bottom: 22, left: 6, right: 17 } as const;
export const REELS_OVERLAY_KEY = 'reelsOverlay';

type Store = Pick<Storage, 'getItem' | 'setItem'>;
const defaultStore = (): Store | null => (typeof localStorage !== 'undefined' ? localStorage : null);

export function readOverlayPref(store: Store | null = defaultStore()): boolean {
  try { return store?.getItem(REELS_OVERLAY_KEY) === '1'; } catch { return false; }
}
export function writeOverlayPref(on: boolean, store: Store | null = defaultStore()): void {
  try { store?.setItem(REELS_OVERLAY_KEY, on ? '1' : '0'); } catch { /* private mode: not remembered */ }
}

/** [on, setOn]: remembered in localStorage. */
export function useReelsOverlay(): [boolean, (on: boolean) => void] {
  const [on, setOn] = useState(() => readOverlayPref());
  return [on, (v) => { setOn(v); writeOverlayPref(v); }];
}

export function ReelsToggle({ on, onChange }: { on: boolean; onChange: (on: boolean) => void }) {
  return (
    <button type="button" className="ro-toggle" aria-pressed={on} onClick={() => onChange(!on)}>
      <svg viewBox="0 0 24 24" width="16" height="16" aria-hidden="true" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
        <rect x="6.5" y="2.5" width="11" height="19" rx="2.5" /><path d="M10.5 18.5h3" />
      </svg>
      Instagram view
    </button>
  );
}

const icon = { viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', strokeWidth: 1.8, strokeLinecap: 'round', strokeLinejoin: 'round' } as const;

/** Wireframe of Instagram's Reels UI over a 9:16 box. Parent must be position:relative. */
export default function ReelsOverlay() {
  const { top, bottom, left, right } = SAFE;
  return (
    <div className="ro" aria-hidden="true" data-testid="reels-overlay">
      <div className="ro-shade" style={{ top: 0, left: 0, right: 0, height: `${top}%` }} />
      <div className="ro-shade" style={{ bottom: 0, left: 0, right: 0, height: `${bottom}%` }} />
      <div className="ro-shade" style={{ top: `${top}%`, bottom: `${bottom}%`, left: 0, width: `${left}%` }} />
      <div className="ro-shade" style={{ top: `${top}%`, bottom: `${bottom}%`, right: 0, width: `${right}%` }} />
      <div className="ro-frame" style={{ top: `${top}%`, bottom: `${bottom}%`, left: `${left}%`, right: `${right}%` }} />

      <div className="ro-top" style={{ height: `${top}%` }}>
        <span className="ro-title">Reels</span>
        <svg className="ro-cam" {...icon}><path d="M4 8h3l1.5-2h7L17 8h3v11H4z" /><circle cx="12" cy="13" r="3.2" /></svg>
      </div>

      <div className="ro-rail" style={{ width: `${right}%`, bottom: `${bottom}%` }}>
        <div className="ro-act"><svg {...icon}><path d="M12 20s-7-4.4-7-10a4 4 0 0 1 7-2.6A4 4 0 0 1 19 10c0 5.6-7 10-7 10z" /></svg><span>12.4K</span></div>
        <div className="ro-act"><svg {...icon}><path d="M4 5h16v11H9l-5 4z" /></svg><span>318</span></div>
        <div className="ro-act"><svg {...icon}><path d="M21 4 3 11l7 3 3 7z" /><path d="m10 14 11-10" /></svg><span>1.2K</span></div>
        <div className="ro-act"><svg {...icon} fill="currentColor" stroke="none"><circle cx="5" cy="12" r="1.6" /><circle cx="12" cy="12" r="1.6" /><circle cx="19" cy="12" r="1.6" /></svg></div>
      </div>

      <div className="ro-bottom" style={{ height: `${bottom}%`, right: `${right}%` }}>
        <div className="ro-who"><span className="ro-avatar" /><span className="ro-handle">yourshow</span><span className="ro-follow">Follow</span></div>
        <span className="ro-line">Caption text…</span>
        <span className="ro-line ro-short">Caption text…</span>
        <span className="ro-audio">♪ Original audio</span>
      </div>
    </div>
  );
}
