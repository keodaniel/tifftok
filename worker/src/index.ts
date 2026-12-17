import { accessEmail, accessToken, checkAccess, timingSafeEqual, type Identity } from "./access";
import { msgClipFailed, msgClipUpdated, msgEditFailed, msgEditReady, msgFailed, msgReady, msgScript, msgSetup, notifyAll, type Message, type NotifyEnv } from "./notify";
import { b64uToBytes, pushConfigured, sendPush } from "./push";
import { reconcile, SOURCE_GONE } from "./reconcile";

export interface Env {
  DB: D1Database;
  BUCKET: R2Bucket;
  ASSETS?: Fetcher;
  ACCESS_TEAM_DOMAIN?: string;
  ACCESS_AUD?: string;
  WORKER_TOKEN?: string;
  /** Test-only override; default 50 MiB. */
  PART_SIZE?: string;
  VAPID_PUBLIC_KEY?: string;
  VAPID_PRIVATE_KEY?: string;
  VAPID_SUBJECT?: string;
  APNS_KEY_P8?: string;
  APNS_KEY_ID?: string;
  APNS_TEAM_ID?: string;
  APNS_TOPIC?: string;
  APNS_SANDBOX?: string;
  /** Access service token client id of the App Review account; unset = no reviewers. */
  REVIEW_CLIENT_ID?: string;
  /** The one episode the reviewer may see. */
  REVIEW_EPISODE_ID?: string;
  NOTIFY_EMAILS?: string;
  NOTIFY_FROM?: string;
  APP_URL?: string;
  /** Email Routing send_email binding; optional until set up. */
  EMAIL?: { send(message: unknown): Promise<void> };
}

/** Fire-and-forget: never changes the route's reply. */
function notify(ctx: ExecutionContext, env: Env, msg: Message | null, email: boolean) {
  if (!msg) return;
  try {
    ctx.waitUntil(notifyAll(env as NotifyEnv, msg, { email }).catch((e) => console.error("notify failed", e)));
  } catch (e) {
    console.error("notify failed", e);
  }
}

const DEFAULT_PART_SIZE = 52428800;
const MAX_SIZE = 6 * 1024 ** 3;
const MAX_AUDIO_SIZE = 2 * 1024 ** 3;
const MAX_ASSET_JSON_BYTES = 10_000;
const MAX_MOUTH_BYTES = 5_000_000;
const MAX_BUNDLE_BYTES = 20_000_000;
const MAX_CLIP_BYTES = 100_000_000;
const STALE_MS = 2 * 3600_000;
const EDIT_STALE_MS = 3 * 3600_000;
const CLIP_STALE_MS = 30 * 60_000;
const MAX_TRANSCRIPT_BYTES = 20_000_000;

class HttpError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

const json = (data: unknown, status = 200, headers: HeadersInit = {}) =>
  new Response(JSON.stringify(data), {
    status,
    headers: { "Content-Type": "application/json", ...headers },
  });

const now = () => new Date().toISOString();
const partSize = (env: Env) => Number(env.PART_SIZE) > 0 ? Number(env.PART_SIZE) : DEFAULT_PART_SIZE;
const sourceKey = (id: string, kind: string = "video") => `episodes/${id}/source.${kind === "audio" ? "m4a" : "mp4"}`;
const sourceType = (kind: string) => (kind === "audio" ? "audio/mp4" : "video/mp4");
const mouthKey = (id: string) => `episodes/${id}/mouth.json`;
const bundleKey = (id: string) => `episodes/${id}/bundle.json`;
const transcriptKey = (id: string) => `episodes/${id}/transcript.json`;
const clipKey = (id: string, key: string, gen = 0) =>
  gen > 0 ? `episodes/${id}/clips/g${gen}/${key}.mp4` : `episodes/${id}/clips/${key}.mp4`;
const posterKeyFor = (videoKey: string) => videoKey.replace(/\.mp4$/, ".jpg");
const MAX_POSTER_BYTES = 2_000_000;
const setupPrefix = (id: string) => `episodes/${id}/setup/`;
const SETUP_FILE_RE = /^[a-z0-9_]+\.(jpg|m4a)$/;
const MAX_SETUP_FILE_BYTES = 10_000_000;
const MAX_SETUP_JSON_BYTES = 200_000;
// "needs_tiff" is accepted from old workers and stored as "needs_review".
const SETUP_STATUSES = ["proposed", "needs_review", "needs_tiff", "confirmed"];

async function body(req: Request): Promise<any> {
  try {
    const v = await req.json();
    return v && typeof v === "object" ? v : {};
  } catch {
    throw new HttpError(400, "Invalid JSON body");
  }
}

interface EpisodeRow {
  id: string;
  title: string;
  file_name: string;
  size_bytes: number;
  upload_id: string | null;
  status: string;
  stage: string | null;
  error: string | null;
  swap_speakers: number;
  created_at: string;
  updated_at: string;
  claimed_at: string | null;
  setup_json: string | null;
  setup_status: string;
  setup_source: string | null;
  setup_preview_pending: number;
  reprocess: string | null;
  generation: number;
  edit_status: string;
  edit_stage: string | null;
  edit_error: string | null;
  edit_claimed_at: string | null;
  edit_profile: string;
  edit_meta: string | null;
  edit_cuts: string | null;
  edit_restored: string | null;
  edit_added: string;
  edit_reviewed: string | null;
  show_id: string | null;
  edit_generation: number;
  edit_updated_at: string | null;
  edit_upload_id: string | null;
  edit_meta_edited: number;
  source_kind: string;
  asset_json: string | null;
  script_json: string | null;
  script_status: string;
  script_feedback: string | null;
  want_full: number;
  edit_seconds: string | null;
  capcut_minutes: number | null;
}

async function getEpisode(env: Env, id: string): Promise<EpisodeRow> {
  const row = await env.DB.prepare("SELECT * FROM episodes WHERE id = ?").bind(id).first<EpisodeRow>();
  if (!row) throw new HttpError(404, "Episode not found");
  return row;
}

type Handler = (req: Request, env: Env, p: string[], ctx: ExecutionContext) => Promise<Response>;
interface Route {
  method: string;
  re: RegExp;
  worker: boolean;
  h: Handler;
}
const routes: Route[] = [];
const route = (method: string, path: string, h: Handler, worker = false) => {
  routes.push({ method, re: new RegExp("^" + path.replace(/:\w+/g, "([^/]+)") + "$"), worker, h });
};

// ---------- user routes ----------

route("POST", "/api/episodes", async (req, env) => {
  const b = await body(req);
  const size = b.size_bytes;
  if (typeof b.file_name !== "string" || !b.file_name) throw new HttpError(400, "file_name required");
  if (!Number.isInteger(size) || size <= 0 || size > MAX_SIZE) throw new HttpError(400, "size_bytes must be between 1 byte and 6 GiB");
  const showId = (await checkShowId(env, b.show_id)) ?? (await defaultShowId(env));
  const kind = b.source === undefined ? "video" : b.source;
  if (kind !== "audio" && kind !== "video") throw new HttpError(400, "source must be audio or video");
  if (kind === "audio" && size > MAX_AUDIO_SIZE) throw new HttpError(400, "size_bytes must be at most 2 GiB for audio");
  let assetJson: string | null = null;
  if (b.asset !== undefined && b.asset !== null) {
    if (typeof b.asset !== "object" || Array.isArray(b.asset)) throw new HttpError(400, "asset must be an object");
    assetJson = JSON.stringify(b.asset);
    if (assetJson.length > MAX_ASSET_JSON_BYTES) throw new HttpError(413, "asset too large");
  }
  let setupJson: string | null = null;
  if (b.setup !== undefined && b.setup !== null) {
    setupJson = JSON.stringify(validNewSetup(b.setup));
    if (setupJson.length > MAX_SETUP_JSON_BYTES) throw new HttpError(413, "Setup too large");
  }
  const id = crypto.randomUUID();
  const title =
    typeof b.title === "string" && b.title.trim()
      ? b.title.trim()
      : b.file_name.replace(/\.[^./]+$/, "");
  const ps = partSize(env);
  const mp = await env.BUCKET.createMultipartUpload(sourceKey(id, kind), {
    httpMetadata: { contentType: sourceType(kind) },
  });
  const t = now();
  await env.DB.prepare(
    `INSERT INTO episodes (id,title,file_name,size_bytes,upload_id,status,created_at,updated_at,want_full,source_kind,asset_json,setup_json,setup_status,setup_source,show_id)
     VALUES (?,?,?,?,?,'uploading',?,?,?,?,?,?,?,?,?)`,
  ).bind(id, title, b.file_name, size, mp.uploadId, t, t, b.full === true ? 1 : 0, kind, assetJson, setupJson, setupJson ? "proposed" : "none", setupJson ? "auto" : null, showId).run();
  return json({ id, part_size: ps, part_count: Math.ceil(size / ps) }, 201);
});

route("PUT", "/api/episodes/:id/parts/:n", async (req, env, [id, nStr]) => {
  const ep = await getEpisode(env, id);
  if (ep.status !== "uploading" || !ep.upload_id) throw new HttpError(409, "Episode is not uploading");
  const n = Number(nStr);
  const count = Math.ceil(ep.size_bytes / partSize(env));
  if (!Number.isInteger(n) || n < 1 || n > count) throw new HttpError(400, `Part number must be 1..${count}`);
  if (!req.body) throw new HttpError(400, "Empty body");
  const mp = env.BUCKET.resumeMultipartUpload(sourceKey(id, ep.source_kind), ep.upload_id);
  const part = await mp.uploadPart(n, req.body);
  await env.DB.prepare(
    "INSERT INTO upload_parts (episode_id,n,etag) VALUES (?,?,?) ON CONFLICT(episode_id,n) DO UPDATE SET etag=excluded.etag",
  ).bind(id, n, part.etag).run();
  return json({ n, etag: part.etag });
});

route("GET", "/api/episodes/:id/parts", async (_req, env, [id]) => {
  await getEpisode(env, id);
  const r = await env.DB.prepare("SELECT n FROM upload_parts WHERE episode_id=? ORDER BY n").bind(id).all<{ n: number }>();
  return json({ parts: r.results.map((x) => x.n) });
});

route("POST", "/api/episodes/:id/complete", async (_req, env, [id]) => {
  const ep = await getEpisode(env, id);
  if (ep.status !== "uploading") return json({ status: ep.status });
  const count = Math.ceil(ep.size_bytes / partSize(env));
  const r = await env.DB.prepare("SELECT n, etag FROM upload_parts WHERE episode_id=? ORDER BY n").bind(id).all<{ n: number; etag: string }>();
  const have = new Set(r.results.map((x) => x.n));
  for (let i = 1; i <= count; i++) if (!have.has(i)) throw new HttpError(400, `Part ${i} is missing`);
  const parts = r.results.filter((x) => x.n <= count).map((x) => ({ partNumber: x.n, etag: x.etag }));
  if (ep.upload_id) {
    try {
      await env.BUCKET.resumeMultipartUpload(sourceKey(id, ep.source_kind), ep.upload_id).complete(parts);
    } catch (e) {
      // A concurrent complete may have won; accept if the object exists.
      if (!(await env.BUCKET.head(sourceKey(id, ep.source_kind)))) throw e;
    }
  }
  await env.DB.prepare("UPDATE episodes SET status='queued', upload_id=NULL, updated_at=? WHERE id=? AND status='uploading'").bind(now(), id).run();
  return json({ status: "queued" });
});

/** Requests whose verified identity is the App Review service token. */
const reviewers = new WeakSet<Request>();

route("GET", "/api/me", async (req) => {
  const reviewer = reviewers.has(req);
  return json({ role: reviewer ? "reviewer" : "editor", read_only: reviewer });
});

/** The iPhone app's sign-in callback (Apple's system sign-in sheet catches this scheme). Fixed, so this is never an open redirect. */
const APP_CALLBACK_SCHEME = "tifftok";
const APP_STATE_RE = /^[A-Za-z0-9_-]{16,128}$/;

/**
 * iPhone sign-in. The app opens this URL in Apple's system sign-in sheet (ASWebAuthenticationSession), where
 * Google sign-in works; Access signs the person in first, then this hands the Access token back to the app on
 * tifftok://signed-in. The sheet's cookies aren't readable by the app, hence the redirect. People only, never a
 * service token; `state` is the app's one-time nonce, echoed so the app can tell the answer is to its own request.
 */
route("GET", "/api/auth/app", async (req) => {
  const state = new URL(req.url).searchParams.get("state") ?? "";
  if (!APP_STATE_RE.test(state)) throw new HttpError(400, "Missing or bad state");
  const token = accessToken(req);
  if (!token || !accessEmail(req)) throw new HttpError(403, "Sign in with your email to use the app");
  const to = new URL(`${APP_CALLBACK_SCHEME}://signed-in`);
  to.searchParams.set("token", token);
  to.searchParams.set("state", state);
  return new Response(null, {
    status: 302,
    headers: { Location: to.toString(), "Cache-Control": "no-store", "Referrer-Policy": "no-referrer" },
  });
});

route("GET", "/api/episodes", async (_req, env) => {
  const rec = await reconcileSafe(env);
  const r = await env.DB.prepare(
    `SELECT e.id, e.title, e.status, e.stage, e.error, e.created_at, e.show_id,
            e.setup_status, e.edit_status, e.script_status, e.source_kind,
            (SELECT COUNT(*) FROM clips c WHERE c.episode_id = e.id) AS clip_count
     FROM episodes e ORDER BY e.created_at DESC`,
  ).all<Record<string, unknown>>();
  return json({ episodes: r.results.map((e) => ({ ...e, source_missing: !!rec?.sourceMissing.has(e.id as string) })) });
});

const CLIP_COLS =
  "id,key,start_s,end_s,title,hook,caption,category,score,layout,reason,decision,subtitle_overrides,render_status,render_error,version,has_poster,skip,cold_open,posted_at";

function parseOverrides(v: unknown): Record<string, string> {
  try {
    const o = JSON.parse(String(v ?? "{}"));
    return o && typeof o === "object" && !Array.isArray(o) ? o : {};
  } catch {
    return {};
  }
}
function parseSkip(v: unknown): [number, number][] {
  try {
    const a = JSON.parse(String(v ?? "[]"));
    return Array.isArray(a) ? a : [];
  } catch {
    return [];
  }
}
function parseColdOpen(v: unknown): { start: number; end: number; mode: string } | null {
  try {
    const o = typeof v === "string" ? JSON.parse(v) : v;
    return o && typeof o === "object" && !Array.isArray(o) ? o : null;
  } catch {
    return null;
  }
}
const outClip = (r: Record<string, unknown>) => ({
  ...r,
  subtitle_overrides: parseOverrides(r.subtitle_overrides),
  has_poster: !!r.has_poster,
  skip: parseSkip(r.skip),
  cold_open: parseColdOpen(r.cold_open),
});

const fin = (x: unknown): x is number => typeof x === "number" && Number.isFinite(x);

/** Skip ranges: at most `max` pairs [a,b], a<b, inside [lo,hi]; returned sorted and non-overlapping, or null. */
function validSkip(v: unknown, lo: number, hi: number, max: number, strict: boolean): [number, number][] | null {
  if (!Array.isArray(v) || v.length > max) return null;
  const out: [number, number][] = [];
  for (const p of v) {
    if (!Array.isArray(p) || p.length !== 2 || !fin(p[0]) || !fin(p[1]) || !(p[0] < p[1])) return null;
    if (strict && (p[0] < lo || p[1] > hi)) return null;
    out.push([p[0], p[1]]);
  }
  out.sort((x, y) => x[0] - y[0]);
  for (let i = 1; i < out.length; i++) if (out[i][0] < out[i - 1][1]) return null;
  return out;
}

