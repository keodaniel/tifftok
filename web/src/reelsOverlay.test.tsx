import { describe, expect, it } from 'vitest';
import { renderToStaticMarkup } from 'react-dom/server';
import ReelsOverlay, { REELS_OVERLAY_KEY, ReelsToggle, SAFE, readOverlayPref, writeOverlayPref } from './components/ReelsOverlay';

const memStore = () => {
  const m = new Map<string, string>();
  return { getItem: (k: string) => m.get(k) ?? null, setItem: (k: string, v: string) => void m.set(k, v) };
};

describe('ReelsOverlay', () => {
  it('draws the safe frame with the right insets', () => {
    expect(SAFE).toEqual({ top: 13, bottom: 22, left: 6, right: 17 });
    const html = renderToStaticMarkup(<ReelsOverlay />);
    expect(html).toContain('class="ro-frame" style="top:13%;bottom:22%;left:6%;right:17%"');
    expect(html).toContain('Reels');
    expect(html).toContain('Original audio');
  });
  it('persists the toggle in localStorage under reelsOverlay', () => {
    const s = memStore();
    expect(readOverlayPref(s)).toBe(false);
    writeOverlayPref(true, s);
    expect(s.getItem(REELS_OVERLAY_KEY)).toBe('1');
    expect(readOverlayPref(s)).toBe(true);
    writeOverlayPref(false, s);
    expect(readOverlayPref(s)).toBe(false);
    expect(readOverlayPref(null)).toBe(false);
  });
  it('toggle exposes aria-pressed', () => {
    expect(renderToStaticMarkup(<ReelsToggle on onChange={() => {}} />)).toContain('aria-pressed="true"');
    expect(renderToStaticMarkup(<ReelsToggle on={false} onChange={() => {}} />)).toContain('aria-pressed="false"');
  });
});
