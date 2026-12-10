# 05 · Push notifications and email

Status: built; unit-tested and checked in a browser, real push delivery not testable here (2026-12-10). Tiff learns that clips are ready (or that processing failed) without keeping the app open.

## Behaviour

| Event (Worker route) | Push | Email |
| --- | --- | --- |
| Episode ready (`POST /api/worker/episodes/:id/done`) | "Clips ready" · "<title> · 3 clips" → opens `#/e/<id>` | yes |
| Episode failed (`POST /api/worker/episodes/:id/fail`) | "Couldn't make clips" · "<title>: <first 120 chars of error>" → `#/e/<id>` | yes |
| Clip re-rendered (`POST /api/worker/clips/:id/rendered`) | "Clip updated" · "<clip title>" → `#/e/<episode>/c/<clip>` | no |
| Clip re-render failed (`POST /api/worker/clips/:id/fail`) | "Re-render failed" · "<clip title>" → editor | no |

- Sending never blocks or fails the worker route: it runs in `ctx.waitUntil`, errors are logged (`console.error`) and swallowed.
- Push goes to every stored subscription (one app, two users: Tiff and DK). Subscriptions answering 404/410 are deleted.
- Email goes to every address in `NOTIFY_EMAILS` (comma list) from `NOTIFY_FROM`, via Cloudflare Email Routing's `send_email` binding. That binding only delivers to **verified destination addresses**, which suits two known users and needs no API key. When the binding or vars are missing, email is skipped silently.

## Push design (Web Push, works on iPhone only from the Home Screen app, iOS 16.4+)

- VAPID (RFC 8292): ES256 JWT `{aud: <endpoint origin>, exp: now+12h, sub: VAPID_SUBJECT}` signed with WebCrypto; header `Authorization: vapid t=<jwt>, k=<VAPID_PUBLIC_KEY>`.
- Payload encryption (RFC 8291, `Content-Encoding: aes128gcm`, RFC 8188 record): ephemeral ECDH P-256, HKDF as in RFC 8291 §3.4, one record, `TTL: 86400`, `Urgency: high`. Payload JSON `{title, body, url}`.
- `worker/scripts/vapid.mjs` prints a new key pair: `VAPID_PUBLIC_KEY` (base64url uncompressed point, 65 bytes) and `VAPID_PRIVATE_KEY` (base64url 32-byte `d`).

## Data

`worker/migrations/0004_push.sql`:

```sql
CREATE TABLE push_subscriptions (
  endpoint TEXT PRIMARY KEY,
  p256dh TEXT NOT NULL,          -- base64url
  auth TEXT NOT NULL,            -- base64url
  user_email TEXT,               -- from the Access JWT, null locally
  created_at TEXT NOT NULL
);
```

## Env (`wrangler.jsonc`)

Vars: `VAPID_PUBLIC_KEY` (""), `VAPID_SUBJECT` ("mailto:" placeholder — the deployer fills it), `NOTIFY_EMAILS` (""), `NOTIFY_FROM` (""), `APP_URL` ("" → links built from the request origin are not available in worker routes, so emails link to APP_URL when set, else no link). Secret: `VAPID_PRIVATE_KEY`. Binding: `send_email: [{ name: "EMAIL" }]` (commented in the config until Email Routing is set up; code treats `env.EMAIL` as optional).

## API (user routes, Access like the rest)

