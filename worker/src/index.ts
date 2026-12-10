import { checkAccess, timingSafeEqual } from "./access";

export interface Env {
  DB: D1Database;
  BUCKET: R2Bucket;
  ASSETS?: Fetcher;
  ACCESS_TEAM_DOMAIN?: string;
  ACCESS_AUD?: string;
  WORKER_TOKEN?: string;
  /** Test-only override; default 50 MiB. */
  PART_SIZE?: string;
}

const DEFAULT_PART_SIZE = 52428800;
const MAX_SIZE = 6 * 1024 ** 3;
const MAX_CLIP_BYTES = 100_000_000;
const STALE_MS = 2 * 3600_000;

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
const sourceKey = (id: string) => `episodes/${id}/source.mp4`;
const clipKey = (id: string, key: string) => `episodes/${id}/clips/${key}.mp4`;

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
}

async function getEpisode(env: Env, id: string): Promise<EpisodeRow> {
  const row = await env.DB.prepare("SELECT * FROM episodes WHERE id = ?").bind(id).first<EpisodeRow>();
  if (!row) throw new HttpError(404, "Episode not found");
  return row;
}

type Handler = (req: Request, env: Env, p: string[]) => Promise<Response>;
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
  const id = crypto.randomUUID();
  const title =
    typeof b.title === "string" && b.title.trim()
      ? b.title.trim()
      : b.file_name.replace(/\.[^./]+$/, "");
  const ps = partSize(env);
  const mp = await env.BUCKET.createMultipartUpload(sourceKey(id), {
    httpMetadata: { contentType: "video/mp4" },
  });
  const t = now();
  await env.DB.prepare(
    "INSERT INTO episodes (id,title,file_name,size_bytes,upload_id,status,created_at,updated_at) VALUES (?,?,?,?,?,'uploading',?,?)",
  ).bind(id, title, b.file_name, size, mp.uploadId, t, t).run();
  return json({ id, part_size: ps, part_count: Math.ceil(size / ps) }, 201);
});

route("PUT", "/api/episodes/:id/parts/:n", async (req, env, [id, nStr]) => {
  const ep = await getEpisode(env, id);
  if (ep.status !== "uploading" || !ep.upload_id) throw new HttpError(409, "Episode is not uploading");
  const n = Number(nStr);
  const count = Math.ceil(ep.size_bytes / partSize(env));
  if (!Number.isInteger(n) || n < 1 || n > count) throw new HttpError(400, `Part number must be 1..${count}`);
  if (!req.body) throw new HttpError(400, "Empty body");
  const mp = env.BUCKET.resumeMultipartUpload(sourceKey(id), ep.upload_id);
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
      await env.BUCKET.resumeMultipartUpload(sourceKey(id), ep.upload_id).complete(parts);
    } catch (e) {
      // A concurrent complete may have won; accept if the object exists.
      if (!(await env.BUCKET.head(sourceKey(id)))) throw e;
    }
  }
  await env.DB.prepare("UPDATE episodes SET status='queued', upload_id=NULL, updated_at=? WHERE id=? AND status='uploading'").bind(now(), id).run();
  return json({ status: "queued" });
});

route("GET", "/api/episodes", async (_req, env) => {
  const r = await env.DB.prepare(
    `SELECT e.id, e.title, e.status, e.stage, e.error, e.created_at,
            (SELECT COUNT(*) FROM clips c WHERE c.episode_id = e.id) AS clip_count
     FROM episodes e ORDER BY e.created_at DESC`,
  ).all();
  return json({ episodes: r.results });
});

