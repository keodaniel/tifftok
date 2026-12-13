# Task 17: iPhone M5, parity with the web app

Plan: `docs/ios.md` (M5). Builds on tasks 11 (script review), 12, 14-16. Not deployed.

## Goal
1. **Script review for phone episodes.** `process_audio` follows the same flow as `process` when `SCRIPT_REVIEW` is on (default): after voices, `phase_script`; a proposed script is uploaded and the episode waits (`waiting_review`); once approved, the reels in the script become the clips, and the approved script's cut tangents become cuts in the bundle's `edit` (kind `tangent`), as `process_edit` does for video episodes. With `SCRIPT_REVIEW=0` the old flow stays.
2. **Script review on the phone.** A Script screen: the AI's cut tangents as struck-through transcript sections (tap to keep or cut), the proposed Reels as cards (Make / Skip), title and chapters, "Ask for changes" (feedback text → `POST …/script/revise`), "Approve" (`POST …/script/approve`). Shapes from `GET/PATCH /api/episodes/:id/script` (read `worker/src/index.ts` and `web/src/components/ScriptReview.tsx`). The episode screen shows a "Review the script" banner when `status == waiting_review` or `script_status == proposed`.
3. **Episode menu on the phone.** Rename (`PATCH /api/episodes/:id {title}`), Delete (`DELETE /api/episodes/:id`, with confirm; also forget the local asset mapping), Run again (`POST /api/episodes/:id/reprocess {mode}`: "Pick new clips" = `clips`, "Start over" = `full`; no `render` for phone episodes), Check speakers.
4. **Native push (APNs).** Worker: table `apns_devices (token TEXT PRIMARY KEY, created_at, last_ok_at)` (migration `0012_apns.sql`); `POST /api/push/apns {token}` and `DELETE /api/push/apns/:token`; `notifyAll` also sends each message to every APNs device: ES256 JWT (`APNS_KEY_P8`, `APNS_KEY_ID`, `APNS_TEAM_ID`, cached 50 min), `POST https://api.push.apple.com/3/device/<token>` (or `api.sandbox.push.apple.com` when `APNS_SANDBOX=1`), headers `apns-topic: APNS_TOPIC`, `apns-push-type: alert`; body `{aps: {alert: {title, body}, sound: "default"}, episode_id, url}`. A 410 or `BadDeviceToken` removes the token. Not configured → skip silently. App: ask permission after the first upload, register, send the token; a tap opens the episode (`episode_id`); entitlement `aps-environment`.
5. **TestFlight lane.** `.github/workflows/ios-testflight.yml`: on tags `ios-v*` or manual dispatch; skips with a clear message when the `ASC_*`/`APPLE_TEAM_ID` secrets are missing; otherwise archives with automatic signing via the App Store Connect API key (`xcodebuild -allowProvisioningUpdates -authenticationKeyPath/-authenticationKeyID/-authenticationKeyIssuerID`), exports an `.ipa` (app-store-connect), and uploads with `xcrun altool --upload-app` (or `xcrun notarytool`-style API key auth). Build number = `github.run_number`.

## Parts and file ownership
| Part | Owns |
| --- | --- |
| A · Worker | `worker/migrations/0012_apns.sql`, `worker/src/**` (new `apns.ts`; `notify.ts` hook), `worker/test/**`, `worker/README.md` (APNs secrets) |
| B · OptiPlex | `server/tankclip/**`, `server/tests/**` |
| C · iOS | `ios/**`, `.github/workflows/ios-testflight.yml` |

All three in parallel.

## Acceptance
- `cd worker && npm test && npm run typecheck`: APNs JWT signing (verify with WebCrypto in the test), device register/unregister, send on notify with a stubbed fetch, 410 removes the token, unconfigured skips.
- `cd server && pytest -q`: audio episode with `SCRIPT_REVIEW=1` stops at `waiting_review` with a proposed script and no bundle; after approval the bundle's clips are the script's reels and its edit has the tangent cuts; `SCRIPT_REVIEW=0` unchanged.
- iOS CI green; the TestFlight workflow is valid YAML and exits 0 with a "secrets not set" notice when they are missing.
