# Podclip: setup and testing guide

For DK. How to get Podclip running and tested, as built on 2026-12-10 (`develop` branch). Follow the parts in order; each ends with a check.

**What Podclip does:** Tiff uploads a podcast recording (≤ 10 min for now) from her iPhone. The OptiPlex transcribes it, Claude picks 1–3 moments, and each one comes back as a 1080×1920 Reel with captions, speaker framing and branding. She reviews, edits, and saves to Photos.

```
iPhone (web app) ──▶ Cloudflare Worker (site + API) ──▶ D1 (database) + R2 (video storage)
                                  ▲
OptiPlex (Docker) ── asks for work every 15 s, uploads clips (outbound only)
```

**Tested so far:** everything on a computer with test-pattern video and a fake transcript: upload, processing, clip playback, editor and re-render, swap speakers, branding, all three layouts. **Not yet:** building the OptiPlex Docker image (the build environment here couldn't reach Debian's package servers), a real deploy, real speech (WhisperX), Claude's real clip picks, Tiff's footage, a real iPhone, push delivery, email. Part F is the plan for those.

---

## What you need

| Item | Notes |
| --- | --- |
| Cloudflare account with your domain (e.g. `tanktiff.com`) | R2 turned on (dashboard → R2; free up to 10 GB) |
| A PC with Git and Node.js 20+ | For deploying. Windows is fine (PowerShell or Git Bash) |
| The OptiPlex with Docker + Compose | Linux: <https://docs.docker.com/engine/install/>. About 15 GB free disk for the image and models |
| Hugging Face account + access token | <https://huggingface.co/settings/tokens>, "Read" token |
| Anthropic API key | <https://console.anthropic.com> → API keys. A 10-minute episode costs a few cents |
| Tiff's iPhone, iOS 16.4+ | 16.4+ is only needed for push notifications |

Keep a scratch note of the values marked 📝; later steps need them.

---

## Part A: Deploy the site to Cloudflare (on your PC, ~20 min)

1. Get the code and build the web app:
   ```bash
   git clone https://github.com/keodaniel/tifftok.git
   cd tifftok
   git checkout develop
   cd web && npm install && npm run build
   cd ../worker && npm install --legacy-peer-deps
   npx wrangler login            # opens the browser
   ```
2. Create the database and the storage bucket:
   ```bash
   npx wrangler d1 create tifftok
   npx wrangler r2 bucket create tifftok
   ```
   The first command prints a `database_id`. Paste it into `worker/wrangler.jsonc` in place of `00000000-0000-0000-0000-000000000000`.
3. Create the tables:
   ```bash
   npx wrangler d1 migrations apply tifftok --remote      # applies 0001–0004
   ```
4. Make the OptiPlex password 📝 and store it:
   ```bash
   node -e "console.log(require('crypto').randomBytes(32).toString('hex'))"
   npx wrangler secret put WORKER_TOKEN                   # paste the value
   ```
5. Deploy:
   ```bash
   npx wrangler deploy
   ```
6. Give it a proper address: Cloudflare dashboard → Workers & Pages → `tifftok` → Settings → Domains & Routes → Add → Custom domain → `clips.tanktiff.com` (or another subdomain). 📝 This is your **app URL**.

✅ **Check:** open the app URL. You should see `{"error":"Access is not configured"}` on `/api/episodes`, and the page itself loads but shows an error. That's correct: the site refuses everyone until Part B.

---

## Part B: Login with Cloudflare Access (~10 min)

1. Dashboard → Zero Trust (first time: pick a team name, Free plan) → Access → Applications → Add an application → **Self-hosted**. Domain: your app URL's hostname.
2. Policy 1, action **Allow**, include **Emails**: yours and Tiff's. Login method: One-time PIN.
3. Create a service token for the OptiPlex: Access → Service credentials → Service Tokens → Create. 📝 Copy the **Client ID** and **Client Secret** now (the secret is shown once).
4. Back on the application, add Policy 2, action **Service Auth**, include **Service Token** → the one you just made.
5. On the application's overview, 📝 copy the **Application Audience (AUD) Tag**. Your team domain is `https://<team-name>.cloudflareaccess.com`.
6. Copy `worker/.deploy.env.example` to `~/.config/tifftok/deploy.env` and set `ACCESS_TEAM_DOMAIN` and `ACCESS_AUD` to those two values (they stay out of the public repo), then deploy again with `cd worker && ./scripts/deploy.sh`.

✅ **Check:** open the app URL on your phone. You get Cloudflare's login page, a code by email, then "Podclip" with an **Upload a video** button. Try in a private window with an email not on the list: it should be refused.

---

## Part C: Set up the OptiPlex (~30 min, mostly waiting)

1. Get the code:
   ```bash
   git clone https://github.com/keodaniel/tifftok.git && cd tifftok && git checkout develop
   cd server && cp .env.example .env
   ```
