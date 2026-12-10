import { getPushKey, pushSubscribe, pushTest, pushUnsubscribe } from './api';

export type PushSupport = 'ok' | 'ios-needs-home-screen' | 'unsupported';
export type PushState = 'on' | 'off' | 'blocked';
export type CardState = 'hidden' | 'needs-home-screen' | 'off' | 'on' | 'blocked';

type Nav = Pick<Navigator, 'userAgent' | 'platform' | 'maxTouchPoints'> & { standalone?: boolean; serviceWorker?: unknown };

/** iPhone/iPad Safari tab: no push until the app is on the Home Screen. */
export function pushSupport(nav: Nav, win: object): PushSupport {
  const ios = /iPhone|iPad|iPod/.test(nav.userAgent) || (nav.platform === 'MacIntel' && nav.maxTouchPoints > 1);
  if (ios && nav.standalone !== true) return 'ios-needs-home-screen';
  if (!('serviceWorker' in nav) || !('PushManager' in win)) return 'unsupported';
  return 'ok';
}

/** key: null while loading, '' when the server has no VAPID key. */
export function cardState(i: {
  support: PushSupport;
  key: string | null;
  state: PushState | null;
  installHintDismissed: boolean;
}): CardState {
  if (i.support === 'unsupported' || i.key === null || i.key === '') return 'hidden';
  if (i.support === 'ios-needs-home-screen') return i.installHintDismissed ? 'needs-home-screen' : 'hidden';
  return i.state ?? 'hidden';
}

export function urlBase64ToUint8Array(s: string): Uint8Array {
  const b64 = (s + '='.repeat((4 - (s.length % 4)) % 4)).replace(/-/g, '+').replace(/_/g, '/');
  const raw = atob(b64);
  const out = new Uint8Array(raw.length);
  for (let i = 0; i < raw.length; i++) out[i] = raw.charCodeAt(i);
  return out;
}

export const currentSupport = () => pushSupport(navigator, window);

/** Never registers the worker: only looks at an existing registration. */
async function existingSubscription(): Promise<PushSubscription | null> {
  const reg = await navigator.serviceWorker.getRegistration('/sw.js');
  return reg ? reg.pushManager.getSubscription() : null;
}

export async function currentState(): Promise<PushState> {
  if (typeof Notification !== 'undefined' && Notification.permission === 'denied') return 'blocked';
  try {
    return (await existingSubscription()) ? 'on' : 'off';
  } catch {
    return 'off';
  }
}

/** Rejects with `message` if `p` hasn't settled after `ms` (the service worker can stall without an error). */
export function withTimeout<T>(p: Promise<T>, ms: number, message: string): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    const t = setTimeout(() => reject(new Error(message)), ms);
    p.then(
      (v) => { clearTimeout(t); resolve(v); },
      (e) => { clearTimeout(t); reject(e); },
    );
  });
}

export async function subscribe(): Promise<PushState> {
  const perm = await Notification.requestPermission(); // must run from the tap
  if (perm === 'denied') return 'blocked';
  if (perm !== 'granted') return 'off';
  const publicKey = await getPushKey();
  if (!publicKey) throw new Error('Notifications are not set up yet.');
  const sub = await withTimeout(
    (async () => {
      await navigator.serviceWorker.register('/sw.js');
      const reg = await navigator.serviceWorker.ready;
      return (
        (await reg.pushManager.getSubscription()) ??
        (await reg.pushManager.subscribe({
          userVisibleOnly: true,
          applicationServerKey: urlBase64ToUint8Array(publicKey) as BufferSource,
        }))
      );
    })(),
    20000,
    'Turning on notifications took too long. Try again.',
  );
  await pushSubscribe(sub.toJSON());
  return 'on';
}

export async function unsubscribe(): Promise<PushState> {
  const sub = await existingSubscription();
  if (sub) {
    const endpoint = sub.endpoint;
    await pushUnsubscribe(endpoint);
    await sub.unsubscribe();
  }
  return 'off';
}

export async function sendTest(): Promise<void> {
  const sub = await existingSubscription();
  if (!sub) throw new Error('Notifications are off on this device.');
  await pushTest(sub.endpoint);
}
