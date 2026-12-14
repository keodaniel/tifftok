# 04 · App polish (Home Screen app)

Status: built and checked in a browser (2026-12-10). Small task, built inline (web only).

## What changed

- `web/public/`: `manifest.webmanifest` (Tank Clips, standalone, portrait, #111), `favicon-32.png`, `icon-192.png`, `icon-512.png`, `icon-maskable-512.png` (art at 84% on a soft background), `apple-touch-icon.png` (180). Since 2026-12-14 all of these and the iPhone AppIcon come from one deployment artwork, `brand/app-icon-source.png`, via `python3 ios/tools/make_icon.py brand/app-icon-source.png` (trims the baked-in frame and rounded corners; iOS needs a square opaque 1024). Swap the artwork and re-run to rebrand.
- `web/index.html`: manifest link with `crossorigin="use-credentials"` (so the fetch carries the Access cookie), icons, `apple-mobile-web-app-status-bar-style: black-translucent` (content already pads by the safe area), app title, description.
- `web/src/components/InstallHint.tsx`: on iPhone/iPad Safari, not opened from the Home Screen, a dismissible card: "Add Tank Clips to your Home Screen — tap Share, then Add to Home Screen". Dismissal in localStorage `tt-a2hs-dismissed`; hidden in `display-mode: standalone`. Tests in `src/install.test.ts`.
- `styles.css`: no tap highlight, `touch-action: manipulation` (no double-tap zoom delay), no overscroll bounce, page background behind the status bar.

## Not done, on purpose

- **No service worker / offline.** The app is useless offline (uploads and clips need the network), and caching pages behind Cloudflare Access risks serving a stale login redirect.
- **No splash screens** (`apple-touch-startup-image` needs one image per device size).

## Checks

- `npm test` 17 passed, `npm run build` OK; manifest and icons served by `vite preview`; home screenshot as iPhone 15 (Playwright device) shows the hint.
- Not checked: adding to a real iPhone Home Screen behind Access (icon, full screen, status bar).
