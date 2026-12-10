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

Process uploads locally: `API_URL=http://localhost:8787 WORKER_TOKEN=dev-token FAKE_PIPELINE=1 python -m tankclip.worker --once` (see `server/README.md`).

## First deploy

Needs `npx wrangler login` (or `CLOUDFLARE_API_TOKEN` with Workers, D1 and R2 edit rights) and R2 enabled on the account.

```bash
npx wrangler d1 create tifftok                      # paste the printed database_id into wrangler.jsonc
npx wrangler r2 bucket create tifftok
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
4. Copy the application's AUD tag and set the vars in `wrangler.jsonc`: `ACCESS_TEAM_DOMAIN` = `https://<team>.cloudflareaccess.com`, `ACCESS_AUD` = the tag. Deploy again.

## Later deploys

`cd web && npm run build && cd ../worker && npx wrangler deploy`. New migrations: `npx wrangler d1 migrations apply tifftok --remote`.