route("GET", "/api/episodes/:id", async (_req, env, [id]) => {
  const episode = await getEpisode(env, id);
  const r = await env.DB.prepare(
    "SELECT id,key,start_s,end_s,title,hook,caption,category,score,layout,reason,decision FROM clips WHERE episode_id=? ORDER BY score IS NULL, score DESC, start_s",
  ).bind(id).all();
  return json({ episode, clips: r.results });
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

route("GET", "/api/clips/:id/video", async (req, env, [id]) => {
  const clip = await env.DB.prepare("SELECT video_key FROM clips WHERE id=?").bind(id).first<{ video_key: string }>();
  if (!clip) throw new HttpError(404, "Clip not found");
  const head = await env.BUCKET.head(clip.video_key);
  if (!head) throw new HttpError(404, "Video not found");
  const size = head.size;
  const base = { "Content-Type": "video/mp4", "Accept-Ranges": "bytes", "Cache-Control": "private, max-age=3600" };
  const rh = req.headers.get("Range");
  const range = rh ? parseRange(rh, size) : null;
  if (range === "bad") {
    return new Response(null, { status: 416, headers: { ...base, "Content-Range": `bytes */${size}` } });
  }
  if (range) {
    const obj = await env.BUCKET.get(clip.video_key, { range });
    if (!obj || !("body" in obj)) throw new HttpError(404, "Video not found");
    return new Response(obj.body, {
      status: 206,
      headers: {
        ...base,
        "Content-Length": String(range.length),
        "Content-Range": `bytes ${range.offset}-${range.offset + range.length - 1}/${size}`,
      },
    });
  }
  const obj = await env.BUCKET.get(clip.video_key);
  if (!obj || !("body" in obj)) throw new HttpError(404, "Video not found");
  return new Response(obj.body, { status: 200, headers: { ...base, "Content-Length": String(size) } });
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
  await env.DB.prepare(
    "UPDATE episodes SET swap_speakers = 1 - swap_speakers, status='queued', stage=NULL, error=NULL, claimed_at=NULL, updated_at=? WHERE id=?",
  ).bind(now(), id).run();
  return json({ status: "queued" });
});

// ---------- worker routes ----------

route("POST", "/api/worker/claim", async (_req, env) => {
  const stale = new Date(Date.now() - STALE_MS).toISOString();
  const t = now();
  const row = await env.DB.prepare(
    `UPDATE episodes SET status='processing', claimed_at=?1, stage=NULL, error=NULL, updated_at=?1
     WHERE id = (SELECT id FROM episodes
                 WHERE status='queued' OR (status='processing' AND claimed_at < ?2)
                 ORDER BY created_at LIMIT 1)
     RETURNING id, title, size_bytes, swap_speakers`,
  ).bind(t, stale).first<{ id: string; title: string; size_bytes: number; swap_speakers: number }>();
  if (!row) return new Response(null, { status: 204 });
  return json({ episode: row });
}, true);

route("GET", "/api/worker/episodes/:id/source", async (_req, env, [id]) => {
  await getEpisode(env, id);
  const obj = await env.BUCKET.get(sourceKey(id));
  if (!obj) throw new HttpError(404, "Source not found");
  return new Response(obj.body, {
    headers: { "Content-Type": "video/mp4", "Content-Length": String(obj.size) },
  });
}, true);

route("POST", "/api/worker/episodes/:id/stage", async (req, env, [id]) => {
  const b = await body(req);
  if (typeof b.stage !== "string" || !b.stage) throw new HttpError(400, "stage required");
  await getEpisode(env, id);
  await env.DB.prepare("UPDATE episodes SET stage=?, updated_at=? WHERE id=?").bind(b.stage, now(), id).run();
  return json({ ok: true });
}, true);

route("POST", "/api/worker/episodes/:id/fail", async (req, env, [id]) => {
  const b = await body(req);
  const error = String(b.error ?? "Unknown error").slice(0, 2000);
  await getEpisode(env, id);
  await env.DB.prepare("UPDATE episodes SET status='failed', error=?, stage=NULL, updated_at=? WHERE id=?").bind(error, now(), id).run();
  return json({ ok: true });
}, true);

route("PUT", "/api/worker/episodes/:id/clips/:key", async (req, env, [id, key]) => {
  if (!/^[a-z0-9_-]{1,40}$/.test(key)) throw new HttpError(400, "Invalid clip key");
  await getEpisode(env, id);
  const len = Number(req.headers.get("Content-Length"));
  if (len > MAX_CLIP_BYTES) throw new HttpError(413, "Clip too large");
  if (!req.body) throw new HttpError(400, "Empty body");
  let data: ReadableStream | ArrayBuffer = req.body;
  if (!len) {
    const buf = await req.arrayBuffer();
    if (buf.byteLength > MAX_CLIP_BYTES) throw new HttpError(413, "Clip too large");
    data = buf;
  }
  const video_key = clipKey(id, key);
  await env.BUCKET.put(video_key, data, { httpMetadata: { contentType: "video/mp4" } });
  return json({ video_key });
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
  };
}

route("POST", "/api/worker/episodes/:id/done", async (req, env, [id]) => {
  const b = await body(req);
  await getEpisode(env, id);
  if (!Array.isArray(b.clips)) throw new HttpError(400, "clips array required");
  const t = now();
  const stmts: D1PreparedStatement[] = [env.DB.prepare("DELETE FROM clips WHERE episode_id=?").bind(id)];
  for (const c of b.clips) {
    if (!c || typeof c.key !== "string" || !/^[a-z0-9_-]{1,40}$/.test(c.key)) throw new HttpError(400, "Invalid clip key");
    if (typeof c.start !== "number" || typeof c.end !== "number") throw new HttpError(400, `Clip ${c.key}: start and end must be numbers`);
    const vk = clipKey(id, c.key);
    if (!(await env.BUCKET.head(vk))) throw new HttpError(400, `Clip ${c.key} has no uploaded video`);
    const f = clipFields(c);
    stmts.push(
      env.DB.prepare(
        "INSERT INTO clips (id,episode_id,key,start_s,end_s,title,hook,caption,category,score,layout,reason,video_key,decision,created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,NULL,?)",
      ).bind(crypto.randomUUID(), id, c.key, c.start, c.end, String(c.title ?? ""), String(c.hook ?? ""), f.caption, f.category, f.score, f.layout, f.reason, vk, t),
    );
  }
  stmts.push(
    env.DB.prepare("UPDATE episodes SET status='ready', stage=NULL, error=NULL, updated_at=? WHERE id=?").bind(t, id),
  );
  await env.DB.batch(stmts);
  return json({ ok: true });
}, true);

// ---------- entry ----------

export default {
  async fetch(req: Request, env: Env): Promise<Response> {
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
          const denied = await checkAccess(req, env);
          if (denied) return denied;
        }
        return await r.h(req, env, m.slice(1).map(decodeURIComponent));
      }
      return json({ error: methodMismatch ? "Method not allowed" : "Not found" }, methodMismatch ? 405 : 404);
    } catch (e) {
      if (e instanceof HttpError) return json({ error: e.message }, e.status);
      console.error(e);
      return json({ error: "Internal error" }, 500);
    }
  },
} satisfies ExportedHandler<Env>;