/** Cold open {start,end,mode}: inside [lo,hi], 1-15 s, mode repeat|move; or null. */
function validColdOpen(v: unknown, lo: number, hi: number, strict: boolean): { start: number; end: number; mode: string } | null {
  if (!v || typeof v !== "object" || Array.isArray(v)) return null;
  const c = v as Record<string, unknown>;
  if (!fin(c.start) || !fin(c.end) || (c.mode !== "repeat" && c.mode !== "move")) return null;
  const len = c.end - c.start;
  if (len < 1 || len > 15) return null;
  if (strict && (c.start < lo || c.end > hi)) return null;
  return { start: c.start, end: c.end, mode: c.mode };
}

function publicEpisode(episode: EpisodeRow) {
  const {
    setup_json: _sj, setup_preview_pending: _sp, edit_meta: _em, edit_cuts: _ec, edit_restored: _er, edit_added: _ead, edit_reviewed: _erv,
    edit_upload_id: _eu, edit_claimed_at: _ecl, edit_meta_edited: _eme, edit_error: _eerr, edit_profile: _ep,
    edit_generation: _eg, edit_updated_at: _eua, script_json: _sc, script_feedback: _sf, asset_json, edit_seconds, ...pub
  } = episode;
  return { ...pub, asset: parseJson(asset_json), edit_seconds: parseJson(edit_seconds) ?? {} };
}

route("GET", "/api/episodes/:id", async (_req, env, [id]) => {
  const rec = await reconcileSafe(env, id);
  const episode = await getEpisode(env, id);
  const r = await env.DB.prepare(
    `SELECT ${CLIP_COLS} FROM clips WHERE episode_id=? ORDER BY score IS NULL, score DESC, start_s`,
  ).bind(id).all<Record<string, unknown>>();
  return json({ episode: { ...publicEpisode(episode), source_missing: !!rec?.sourceMissing.has(id) }, clips: r.results.map(outClip) });
});

route("PATCH", "/api/episodes/:id", async (req, env, [id]) => {
  const b = await body(req);
  const showId = await checkShowId(env, b.show_id);
  let title: string | undefined;
  let capcut: number | undefined;
  if (b.capcut_minutes !== undefined) {
    const m = b.capcut_minutes;
    if (typeof m !== "number" || !Number.isInteger(m) || m < 1 || m > 1440) throw new HttpError(400, "capcut_minutes must be a whole number from 1 to 1440");
    capcut = m;
  }
  if (b.title !== undefined || (showId === undefined && capcut === undefined)) {
    const t = typeof b.title === "string" ? b.title.trim() : "";
    if (t.length < 1 || t.length > 120) throw new HttpError(400, "Title must be 1 to 120 characters");
    title = t;
  }
  await getEpisode(env, id);
  await env.DB.prepare("UPDATE episodes SET title=COALESCE(?, title), show_id=COALESCE(?, show_id), capcut_minutes=COALESCE(?, capcut_minutes), updated_at=? WHERE id=?")
    .bind(title ?? null, showId ?? null, capcut ?? null, now(), id).run();
  return json({ episode: publicEpisode(await getEpisode(env, id)) });
});

/** Bring D1 in step with R2 (files deleted in the dashboard). Never fails the request it rides on. */
// Polling pages (every 5 to 10 s while busy) reuse a recent result instead of listing R2 again.
const recentRec = new Map<string, { at: number; res: Awaited<ReturnType<typeof reconcile>> }>();
async function reconcileSafe(env: Env, id?: string, fresh = false) {
  const k = id ?? "*";
  const hit = recentRec.get(k);
  if (!fresh && hit && Date.now() - hit.at < (id ? 10_000 : 30_000)) return hit.res;
  try {
    const res = await reconcile(env, id, { maxPages: id ? 5 : 10 });
    if (recentRec.size > 200) recentRec.clear();
    recentRec.set(k, { at: Date.now(), res });
    return res;
  } catch (e) {
    console.error("reconcile failed", e);
    return null;
  }
}

/** For actions that need the original recording again. */
async function requireSource(env: Env, ep: EpisodeRow) {
  if (!(await env.BUCKET.head(sourceKey(ep.id, ep.source_kind)))) throw new HttpError(409, SOURCE_GONE);
}

const EDIT_SCREENS = ["script", "clips", "clip_editor", "full_episode", "export", "setup"];

route("POST", "/api/episodes/:id/edit-time", async (req, env, [id]) => {
  const b = await body(req);
  if (typeof b.screen !== "string" || !EDIT_SCREENS.includes(b.screen)) throw new HttpError(400, `screen must be one of ${EDIT_SCREENS.join(", ")}`);
  const s = b.seconds;
  if (typeof s !== "number" || !Number.isFinite(s) || s <= 0 || s > 3600) throw new HttpError(400, "seconds must be more than 0 and at most 3600");
  await getEpisode(env, id);
  // The screen name is from the allowlist above, so the JSON path is safe.
  const path = `$.${b.screen}`;
  await env.DB.prepare(
    "UPDATE episodes SET edit_seconds = json_set(COALESCE(edit_seconds, '{}'), ?1, COALESCE(json_extract(COALESCE(edit_seconds, '{}'), ?1), 0) + ?2) WHERE id = ?3",
  ).bind(path, s, id).run();
  const row = await getEpisode(env, id);
  return json({ edit_seconds: parseJson(row.edit_seconds) ?? {} });
});

const BUSY_MSG = "Episode is being processed. Try again when it's done.";

route("DELETE", "/api/episodes/:id", async (_req, env, [id]) => {
  const ep = await getEpisode(env, id);
  const rendering = await env.DB.prepare("SELECT 1 AS x FROM clips WHERE episode_id=? AND render_status='rendering' LIMIT 1").bind(id).first();
  if (ep.status === "processing" || ep.edit_status === "processing" || rendering) throw new HttpError(409, BUSY_MSG);
  const uploads: [string, string | null][] = [
    [sourceKey(id, ep.source_kind), ep.upload_id],
    [editKey(id, ep.edit_generation, "episode.mp4"), ep.edit_upload_id],
  ];
  for (const [key, uploadId] of uploads) {
    if (!uploadId) continue;
    try {
      await env.BUCKET.resumeMultipartUpload(key, uploadId).abort();
    } catch (e) {
      console.warn("abort upload failed", e);
    }
  }
  let cursor: string | undefined;
  do {
    const l = await env.BUCKET.list({ prefix: `episodes/${id}/`, cursor });
    if (l.objects.length) await env.BUCKET.delete(l.objects.map((o) => o.key));
    cursor = l.truncated ? l.cursor : undefined;
  } while (cursor);
  await env.DB.batch([
    env.DB.prepare("DELETE FROM upload_parts WHERE episode_id=?").bind(id),
    env.DB.prepare("DELETE FROM clips WHERE episode_id=?").bind(id),
    env.DB.prepare("DELETE FROM episodes WHERE id=?").bind(id),
  ]);
  return json({ ok: true });
});

// ---------- shows ----------
// A show is one podcast: its hosts, look (brand), AI editor guidance and clip defaults.
// The D1 row stores hosts/brand/ai/clips as JSON text; brand/ai/clips hold only what was set,
// and readShow merges them over SHOW_DEFAULTS. Every worker claim payload carries the full
// `show` of its episode (episode job: episode.show; clip job: clip.show and clip.episode.show;
// edit job: edit.show; setup_preview job: setup_preview.show).

type Seat = "left" | "right" | null;
interface ShowHost { name: string; seat: Seat }
interface Show {
  id: string;
  name: string;
  hosts: ShowHost[];
  brand: Record<string, string | boolean>;
  ai: { about: string; tone: string; categories: string[]; hashtags: string[]; keep: string; cut: string; audience: string; banned_words: string[]; title_examples: string[]; avoid: string };
  glossary: Record<string, string>;
  clips: { count: number; min_len: number; max_len: number; layout: string };
  created_at: string;
  updated_at: string;
}
interface ShowRow {
  id: string; name: string; hosts_json: string; brand_json: string; ai_json: string; clips_json: string; glossary_json?: string;
  created_at: string; updated_at: string;
}

const DEFAULT_SHOW_HOSTS: ShowHost[] = [{ name: "Host 1", seat: "left" }, { name: "Host 2", seat: "right" }];
const DEFAULT_BRAND: Record<string, string | boolean> = {
  caption_font: "Anton", caption_color: "FFFFFF", caption_highlight: "FFD60A", caption_uppercase: true,
  hook_title: true, hook_font: "Anton", hook_color: "FFFFFF", hook_box: "1C1C1E", end_text: "",
};
const DEFAULT_AI = { about: "", tone: "", categories: ["advice", "opinion", "story", "funny", "other"], hashtags: [] as string[], keep: "", cut: "", audience: "", banned_words: [] as string[], title_examples: [] as string[], avoid: "" };
const DEFAULT_CLIPS = { count: 5, min_len: 20, max_len: 60, layout: "active_speaker" };
const SHOW_LAYOUTS = ["active_speaker", "split", "wide"];

const isPlain = (v: unknown): v is Record<string, any> => !!v && typeof v === "object" && !Array.isArray(v);

function parseObj(text: string | null | undefined): Record<string, any> {
  try {
    const v = JSON.parse(text ?? "{}");
    return isPlain(v) ? v : {};
  } catch {
    return {};
  }
}

function showFromRow(r: ShowRow): Show {
  let hosts: ShowHost[] = [];
  try {
    const v = JSON.parse(r.hosts_json);
    if (Array.isArray(v)) hosts = v.filter((h) => h && typeof h.name === "string").map((h) => ({ name: h.name, seat: h.seat === "left" || h.seat === "right" ? h.seat : null }));
  } catch {
    // use defaults below
  }
  if (!hosts.length) hosts = DEFAULT_SHOW_HOSTS.map((h) => ({ ...h }));
  return {
    id: r.id,
    name: r.name,
    hosts,
    brand: { ...DEFAULT_BRAND, ...parseObj(r.brand_json) },
    ai: { ...DEFAULT_AI, ...parseObj(r.ai_json) },
    glossary: cleanGlossary(parseObj(r.glossary_json)),
    clips: { ...DEFAULT_CLIPS, ...parseObj(r.clips_json) },
    created_at: r.created_at,
    updated_at: r.updated_at,
  };
}

async function readShowRow(env: Env, id: string): Promise<ShowRow | null> {
  return env.DB.prepare("SELECT * FROM shows WHERE id=?").bind(id).first<ShowRow>();
}

async function readShow(env: Env, id: string): Promise<Show> {
  const r = await readShowRow(env, id);
  if (!r) throw new HttpError(404, "Show not found");
  return showFromRow(r);
}

/** The show for an episode; a neutral default if the row is somehow missing, so claims never fail. */
async function showForEpisode(env: Env, id: string): Promise<Show> {
  const r = await readShowRow(env, id);
  if (r) return showFromRow(r);
  const t = now();
  return showFromRow({ id, name: "My podcast", hosts_json: "[]", brand_json: "{}", ai_json: "{}", clips_json: "{}", glossary_json: "{}", created_at: t, updated_at: t });
}

interface PostedBrief { title: string; hook: string; episode_id: string; start: number; end: number; posted_at: string }

/** A show for a job payload: the Show plus `posted` (its last 30 posted Reels and every one of this episode). */
async function showForJob(env: Env, showId: string, episodeId: string): Promise<Show & { posted: PostedBrief[] }> {
  const show = await showForEpisode(env, showId);
  const cols = "id, title, hook, episode_id, start_s, end_s, posted_at";
  const [recent, own] = await Promise.all([
    env.DB.prepare(`SELECT ${cols} FROM posted WHERE show_id=? ORDER BY posted_at DESC, id LIMIT 30`).bind(showId).all<any>(),
    env.DB.prepare(`SELECT ${cols} FROM posted WHERE show_id=? AND episode_id=? ORDER BY posted_at DESC, id`).bind(showId, episodeId).all<any>(),
  ]);
  const seen = new Set<string>();
  const posted: PostedBrief[] = [];
  for (const r of [...recent.results, ...own.results]) {
    if (seen.has(r.id)) continue;
    seen.add(r.id);
    posted.push({ title: r.title, hook: r.hook, episode_id: r.episode_id, start: r.start_s, end: r.end_s, posted_at: r.posted_at });
  }
  return { ...show, posted };
}

async function defaultShowId(env: Env): Promise<string> {
  const s = await env.DB.prepare("SELECT value FROM settings WHERE key='default_show'").first<{ value: string }>();
  if (s && (await readShowRow(env, s.value))) return s.value;
  const first = await env.DB.prepare("SELECT id FROM shows ORDER BY created_at, id LIMIT 1").first<{ id: string }>();
  return first?.id ?? "default";
}

function vText(v: unknown, label: string, max: number, min = 0): string {
  if (typeof v !== "string") throw new HttpError(400, `${label} must be text`);
  const t = v.trim();
  if (t.length < min || t.length > max) {
    throw new HttpError(400, min > 0 ? `${label} must be ${min} to ${max} characters` : `${label} must be at most ${max} characters`);
  }
  return t;
}
function vBool(v: unknown, label: string): boolean {
  if (typeof v !== "boolean") throw new HttpError(400, `${label} must be true or false`);
  return v;
}
function vColor(v: unknown, label: string): string {
  if (typeof v !== "string" || !/^[0-9a-fA-F]{6}$/.test(v.trim())) throw new HttpError(400, `${label} must be a 6-digit hex colour like FFD60A (no #)`);
  return v.trim().toUpperCase();
}
function vInt(v: unknown, label: string, min: number, max: number): number {
  if (typeof v !== "number" || !Number.isInteger(v) || v < min || v > max) throw new HttpError(400, `${label} must be a whole number from ${min} to ${max}`);
  return v;
}

/** Trims keys and values, drops empties, and keeps one entry per key (case-insensitive, last wins). */
function cleanGlossary(o: Record<string, any>): Record<string, string> {
  const byLower = new Map<string, [string, string]>();
  for (const [k, v] of Object.entries(o)) {
    if (typeof v !== "string") continue;
    const key = k.trim();
    const val = v.trim();
    if (!key || !val) continue;
    byLower.delete(key.toLowerCase());
    byLower.set(key.toLowerCase(), [key, val]);
  }
  return Object.fromEntries(byLower.values());
}

function vGlossary(v: unknown): Record<string, string> {
  if (!isPlain(v)) throw new HttpError(400, "glossary must be an object of heard word to written word");
  const entries = Object.entries(v);
  if (entries.length > 200) throw new HttpError(400, "A glossary can hold at most 200 names");
  for (const [k, val] of entries) {
    vText(k, "Each heard word", 60, 1);
    vText(val, `The spelling for "${k}"`, 60, 1);
  }
  return cleanGlossary(v);
}

function vHosts(v: unknown): ShowHost[] {
  if (!Array.isArray(v) || v.length < 1 || v.length > 6) throw new HttpError(400, "A show needs 1 to 6 hosts");
  const seats = new Set<string>();
  return v.map((h) => {
    if (!isPlain(h)) throw new HttpError(400, "Each host needs a name and a seat");
    const name = vText(h.name, "Host name", 40, 1);
    const seat = h.seat ?? null;
    if (seat !== null && seat !== "left" && seat !== "right") throw new HttpError(400, "Host seat must be left, right or null (off camera)");
    if (seat) {
      if (seats.has(seat)) throw new HttpError(400, `Only one host can sit ${seat}`);
      seats.add(seat);
    }
    return { name, seat: seat as Seat };
  });
}

const BRAND_VALIDATORS: Record<string, (v: unknown) => string | boolean> = {
  caption_font: (v) => vText(v, "caption_font", 60, 1),
  caption_color: (v) => vColor(v, "caption_color"),
  caption_highlight: (v) => vColor(v, "caption_highlight"),
  caption_uppercase: (v) => vBool(v, "caption_uppercase"),
  hook_title: (v) => vBool(v, "hook_title"),
  hook_font: (v) => vText(v, "hook_font", 60, 1),
  hook_color: (v) => vColor(v, "hook_color"),
  hook_box: (v) => vColor(v, "hook_box"),
  end_text: (v) => vText(v, "end_text", 80),
};