| Method + path | Body → reply |
| --- | --- |
| `GET /api/push/key` | `{publicKey}` (`""` when not configured) |
| `POST /api/push/subscribe` | `{endpoint, keys: {p256dh, auth}}` (`PushSubscription.toJSON()`) → `{ok: true}`; upsert. 400 if the endpoint isn't `https:` or keys are missing |
| `POST /api/push/unsubscribe` | `{endpoint}` → `{ok: true}` |
| `POST /api/push/test` | `{endpoint}` → `{ok: true}` after sending "Notifications are on" to that one subscription (404 if unknown; 502 `{error}` with the push service's status if it refuses) |

## Web

- `web/public/sw.js`: **push only, no fetch handler, no caching** (see task 04). `push` → `showNotification(title, {body, icon: '/icon-192.png', badge: '/icon-192.png', data: {url}})`; `notificationclick` → focus an open app window and navigate it to `url`, else `clients.openWindow(url)`.
- `web/src/push.ts` (pure helpers tested + thin browser glue): `pushSupport()` → `'ok' | 'ios-needs-home-screen' | 'unsupported'` (iOS Safari not standalone → needs home screen; no `PushManager`/`serviceWorker` → unsupported); `subscribe()` (register `/sw.js`, `Notification.requestPermission()` from the tap, `pushManager.subscribe({userVisibleOnly: true, applicationServerKey})`, POST subscribe); `unsubscribe()`; `currentState()` → `'on' | 'off' | 'blocked'`.
- `web/src/components/NotifyCard.tsx` on the home page under the upload button, compact:
  - unsupported → hidden; ios-needs-home-screen → "Add to Home Screen to get a notification when clips are ready." (only if the install hint was dismissed, to avoid two cards); key not configured → hidden.
  - off → "Get a notification when clips are ready" + **Turn on**; on → "Notifications are on" + **Send test** + **Turn off**; blocked → "Notifications are blocked. Allow them in Settings → Notifications → Tank Clips."
- The service worker is registered only by `subscribe()`/when already on, never at page load otherwise.

## Parts

| Part | Owns |
| --- | --- |
| A · worker | `worker/**` (`src/push.ts` for VAPID + encryption, `src/notify.ts` for events → push/email, routes, migration, wrangler.jsonc, scripts/vapid.mjs, README section "Notifications") |
| B · web | `web/**` |

## Checks

- A: unit tests: a payload encrypted by `push.ts` decrypts with Node's `crypto` using a test subscription key pair (implement the RFC 8291 receiver side in the test); the VAPID JWT verifies with the public key; done/fail/rendered routes call the sender (stub `fetch` to a fake push endpoint, assert one POST with `Content-Encoding: aes128gcm` and a vapid header); a 410 deletes the subscription; email skipped without `env.EMAIL`, and with a stub `EMAIL.send` receives a MIME message to each `NOTIFY_EMAILS` address with the episode title in the subject. `npm test`, `npm run typecheck`.
- B: `npm test` (pushSupport cases, card state mapping), `npm run build`; screenshots at 375px of the card in off / on / blocked / needs-home-screen states (mocked), looked at.
- Orchestrator: wrangler dev end to end with a fake push endpoint is not possible (browsers' push services are external); check the route wiring with the unit tests and the subscribe flow in Chromium (permission granted via Playwright, subscription stored in D1).
- User: real iPhone from the Home Screen: turn on, Send test, then a real episode.

## Edge cases

| Case | Behaviour |
| --- | --- |
| iPhone Safari tab (not Home Screen) | Card says to add to Home Screen; no permission prompt |
| Permission denied | "blocked" text; no retry button (iOS won't ask again) |
| Subscription expired (410) | Deleted on the next send; card shows "off" on that phone next time (`getSubscription()` null) |
| Email Routing not set up | Email skipped, push still works |
| Many subscriptions | Sent in parallel (`Promise.allSettled`) |

## Results (2026-12-10)

- Tests: worker 13 (+ typecheck; a node:crypto receiver independently decrypts the aes128gcm payload, the VAPID JWT verifies with the public key), web 28 (+ build). `wrangler deploy --dry-run` bundles the `cloudflare:email` import.
- Screenshots of the card (off / on / blocked / needs-home-screen) at 375px, mocked.
- Headless Chromium can't subscribe (Playwright contexts are incognito-like: "Push API not supported in incognito"), so subscribe → D1 wasn't exercised in a browser. Added a 20 s timeout around service-worker registration + subscribe so the card can't hang.
- As built: push `url` is `/#/e/<id>` or `/#/e/<id>/c/<clip>`; without VAPID keys push is skipped, `/api/push/key` returns `""` (card hidden) and `/api/push/test` 503; email subject "<title>: <body>", base64 body; Turn off deletes the server row, then unsubscribes the browser.
- User checks after deploy: on the iPhone Home Screen app, Turn on → Send test; a real episode sends push + email; email arrives only at verified Email Routing addresses.