2. Fill in `server/.env`:
   | Setting | Value |
   | --- | --- |
   | `API_URL` | your app URL, e.g. `https://clips.tanktiff.com` (no trailing slash) |
   | `WORKER_TOKEN` | the OptiPlex password from Part A step 4 |
   | `CF_ACCESS_CLIENT_ID` / `CF_ACCESS_CLIENT_SECRET` | the service token from Part B step 3 |
   | `HF_TOKEN` | your Hugging Face token |
   | `ANTHROPIC_API_KEY` | your Anthropic key |
   | `FAKE_PIPELINE` | **`1` for now** (dry run in Part F test 1) |
   Leave the rest as they are.
3. On Hugging Face, logged in as the token's owner, open these pages and accept the terms on each: <https://huggingface.co/pyannote/speaker-diarization-community-1> (the model current WhisperX uses), <https://huggingface.co/pyannote/speaker-diarization-3.1> and <https://huggingface.co/pyannote/segmentation-3.0> (older WhisperX). Without this, transcription fails with a 401/403.
4. Optional branding: put Tiff's logo (transparent PNG, ideally ~600 px wide) at `server/brand/logo.png`, then in `.env` set `BRAND_LOGO=/brand/logo.png` and `BRAND_END_TEXT=Follow @tanktiff` (or empty). Leave `BRAND_LOGO` empty if there's no file: a path to a missing file makes every render fail.
5. Start it:
   ```bash
   docker compose up -d --build      # first build takes a while: PyTorch + WhisperX
   docker compose logs -f            # Ctrl+C stops watching, not the worker
   ```

If the build fails, send me its last 30 lines: this is its first real build.

✅ **Check:** the log stays quiet (no `poll failed` lines). `poll failed: HTTP 401` means `WORKER_TOKEN` doesn't match; `HTTP 403` or an HTML login page means the service token or Policy 2 is wrong.

---

## Part D: Notifications (optional, ~15 min)

**Push** (iPhone, from the Home Screen app):
1. On your PC in `worker/`: `node scripts/vapid.mjs`. It prints two keys.
2. Put `VAPID_PUBLIC_KEY` in `wrangler.jsonc`, set `VAPID_SUBJECT` to `mailto:` + your email in `~/.config/tifftok/deploy.env` (private, not the repo), and store the private key: `npx wrangler secret put VAPID_PRIVATE_KEY`.
3. `./scripts/deploy.sh`.

**Email** (when clips are ready or processing fails):
1. Dashboard → your domain → Email → Email Routing → enable. Under Destination addresses add yours and Tiff's; each of you clicks the verification link. Email only goes to verified addresses.
2. In `~/.config/tifftok/deploy.env` set `NOTIFY_EMAILS` (both addresses, comma-separated; private, not the repo). In `wrangler.jsonc` set `NOTIFY_FROM` (e.g. `clips@tanktiff.com`) and `APP_URL` (your app URL), and uncomment the `send_email` line.
3. `./scripts/deploy.sh`.

✅ **Check:** see Part F test 1, step 7.

---

## Part E: Set up Tiff's iPhone (5 min)

1. Settings → Camera → Formats → **Most Compatible**. Settings → Camera → Record Video → **HDR Video off**. (Other settings make files the app rejects, with a message saying which setting to change.)
2. Record at 4K 30 fps (Settings → Camera → Record Video).
3. Open the app URL in Safari, log in, then Share → **Add to Home Screen**. From now on open Podclip from the Home Screen icon (needed for notifications).
4. In the app, under the upload button: **Turn on** notifications → allow → **Send test**.

---

## Part F: Testing plan

Tick each line. Note anything odd with a screenshot.

### Test 1: dry run (fake transcript, real everything else) — DK, ~20 min

OptiPlex `.env` has `FAKE_PIPELINE=1`. Use any 1–3 minute video recorded in Most Compatible.

1. [ ] Upload from the iPhone Home Screen app. The progress bar fills; the page then shows the episode as **Waiting**.
2. [ ] Within ~15 s the status moves through Downloading → Checking video → Transcribing → Picking clips → Rendering clips → Saving clips → **Ready**. The OptiPlex log shows each stage.
3. [ ] 1–3 clips ("Test clip 1"…, made-up words as subtitles) play in the page, each 1080×1920 and in one of three layouts.
4. [ ] **Keep / Skip** stick after reloading. **Copy caption** works. **Save / Share** offers "Save Video", and the clip lands in Photos.
5. [ ] **Edit** a clip: move the start +0.5 twice, pick Wide, change the title, tap a word → Hide word → **Save and re-render**. Within ~1–2 min the new version plays with all four changes.
6. [ ] **Swap speakers** re-renders the episode; your edits and Keep/Skip survive.
7. [ ] Notifications (if set up): a push "Clips ready" arrived on the iPhone and tapping it opened the episode; an email arrived at both addresses.
8. [ ] Upload a video recorded with HDR on (or a default HEVC iPhone video): it fails at **Checking video** with a message naming the iPhone settings.
9. [ ] Start an upload, turn on airplane mode for a minute, turn it off: the upload pauses; picking the same video again resumes without starting over.

### Test 2: real pipeline — DK, ~30 min

Set `FAKE_PIPELINE=0` in `.env`, then `docker compose up -d`. Use a real 3–5 minute recording of both hosts talking.

