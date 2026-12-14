# Tank Clips Worker (API + web app)

One Cloudflare Worker serves the API (`/api/*`, D1 + R2) and the built web app (`../web/dist`). Contract: `docs/tasks/01-mvp-test.md`.

## Local

```bash
cd web && npm install && npm run build
cd ../worker && npm install --legacy-peer-deps
cp .dev.vars.example .dev.vars                      # WORKER_TOKEN=dev-token
npx wrangler d1 migrations apply tifftok --local
npx wrangler dev                                    # http://localhost:8787
npm test && npm run typecheck
```

Process uploads locally: `API_URL=http://localhost:8787 WORKER_TOKEN=dev-token FAKE_PIPELINE=1 python -m clipworker.worker --once` (see `server/README.md`).

## First deploy

Needs `npx wrangler login` (or `CLOUDFLARE_API_TOKEN` with Workers, D1 and R2 edit rights) and R2 enabled on the account.

```bash
npx wrangler d1 create tifftok                      # paste the printed database_id into wrangler.jsonc
npx wrangler r2 bucket create tifftok
# If either command offers to add the binding to wrangler.jsonc for you, answer No:
# the config already binds them as DB and BUCKET, and an added "tifftok" binding
# collides ("Bindings must have unique names").
npx wrangler d1 migrations apply tifftok --remote
openssl rand -hex 32                                # the worker token; also goes in server/.env
npx wrangler secret put WORKER_TOKEN
cd ../web && npm run build && cd ../worker && npx wrangler deploy
```

The site answers 403 "Access is not configured" to everyone until the next step.

## Cloudflare Access (login)

1. Zero Trust → Access → Applications → Add → Self-hosted, on the Worker's hostname (`tifftok.<subdomain>.workers.dev`, or a custom domain such as `clips.tanktiff.com`).
2. Policy 1, **Allow**: emails of Tiff and you (one-time PIN).
3. Policy 2, **Service Auth**: a service token for the OptiPlex (Access → Service credentials → create). Its client id/secret go in `server/.env` as `CF_ACCESS_CLIENT_ID` / `CF_ACCESS_CLIENT_SECRET`.
4. Copy the application's AUD tag. Put it and the team domain in your private deploy env file, not in `wrangler.jsonc` (the repo is public): `cp .deploy.env.example ~/.config/tifftok/deploy.env`, then set `ACCESS_TEAM_DOMAIN` = `https://<team>.cloudflareaccess.com` and `ACCESS_AUD` = the tag, plus the alert addresses. Deploy again with `./scripts/deploy.sh`.

## Later deploys

`cd web && npm run build && cd ../worker && ./scripts/deploy.sh`. New migrations first: `npx wrangler d1 migrations apply tifftok --remote`.

**Never run a bare `npx wrangler deploy` on the live Worker.** `wrangler.jsonc` leaves `ACCESS_TEAM_DOMAIN`, `ACCESS_AUD` and the alert addresses empty (they are private), and `scripts/deploy.sh` passes them with `--var` from `~/.config/tifftok/deploy.env`. A bare deploy would blank them, and every request would get 403 "Access is not configured" until the next proper deploy.

## Notifications

Push (Web Push, VAPID) and email when an episode is ready or fails; spec: `docs/tasks/05-notifications.md`.

1. `node scripts/vapid.mjs` prints `VAPID_PUBLIC_KEY` and `VAPID_PRIVATE_KEY`.
2. Put the public key in `wrangler.jsonc` vars (`VAPID_PUBLIC_KEY`), and store the private one as a secret: `npx wrangler secret put VAPID_PRIVATE_KEY`. Set `VAPID_SUBJECT` to a real `mailto:` address. For local dev put both keys in `.dev.vars`.
3. Email (optional; push works without it): enable Email Routing on your domain (Cloudflare dashboard → Email → Email Routing), add each recipient under Destination addresses and click the verification link each receives (the `send_email` binding only delivers to verified addresses). Set `NOTIFY_EMAILS` (comma list), `NOTIFY_FROM` (an address on that domain) and `APP_URL`, then uncomment the `send_email` binding (`EMAIL`) in `wrangler.jsonc`.
4. `npx wrangler d1 migrations apply tifftok --remote` (adds `push_subscriptions`), then `npx wrangler deploy`.

Subscriptions are made from the web app (iPhone: from the Home Screen app, iOS 16.4+). Missing keys or binding are skipped silently.

### APNs (iPhone app)

The iPhone app registers its device token with `POST /api/push/apns {token}` (`DELETE /api/push/apns/:token` to remove); migration `0012_apns.sql` adds `apns_devices`. Every notification is also sent to these devices when all four are set, otherwise skipped silently:

