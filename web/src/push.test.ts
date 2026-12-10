import { describe, expect, it } from 'vitest';
import { cardState, pushSupport, urlBase64ToUint8Array } from './push';

const IPHONE = 'Mozilla/5.0 (iPhone; CPU iPhone OS 26_1 like Mac OS X) AppleWebKit/605.1.15 Version/26.1 Mobile/15E148 Safari/604.1';
const CHROME = 'Mozilla/5.0 (Windows NT 10.0) Chrome/140';
const nav = (ua: string, extra: Record<string, unknown> = {}) =>
  ({ userAgent: ua, platform: 'Win32', maxTouchPoints: 0, serviceWorker: {}, ...extra }) as never;

describe('pushSupport', () => {
  it('iPhone Safari tab needs Home Screen', () =>
    expect(pushSupport(nav(IPHONE, { platform: 'iPhone', maxTouchPoints: 5 }), {})).toBe('ios-needs-home-screen'));
  it('iPhone standalone is ok', () =>
    expect(pushSupport(nav(IPHONE, { platform: 'iPhone', maxTouchPoints: 5, standalone: true }), { PushManager: 1 })).toBe('ok'));
  it('desktop Chrome with PushManager', () => expect(pushSupport(nav(CHROME), { PushManager: 1 })).toBe('ok'));
  it('no PushManager', () => expect(pushSupport(nav(CHROME), {})).toBe('unsupported'));
  it('no serviceWorker', () => {
    const n = nav(CHROME) as unknown as Record<string, unknown>;
    delete n.serviceWorker;
    expect(pushSupport(n as never, { PushManager: 1 })).toBe('unsupported');
  });
});

describe('cardState', () => {
  const base = { support: 'ok' as const, key: 'K', state: 'off' as const, installHintDismissed: false };
  it('maps on/off/blocked', () => {
    expect(cardState(base)).toBe('off');
    expect(cardState({ ...base, state: 'on' })).toBe('on');
    expect(cardState({ ...base, state: 'blocked' })).toBe('blocked');
  });
  it('hidden when unsupported, key missing or loading, state unknown', () => {
    expect(cardState({ ...base, support: 'unsupported' })).toBe('hidden');
    expect(cardState({ ...base, key: '' })).toBe('hidden');
    expect(cardState({ ...base, key: null })).toBe('hidden');
    expect(cardState({ ...base, state: null })).toBe('hidden');
  });
  it('needs-home-screen only after the install hint was dismissed', () => {
    const i = { ...base, support: 'ios-needs-home-screen' as const, state: null };
    expect(cardState(i)).toBe('hidden');
    expect(cardState({ ...i, installHintDismissed: true })).toBe('needs-home-screen');
    expect(cardState({ ...i, installHintDismissed: true, key: '' })).toBe('hidden');
  });
});

describe('urlBase64ToUint8Array', () => {
  it('decodes base64url without padding', () => {
    expect(Array.from(urlBase64ToUint8Array('-_8'))).toEqual([251, 255]);
    expect(Array.from(urlBase64ToUint8Array('AQID'))).toEqual([1, 2, 3]);
  });
});

import { withTimeout } from './push';
describe('withTimeout', () => {
  it('passes a value through', async () => expect(await withTimeout(Promise.resolve(3), 50, 'slow')).toBe(3));
  it('rejects when too slow', async () =>
    expect(withTimeout(new Promise(() => {}), 10, 'slow')).rejects.toThrow('slow'));
});