1. [ ] The first job downloads the Whisper and speaker models (several minutes, once). Transcribing then takes roughly the length of the video.
2. [ ] Clips have real subtitles that match the speech, and the right person is on screen. If not: **Swap speakers** once; if heads are cut off, adjust `BOX_LEFT` / `BOX_RIGHT` (Troubleshooting).
3. [ ] Each card shows a sensible score, category, title, caption and "Why".
4. [ ] Edit → subtitles show the real words; fixing a misheard word re-renders with the fix.
5. [ ] Fillers: on the OptiPlex, `ls server/data` shows one folder per episode (newest last with `ls -t`). Run
   `docker compose exec worker podclip stats /data/<episode-id>/work/transcript.json` and send me its output.
   `fillers` above 0 (a few per minute is normal speech) means Whisper kept the "um"s; `speakers` should show two labels with similar word counts; `no_speaker` should be near 0.

This is milestone 1, task 6 (WhisperX on real audio). If transcription fails, send me the last 30 lines of `docker compose logs`.

### Test 3: Tiff's test — Tiff, with an episode she has already cut in CapCut

> **Gate needs redefining (2026-12-13):** there are no CapCut versions to compare with; see `docs/progress.md`, milestone 1.

1. [ ] She records (or picks) ≤ 10 minutes, uploads from the Home Screen app, and gets the notification.
2. [ ] For each clip: watch, Keep or Skip, edit what bothers her, note **how long** the edits took.
3. [ ] Compare side by side with her CapCut versions: framing, captions (size, position, highlight colour), title, logo, pacing.
4. [ ] Her verdict on: switching vs split screen as the default, caption style, title on/off, end text, clip length. These are the open decisions in `docs/spec.md`.

Milestone 1 is done when she accepts the style on five clips from one real episode.

---

## Troubleshooting

| What you see | Likely cause → fix |
| --- | --- |
| `Access is not configured` | Part B step 6 not deployed yet |
| Login page loops, or the app says 403 after login | `ACCESS_AUD` / `ACCESS_TEAM_DOMAIN` don't match the Access application; copy them again and deploy |
| `Forbidden: no Access login on this request` | Access isn't in front of the URL you opened: the Access application's domain must be exactly the hostname in the address bar (workers.dev vs custom domain, `www.` or not) |
| `Forbidden: Access login rejected (...)` | `ACCESS_AUD` / `ACCESS_TEAM_DOMAIN` wrong: AUD from *this* application, domain as `https://<team>.cloudflareaccess.com` with no path; deploy again |
| Episode stuck on **Waiting** | OptiPlex not running or can't reach the site: `docker compose ps`, `docker compose logs --tail 50` |
| Log: `poll failed: HTTP 401` | `WORKER_TOKEN` in `.env` ≠ the Worker secret; set both again |
| Log: `poll failed: HTTP 403` / HTML in the error | Service token wrong, or Policy 2 (Service Auth) missing |
| Failed at Transcribing with 401/403, or `GatedRepoError` | Hugging Face terms not accepted for the model the log names (Part C step 3), or a bad `HF_TOKEN` |
| Failed at Picking clips | `ANTHROPIC_API_KEY` missing or out of credit; "No clips found" means the video was too short or had no usable moment |
| Failed at Rendering clips naming `/brand/logo.png` | `BRAND_LOGO` set but the file isn't in `server/brand/` |
| Wrong person on screen | **Swap speakers** on the episode page |
| Crops cut off heads | Edit `BOX_LEFT` / `BOX_RIGHT` in `.env` (`x,y,width,height` as fractions of the frame; default left and right halves), `docker compose up -d`, then Swap speakers twice to re-render |
| "Transcript missing" when re-rendering | Episode was processed before the editor existed; upload it again |
| No push notification | Must be opened from the Home Screen icon, iOS 16.4+; card says **on**; try **Send test**; check the keys in Part D |
| No email | Address not verified in Email Routing, or `send_email` still commented out |
| Upload stops at a percentage | Keep Safari/the app open and the phone awake; pick the same video again to resume |

---

## Day to day

- **Update after new code:** on the PC: `git pull`, `cd web && npm run build`, `cd ../worker && npx wrangler d1 migrations apply tifftok --remote && ./scripts/deploy.sh`. On the OptiPlex: `git pull && cd server && docker compose up -d --build`.
- **Where things live:** uploads and clips in R2 (`tifftok` bucket); episode working files on the OptiPlex in `server/data/<episode-id>/`.
- **Storage:** nothing is deleted automatically yet. Each upload stays in R2 (about 350 MB per minute of 4K) and in `server/data/`. Delete old ones by hand for now (R2 dashboard, and the folder on the OptiPlex).
- **Limits for now:** videos up to 10 minutes; 1–3 clips of 20–60 s (`CLIP_COUNT`, `CLIP_MIN`, `CLIP_MAX` in `.env`).

## Where to read more

`worker/README.md` (deploy, Access, notifications), `server/README.md` (OptiPlex), `docs/tasks/01…05` (what each feature does and what was tested), `docs/spec.md` (the full plan).