- `npx wrangler secret put APNS_KEY_P8` (contents of the `AuthKey_XXXX.p8` from Apple Developer, Keys, with APNs enabled)
- `APNS_KEY_ID` (the key's 10-character id), `APNS_TEAM_ID`, `APNS_TOPIC` (the app's bundle id) as vars or secrets
- `APNS_SANDBOX=1` for development/TestFlight-debug builds (uses api.sandbox.push.apple.com); leave unset for production

Tokens Apple reports as dead (410, BadDeviceToken, DeviceTokenNotForTopic) are deleted.

## Full episode edit

Task 07 adds columns `edit_*` on `episodes` (migration `0007_full_edit.sql`; apply it with `npx wrangler d1 migrations apply tifftok --remote` before deploying the code). User routes: `POST|GET|PATCH /api/episodes/:id/edit`, `GET .../edit/video` (Range) and `.../edit/srt`. Worker routes under `/api/worker/episodes/:id/edit/` (`stage`, `fail`, `upload`, `upload/:n`, `upload/complete`, `srt`, `done`); `/api/worker/claim` returns `{edit: {...}}` after setup previews, episodes and clip renders. R2 keys: `episodes/<id>/edit/<generation>/episode.mp4|srt`.

## Script review

Task 11 adds `script_json`, `script_status` (`none | writing | proposed | approved`), `script_feedback` and `want_full` on `episodes` (migration `0009_script.sql`; apply it before deploying the code). Worker: `PUT /api/worker/episodes/:id/script` parks the episode at `waiting_review` and pushes "Script ready to review"; the claim's `episode` (and the edit claim) carries the approved `script`, plus `script_feedback` and, while revising, `script_draft`. User: `GET|PATCH /api/episodes/:id/script`, `POST .../script/revise`, `.../script/approve` (`{full?}` queues the edit too) and `.../script/reels` (`{ids}`, queues one clip render per Reel; the clip key is the Reel id). Spec: `docs/tasks/11-script-review.md`.

## Shows

Task 13 (`docs/tasks/13-shows.md`) adds the `shows` table and `episodes.show_id` (migration `0011_shows.sql`). The migration creates show `default` ("My podcast") from the old host names. Load a profile over it right after the migration, before deploying the code:

```bash
npx wrangler d1 migrations apply tifftok --remote
node scripts/import-show.mjs ../shows/p2p.json --id default --remote
```

Routes: `GET|POST /api/shows`, `GET|PATCH|DELETE /api/shows/:id`, `PUT /api/settings/default_show`. `GET|PUT /api/settings` stay as a view of the default show's left/right host names for older clients. Every worker job from `/api/worker/claim` carries `show`. Setup status `needs_tiff` is now `needs_review` (an old OptiPlex worker's `needs_tiff` is still accepted).

## App Review account

Apple's reviewers need to sign in without Tiff's Google/email login. They use an Access **service token**, and the Worker treats that token as a read-only reviewer who can only see one sample episode (task 20, item 1b).

1. Zero Trust dashboard, Access, Service Auth, Create Service Token. Copy the **Client ID** and **Client Secret** (the secret is shown once). These are the "Code ID" and "Code" the app asks for under "Sign in with a review code".
2. Open the Access application for `clips.tanktiff.com`, Policies, Add a policy: action **Service Auth**, include the token you just made. (A Service Auth policy is separate from the Allow policy for people.)
3. Tell the Worker who the reviewer is and which episode they may see:
   ```bash
   npx wrangler secret put REVIEW_CLIENT_ID    # the token's Client ID, e.g. abc123.access (or put it in wrangler.jsonc vars)
   npx wrangler secret put REVIEW_EPISODE_ID   # the sample episode's id (or a var)
   ```
   With `REVIEW_CLIENT_ID` unset there are no reviewers. Any other service token behaves as before (an editor).
4. Apply the migration before deploying the code (adds `edit_seconds` and `capcut_minutes`): `npx wrangler d1 migrations apply tifftok --remote`, then deploy from a clean `develop` worktree.

The reviewer can only `GET`: the episode list (filtered to the sample), `/api/episodes/<sample>/...`, the sample's clip `video`/`poster`, `/api/shows`, `/api/settings` and `/api/me`. Every write gets 403 `This demo account can't change anything.`; other episodes and routes get 404. The rule is applied once in the fetch dispatch, so new routes are closed to reviewers by default. `GET /api/me` returns `{role: "editor"|"reviewer", read_only}`.

## Edit time

Migration `0015_edit_time.sql`. `POST /api/episodes/:id/edit-time {screen, seconds}` adds `seconds` (0 to 3600 per call) to that screen's total; screens: `script`, `clips`, `clip_editor`, `full_episode`, `export`, `setup`. `PATCH /api/episodes/:id` also takes `capcut_minutes` (1 to 1440). Episodes return `edit_seconds` (object) and `capcut_minutes`.