function vBrand(v: unknown): Record<string, string | boolean> {
  if (!isPlain(v)) throw new HttpError(400, "brand must be an object");
  const out: Record<string, string | boolean> = {};
  for (const [k, val] of Object.entries(v)) {
    const f = BRAND_VALIDATORS[k];
    if (!f) throw new HttpError(400, `Unknown brand setting: ${k}`);
    out[k] = f(val);
  }
  return out;
}

function vAi(v: unknown): Record<string, any> {
  if (!isPlain(v)) throw new HttpError(400, "ai must be an object");
  const out: Record<string, any> = {};
  for (const [k, val] of Object.entries(v)) {
    if (k === "about" || k === "tone" || k === "keep" || k === "cut" || k === "audience" || k === "avoid") out[k] = vText(val, k, 500);
    else if (k === "categories") {
      if (!Array.isArray(val)) throw new HttpError(400, "categories must be a list");
      const cats: string[] = [];
      for (const c of val) {
        const t = typeof c === "string" ? c.trim() : "";
        if (!/^[a-z][a-z0-9_-]{0,19}$/.test(t)) throw new HttpError(400, "Categories must be lowercase words of up to 20 characters");
        if (!cats.includes(t)) cats.push(t);
      }
      if (!cats.includes("other")) cats.push("other");
      if (cats.length < 2 || cats.length > 8) throw new HttpError(400, "A show needs 2 to 8 categories (including other)");
      out[k] = cats;
    } else if (k === "hashtags") {
      if (!Array.isArray(val) || val.length > 10) throw new HttpError(400, "hashtags must be a list of at most 10");
      const tags: string[] = [];
      for (const h of val) {
        const t = typeof h === "string" ? h.trim().replace(/^#+/, "") : "";
        if (!/^[A-Za-z0-9_]{1,30}$/.test(t)) throw new HttpError(400, "Hashtags must be letters, numbers or underscores, up to 30 characters");
        if (!tags.includes(t)) tags.push(t);
      }
      out[k] = tags;
    } else if (k === "banned_words") {
      if (!Array.isArray(val) || val.length > 30) throw new HttpError(400, "banned_words must be a list of at most 30 words");
      const words: string[] = [];
      for (const w of val) {
        const t = typeof w === "string" ? w.trim() : "";
        if (t.length < 1 || t.length > 40) throw new HttpError(400, "Each banned word must be 1 to 40 characters");
        if (!words.some((x) => x.toLowerCase() === t.toLowerCase())) words.push(t);
      }
      out[k] = words;
    } else if (k === "title_examples") {
      if (!Array.isArray(val) || val.length > 5) throw new HttpError(400, "title_examples must be a list of at most 5 titles");
      out[k] = val.map((x) => vText(x, "Each example title", 100, 1));
    } else throw new HttpError(400, `Unknown AI setting: ${k}`);
  }
  return out;
}

function vClips(v: unknown): Record<string, any> {
  if (!isPlain(v)) throw new HttpError(400, "clips must be an object");
  const out: Record<string, any> = {};
  for (const [k, val] of Object.entries(v)) {
    if (k === "count") out[k] = vInt(val, "Clip count", 1, 15);
    else if (k === "min_len") out[k] = vInt(val, "Minimum clip length", 10, 90);
    else if (k === "max_len") out[k] = vInt(val, "Maximum clip length", 11, 120);
    else if (k === "layout") {
      if (typeof val !== "string" || !SHOW_LAYOUTS.includes(val)) throw new HttpError(400, "layout must be active_speaker, split or wide");
      out[k] = val;
    } else throw new HttpError(400, `Unknown clips setting: ${k}`);
  }
  return out;
}

/** Applies a partial show body over the stored raw sections; returns the new raw values (validated). */
function applyShowPatch(b: Record<string, any>, cur: { name: string; hosts: ShowHost[]; brand: Record<string, any>; ai: Record<string, any>; clips: Record<string, any>; glossary: Record<string, string> }) {
  const name = b.name !== undefined ? vText(b.name, "Show name", 80, 1) : cur.name;
  const hosts = b.hosts !== undefined ? vHosts(b.hosts) : cur.hosts;
  const brand = b.brand !== undefined ? { ...cur.brand, ...vBrand(b.brand) } : cur.brand;
  const ai = b.ai !== undefined ? { ...cur.ai, ...vAi(b.ai) } : cur.ai;
  const clips = b.clips !== undefined ? { ...cur.clips, ...vClips(b.clips) } : cur.clips;
  const glossary = b.glossary !== undefined ? vGlossary(b.glossary) : cur.glossary;
  const eff = { ...DEFAULT_CLIPS, ...clips };
  if (eff.max_len <= eff.min_len) throw new HttpError(400, "Maximum clip length must be longer than the minimum");
  return { name, hosts, brand, ai, clips, glossary };
}

route("GET", "/api/shows", async (_req, env) => {
  const r = await env.DB.prepare("SELECT * FROM shows ORDER BY created_at, id").all<ShowRow>();
  return json({ shows: r.results.map(showFromRow), default_id: await defaultShowId(env) });
});

route("POST", "/api/shows", async (req, env) => {
  const b = await body(req);
  if (b.name === undefined) throw new HttpError(400, "Show name required");
  const v = applyShowPatch(b, { name: "", hosts: DEFAULT_SHOW_HOSTS.map((h) => ({ ...h })), brand: {}, ai: {}, clips: {}, glossary: {} });
  const id = crypto.randomUUID();
  const t = now();
  await env.DB.prepare("INSERT INTO shows (id,name,hosts_json,brand_json,ai_json,clips_json,glossary_json,created_at,updated_at) VALUES (?,?,?,?,?,?,?,?,?)")
    .bind(id, v.name, JSON.stringify(v.hosts), JSON.stringify(v.brand), JSON.stringify(v.ai), JSON.stringify(v.clips), JSON.stringify(v.glossary), t, t).run();
  return json(await readShow(env, id), 201);
});

route("GET", "/api/shows/:id", async (_req, env, [id]) => json(await readShow(env, id)));

route("PATCH", "/api/shows/:id", async (req, env, [id]) => {
  const b = await body(req);
  const row = await readShowRow(env, id);
  if (!row) throw new HttpError(404, "Show not found");
  const cur = showFromRow(row);
  const v = applyShowPatch(b, {
    name: cur.name, hosts: cur.hosts,
    brand: parseObj(row.brand_json), ai: parseObj(row.ai_json), clips: parseObj(row.clips_json), glossary: cur.glossary,
  });
  await env.DB.prepare("UPDATE shows SET name=?, hosts_json=?, brand_json=?, ai_json=?, clips_json=?, glossary_json=?, updated_at=? WHERE id=?")
    .bind(v.name, JSON.stringify(v.hosts), JSON.stringify(v.brand), JSON.stringify(v.ai), JSON.stringify(v.clips), JSON.stringify(v.glossary), now(), id).run();
  return json(await readShow(env, id));
});

route("POST", "/api/shows/:id/glossary", async (req, env, [id]) => {
  const b = await body(req);
  const row = await readShowRow(env, id);
  if (!row) throw new HttpError(404, "Show not found");
  const heard = vText(b.heard, "heard", 60, 1);
  const written = vText(b.written, "written", 60, 1);
  const g = cleanGlossary({ ...cleanGlossary(parseObj(row.glossary_json)), [heard]: written });
  if (Object.keys(g).length > 200) throw new HttpError(400, "A glossary can hold at most 200 names");
  await env.DB.prepare("UPDATE shows SET glossary_json=?, updated_at=? WHERE id=?").bind(JSON.stringify(g), now(), id).run();
  return json(await readShow(env, id));
});

route("DELETE", "/api/shows/:id/glossary/:heard", async (_req, env, [id, heard]) => {
  const row = await readShowRow(env, id);
  if (!row) throw new HttpError(404, "Show not found");
  const key = heard.trim().toLowerCase();
  const g = Object.fromEntries(Object.entries(cleanGlossary(parseObj(row.glossary_json))).filter(([k]) => k.toLowerCase() !== key));
  await env.DB.prepare("UPDATE shows SET glossary_json=?, updated_at=? WHERE id=?").bind(JSON.stringify(g), now(), id).run();
  return json(await readShow(env, id));
});

route("DELETE", "/api/shows/:id", async (_req, env, [id]) => {
  if (!(await readShowRow(env, id))) throw new HttpError(404, "Show not found");
  const n = await env.DB.prepare("SELECT COUNT(*) AS n FROM shows").first<{ n: number }>();
  if ((n?.n ?? 0) <= 1) throw new HttpError(409, "You can't delete your only show");
  const used = await env.DB.prepare("SELECT COUNT(*) AS n FROM episodes WHERE show_id=?").bind(id).first<{ n: number }>();
  if ((used?.n ?? 0) > 0) throw new HttpError(409, "This show has episodes. Move or delete them first.");
  const wasDefault = (await defaultShowId(env)) === id;
  await env.DB.prepare("DELETE FROM shows WHERE id=?").bind(id).run();
  if (wasDefault) {
    const next = await env.DB.prepare("SELECT id FROM shows ORDER BY created_at, id LIMIT 1").first<{ id: string }>();
    if (next) await env.DB.prepare("INSERT INTO settings (key,value) VALUES ('default_show',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value").bind(next.id).run();
  }
  return json({ ok: true });
});

route("PUT", "/api/settings/default_show", async (req, env) => {
  const b = await body(req);
  if (typeof b.id !== "string" || !(await readShowRow(env, b.id))) throw new HttpError(400, "Unknown show");
  await env.DB.prepare("INSERT INTO settings (key,value) VALUES ('default_show',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value").bind(b.id).run();
  return json({ default_id: b.id });
});

/** Validates a show_id from a request body; undefined when absent. */
async function checkShowId(env: Env, v: unknown): Promise<string | undefined> {
  if (v === undefined) return undefined;
  if (typeof v !== "string" || !(await readShowRow(env, v))) throw new HttpError(400, "Unknown show");
  return v;
}

// ---------- settings (back-compat view of the default show's left/right hosts) ----------

async function readHosts(env: Env): Promise<{ left: string; right: string }> {
  const show = await showForEpisode(env, await defaultShowId(env));
  const seat = (s: "left" | "right", fallback: string) => show.hosts.find((h) => h.seat === s)?.name ?? fallback;
  return { left: seat("left", "Host 1"), right: seat("right", "Host 2") };
}

route("GET", "/api/settings", async (_req, env) => json({ hosts: await readHosts(env) }));

route("PUT", "/api/settings", async (req, env) => {
  const b = await body(req);
  const h = b.hosts && typeof b.hosts === "object" ? b.hosts : {};
  const left = typeof h.left === "string" ? h.left.trim() : "";
  const right = typeof h.right === "string" ? h.right.trim() : "";
  for (const n of [left, right]) if (n.length < 1 || n.length > 30) throw new HttpError(400, "Host names must be 1 to 30 characters");
  const id = await defaultShowId(env);
  const show = await readShow(env, id);
  const hosts = show.hosts.map((x) => ({ ...x }));
  for (const [seat, name] of [["left", left], ["right", right]] as const) {
    const i = hosts.findIndex((x) => x.seat === seat);
    if (i >= 0) hosts[i].name = name;
    else hosts.push({ name, seat });
  }
  await env.DB.prepare("UPDATE shows SET hosts_json=?, updated_at=? WHERE id=?").bind(JSON.stringify(hosts.slice(0, 6)), now(), id).run();
  return json({ hosts: { left, right } });
});

function validNewSetup(v: any): Record<string, any> {
  if (!v || typeof v !== "object" || Array.isArray(v)) throw new HttpError(400, "setup must be an object");
  const fr = v.frame;
  if (!Array.isArray(fr) || fr.length !== 2 || !fr.every((n: unknown) => typeof n === "number" && Number.isFinite(n) && n > 0))
    throw new HttpError(400, "setup.frame must be [w, h]");
  const hosts = v.hosts;
  if (!hosts || typeof hosts !== "object" || Array.isArray(hosts)) throw new HttpError(400, "setup.hosts required");
  for (const s of ["left", "right"]) {
    const box = hosts[s]?.box;
    if (!Array.isArray(box) || box.length !== 4 || !box.every((n: unknown) => typeof n === "number" && Number.isFinite(n)))
      throw new HttpError(400, `setup.hosts.${s}.box must be 4 numbers`);
  }
  return v;
}

route("PUT", "/api/episodes/:id/mouth", async (req, env, [id]) => {
  await getEpisode(env, id);
  const len = Number(req.headers.get("Content-Length"));
  if (len > MAX_MOUTH_BYTES) throw new HttpError(413, "Mouth track too large");
  const buf = await req.arrayBuffer();
  if (!buf.byteLength) throw new HttpError(400, "Empty body");
  if (buf.byteLength > MAX_MOUTH_BYTES) throw new HttpError(413, "Mouth track too large");
  let m: any;
  try {
    m = JSON.parse(new TextDecoder().decode(buf));
  } catch {
    throw new HttpError(400, "Invalid JSON body");
  }
  if (!m || typeof m !== "object" || typeof m.rate !== "number" || !Number.isFinite(m.rate) || !Array.isArray(m.samples))
    throw new HttpError(400, "Mouth track needs numeric rate and samples array");
  await env.BUCKET.put(mouthKey(id), buf, { httpMetadata: { contentType: "application/json" } });
  return json({ ok: true });
});

route("GET", "/api/episodes/:id/bundle", async (_req, env, [id]) => {
  await getEpisode(env, id);
  const obj = await env.BUCKET.get(bundleKey(id));
  if (!obj) throw new HttpError(404, "Bundle not found");
  return new Response(obj.body, { headers: { "Content-Type": "application/json", "Cache-Control": "private, no-cache" } });
});

route("GET", "/api/episodes/:id/transcript", async (_req, env, [id]) => {
  const obj = await env.BUCKET.get(transcriptKey(id));
  if (!obj) throw new HttpError(404, "Transcript not found");
  return new Response(obj.body, { headers: { "Content-Type": "application/json" } });
});

interface ClipRow extends Record<string, unknown> {
  id: string;
  episode_id: string;
  key: string;
  start_s: number;
  end_s: number;
  layout: string;
  render_status: string | null;
  video_key: string;
  version: number;
}

async function editableClip(env: Env, id: string): Promise<ClipRow> {
  const clip = await env.DB.prepare("SELECT * FROM clips WHERE id=?").bind(id).first<ClipRow>();
  if (!clip) throw new HttpError(404, "Clip not found");
  const ep = await getEpisode(env, clip.episode_id);
  if (clip.render_status === "queued" || clip.render_status === "rendering") throw new HttpError(409, "Clip is rendering");
  if (ep.status !== "ready") throw new HttpError(409, `Episode is ${ep.status}`);
  return clip;
}

route("PATCH", "/api/clips/:id", async (req, env, [id]) => {
  const b = await body(req);
  const clip = await editableClip(env, id);
  const sets: string[] = [];
  const vals: unknown[] = [];
  const set = (col: string, v: unknown) => {
    sets.push(`${col}=?`);
    vals.push(v);
  };
  const start = b.start_s !== undefined ? b.start_s : clip.start_s;
  const end = b.end_s !== undefined ? b.end_s : clip.end_s;
  if (b.start_s !== undefined || b.end_s !== undefined) {
    if (typeof start !== "number" || typeof end !== "number" || !Number.isFinite(start) || !Number.isFinite(end))
      throw new HttpError(400, "start_s and end_s must be finite numbers");
    if (start < 0 || start >= end) throw new HttpError(400, "Need 0 <= start_s < end_s");
    if (end - start < 5 || end - start > 120) throw new HttpError(400, "Length must be 5 to 120 seconds");
    if (b.start_s !== undefined) set("start_s", start);
    if (b.end_s !== undefined) set("end_s", end);
  }
  if (b.layout !== undefined) {
    if (typeof b.layout !== "string" || !LAYOUTS.includes(b.layout)) throw new HttpError(400, "Invalid layout");
    set("layout", b.layout);
  }
  if (b.hook !== undefined) {
    if (typeof b.hook !== "string" || b.hook.length > 120) throw new HttpError(400, "hook must be a string of at most 120 characters");
    set("hook", b.hook);
  }
  if (b.caption !== undefined) {
    if (typeof b.caption !== "string" || b.caption.length > 2200) throw new HttpError(400, "caption must be a string of at most 2200 characters");
    set("caption", b.caption);
  }
  if (b.subtitle_overrides !== undefined) {
    const o = validOverrides(b.subtitle_overrides);
    if (!o) throw new HttpError(400, "Invalid subtitle_overrides");
    set("subtitle_overrides", JSON.stringify(o));
  }
  if (b.skip !== undefined) {
    const sk = validSkip(b.skip, start, end, 4, true);
    if (!sk) throw new HttpError(400, "skip must be at most 4 sorted, non-overlapping [from, to] pairs inside the clip");
    set("skip", JSON.stringify(sk));
  }
  if (b.cold_open !== undefined) {
    if (b.cold_open === null) set("cold_open", null);
    else {
      const co = validColdOpen(b.cold_open, start, end, true);
      if (!co) throw new HttpError(400, "cold_open must be {start, end, mode} inside the clip, 1 to 15 seconds, mode repeat or move");
      set("cold_open", JSON.stringify(co));
    }
  }
  if (sets.length) {
    await env.DB.prepare(`UPDATE clips SET ${sets.join(",")} WHERE id=?`).bind(...vals, id).run();
  }
  const row = await env.DB.prepare(`SELECT ${CLIP_COLS} FROM clips WHERE id=?`).bind(id).first<Record<string, unknown>>();
  return json(outClip(row!));
});

route("POST", "/api/clips/:id/posted", async (req, env, [id]) => {
  const b = await body(req);
  let at = now();
  if (b.posted_at !== undefined && b.posted_at !== null) {
    if (typeof b.posted_at !== "string" || Number.isNaN(Date.parse(b.posted_at))) throw new HttpError(400, "posted_at must be a date like 2026-12-14T09:30:00Z");
    at = new Date(b.posted_at).toISOString();
  }
  const clip = await env.DB.prepare("SELECT id, episode_id, title, hook, caption, start_s, end_s FROM clips WHERE id=?").bind(id).first<any>();
  if (!clip) throw new HttpError(404, "Clip not found");
  const ep = await env.DB.prepare("SELECT show_id FROM episodes WHERE id=?").bind(clip.episode_id).first<{ show_id: string }>();
  await env.DB.batch([
    env.DB.prepare("UPDATE clips SET posted_at=? WHERE id=?").bind(at, id),
    env.DB.prepare(
      `INSERT INTO posted (id,show_id,episode_id,clip_id,title,hook,caption,start_s,end_s,posted_at,created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?)
       ON CONFLICT(clip_id) DO UPDATE SET show_id=excluded.show_id, episode_id=excluded.episode_id, title=excluded.title, hook=excluded.hook,
         caption=excluded.caption, start_s=excluded.start_s, end_s=excluded.end_s, posted_at=excluded.posted_at`,
    ).bind(crypto.randomUUID(), ep?.show_id ?? "default", clip.episode_id, id, clip.title ?? "", clip.hook ?? "", clip.caption ?? "", clip.start_s, clip.end_s, at, now()),
  ]);
  const row = await env.DB.prepare(`SELECT ${CLIP_COLS} FROM clips WHERE id=?`).bind(id).first<Record<string, unknown>>();
  return json(outClip(row!));
});

route("DELETE", "/api/clips/:id/posted", async (_req, env, [id]) => {
  if (!(await env.DB.prepare("SELECT 1 AS x FROM clips WHERE id=?").bind(id).first())) throw new HttpError(404, "Clip not found");
  await env.DB.batch([
    env.DB.prepare("UPDATE clips SET posted_at=NULL WHERE id=?").bind(id),
    env.DB.prepare("DELETE FROM posted WHERE clip_id=?").bind(id),
  ]);
  const row = await env.DB.prepare(`SELECT ${CLIP_COLS} FROM clips WHERE id=?`).bind(id).first<Record<string, unknown>>();
  return json(outClip(row!));
});

route("GET", "/api/shows/:id/posted", async (_req, env, [id]) => {
  if (!(await readShowRow(env, id))) throw new HttpError(404, "Show not found");
  const r = await env.DB.prepare(
    "SELECT id, episode_id, clip_id, title, hook, caption, start_s, end_s, posted_at FROM posted WHERE show_id=? ORDER BY posted_at DESC, id LIMIT 200",
  ).bind(id).all<any>();
  return json({ posted: r.results.map(({ start_s, end_s, ...p }) => ({ ...p, start: start_s, end: end_s })) });
});

function validOverrides(v: unknown): Record<string, string> | null {
  if (!v || typeof v !== "object" || Array.isArray(v)) return null;
  const e = Object.entries(v as Record<string, unknown>);
  if (e.length > 2000) return null;
  for (const [k, t] of e) if (!/^\d{1,7}$/.test(k) || typeof t !== "string" || t.length > 60) return null;
  return v as Record<string, string>;
}

const RENDERED_ON_IPHONE = "Rendered on iPhone";

route("POST", "/api/clips/:id/render", async (_req, env, [id]) => {
  const clip = await editableClip(env, id);
  const cep = await getEpisode(env, clip.episode_id);
  if (cep.source_kind === "audio") throw new HttpError(409, RENDERED_ON_IPHONE);
  await requireSource(env, cep);
  await env.DB.prepare("UPDATE clips SET render_status='queued', render_error=NULL, render_claimed_at=NULL WHERE id=?").bind(id).run();
  return json({ render_status: "queued" });
});

function parseRange(h: string, size: number): { offset: number; length: number } | "bad" | null {
  const m = /^bytes=(\d*)-(\d*)$/.exec(h.trim());
  if (!m || (m[1] === "" && m[2] === "")) return null; // ignore malformed -> full
  let start: number, end: number;
  if (m[1] === "") {
    const n = Number(m[2]);
    if (n === 0) return "bad";
    start = Math.max(0, size - n);
    end = size - 1;
  } else {
    start = Number(m[1]);
    end = m[2] === "" ? size - 1 : Math.min(Number(m[2]), size - 1);
  }
  if (start >= size || start > end) return "bad";
  return { offset: start, length: end - start + 1 };
}

/** Serve an R2 object with Range support (video and audio seeking in Safari). */
async function serveObject(req: Request, env: Env, key: string, contentType: string, cache: string, what: string): Promise<Response> {
  const head = await env.BUCKET.head(key);
  if (!head) throw new HttpError(404, `${what} not found`);
  const size = head.size;
  const base = { "Content-Type": contentType, "Accept-Ranges": "bytes", "Cache-Control": cache };
  const rh = req.headers.get("Range");
  const range = rh ? parseRange(rh, size) : null;
  if (range === "bad") {
    return new Response(null, { status: 416, headers: { ...base, "Content-Range": `bytes */${size}` } });
  }
  if (range) {
    const obj = await env.BUCKET.get(key, { range });
    if (!obj || !("body" in obj)) throw new HttpError(404, `${what} not found`);
    return new Response(obj.body, {
      status: 206,
      headers: {
        ...base,
        "Content-Length": String(range.length),
        "Content-Range": `bytes ${range.offset}-${range.offset + range.length - 1}/${size}`,
      },
    });
  }
  const obj = await env.BUCKET.get(key);
  if (!obj || !("body" in obj)) throw new HttpError(404, `${what} not found`);
  return new Response(obj.body, { status: 200, headers: { ...base, "Content-Length": String(size) } });
}

/** A file that should be there is not: tidy that episode up in the background. */
async function onMissing<T>(ctx: ExecutionContext, env: Env, episodeId: string, f: () => Promise<T>): Promise<T> {
  try {
    return await f();
  } catch (e) {
    if (e instanceof HttpError && e.status === 404) ctx.waitUntil(reconcileSafe(env, episodeId, true));
    throw e;
  }
}

route("GET", "/api/clips/:id/video", async (req, env, [id], ctx) => {
  const clip = await env.DB.prepare("SELECT video_key, episode_id FROM clips WHERE id=?").bind(id).first<{ video_key: string; episode_id: string }>();
  if (!clip || !clip.video_key) throw new HttpError(404, clip ? "Video not found" : "Clip not found");
  return onMissing(ctx, env, clip.episode_id, () => serveObject(req, env, clip.video_key, "video/mp4", "private, max-age=3600", "Video"));
});

route("GET", "/api/clips/:id/poster", async (_req, env, [id], ctx) => {
  const clip = await env.DB.prepare("SELECT video_key, has_poster, episode_id FROM clips WHERE id=?").bind(id).first<{ video_key: string; has_poster: number; episode_id: string }>();
  if (!clip || !clip.has_poster) throw new HttpError(404, "Poster not found");
  const obj = await env.BUCKET.get(posterKeyFor(clip.video_key));
  if (!obj) {
    ctx.waitUntil(reconcileSafe(env, clip.episode_id, true));
    throw new HttpError(404, "Poster not found");
  }
  return new Response(obj.body, { headers: { "Content-Type": "image/jpeg", "Cache-Control": "private, max-age=31536000, immutable" } });
});

route("POST", "/api/clips/:id/decision", async (req, env, [id]) => {
  const b = await body(req);
  const d = b.decision;
  if (d !== null && d !== "approved" && d !== "rejected") throw new HttpError(400, "decision must be approved, rejected or null");
  const r = await env.DB.prepare("UPDATE clips SET decision=? WHERE id=?").bind(d, id).run();
  if (!r.meta.changes) throw new HttpError(404, "Clip not found");
  return json({ ok: true });
});

route("POST", "/api/episodes/:id/swap", async (_req, env, [id]) => {
  const ep = await getEpisode(env, id);
  if (ep.status === "uploading" || ep.status === "processing") throw new HttpError(409, `Episode is ${ep.status}`);
  await requireSource(env, ep);
  if (ep.status === "waiting_setup") {
    await env.DB.prepare("UPDATE episodes SET swap_speakers = 1 - swap_speakers, updated_at=? WHERE id=?").bind(now(), id).run();
    return json({ status: "waiting_setup" });
  }
  await env.DB.prepare(
    "UPDATE episodes SET swap_speakers = 1 - swap_speakers, status='queued', stage=NULL, error=NULL, claimed_at=NULL, updated_at=? WHERE id=?",
  ).bind(now(), id).run();
  return json({ status: "queued" });
});

const REPROCESS_MODES = ["render", "clips", "full"];

route("POST", "/api/episodes/:id/reprocess", async (req, env, [id]) => {
  const b = await body(req);
  const mode = b.mode;
  if (typeof mode !== "string" || !REPROCESS_MODES.includes(mode)) throw new HttpError(400, "mode must be render, clips or full");
  const ep = await getEpisode(env, id);
  const audio = ep.source_kind === "audio";
  if (audio && mode === "render") throw new HttpError(409, RENDERED_ON_IPHONE);
  if (ep.status === "uploading" || ep.status === "queued") throw new HttpError(409, `Episode is ${ep.status}`);
  if (ep.status === "processing" && ep.claimed_at && ep.claimed_at >= new Date(Date.now() - STALE_MS).toISOString())
    throw new HttpError(409, "Episode is processing");
  await requireSource(env, ep);
  const t = now();
  const stmts: D1PreparedStatement[] = [
    env.DB.prepare(
      `UPDATE episodes SET status='queued', stage=NULL, error=NULL, claimed_at=NULL, reprocess=?, generation=generation+1, updated_at=?
         ${mode === "clips" || mode === "full" ? ", script_status='none', script_json=NULL, script_feedback=NULL" : ""}
         ${mode === "full" && !audio ? ", setup_json=NULL, setup_source=NULL, setup_status='none', swap_speakers=0, setup_preview_pending=0" : ""}
       WHERE id=?`,
    ).bind(mode, t, id),
    env.DB.prepare(
      "UPDATE clips SET render_status=NULL, render_error=NULL, render_claimed_at=NULL WHERE episode_id=? AND render_status IN ('queued','failed')",
    ).bind(id),
  ];
  await env.DB.batch(stmts);
  if (mode === "full") {
    try {
      const prefix = setupPrefix(id);
      let cursor: string | undefined;
      do {
        const l = await env.BUCKET.list({ prefix, cursor });
        if (l.objects.length) await env.BUCKET.delete(l.objects.map((o) => o.key));
        cursor = l.truncated ? l.cursor : undefined;
      } while (cursor);
    } catch (e) {
      console.error("setup cleanup failed", e);
    }
  }
  return json({ status: "queued", mode });
});


// ---------- full episode edit (user) ----------

const EDIT_PROFILES = ["light", "balanced", "tight"];
const editKey = (id: string, gen: number, name: "episode.mp4" | "episode.srt" | "preview.m4a") => `episodes/${id}/edit/${gen}/${name}`;
const editPrefix = (id: string) => `episodes/${id}/edit/`;
const CUT_ID_RE = /^c[0-9a-f]{8}$/;

function parseJson(v: string | null): any {
  if (!v) return null;
  try {
    return JSON.parse(v);
  } catch {
    return null;
  }
}

const isStr = (v: unknown, max: number): v is string => typeof v === "string" && v.length <= max;
const strList = (v: unknown, maxItems: number, maxLen: number) =>
  Array.isArray(v) && v.length <= maxItems && v.every((x) => isStr(x, maxLen));

function validMeta(m: any): Record<string, unknown> {
  if (!m || typeof m !== "object" || Array.isArray(m)) throw new HttpError(400, "meta must be an object");
  const out: Record<string, unknown> = { ...m };
  if (m.title !== undefined && !isStr(m.title, 200)) throw new HttpError(400, "meta.title must be a string of at most 200 characters");
  if (m.summary !== undefined && !isStr(m.summary, 5000)) throw new HttpError(400, "meta.summary must be a string of at most 5000 characters");
  if (m.chapters !== undefined) {
    if (!Array.isArray(m.chapters) || m.chapters.length > 100) throw new HttpError(400, "meta.chapters must be an array of at most 100");
    for (const c of m.chapters) {
      if (!c || typeof c.at !== "number" || !Number.isFinite(c.at) || c.at < 0 || !isStr(c.title, 300))
        throw new HttpError(400, "Each chapter needs at (number >= 0) and title (string)");
    }
  }
  for (const k of ["alternatives", "tags"]) {
    if (m[k] !== undefined && !strList(m[k], 200, 500)) throw new HttpError(400, `meta.${k} must be an array of strings`);
  }
  if (JSON.stringify(out).length > 100_000) throw new HttpError(413, "meta too large");
  return out;
}

route("POST", "/api/episodes/:id/edit", async (req, env, [id]) => {
  const b = await body(req);
  const profile = b.profile === undefined ? undefined : b.profile;
  if (profile !== undefined && (typeof profile !== "string" || !EDIT_PROFILES.includes(profile)))
    throw new HttpError(400, "profile must be light, balanced or tight");
  const ep = await getEpisode(env, id);
  if (ep.source_kind === "audio") throw new HttpError(409, RENDERED_ON_IPHONE);
  if (ep.status === "uploading") throw new HttpError(409, "Episode is uploading");
  if (ep.edit_status === "processing" && ep.edit_claimed_at && ep.edit_claimed_at >= new Date(Date.now() - EDIT_STALE_MS).toISOString())
    throw new HttpError(409, "Full episode is being made");
  await requireSource(env, ep);
  const t = now();
  await env.DB.prepare(
    `UPDATE episodes SET edit_status='queued', edit_stage=NULL, edit_error=NULL, edit_claimed_at=NULL,
       edit_profile=COALESCE(?1, edit_profile), edit_generation=edit_generation+1, edit_upload_id=NULL, edit_updated_at=?2
     WHERE id=?3`,
  ).bind(profile ?? null, t, id).run();
  // bind order: ?1 profile, ?2 time, ?3 id
  return json({ status: "queued", profile: profile ?? ep.edit_profile, generation: ep.edit_generation + 1 });
});

const MANUAL_ID_RE = /^m[a-z0-9]{4,20}$/;

/** Stored manual cuts; anything that is not an array counts as none. */
function addedOf(v: string | null): { id: string; start: number; end: number }[] {
  const a = parseJson(v);
  return Array.isArray(a) ? a : [];
}

function validAdded(v: unknown): { id: string; start: number; end: number }[] {
  const bad = (m: string) => new HttpError(400, `added: ${m}`);
  if (!Array.isArray(v) || v.length > 500) throw bad("must be an array of at most 500 cuts");
  const seen = new Set<string>();
  const out: { id: string; start: number; end: number }[] = [];
  for (const c of v) {
    if (!c || typeof c !== "object" || Array.isArray(c)) throw bad("each cut needs id, start and end");
    const { id, start, end } = c as Record<string, unknown>;
    if (typeof id !== "string" || !MANUAL_ID_RE.test(id)) throw bad("id must be m followed by 4 to 20 lowercase letters or digits");
    if (seen.has(id)) throw bad(`duplicate id ${id}`);
    seen.add(id);
    if (typeof start !== "number" || typeof end !== "number" || !Number.isFinite(start) || !Number.isFinite(end) || start < 0 || !(end > start))
      throw bad(`${id} needs finite times with 0 <= start < end`);
    if (end - start > 1800) throw bad(`${id} is longer than 30 minutes`);
    out.push({ id, start, end });
  }
  return out.sort((a, b) => a.start - b.start);
}

route("GET", "/api/episodes/:id/edit", async (_req, env, [id]) => {
  const ep = await getEpisode(env, id);
  let video = false;
  let srt = false;
  let audio = false;
  if (ep.edit_status === "ready" || ep.edit_generation > 0) {
    video = !!(await env.BUCKET.head(editKey(id, ep.edit_generation, "episode.mp4")));
    srt = !!(await env.BUCKET.head(editKey(id, ep.edit_generation, "episode.srt")));
    audio = !!(await env.BUCKET.head(editKey(id, ep.edit_generation, "preview.m4a")));
  }
  const restored = parseJson(ep.edit_restored);
  const reviewed = parseJson(ep.edit_reviewed);
  return json({
    status: ep.edit_status,
    stage: ep.edit_stage,
    error: ep.edit_error,
    profile: ep.edit_profile,
    meta: parseJson(ep.edit_meta),
    cuts: parseJson(ep.edit_cuts),
    restored: Array.isArray(restored) ? restored : [],
    added: addedOf(ep.edit_added),
    reviewed: Array.isArray(reviewed) ? reviewed : [],
    video,
    srt,
    audio,
    generation: ep.edit_generation,
    updated_at: ep.edit_updated_at,
  });
});

route("PATCH", "/api/episodes/:id/edit", async (req, env, [id]) => {
  const b = await body(req);
  const ep = await getEpisode(env, id);
  const sets: string[] = [];
  const vals: unknown[] = [];
  if (b.meta !== undefined) {
    sets.push("edit_meta=?", "edit_meta_edited=1");
    vals.push(JSON.stringify(validMeta(b.meta)));
  }
  const idList = (name: string, v: unknown): string[] => {
    if (!Array.isArray(v) || v.length > 5000 || !v.every((x) => typeof x === "string" && CUT_ID_RE.test(x)))
      throw new HttpError(400, `${name} must be an array of cut ids`);
    return [...new Set(v as string[])];
  };
  const oldRestored: string[] = parseJson(ep.edit_restored) ?? [];
  const oldReviewed: string[] = parseJson(ep.edit_reviewed) ?? [];
  const newRestored = b.restored === undefined ? oldRestored : idList("restored", b.restored);
  const newReviewed = b.reviewed === undefined ? oldReviewed : idList("reviewed", b.reviewed);
  if (b.restored !== undefined) {
    sets.push("edit_restored=?");
    vals.push(JSON.stringify(newRestored));
  }
  if (b.added !== undefined) {
    sets.push("edit_added=?");
    vals.push(JSON.stringify(validAdded(b.added)));
  }
  if (b.reviewed !== undefined) {
    sets.push("edit_reviewed=?");
    vals.push(JSON.stringify(newReviewed));
  }
  const stmts: D1PreparedStatement[] = [];
  if (sets.length) {
    stmts.push(env.DB.prepare(`UPDATE episodes SET ${sets.join(",")}, edit_updated_at=? WHERE id=?`).bind(...vals, now(), id));
  }
  // One feedback row per decision change; a cut in both lists counts as restored.
  const changed = new Set([
    ...newRestored.filter((x) => !oldRestored.includes(x)),
    ...newReviewed.filter((x) => !oldReviewed.includes(x)),
  ]);
  if (changed.size && ep.show_id) {
    const cutList = parseJson(ep.edit_cuts)?.cuts;
    const byId = new Map<string, any>((Array.isArray(cutList) ? cutList : []).map((c: any) => [c?.id, c]));
    for (const cid of changed) {
      const c = byId.get(cid);
      if (!c) continue;
      stmts.push(
        env.DB.prepare(
          "INSERT INTO cut_feedback (show_id, episode_id, cut_id, kind, tier, action, created_at) VALUES (?,?,?,?,?,?,?)",
        ).bind(ep.show_id, id, cid, String(c.kind ?? ""), String(c.tier ?? "auto"), newRestored.includes(cid) ? "restored" : "kept", now()),
      );
    }
  }
  if (stmts.length) await env.DB.batch(stmts);
  const row = await getEpisode(env, id);
  const restored = parseJson(row.edit_restored);
  const reviewed = parseJson(row.edit_reviewed);
  return json({
    meta: parseJson(row.edit_meta),
    restored: Array.isArray(restored) ? restored : [],
    added: addedOf(row.edit_added),
    reviewed: Array.isArray(reviewed) ? reviewed : [],
  });
});

route("GET", "/api/episodes/:id/edit/audio", async (req, env, [id]) => {
  const ep = await getEpisode(env, id);
  return serveObject(req, env, editKey(id, ep.edit_generation, "preview.m4a"), "audio/mp4", "private, no-cache", "Preview audio");
});

route("GET", "/api/shows/:id/cut-stats", async (_req, env, [id]) => {
  await readShow(env, id);
  const { results } = await env.DB.prepare(
    "SELECT kind, tier, action, COUNT(*) AS n FROM cut_feedback WHERE show_id=? GROUP BY kind, tier, action",
  ).bind(id).all<{ kind: string; tier: string; action: string; n: number }>();
  const kinds: Record<string, Record<string, { kept: number; restored: number }>> = {};
  for (const r of results) {
    const t = ((kinds[r.kind] ??= {})[r.tier] ??= { kept: 0, restored: 0 });
    if (r.action === "restored" || r.action === "kept") t[r.action] = r.n;
  }
  return json({ kinds });
});

function safeName(title: string, ext: string): string {
  const base = title.replace(/[^\w\- ]+/g, "").trim().replace(/\s+/g, "-").slice(0, 80) || "episode";
  return `${base}.${ext}`;
}

route("GET", "/api/episodes/:id/edit/video", async (req, env, [id], ctx) => {
  const ep = await getEpisode(env, id);
  const res = await onMissing(ctx, env, id, () => serveObject(req, env, editKey(id, ep.edit_generation, "episode.mp4"), "video/mp4", "private, no-cache", "Video"));
  if (new URL(req.url).searchParams.get("download") === "1") {
    res.headers.set("Content-Disposition", `attachment; filename="${safeName(ep.title, "mp4")}"`);
  }
  return res;
});

route("GET", "/api/episodes/:id/edit/srt", async (req, env, [id]) => {
  const ep = await getEpisode(env, id);
  const obj = await env.BUCKET.get(editKey(id, ep.edit_generation, "episode.srt"));
  if (!obj) throw new HttpError(404, "Subtitles not found");
  return new Response(obj.body, {
    headers: {
      "Content-Type": "text/plain; charset=utf-8",
      "Content-Disposition": `attachment; filename="${safeName(ep.title, "srt")}"`,
      "Cache-Control": "private, no-cache",
    },
  });
});

// ---------- setup (user) ----------

function parseSetup(v: string | null): Record<string, any> | null {
  if (!v) return null;
  try {
    const o = JSON.parse(v);
    return o && typeof o === "object" && !Array.isArray(o) ? o : null;
  } catch {
    return null;
  }
}

route("GET", "/api/episodes/:id/setup", async (_req, env, [id]) => {
  const ep = await getEpisode(env, id);
  const files: Record<string, string> = {};
  const prefix = setupPrefix(id);
  let cursor: string | undefined;
  do {
    const l = await env.BUCKET.list({ prefix, cursor });
    for (const o of l.objects) {
      const name = o.key.slice(prefix.length);
      if (SETUP_FILE_RE.test(name)) files[name] = `/api/episodes/${id}/setup/files/${name}`;
    }
    cursor = l.truncated ? l.cursor : undefined;
  } while (cursor);
  return json({
    status: ep.setup_status,
    source: ep.setup_source,
    setup: parseSetup(ep.setup_json),
    swap_speakers: ep.swap_speakers,
    files,
  });
});

route("GET", "/api/episodes/:id/setup/files/:name", async (req, env, [id, name]) => {
  if (!SETUP_FILE_RE.test(name)) throw new HttpError(404, "File not found");
  const ct = name.endsWith(".jpg") ? "image/jpeg" : "audio/mp4";
  return serveObject(req, env, setupPrefix(id) + name, ct, "private, no-cache", "File");
});

const frac = (v: unknown) => typeof v === "number" && Number.isFinite(v);
function fractionBox(v: unknown, frame: [number, number]): number[] {
  if (!Array.isArray(v) || v.length !== 4 || !v.every(frac)) throw new HttpError(400, "Each box must be [x, y, w, h] fractions");
  const [x, y, w, h] = v as number[];
  const E = 1e-6;
  if (x < -E || y < -E || w <= 0 || h <= 0 || x + w > 1 + E || y + h > 1 + E) throw new HttpError(400, "Box must lie inside the frame");
  const px = Math.max(0, Math.round(x * frame[0]));
  const py = Math.max(0, Math.round(y * frame[1]));
  const pw = Math.min(frame[0] - px, Math.round(w * frame[0]));
  const ph = Math.min(frame[1] - py, Math.round(h * frame[1]));
  if (pw < 2 || ph < 2) throw new HttpError(400, "Box is too small");
  return [px, py, pw, ph];
}

route("POST", "/api/episodes/:id/setup", async (req, env, [id]) => {
  const b = await body(req);
  const ep = await getEpisode(env, id);
  const t = now();
  if (b.action === "confirm") {
    if (ep.setup_status === "none") throw new HttpError(409, "Setup is not ready yet");
    const requeue = ep.status === "waiting_setup";
    await env.DB.prepare(
      `UPDATE episodes SET setup_status='confirmed', setup_source=CASE WHEN setup_status='confirmed' THEN setup_source ELSE 'user' END,
         status=CASE WHEN status='waiting_setup' THEN 'queued' ELSE status END,
         stage=CASE WHEN status='waiting_setup' THEN NULL ELSE stage END,
         claimed_at=CASE WHEN status='waiting_setup' THEN NULL ELSE claimed_at END, updated_at=? WHERE id=?`,
    ).bind(t, id).run();
    return json({ setup_status: "confirmed", status: requeue ? "queued" : ep.status });
  }
  if (b.action === "swap") {
    if (ep.status === "uploading" || ep.status === "processing") {
      // Only the mapping changes; the server reads swap_speakers when it plans.
      await env.DB.prepare("UPDATE episodes SET swap_speakers = 1 - swap_speakers, updated_at=? WHERE id=?").bind(t, id).run();
      return json({ swap_speakers: 1 - ep.swap_speakers, status: ep.status });
    }
    const requeue = ep.status === "ready";
    await env.DB.prepare(
      `UPDATE episodes SET swap_speakers = 1 - swap_speakers, updated_at=?1,
         status=CASE WHEN status='ready' THEN 'queued' ELSE status END,
         stage=CASE WHEN status='ready' THEN NULL ELSE stage END,
         error=CASE WHEN status='ready' THEN NULL ELSE error END,
         claimed_at=CASE WHEN status='ready' THEN NULL ELSE claimed_at END
       WHERE id=?2`,
    ).bind(t, id).run();
    return json({ swap_speakers: 1 - ep.swap_speakers, status: requeue ? "queued" : ep.status });
  }
  if (b.action === "adjust") {
    const setup = parseSetup(ep.setup_json);
    const fr = setup?.frame;
    if (!setup || !Array.isArray(fr) || fr.length !== 2 || !(fr[0] > 0) || !(fr[1] > 0)) throw new HttpError(409, "Setup is not ready yet");
    const hosts = b.hosts;
    if (!hosts || typeof hosts !== "object" || Array.isArray(hosts)) throw new HttpError(400, "hosts required");
    const sides = ["left", "right"].filter((s) => hosts[s] !== undefined);
    if (!sides.length) throw new HttpError(400, "hosts.left or hosts.right required");
    setup.hosts = setup.hosts && typeof setup.hosts === "object" ? setup.hosts : {};
    for (const s of sides) {
      const box = fractionBox(hosts[s], fr as [number, number]);
      setup.hosts[s] = { ...(setup.hosts[s] ?? {}), box };
    }
    await env.DB.prepare(
      "UPDATE episodes SET setup_json=?, setup_source='user', setup_status='proposed', setup_preview_pending=1, updated_at=? WHERE id=?",
    ).bind(JSON.stringify(setup), t, id).run();
    return json({ setup_status: "proposed", setup });
  }
  throw new HttpError(400, "action must be confirm, swap or adjust");
});

route("GET", "/api/push/key", async (_req, env) => json({ publicKey: pushConfigured(env) ? env.VAPID_PUBLIC_KEY : "" }));

function parseSub(b: any): { endpoint: string; p256dh: string; auth: string } {
  const endpoint = b.endpoint;
  const p256dh = b.keys?.p256dh;
  const auth = b.keys?.auth;
  let ok = typeof endpoint === "string" && endpoint.length <= 2000;
  if (ok) {
    try {
      ok = new URL(endpoint).protocol === "https:";
    } catch {
      ok = false;
    }
  }
  if (!ok) throw new HttpError(400, "endpoint must be an https URL");
  if (typeof p256dh !== "string" || typeof auth !== "string" || !p256dh || !auth) throw new HttpError(400, "keys.p256dh and keys.auth required");
  try {
    if (b64uToBytes(p256dh).length !== 65 || b64uToBytes(auth).length < 1) throw new Error();
  } catch {
    throw new HttpError(400, "Invalid keys");
  }
  return { endpoint, p256dh, auth };
}

route("POST", "/api/push/subscribe", async (req, env) => {
  const s = parseSub(await body(req));
  await env.DB.prepare(
    `INSERT INTO push_subscriptions (endpoint,p256dh,auth,user_email,created_at) VALUES (?,?,?,?,?)
     ON CONFLICT(endpoint) DO UPDATE SET p256dh=excluded.p256dh, auth=excluded.auth, user_email=excluded.user_email`,
  ).bind(s.endpoint, s.p256dh, s.auth, accessEmail(req), now()).run();
  return json({ ok: true });
});

route("POST", "/api/push/unsubscribe", async (req, env) => {
  const b = await body(req);
  if (typeof b.endpoint !== "string" || !b.endpoint) throw new HttpError(400, "endpoint required");
  await env.DB.prepare("DELETE FROM push_subscriptions WHERE endpoint=?").bind(b.endpoint).run();
  return json({ ok: true });
});

route("POST", "/api/push/apns", async (req, env) => {
  const b = await body(req);
  if (typeof b.token !== "string" || !/^[0-9a-fA-F]{32,200}$/.test(b.token)) throw new HttpError(400, "token must be a hex string of 32-200 characters");
  await env.DB.prepare("INSERT INTO apns_devices (token,created_at) VALUES (?,?) ON CONFLICT(token) DO NOTHING").bind(b.token.toLowerCase(), now()).run();
  return json({ ok: true });
});

route("DELETE", "/api/push/apns/:token", async (_req, env, p) => {
  await env.DB.prepare("DELETE FROM apns_devices WHERE token=?").bind(p[0].toLowerCase()).run();
  return json({ ok: true });
});

route("POST", "/api/push/test", async (req, env) => {
  const b = await body(req);
  if (typeof b.endpoint !== "string" || !b.endpoint) throw new HttpError(400, "endpoint required");
  const sub = await env.DB.prepare("SELECT endpoint, p256dh, auth FROM push_subscriptions WHERE endpoint=?").bind(b.endpoint).first<{ endpoint: string; p256dh: string; auth: string }>();
  if (!sub) throw new HttpError(404, "Subscription not found");
  if (!pushConfigured(env)) throw new HttpError(503, "Push is not configured");
  let status: number;
  try {
    ({ status } = await sendPush(sub, { title: "Notifications are on", body: "You'll hear from us when clips are ready.", url: "/" }, env));
  } catch (e) {
    console.error("push test failed", e);
    return json({ error: "Push service unreachable" }, 502);
  }
  if (status === 404 || status === 410) {
    await env.DB.prepare("DELETE FROM push_subscriptions WHERE endpoint=?").bind(sub.endpoint).run();
  }
  if (status >= 400) return json({ error: `Push service refused: ${status}`, status }, 502);
  return json({ ok: true });
});

// ---------- script review (user) ----------

const TANGENT_DECISIONS = ["cut", "keep"];
const REEL_DECISIONS = ["make", "skip"];
const MAX_SCRIPT_BYTES = 1_000_000;

function scriptOf(ep: EpisodeRow): Record<string, any> {
  const s = parseJson(ep.script_json);
  if (!s || typeof s !== "object" || Array.isArray(s) || ep.script_status === "none") throw new HttpError(409, "No script yet");
  if (!Array.isArray(s.tangents)) s.tangents = [];
  if (!Array.isArray(s.reels)) s.reels = [];
  return s;
}

const randHex = (n: number) =>
  [...crypto.getRandomValues(new Uint8Array(Math.ceil(n / 2)))].map((x) => x.toString(16).padStart(2, "0")).join("").slice(0, n);

/** A hand-picked span of the episode: 5 to 120 s plus an optional title. */
function validSpan(v: unknown, what: string, keys: [string, string] = ["start", "end"]): { start: number; end: number; title: string } {
  if (!v || typeof v !== "object" || Array.isArray(v)) throw new HttpError(400, `${what} must be an object`);
  const o = v as Record<string, unknown>;
  const start = o[keys[0]];
  const end = o[keys[1]];
  if (typeof start !== "number" || typeof end !== "number" || !Number.isFinite(start) || !Number.isFinite(end) || start < 0 || !(end > start))
    throw new HttpError(400, `${keys[0]} and ${keys[1]} must be finite numbers with 0 <= ${keys[0]} < ${keys[1]}`);
  if (end - start < 5 || end - start > 120) throw new HttpError(400, "A Reel must be 5 to 120 seconds long");
  if (o.title !== undefined && (typeof o.title !== "string" || o.title.length > 120)) throw new HttpError(400, "title must be a string of at most 120 characters");
  return { start, end, title: (o.title as string | undefined) ?? "" };
}

route("GET", "/api/episodes/:id/script", async (_req, env, [id]) => {
  const ep = await getEpisode(env, id);
  return json({ status: ep.script_status, script: parseJson(ep.script_json) });
});

route("PATCH", "/api/episodes/:id/script", async (req, env, [id]) => {
  const b = await body(req);
  const ep = await getEpisode(env, id);
  if (ep.script_status !== "proposed" && ep.script_status !== "approved") throw new HttpError(409, "No script to edit");
  const approved = ep.script_status === "approved";
  const locked = "The script is approved; only Reel decisions can change";
  const script = scriptOf(ep);
  if (b.decisions !== undefined) {
    const d = b.decisions;
    if (!d || typeof d !== "object" || Array.isArray(d)) throw new HttpError(400, "decisions must be an object");
    const items = new Map<string, any>();
    for (const t of script.tangents) if (t && typeof t.id === "string") items.set(t.id, t);
    for (const r of script.reels) if (r && typeof r.id === "string") items.set(r.id, r);
    for (const [k, v] of Object.entries(d)) {
      const item = items.get(k);
      if (!item) throw new HttpError(400, `Unknown id ${k}`);
      const isTangent = k.startsWith("t");
      if (typeof v !== "string" || !(isTangent ? TANGENT_DECISIONS : REEL_DECISIONS).includes(v))
        throw new HttpError(400, `${k}: decision must be ${isTangent ? "cut or keep" : "make or skip"}`);
      if (approved && isTangent) throw new HttpError(409, locked);
      item.decision = v;
    }
  }
  if (b.title !== undefined) {
    if (typeof b.title !== "string" || b.title.length > 200) throw new HttpError(400, "title must be a string of at most 200 characters");
    if (approved) throw new HttpError(409, locked);
    script.title = b.title;
  }
  if (b.chapters !== undefined) {
    const ch = b.chapters;
    if (!Array.isArray(ch) || ch.length > 100) throw new HttpError(400, "chapters must be an array of at most 100");
    for (const c of ch) {
      if (!c || typeof c.at !== "number" || !Number.isFinite(c.at) || c.at < 0 || !isStr(c.title, 300))
        throw new HttpError(400, "Each chapter needs at (number >= 0) and title (string)");
    }
    if (approved) throw new HttpError(409, locked);
    script.chapters = ch.map((c: any) => ({ at: c.at, title: c.title }));
  }
  if (b.add_reel !== undefined) {
    if (ep.script_status !== "proposed") throw new HttpError(409, "Reels can be added only while the script is waiting for review");
    const { start, end, title } = validSpan(b.add_reel, "add_reel");
    script.reels.push({ id: "u" + randHex(8), start, end, title, hook: "", reason: "Added by you", decision: "make", score: null });
  }
  await env.DB.prepare("UPDATE episodes SET script_json=?, updated_at=? WHERE id=?").bind(JSON.stringify(script), now(), id).run();
  return json({ status: ep.script_status, script });
});

route("POST", "/api/episodes/:id/script/revise", async (req, env, [id]) => {
  const b = await body(req);
  const fb = typeof b.feedback === "string" ? b.feedback.trim() : "";
  if (!fb || fb.length > 2000) throw new HttpError(400, "feedback must be 1 to 2000 characters");
  const ep = await getEpisode(env, id);
  if (ep.script_status !== "proposed") throw new HttpError(409, "The script can be revised only while it is waiting for review");
  await env.DB.prepare(
    `UPDATE episodes SET script_feedback=?, script_status='writing', status='queued', stage=NULL, error=NULL, claimed_at=NULL, updated_at=? WHERE id=?`,
  ).bind(fb, now(), id).run();
  return json({ status: "queued", script_status: "writing" });
});

route("POST", "/api/episodes/:id/script/approve", async (req, env, [id]) => {
  const b = await body(req);
  const ep = await getEpisode(env, id);
  if (ep.script_status !== "proposed") throw new HttpError(409, "There is no script waiting for approval");
  const script = scriptOf(ep);
  script.status = "approved";
  const t = now();
  const wantFull = b.full === true || ep.want_full === 1;
  const requeue = ep.status === "waiting_review";
  await env.DB.prepare(
    `UPDATE episodes SET script_status='approved', script_json=?1, want_full=?2,
       status=CASE WHEN status='waiting_review' THEN 'queued' ELSE status END,
       stage=CASE WHEN status='waiting_review' THEN NULL ELSE stage END,
       claimed_at=CASE WHEN status='waiting_review' THEN NULL ELSE claimed_at END, updated_at=?3 WHERE id=?4`,
  ).bind(JSON.stringify(script), wantFull ? 1 : 0, t, id).run();
  let editQueued = false;
  if (wantFull && !["queued", "processing", "ready"].includes(ep.edit_status)) {
    await env.DB.prepare(
      `UPDATE episodes SET edit_status='queued', edit_stage=NULL, edit_error=NULL, edit_claimed_at=NULL,
         edit_generation=edit_generation+1, edit_upload_id=NULL, edit_updated_at=?1 WHERE id=?2`,
    ).bind(t, id).run();
    editQueued = true;
  }
  return json({ script_status: "approved", status: requeue ? "queued" : ep.status, want_full: wantFull, edit_queued: editQueued });
});

route("POST", "/api/episodes/:id/script/reels", async (req, env, [id]) => {
  const b = await body(req);
  const ids = b.ids;
  if (!Array.isArray(ids) || !ids.length || ids.length > 15 || !ids.every((x) => typeof x === "string"))
    throw new HttpError(400, "ids must be an array of 1 to 15 Reel ids");
  const ep = await getEpisode(env, id);
  if (ep.script_status !== "approved") throw new HttpError(409, "Approve the script first");
  if (ep.status !== "ready") throw new HttpError(409, `Episode is ${ep.status}`);
  const script = scriptOf(ep);
  const uniq = [...new Set(ids as string[])];
  const existing = await env.DB.prepare("SELECT key FROM clips WHERE episode_id=?").bind(id).all<{ key: string }>();
  const have = new Set(existing.results.map((x) => x.key));
  const picked: any[] = [];
  for (const rid of uniq) {
    const reel = script.reels.find((r: any) => r && r.id === rid);
    if (!reel) throw new HttpError(400, `Unknown Reel ${rid}`);
    if (!/^[a-z0-9_-]{1,40}$/.test(rid)) throw new HttpError(400, `Invalid Reel id ${rid}`);
    if (have.has(rid)) throw new HttpError(409, `Reel ${rid} is already a clip`);
    if (typeof reel.start !== "number" || typeof reel.end !== "number" || !(reel.start >= 0) || !(reel.end > reel.start))
      throw new HttpError(400, `Reel ${rid} has no valid times`);
    picked.push(reel);
  }
  const t = now();
  const out: { id: string; key: string }[] = [];
  const stmts: D1PreparedStatement[] = [];
  for (const reel of picked) {
    const f = clipFields(reel);
    const clipId = crypto.randomUUID();
    out.push({ id: clipId, key: reel.id });
    stmts.push(
      env.DB.prepare(
        `INSERT INTO clips (id,episode_id,key,start_s,end_s,title,hook,caption,category,score,layout,reason,video_key,decision,created_at,subtitle_overrides,render_status,skip,cold_open)
         VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,NULL,?,'{}','queued',?,?)`,
      ).bind(clipId, id, reel.id, reel.start, reel.end, String(reel.title ?? ""), String(reel.hook ?? ""), f.caption, f.category, f.score, f.layout, f.reason, clipKey(id, reel.id, ep.generation), t, f.skipJson ?? "[]", f.coldJson),
    );
    reel.decision = "make";
  }
  stmts.push(env.DB.prepare("UPDATE episodes SET script_json=?, updated_at=? WHERE id=?").bind(JSON.stringify(script), t, id));
  await env.DB.batch(stmts);
  return json({ clips: out }, 201);
});

route("POST", "/api/episodes/:id/clips", async (req, env, [id]) => {
  const b = await body(req);
  const ep = await getEpisode(env, id);
  if (ep.status !== "ready") throw new HttpError(409, `Episode is ${ep.status}`);
  const { start, end, title } = validSpan(b, "body", ["start_s", "end_s"]);
  const key = "m" + randHex(8);
  const layout = ep.show_id ? (await showForEpisode(env, ep.show_id)).clips.layout : "active_speaker";
  await env.DB.prepare(
    `INSERT INTO clips (id,episode_id,key,start_s,end_s,title,hook,caption,category,score,layout,reason,video_key,decision,created_at,subtitle_overrides,render_status,skip,cold_open)
     VALUES (?,?,?,?,?,?,'','','other',NULL,?,'Made from the transcript',?,NULL,?,'{}',?,'[]',NULL)`,
  ).bind(crypto.randomUUID(), id, key, start, end, title, LAYOUTS.includes(layout) ? layout : "active_speaker", clipKey(id, key, ep.generation), now(), ep.source_kind === "video" ? "queued" : null).run();
  const row = await env.DB.prepare(`SELECT ${CLIP_COLS} FROM clips WHERE episode_id=? AND key=?`).bind(id, key).first<Record<string, unknown>>();
  return json({ clip: outClip(row!) }, 201);
});

// ---------- worker routes ----------

async function claimEdit(env: Env, t: string): Promise<Response> {
  const stale = new Date(Date.now() - EDIT_STALE_MS).toISOString();
  const e = await env.DB.prepare(
    `UPDATE episodes SET edit_status='processing', edit_claimed_at=?1, edit_stage=NULL, edit_error=NULL, edit_updated_at=?1
     WHERE id = (SELECT id FROM episodes
                 WHERE status='ready' AND source_kind='video' AND (edit_status='queued' OR (edit_status='processing' AND edit_claimed_at < ?2))
                 ORDER BY edit_updated_at, created_at LIMIT 1)
     RETURNING id, title, size_bytes, swap_speakers, show_id, edit_profile, edit_restored, edit_added, edit_generation, setup_json, script_status, script_json`,
  ).bind(t, stale).first<any>();
  if (!e) return new Response(null, { status: 204 });
  const restored = parseJson(e.edit_restored);
  return json({
    edit: {
      id: e.id,
      title: e.title,
      size_bytes: e.size_bytes,
      swap_speakers: e.swap_speakers,
      show: await showForJob(env, e.show_id, e.id),
      profile: e.edit_profile,
      restored: Array.isArray(restored) ? restored : [],
      added: addedOf(e.edit_added),
      generation: e.edit_generation,
      setup: parseSetup(e.setup_json),
      script: e.script_status === "approved" ? parseJson(e.script_json) : null,
    },
  });
}

route("POST", "/api/worker/claim", async (_req, env) => {
  // A job whose source file was deleted (outside the app) fails here with a clear message
  // instead of reaching the OptiPlex, and the next job is handed out.
  for (let i = 0; i < 10; i++) {
    const res = await claimOnce(env);
    if (res.status !== 200) return res;
    const job = (await res.clone().json()) as Record<string, any>;
    const kind = Object.keys(job)[0];
    const epId: string = kind === "clip" ? job.clip.episode_id : job[kind].id;
    const ep = await env.DB.prepare("SELECT source_kind FROM episodes WHERE id=?").bind(epId).first<{ source_kind: string }>();
    if (!ep || (await env.BUCKET.head(sourceKey(epId, ep.source_kind)))) return res;
    const t = now();
    if (kind === "episode")
      await env.DB.prepare("UPDATE episodes SET status='failed', stage=NULL, error=?, claimed_at=NULL, updated_at=? WHERE id=?").bind(SOURCE_GONE, t, epId).run();
    else if (kind === "clip")
      await env.DB.prepare("UPDATE clips SET render_status='failed', render_error=?, render_claimed_at=NULL WHERE id=?").bind(SOURCE_GONE, job.clip.id).run();
    else if (kind === "edit")
      await env.DB.prepare("UPDATE episodes SET edit_status='failed', edit_stage=NULL, edit_error=?, edit_claimed_at=NULL, edit_updated_at=? WHERE id=?").bind(SOURCE_GONE, t, epId).run();
  }
  return new Response(null, { status: 204 });
}, true);

async function claimOnce(env: Env): Promise<Response> {
  const stale = new Date(Date.now() - STALE_MS).toISOString();
  const t = now();
  const sp = await env.DB.prepare(
    `UPDATE episodes SET setup_preview_pending=0
     WHERE id = (SELECT id FROM episodes WHERE setup_preview_pending=1 AND status != 'uploading' AND source_kind='video' ORDER BY updated_at LIMIT 1)
     RETURNING id, title, size_bytes, swap_speakers, setup_json, show_id`,
  ).first<{ id: string; title: string; size_bytes: number; swap_speakers: number; setup_json: string | null; show_id: string }>();
  if (sp) {
    const { setup_json, show_id, ...rest } = sp;
    return json({ setup_preview: { ...rest, setup: parseSetup(setup_json), show: await showForJob(env, show_id, rest.id) } });
  }
  const row = await env.DB.prepare(
    `UPDATE episodes SET status='processing', claimed_at=?1, stage=NULL, error=NULL, updated_at=?1
     WHERE id = (SELECT id FROM episodes
                 WHERE status='queued' OR (status='processing' AND claimed_at < ?2)
                 ORDER BY created_at LIMIT 1)
     RETURNING id, title, size_bytes, swap_speakers, reprocess, show_id`,
  ).bind(t, stale).first<{ id: string; title: string; size_bytes: number; swap_speakers: number; reprocess: string | null; show_id: string }>();
  if (row) {
    const full = await env.DB.prepare("SELECT setup_status, setup_json, script_status, script_json, script_feedback, source_kind, asset_json FROM episodes WHERE id=?").bind(row.id).first<{
      setup_status: string; setup_json: string | null; script_status: string; script_json: string | null; script_feedback: string | null;
      source_kind: string; asset_json: string | null;
    }>();
    const last = await env.DB.prepare(
      "SELECT setup_json FROM episodes WHERE id != ? AND setup_status='confirmed' AND setup_json IS NOT NULL ORDER BY updated_at DESC LIMIT 1",
    ).bind(row.id).first<{ setup_json: string }>();
    const { show_id, ...rowRest } = row;
    return json({
      episode: {
        ...rowRest,
        show: await showForJob(env, show_id, row.id),
        source_kind: full?.source_kind ?? "video",
        asset: parseJson(full?.asset_json ?? null),
        setup_status: full?.setup_status ?? "none",
        setup: parseSetup(full?.setup_json ?? null),
        last_setup: parseSetup(last?.setup_json ?? null),
        script: full?.script_status === "approved" ? parseJson(full.script_json) : null,
        script_feedback: full?.script_feedback ?? null,
        // The previous proposal with the user's decisions, for a revision.
        script_draft: full?.script_status === "writing" ? parseJson(full.script_json) : null,
      },
    });
  }
  const clipStale = new Date(Date.now() - CLIP_STALE_MS).toISOString();
  const c = await env.DB.prepare(
    `UPDATE clips SET render_status='rendering', render_claimed_at=?1
     WHERE id = (SELECT c.id FROM clips c JOIN episodes e ON e.id = c.episode_id
                 WHERE e.status='ready' AND e.source_kind='video'
                   AND (c.render_status='queued' OR (c.render_status='rendering' AND c.render_claimed_at < ?2))
                 ORDER BY c.created_at, c.start_s LIMIT 1)
     RETURNING id, episode_id, key, start_s, end_s, layout, hook, subtitle_overrides, skip, cold_open`,
  ).bind(t, clipStale).first<Record<string, any>>();
  if (!c) return claimEdit(env, t);
  const ep = await env.DB.prepare("SELECT id, title, size_bytes, swap_speakers, show_id FROM episodes WHERE id=?").bind(c.episode_id).first<Record<string, any>>();
  const show = await showForJob(env, ep?.show_id ?? "default", c.episode_id);
  return json({
    clip: {
      id: c.id,
      episode_id: c.episode_id,
      key: c.key,
      start: c.start_s,
      end: c.end_s,
      layout: c.layout,
      hook: c.hook,
      subtitle_overrides: parseOverrides(c.subtitle_overrides),
      skip: parseSkip(c.skip),
      cold_open: parseColdOpen(c.cold_open),
      show,
      episode: ep ? { id: ep.id, title: ep.title, size_bytes: ep.size_bytes, swap_speakers: ep.swap_speakers, show } : ep,
    },
  });
}

route("POST", "/api/worker/episodes/:id/reprocessed", async (_req, env, [id]) => {
  await getEpisode(env, id);
  await env.DB.prepare("UPDATE episodes SET reprocess=NULL WHERE id=?").bind(id).run();
  return json({ ok: true });
}, true);

route("PUT", "/api/worker/episodes/:id/transcript", async (req, env, [id]) => {
  await getEpisode(env, id);
  const len = Number(req.headers.get("Content-Length"));
  if (len > MAX_TRANSCRIPT_BYTES) throw new HttpError(413, "Transcript too large");
  const buf = await req.arrayBuffer();
  if (!buf.byteLength) throw new HttpError(400, "Empty body");
  if (buf.byteLength > MAX_TRANSCRIPT_BYTES) throw new HttpError(413, "Transcript too large");
  await env.BUCKET.put(transcriptKey(id), buf, { httpMetadata: { contentType: "application/json" } });
  return json({ ok: true });
}, true);

route("POST", "/api/worker/clips/:id/rendered", async (_req, env, [id], ctx) => {
  const clip = await env.DB.prepare("SELECT video_key, version, title, episode_id FROM clips WHERE id=?").bind(id).first<{ video_key: string; version: number; title: string; episode_id: string }>();
  if (!clip) throw new HttpError(404, "Clip not found");
  if (!(await env.BUCKET.head(clip.video_key))) throw new HttpError(400, "Clip has no uploaded video");
  const version = clip.version + 1;
  await env.DB.prepare(
    "UPDATE clips SET version=?, render_status=NULL, render_error=NULL, render_claimed_at=NULL WHERE id=?",
  ).bind(version, id).run();
  notify(ctx, env, msgClipUpdated(clip.episode_id, id, clip.title), false);
  return json({ version });
}, true);

route("POST", "/api/worker/clips/:id/fail", async (req, env, [id], ctx) => {
  const b = await body(req);
  const error = String(b.error ?? "Unknown error").slice(0, 2000);
  const r = await env.DB.prepare("UPDATE clips SET render_status='failed', render_error=?, render_claimed_at=NULL WHERE id=?").bind(error, id).run();
  if (!r.meta.changes) throw new HttpError(404, "Clip not found");
  const c = await env.DB.prepare("SELECT title, episode_id FROM clips WHERE id=?").bind(id).first<{ title: string; episode_id: string }>();
  if (c) notify(ctx, env, msgClipFailed(c.episode_id, id, c.title), false);
  return json({ ok: true });
}, true);

route("GET", "/api/worker/episodes/:id/source", async (_req, env, [id]) => {
  const ep = await getEpisode(env, id);
  const obj = await env.BUCKET.get(sourceKey(id, ep.source_kind));
  if (!obj) throw new HttpError(404, "Source not found");
  return new Response(obj.body, {
    headers: { "Content-Type": sourceType(ep.source_kind), "Content-Length": String(obj.size) },
  });
}, true);

route("GET", "/api/worker/episodes/:id/mouth", async (_req, env, [id]) => {
  await getEpisode(env, id);
  const obj = await env.BUCKET.get(mouthKey(id));
  if (!obj) throw new HttpError(404, "Mouth track not found");
  return new Response(obj.body, { headers: { "Content-Type": "application/json" } });
}, true);

route("PUT", "/api/worker/episodes/:id/bundle", async (req, env, [id]) => {
  await getEpisode(env, id);
  const len = Number(req.headers.get("Content-Length"));
  if (len > MAX_BUNDLE_BYTES) throw new HttpError(413, "Bundle too large");
  const buf = await req.arrayBuffer();
  if (!buf.byteLength) throw new HttpError(400, "Empty body");
  if (buf.byteLength > MAX_BUNDLE_BYTES) throw new HttpError(413, "Bundle too large");
  let m: any;
  try {
    m = JSON.parse(new TextDecoder().decode(buf));
  } catch {
    throw new HttpError(400, "Invalid JSON body");
  }
  if (!m || typeof m !== "object" || Array.isArray(m) || m.version === undefined) throw new HttpError(400, "Bundle must be an object with version");
  await env.BUCKET.put(bundleKey(id), buf, { httpMetadata: { contentType: "application/json" } });
  return json({ ok: true });
}, true);

// ---------- setup (worker) ----------

route("PUT", "/api/worker/episodes/:id/setup/files/:name", async (req, env, [id, name]) => {
  if (!SETUP_FILE_RE.test(name)) throw new HttpError(400, "Invalid file name");
  await getEpisode(env, id);
  const len = Number(req.headers.get("Content-Length"));
  if (len > MAX_SETUP_FILE_BYTES) throw new HttpError(413, "File too large");
  const buf = await req.arrayBuffer();
  if (!buf.byteLength) throw new HttpError(400, "Empty body");
  if (buf.byteLength > MAX_SETUP_FILE_BYTES) throw new HttpError(413, "File too large");
  const ct = name.endsWith(".jpg") ? "image/jpeg" : "audio/mp4";
  await env.BUCKET.put(setupPrefix(id) + name, buf, { httpMetadata: { contentType: ct } });
  return json({ ok: true });
}, true);

route("PUT", "/api/worker/episodes/:id/setup", async (req, env, [id], ctx) => {
  const b = await body(req);
  const ep = await getEpisode(env, id);
  if (!b.setup || typeof b.setup !== "object" || Array.isArray(b.setup)) throw new HttpError(400, "setup object required");
  if (typeof b.status !== "string" || !SETUP_STATUSES.includes(b.status)) throw new HttpError(400, "status must be proposed, needs_review or confirmed");
  if (b.source !== "auto" && b.source !== "previous") throw new HttpError(400, "source must be auto or previous");
  const setup: Record<string, any> = b.setup;
  const old = parseSetup(ep.setup_json);
  let source: string = b.source;
  if (ep.setup_source === "user") {
    source = "user";
    if (old?.hosts) setup.hosts = old.hosts;
  }
  let status: string = b.status === "needs_tiff" ? "needs_review" : b.status;
  if (ep.setup_status === "confirmed" && status === "proposed") status = "confirmed";
  const text = JSON.stringify(setup);
  if (text.length > MAX_SETUP_JSON_BYTES) throw new HttpError(413, "Setup too large");
  await env.DB.prepare("UPDATE episodes SET setup_json=?, setup_status=?, setup_source=?, updated_at=? WHERE id=?")
    .bind(text, status, source, now(), id).run();
  if ((status === "proposed" || status === "needs_review") && ep.setup_status !== status) {
    notify(ctx, env, msgSetup(id, ep.title), false);
  }
  return json({ status, source });
}, true);

route("GET", "/api/worker/episodes/:id/setup", async (_req, env, [id]) => {
  const ep = await getEpisode(env, id);
  return json({ status: ep.setup_status, source: ep.setup_source, setup: parseSetup(ep.setup_json), swap_speakers: ep.swap_speakers });
}, true);

// ---------- script review (worker) ----------

route("PUT", "/api/worker/episodes/:id/script", async (req, env, [id], ctx) => {
  const ep = await getEpisode(env, id);
  const text = await req.text();
  if (text.length > MAX_SCRIPT_BYTES) throw new HttpError(413, "Script too large");
  let s: any;
  try {
    s = JSON.parse(text);
  } catch {
    throw new HttpError(400, "Invalid JSON body");
  }
  if (!s || typeof s !== "object" || Array.isArray(s) || !Array.isArray(s.tangents) || !Array.isArray(s.reels))
    throw new HttpError(400, "script needs tangents and reels arrays");
  s.status = "proposed";
  const stored = JSON.stringify(s);
  await env.DB.prepare(
    `UPDATE episodes SET script_json=?, script_status='proposed', script_feedback=NULL,
       status='waiting_review', stage='waiting_review', claimed_at=NULL, updated_at=? WHERE id=?`,
  ).bind(stored, now(), id).run();
  notify(ctx, env, msgScript(id, ep.title), false);
  return json({ ok: true, status: "waiting_review" });
}, true);

route("POST", "/api/worker/episodes/:id/wait_setup", async (_req, env, [id]) => {
  await getEpisode(env, id);
  // If the user confirmed in the meantime, don't park the episode: nobody would wake it.
  await env.DB.prepare(
    `UPDATE episodes SET status=CASE WHEN setup_status='confirmed' THEN 'queued' ELSE 'waiting_setup' END,
       stage=CASE WHEN setup_status='confirmed' THEN NULL ELSE 'waiting_setup' END, claimed_at=NULL, updated_at=? WHERE id=?`,
  ).bind(now(), id).run();
  const ep = await getEpisode(env, id);
  return json({ ok: true, status: ep.status });
}, true);

route("POST", "/api/worker/episodes/:id/stage", async (req, env, [id]) => {
  const b = await body(req);
  if (typeof b.stage !== "string" || !b.stage) throw new HttpError(400, "stage required");
  await getEpisode(env, id);
  await env.DB.prepare("UPDATE episodes SET stage=?, updated_at=? WHERE id=?").bind(b.stage, now(), id).run();
  return json({ ok: true });
}, true);

route("POST", "/api/worker/episodes/:id/fail", async (req, env, [id], ctx) => {
  const b = await body(req);
  const error = String(b.error ?? "Unknown error").slice(0, 2000);
  const ep = await getEpisode(env, id);
  await env.DB.prepare("UPDATE episodes SET status='failed', error=?, stage=NULL, updated_at=? WHERE id=?").bind(error, now(), id).run();
  notify(ctx, env, msgFailed(id, ep.title, error), true);
  return json({ ok: true });
}, true);

route("PUT", "/api/worker/episodes/:id/clips/:key", async (req, env, [id, key]) => {
  if (!/^[a-z0-9_-]{1,40}$/.test(key)) throw new HttpError(400, "Invalid clip key");
  const ep = await getEpisode(env, id);
  const len = Number(req.headers.get("Content-Length"));
  if (len > MAX_CLIP_BYTES) throw new HttpError(413, "Clip too large");
  if (!req.body) throw new HttpError(400, "Empty body");
  let data: ReadableStream | ArrayBuffer = req.body;
  if (!len) {
    const buf = await req.arrayBuffer();
    if (buf.byteLength > MAX_CLIP_BYTES) throw new HttpError(413, "Clip too large");
    data = buf;
  }
  const video_key = clipKey(id, key, ep.generation);
  await env.BUCKET.put(video_key, data, { httpMetadata: { contentType: "video/mp4" } });
  await env.DB.prepare("UPDATE clips SET has_poster=0 WHERE episode_id=? AND video_key=?").bind(id, video_key).run();
  return json({ video_key });
}, true);

route("PUT", "/api/worker/episodes/:id/clips/:key/poster", async (req, env, [id, key]) => {
  if (!/^[a-z0-9_-]{1,40}$/.test(key)) throw new HttpError(400, "Invalid clip key");
  const ep = await getEpisode(env, id);
  // Same key the video upload just used. On a first run or a reprocess the clip row for this generation
  // only appears at `done`, which picks the poster up from R2.
  const video_key = clipKey(id, key, ep.generation);
  if (!(await env.BUCKET.head(video_key))) throw new HttpError(404, "Clip not found");
  if (Number(req.headers.get("Content-Length")) > MAX_POSTER_BYTES) throw new HttpError(413, "Poster too large");
  const buf = await req.arrayBuffer();
  if (buf.byteLength === 0) throw new HttpError(400, "Empty body");
  if (buf.byteLength > MAX_POSTER_BYTES) throw new HttpError(413, "Poster too large");
  await env.BUCKET.put(posterKeyFor(video_key), buf, { httpMetadata: { contentType: "image/jpeg" } });
  await env.DB.prepare("UPDATE clips SET has_poster=1 WHERE episode_id=? AND video_key=?").bind(id, video_key).run();
  return json({ ok: true });
}, true);

const CATEGORIES = ["coaching", "opinion", "story", "funny", "other"];
const LAYOUTS = ["active_speaker", "split", "wide"];

function clipFields(c: Record<string, unknown>) {
  const hook = String(c.hook ?? "");
  const cat = typeof c.category === "string" ? c.category.trim().toLowerCase() : "";
  const lay = typeof c.layout === "string" ? c.layout.trim().toLowerCase() : "";
  const n = typeof c.score === "number" ? c.score : typeof c.score === "string" && c.score.trim() !== "" ? Number(c.score) : NaN;
  return {
    caption: String(c.caption ?? "") || hook,
    category: CATEGORIES.includes(cat) ? cat : "other",
    score: Number.isFinite(n) ? Math.max(0, Math.min(100, Math.round(n))) : 50,
    layout: LAYOUTS.includes(lay) ? lay : "active_speaker",
    reason: String(c.reason ?? ""),
    ...skipColdFields(c),
  };
}

/** skip/cold_open from a script reel or an uploaded clip; malformed values count as absent. */
function skipColdFields(c: Record<string, unknown>) {
  const lo = typeof c.start === "number" ? c.start : -Infinity;
  const hi = typeof c.end === "number" ? c.end : Infinity;
  const sk = c.skip === undefined ? null : validSkip(c.skip, lo, hi, 4, true);
  const explicitNull = c.cold_open === null;
  const co = c.cold_open === undefined || explicitNull ? null : validColdOpen(c.cold_open, lo, hi, true);
  return {
    skipJson: sk ? JSON.stringify(sk) : null,
    coldJson: co ? JSON.stringify(co) : null,
    coldGiven: explicitNull || co ? 1 : 0,
  };
}

route("POST", "/api/worker/episodes/:id/done", async (req, env, [id], ctx) => {
  const b = await body(req);
  const ep = await getEpisode(env, id);
  if (!Array.isArray(b.clips)) throw new HttpError(400, "clips array required");
  const audio = ep.source_kind === "audio";
  if (audio && !(await env.BUCKET.head(bundleKey(id)))) throw new HttpError(400, "Episode has no uploaded bundle");
  const t = now();
  const replace = b.replace === true;
  const existing = await env.DB.prepare("SELECT key, video_key FROM clips WHERE episode_id=?").bind(id).all<{ key: string; video_key: string }>();
  const have = replace ? new Set<string>() : new Set(existing.results.map((x) => x.key));
  const oldVideoKeys = existing.results.map((x) => x.video_key);
  const newVideoKeys = new Set<string>();
  const keys = new Set<string>();
  const stmts: D1PreparedStatement[] = [];
  if (replace) stmts.push(env.DB.prepare("DELETE FROM clips WHERE episode_id=?").bind(id));
  for (const c of b.clips) {
    if (!c || typeof c.key !== "string" || !/^[a-z0-9_-]{1,40}$/.test(c.key)) throw new HttpError(400, "Invalid clip key");
    if (typeof c.start !== "number" || typeof c.end !== "number") throw new HttpError(400, `Clip ${c.key}: start and end must be numbers`);
    const vk = audio ? "" : clipKey(id, c.key, ep.generation);
    newVideoKeys.add(vk);
    if (!audio && !(await env.BUCKET.head(vk))) throw new HttpError(400, `Clip ${c.key} has no uploaded video`);
    const hasPoster = !audio && (await env.BUCKET.head(posterKeyFor(vk))) ? 1 : 0;
    const f = clipFields(c);
    const ov = c.subtitle_overrides === undefined ? null : validOverrides(c.subtitle_overrides);
    const ovJson = ov ? JSON.stringify(ov) : null;
    keys.add(c.key);
    if (have.has(c.key)) {
      stmts.push(
        env.DB.prepare(
          `UPDATE clips SET start_s=?, end_s=?, title=?, hook=?, caption=?, category=?, score=?, layout=?, reason=?, video_key=?,
             subtitle_overrides=COALESCE(?, subtitle_overrides), skip=COALESCE(?, skip), cold_open=CASE WHEN ? THEN ? ELSE cold_open END,
             version=version+1, has_poster=?,
             render_status=NULL, render_error=NULL, render_claimed_at=NULL
           WHERE episode_id=? AND key=?`,
        ).bind(c.start, c.end, String(c.title ?? ""), String(c.hook ?? ""), f.caption, f.category, f.score, f.layout, f.reason, vk, ovJson, f.skipJson, f.coldGiven, f.coldJson, hasPoster, id, c.key),
      );
    } else {
      stmts.push(
        env.DB.prepare(
          "INSERT INTO clips (id,episode_id,key,start_s,end_s,title,hook,caption,category,score,layout,reason,video_key,decision,created_at,subtitle_overrides,has_poster,skip,cold_open) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,NULL,?,?,?,?,?)",
        ).bind(crypto.randomUUID(), id, c.key, c.start, c.end, String(c.title ?? ""), String(c.hook ?? ""), f.caption, f.category, f.score, f.layout, f.reason, vk, t, ovJson ?? "{}", hasPoster, f.skipJson ?? "[]", f.coldJson),
      );
    }
  }
  for (const k of have) {
    if (!keys.has(k)) stmts.push(env.DB.prepare("DELETE FROM clips WHERE episode_id=? AND key=?").bind(id, k));
  }
  stmts.push(
    env.DB.prepare("UPDATE episodes SET status='ready', stage=NULL, error=NULL, updated_at=? WHERE id=?").bind(t, id),
  );
  await env.DB.batch(stmts);
  try {
    const stale = oldVideoKeys.filter((k) => k && !newVideoKeys.has(k)).flatMap((k) => [k, posterKeyFor(k)]);
    if (stale.length) await env.BUCKET.delete(stale);
  } catch (e) {
    console.error("old clip cleanup failed", e);
  }
  notify(ctx, env, msgReady(id, ep.title, keys.size), true);
  return json({ ok: true });
}, true);


// ---------- full episode edit (worker) ----------

route("POST", "/api/worker/episodes/:id/edit/stage", async (req, env, [id]) => {
  const b = await body(req);
  if (typeof b.stage !== "string" || !b.stage) throw new HttpError(400, "stage required");
  await getEpisode(env, id);
  await env.DB.prepare("UPDATE episodes SET edit_stage=?, edit_updated_at=? WHERE id=?").bind(b.stage, now(), id).run();
  return json({ ok: true });
}, true);

route("POST", "/api/worker/episodes/:id/edit/fail", async (req, env, [id], ctx) => {
  const b = await body(req);
  const error = String(b.error ?? "Unknown error").slice(0, 2000);
  const ep = await getEpisode(env, id);
  await env.DB.prepare(
    "UPDATE episodes SET edit_status='failed', edit_error=?, edit_stage=NULL, edit_claimed_at=NULL, edit_updated_at=? WHERE id=?",
  ).bind(error, now(), id).run();
  notify(ctx, env, msgEditFailed(id, ep.title, error), true);
  return json({ ok: true });
}, true);

route("POST", "/api/worker/episodes/:id/edit/upload", async (_req, env, [id]) => {
  const ep = await getEpisode(env, id);
  const mp = await env.BUCKET.createMultipartUpload(editKey(id, ep.edit_generation, "episode.mp4"), {
    httpMetadata: { contentType: "video/mp4" },
  });
  await env.DB.prepare("UPDATE episodes SET edit_upload_id=? WHERE id=?").bind(mp.uploadId, id).run();
  return json({ uploadId: mp.uploadId });
}, true);

route("PUT", "/api/worker/episodes/:id/edit/upload/:n", async (req, env, [id, nStr]) => {
  const ep = await getEpisode(env, id);
  const uploadId = new URL(req.url).searchParams.get("uploadId");
  if (!uploadId || uploadId !== ep.edit_upload_id) throw new HttpError(409, "No such upload in progress");
  const n = Number(nStr);
  if (!Number.isInteger(n) || n < 1 || n > 10000) throw new HttpError(400, "Part number must be 1..10000");
  if (!req.body) throw new HttpError(400, "Empty body");
  const mp = env.BUCKET.resumeMultipartUpload(editKey(id, ep.edit_generation, "episode.mp4"), uploadId);
  const part = await mp.uploadPart(n, req.body);
  return json({ etag: part.etag });
}, true);

route("POST", "/api/worker/episodes/:id/edit/upload/complete", async (req, env, [id]) => {
  const b = await body(req);
  const ep = await getEpisode(env, id);
  if (typeof b.uploadId !== "string" || b.uploadId !== ep.edit_upload_id) throw new HttpError(409, "No such upload in progress");
  const parts = b.parts;
  if (!Array.isArray(parts) || !parts.length || !parts.every((p) => p && Number.isInteger(p.partNumber) && typeof p.etag === "string"))
    throw new HttpError(400, "parts must be [{partNumber, etag}]");
  const sorted = [...parts].sort((a, c) => a.partNumber - c.partNumber).map((p) => ({ partNumber: p.partNumber, etag: p.etag }));
  await env.BUCKET.resumeMultipartUpload(editKey(id, ep.edit_generation, "episode.mp4"), b.uploadId).complete(sorted);
  await env.DB.prepare("UPDATE episodes SET edit_upload_id=NULL WHERE id=?").bind(id).run();
  return json({ ok: true });
}, true);

route("PUT", "/api/worker/episodes/:id/edit/srt", async (req, env, [id]) => {
  const ep = await getEpisode(env, id);
  const buf = await req.arrayBuffer();
  if (!buf.byteLength) throw new HttpError(400, "Empty body");
  if (buf.byteLength > MAX_TRANSCRIPT_BYTES) throw new HttpError(413, "Subtitles too large");
  await env.BUCKET.put(editKey(id, ep.edit_generation, "episode.srt"), buf, {
    httpMetadata: { contentType: "text/plain; charset=utf-8" },
  });
  return json({ ok: true });
}, true);

route("PUT", "/api/worker/episodes/:id/edit/audio", async (req, env, [id]) => {
  const ep = await getEpisode(env, id);
  const buf = await req.arrayBuffer();
  if (!buf.byteLength) throw new HttpError(400, "Empty body");
  if (buf.byteLength > 95 * 1024 * 1024) throw new HttpError(413, "Preview audio too large");
  await env.BUCKET.put(editKey(id, ep.edit_generation, "preview.m4a"), buf, { httpMetadata: { contentType: "audio/mp4" } });
  return json({ ok: true });
}, true);

route("POST", "/api/worker/episodes/:id/edit/done", async (req, env, [id], ctx) => {
  const b = await body(req);
  const ep = await getEpisode(env, id);
  if (!b.meta || typeof b.meta !== "object" || Array.isArray(b.meta)) throw new HttpError(400, "meta object required");
  if (!b.edit || typeof b.edit !== "object" || Array.isArray(b.edit)) throw new HttpError(400, "edit object required");
  if (!(await env.BUCKET.head(editKey(id, ep.edit_generation, "episode.mp4")))) throw new HttpError(400, "Episode has no uploaded video");
  const { keep: _keep, ...cuts } = b.edit as Record<string, unknown>;
  const cutsJson = JSON.stringify(cuts);
  if (cutsJson.length > 5_000_000) throw new HttpError(413, "edit too large");
  const metaJson = JSON.stringify(b.meta);
  if (metaJson.length > 200_000) throw new HttpError(413, "meta too large");
  await env.DB.prepare(
    `UPDATE episodes SET edit_status='ready', edit_stage=NULL, edit_error=NULL, edit_claimed_at=NULL, edit_upload_id=NULL,
       edit_cuts=?1, edit_meta=CASE WHEN edit_meta_edited=1 AND edit_meta IS NOT NULL THEN edit_meta ELSE ?2 END,
       edit_updated_at=?3 WHERE id=?4`,
  ).bind(cutsJson, metaJson, now(), id).run();
  try {
    const keepPrefix = `${editPrefix(id)}${ep.edit_generation}/`;
    let cursor: string | undefined;
    do {
      const l = await env.BUCKET.list({ prefix: editPrefix(id), cursor });
      const old = l.objects.map((o) => o.key).filter((k) => !k.startsWith(keepPrefix));
      if (old.length) await env.BUCKET.delete(old);
      cursor = l.truncated ? l.cursor : undefined;
    } while (cursor);
  } catch (e) {
    console.error("old edit cleanup failed", e);
  }
  notify(ctx, env, msgEditReady(id, ep.title), true);
  return json({ ok: true });
}, true);

// ---------- entry ----------

const READ_ONLY_MSG = "This demo account can't change anything.";

function isReviewer(who: Identity, env: Env): boolean {
  return !!env.REVIEW_CLIENT_ID && !who.email && who.commonName === env.REVIEW_CLIENT_ID;
}

/**
 * Central scoping for the reviewer, applied before any route runs so new routes are closed by default:
 * GET only; the episode list, /api/me, /api/shows, /api/settings, everything under the sample episode
 * and the sample's clip video/poster. Anything else is refused.
 */
async function reviewerGate(req: Request, path: string, env: Env): Promise<Response | null> {
  if (req.method !== "GET") return json({ error: READ_ONLY_MSG }, 403);
  if (path === "/api/episodes" || path === "/api/me" || path === "/api/settings" || path === "/api/shows" || path.startsWith("/api/shows/")) return null;
  const ep = /^\/api\/episodes\/([^/]+)(\/|$)/.exec(path);
  if (ep) {
    return env.REVIEW_EPISODE_ID && decodeURIComponent(ep[1]) === env.REVIEW_EPISODE_ID ? null : json({ error: "Episode not found" }, 404);
  }
  const clip = /^\/api\/clips\/([^/]+)\/(video|poster)$/.exec(path);
  if (clip) {
    const row = await env.DB.prepare("SELECT episode_id FROM clips WHERE id = ?").bind(decodeURIComponent(clip[1])).first<{ episode_id: string }>();
    return row && env.REVIEW_EPISODE_ID && row.episode_id === env.REVIEW_EPISODE_ID ? null : json({ error: "Clip not found" }, 404);
  }
  return json({ error: "Not found" }, 404);
}

/** Filters the episode list down to the sample, whatever the query was. */
async function onlySample(res: Response, env: Env): Promise<Response> {
  if (!res.ok) return res;
  const data = (await res.json()) as { episodes?: { id: string }[] };
  return json({ ...data, episodes: (data.episodes ?? []).filter((e) => !!env.REVIEW_EPISODE_ID && e.id === env.REVIEW_EPISODE_ID) });
}

export default {
  async fetch(req: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const url = new URL(req.url);
    if (!url.pathname.startsWith("/api/")) {
      if (env.ASSETS) return env.ASSETS.fetch(req);
      return json({ error: "Not found" }, 404);
    }
    try {
      let methodMismatch = false;
      for (const r of routes) {
        const m = r.re.exec(url.pathname);
        if (!m) continue;
        if (r.method !== req.method) {
          methodMismatch = true;
          continue;
        }
        if (r.worker) {
          const auth = req.headers.get("Authorization") ?? "";
          const token = auth.startsWith("Bearer ") ? auth.slice(7) : "";
          if (!env.WORKER_TOKEN || !timingSafeEqual(token, env.WORKER_TOKEN)) {
            return json({ error: "Unauthorized" }, 401);
          }
        } else {
          const who = await checkAccess(req, env);
          if (who instanceof Response) return who;
          if (isReviewer(who, env)) {
            reviewers.add(req);
            const blocked = await reviewerGate(req, url.pathname, env);
            if (blocked) return blocked;
            const res = await r.h(req, env, m.slice(1).map(decodeURIComponent), ctx);
            return url.pathname === "/api/episodes" ? await onlySample(res, env) : res;
          }
        }
        return await r.h(req, env, m.slice(1).map(decodeURIComponent), ctx);
      }
      return json({ error: methodMismatch ? "Method not allowed" : "Not found" }, methodMismatch ? 405 : 404);
    } catch (e) {
      if (e instanceof HttpError) return json({ error: e.message }, e.status);
      console.error(e);
      return json({ error: "Internal error" }, 500);
    }
  },
  async scheduled(_ev: ScheduledController, env: Env, _ctx: ExecutionContext): Promise<void> {
    const r = await reconcile(env, undefined, { maxPages: 500 });
    if (!r) console.error("reconcile: bucket listing too large to finish");
  },
} satisfies ExportedHandler<Env>;
