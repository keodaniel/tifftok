// Keep D1 in step with R2 when files are deleted outside the app (for example in the
// Cloudflare dashboard). docs/tasks/19-r2-reconcile.md has the rules; planReconcile is pure.

export interface RecEpisode {
  id: string;
  status: string;
  source_kind: string;
  edit_status: string;
  edit_generation: number;
}
export interface RecClip {
  id: string;
  episode_id: string;
  video_key: string;
  render_status: string | null;
  has_poster: number;
}

export type RecAction =
  | { kind: "delete_episode"; id: string }
  | { kind: "fail_episode"; id: string; status: string }
  | { kind: "delete_clip"; id: string; video_key: string }
  | { kind: "clear_poster"; id: string; video_key: string }
  | { kind: "clear_edit"; id: string; generation: number };

export const SOURCE_GONE = "The original recording was deleted, so this step can't run. Finished clips are kept.";

export const sourceKeyOf = (id: string, kind: string) => `episodes/${id}/source.${kind === "audio" ? "m4a" : "mp4"}`;
export const bundleKeyOf = (id: string) => `episodes/${id}/bundle.json`;
export const editVideoKeyOf = (id: string, gen: number) => `episodes/${id}/edit/${gen}/episode.mp4`;
export const posterKeyOf = (videoKey: string) => videoKey.replace(/\.mp4$/, ".jpg");

/** Statuses that will need the source file again. */
const NEEDS_SOURCE = ["queued", "processing", "waiting_setup", "waiting_review"];

/**
 * Decide what to change for each episode, given every R2 key under `episodes/<id>/`.
 * `keys` must be the complete listing for the episodes passed in.
 */
export function planReconcile(episodes: RecEpisode[], clips: RecClip[], keys: Set<string>): RecAction[] {
  const out: RecAction[] = [];
  const byEp = new Map<string, RecClip[]>();
  for (const c of clips) {
    const l = byEp.get(c.episode_id);
    if (l) l.push(c);
    else byEp.set(c.episode_id, [c]);
  }
  const prefixes = new Set<string>();
  for (const k of keys) {
    const m = /^episodes\/([^/]+)\//.exec(k);
    if (m) prefixes.add(m[1]);
  }
  for (const ep of episodes) {
    // A multipart upload in flight has no listed object yet.
    if (ep.status === "uploading") continue;
    if (!prefixes.has(ep.id)) {
      out.push({ kind: "delete_episode", id: ep.id });
      continue;
    }
    const audio = ep.source_kind === "audio";
    const source = keys.has(sourceKeyOf(ep.id, ep.source_kind));
    let videos = 0;
    for (const c of byEp.get(ep.id) ?? []) {
      if (audio || !c.video_key) continue; // audio Reels are rendered on the iPhone
      if (!keys.has(c.video_key)) {
        // A queued or rendering clip may not have its file yet; the claim handles a missing source.
        if (c.render_status === null || c.render_status === "failed") out.push({ kind: "delete_clip", id: c.id, video_key: c.video_key });
        else if (source) videos++;
        continue;
      }
      videos++;
      if (c.has_poster && !keys.has(posterKeyOf(c.video_key))) out.push({ kind: "clear_poster", id: c.id, video_key: c.video_key });
    }
    const edit = ep.edit_generation > 0 && keys.has(editVideoKeyOf(ep.id, ep.edit_generation));
    if (ep.edit_status === "ready" && !edit) out.push({ kind: "clear_edit", id: ep.id, generation: ep.edit_generation });
    if (!source) {
      // Nothing left to watch or make: the episode goes away.
      const phoneClips = audio && keys.has(bundleKeyOf(ep.id)) && (byEp.get(ep.id)?.length ?? 0) > 0;
      if (!videos && !edit && !phoneClips) {
        out.push({ kind: "delete_episode", id: ep.id });
        continue;
      }
      if (NEEDS_SOURCE.includes(ep.status)) out.push({ kind: "fail_episode", id: ep.id, status: ep.status });
    }
  }
  return out;
}

interface ReconcileEnv {
  DB: D1Database;
  BUCKET: R2Bucket;
}

async function listKeys(env: ReconcileEnv, prefix: string, maxPages = 50): Promise<Set<string> | null> {
  const keys = new Set<string>();
  let cursor: string | undefined;
  for (let page = 0; page < maxPages; page++) {
    const l = await env.BUCKET.list({ prefix, cursor });
    for (const o of l.objects) keys.add(o.key);
    if (!l.truncated) return keys;
    cursor = l.cursor;
  }
  return null; // too big to finish here; the cron run picks it up
}

