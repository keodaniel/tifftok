import { describe, expect, it } from 'vitest';
import { shouldShowInstallHint } from './components/InstallHint';

const store = (v: string | null) => ({ getItem: () => v });
const nav = (ua: string, extra: Record<string, unknown> = {}) =>
  ({ userAgent: ua, platform: 'iPhone', maxTouchPoints: 5, ...extra }) as unknown as Navigator;
const IPHONE = 'Mozilla/5.0 (iPhone; CPU iPhone OS 26_1 like Mac OS X) AppleWebKit/605.1.15 Version/26.1 Mobile/15E148 Safari/604.1';

describe('shouldShowInstallHint', () => {
  it('shows in iPhone Safari', () => expect(shouldShowInstallHint(nav(IPHONE), store(null))).toBe(true));
  it('hides when opened from the Home Screen', () =>
    expect(shouldShowInstallHint(nav(IPHONE, { standalone: true }), store(null))).toBe(false));
  it('hides once dismissed', () => expect(shouldShowInstallHint(nav(IPHONE), store('1'))).toBe(false));
  it('hides on desktop', () =>
    expect(shouldShowInstallHint(nav('Mozilla/5.0 (Windows NT 10.0) Chrome/140', { platform: 'Win32', maxTouchPoints: 0 }), store(null))).toBe(false));
  it('shows on iPad (desktop UA)', () =>
    expect(shouldShowInstallHint(nav('Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) Safari/605', { platform: 'MacIntel' }), store(null))).toBe(true));
});