export interface ReconcileResult {
  actions: RecAction[];
  /** Episodes (still present) whose source file is gone. */
  sourceMissing: Set<string>;
}

/** Reconcile one episode, or all episodes when id is omitted. Returns null if R2 was too big to list here. */
export async function reconcile(env: ReconcileEnv, id?: string, opts: { dryRun?: boolean; maxPages?: number } = {}): Promise<ReconcileResult | null> {
  const keys = await listKeys(env, id ? `episodes/${id}/` : "episodes/", opts.maxPages);
  if (!keys) return null;
  const epSql = "SELECT id, status, source_kind, edit_status, edit_generation FROM episodes" + (id ? " WHERE id=?" : "");
  const clipSql = "SELECT id, episode_id, video_key, render_status, has_poster FROM clips" + (id ? " WHERE episode_id=?" : "");
  const [eps, clips] = await Promise.all([
    (id ? env.DB.prepare(epSql).bind(id) : env.DB.prepare(epSql)).all<RecEpisode>(),
    (id ? env.DB.prepare(clipSql).bind(id) : env.DB.prepare(clipSql)).all<RecClip>(),
  ]);
  const actions = planReconcile(eps.results, clips.results, keys);
  const deleted = new Set(actions.filter((a) => a.kind === "delete_episode").map((a) => a.id));
  const sourceMissing = new Set(
    eps.results.filter((e) => e.status !== "uploading" && !deleted.has(e.id) && !keys.has(sourceKeyOf(e.id, e.source_kind))).map((e) => e.id),
  );
  if (!opts.dryRun && actions.length) await apply(env, actions, keys);
  return { actions, sourceMissing };
}

async function apply(env: ReconcileEnv, actions: RecAction[], keys: Set<string>) {
  const t = new Date().toISOString();
  const stmts: D1PreparedStatement[] = [];
  const leftovers: string[] = [];
  for (const a of actions) {
    switch (a.kind) {
      case "delete_episode":
        // Guarded so an episode that started uploading again in the meantime is left alone.
        stmts.push(
          env.DB.prepare("DELETE FROM clips WHERE episode_id=? AND EXISTS (SELECT 1 FROM episodes WHERE id=? AND status!='uploading')").bind(a.id, a.id),
          env.DB.prepare("DELETE FROM upload_parts WHERE episode_id=? AND EXISTS (SELECT 1 FROM episodes WHERE id=? AND status!='uploading')").bind(a.id, a.id),
          env.DB.prepare("DELETE FROM episodes WHERE id=? AND status!='uploading'").bind(a.id),
        );
        for (const k of keys) if (k.startsWith(`episodes/${a.id}/`)) leftovers.push(k);
        break;
      case "fail_episode":
        stmts.push(
          env.DB.prepare("UPDATE episodes SET status='failed', stage=NULL, error=?, claimed_at=NULL, updated_at=? WHERE id=? AND status=?").bind(SOURCE_GONE, t, a.id, a.status),
        );
        break;
      case "delete_clip":
        // video_key guard: a worker `done` that just swapped in a new file wins.
        stmts.push(env.DB.prepare("DELETE FROM clips WHERE id=? AND video_key=? AND (render_status IS NULL OR render_status='failed')").bind(a.id, a.video_key));
        break;
      case "clear_poster":
        stmts.push(env.DB.prepare("UPDATE clips SET has_poster=0 WHERE id=? AND video_key=?").bind(a.id, a.video_key));
        break;
      case "clear_edit":
        stmts.push(
          env.DB.prepare("UPDATE episodes SET edit_status='none', edit_stage=NULL, edit_error=NULL, edit_updated_at=? WHERE id=? AND edit_status='ready' AND edit_generation=?").bind(t, a.id, a.generation),
        );
        break;
    }
  }
  for (let i = 0; i < stmts.length; i += 50) await env.DB.batch(stmts.slice(i, i + 50));
  for (let i = 0; i < leftovers.length; i += 1000) await env.BUCKET.delete(leftovers.slice(i, i + 1000));
  console.log("reconcile", JSON.stringify(actions.map((a) => `${a.kind}:${a.id}`)));
}
