import { env } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import worker, { type Env } from "../src/index";
import { planReconcile, SOURCE_GONE, type RecClip, type RecEpisode } from "../src/reconcile";

const E = env as unknown as Env;
const L = "http://localhost";
const auth = { Authorization: "Bearer test-token" };
const ctx = { waitUntil() {}, passThroughOnException() {} } as unknown as ExecutionContext;
const call = (path: string, init: RequestInit = {}) => worker.fetch(new Request(L + path, init), E, ctx);
const jpost = (path: string, body: unknown, headers: HeadersInit = {}) =>
  call(path, { method: "POST", headers: { "Content-Type": "application/json", ...headers }, body: JSON.stringify(body) });
const wpost = (path: string, body: unknown = {}) => jpost(path, body, auth);
const bytes = (n: number, seed: number) => Uint8Array.from({ length: n }, (_, i) => (i * 7 + seed) & 255);
const cron = () => worker.scheduled!({} as ScheduledController, E, ctx);
const row = (id: string) => E.DB.prepare("SELECT * FROM episodes WHERE id=?").bind(id).first<any>();
const clipRows = (id: string) => E.DB.prepare("SELECT * FROM clips WHERE episode_id=? ORDER BY key").bind(id).all<any>().then((r) => r.results);

async function claimAll() {
  for (let i = 0; i < 20; i++) {
    const r = await call("/api/worker/claim", { method: "POST", headers: auth });
    if (r.status === 204) return;
  }
}

async function uploaded() {
  await claimAll();
  const r = await jpost("/api/episodes", { file_name: "ep.mp4", size_bytes: 100 });
  const { id } = (await r.json()) as any;
  await call(`/api/episodes/${id}/parts/1`, { method: "PUT", body: bytes(100, 1) });
  await call(`/api/episodes/${id}/complete`, { method: "POST" });
  return id as string;
}

/** Ready, with clips a and b (videos + posters) at generation 0. */
async function readyEpisode() {
  const id = await uploaded();
  const r = await call("/api/worker/claim", { method: "POST", headers: auth });
  expect(((await r.json()) as any).episode.id).toBe(id);
  for (const k of ["a", "b"]) {
    await call(`/api/worker/episodes/${id}/clips/${k}`, { method: "PUT", headers: auth, body: bytes(50, k.charCodeAt(0)) });
    await call(`/api/worker/episodes/${id}/clips/${k}/poster`, { method: "PUT", headers: auth, body: bytes(20, 3) });
  }
  expect((await wpost(`/api/worker/episodes/${id}/done`, {
    clips: [{ key: "a", start: 1, end: 30, title: "A" }, { key: "b", start: 40, end: 70, title: "B" }],
  })).status).toBe(200);
  return id;
}

describe("planReconcile", () => {
  const ep = (o: Partial<RecEpisode> = {}): RecEpisode => ({ id: "e", status: "ready", source_kind: "video", edit_status: "none", edit_generation: 0, ...o });
  const clip = (o: Partial<RecClip> = {}): RecClip => ({ id: "c", episode_id: "e", video_key: "episodes/e/clips/a.mp4", render_status: null, has_poster: 1, ...o });
  const keys = (...k: string[]) => new Set(k.map((x) => `episodes/e/${x}`));

  it("leaves a complete episode alone", () => {
    expect(planReconcile([ep()], [clip()], keys("source.mp4", "clips/a.mp4", "clips/a.jpg"))).toEqual([]);
  });
  it("removes an episode with no files, but never one still uploading", () => {
    expect(planReconcile([ep()], [clip()], new Set())).toEqual([{ kind: "delete_episode", id: "e" }]);
    expect(planReconcile([ep({ status: "uploading" })], [], new Set())).toEqual([]);
  });
  it("removes finished clips whose video is gone and clears missing posters", () => {
    const a = planReconcile([ep()], [clip(), clip({ id: "d", video_key: "episodes/e/clips/b.mp4" })], keys("source.mp4", "clips/b.mp4"));
    expect(a).toEqual([
      { kind: "delete_clip", id: "c", video_key: "episodes/e/clips/a.mp4" },
      { kind: "clear_poster", id: "d", video_key: "episodes/e/clips/b.mp4" },
    ]);
  });
  it("keeps queued clips that have no file yet", () => {
    expect(planReconcile([ep()], [clip({ render_status: "queued" })], keys("source.mp4"))).toEqual([]);
  });
  it("keeps an episode whose source is gone while clips remain, failing pending work", () => {
    expect(planReconcile([ep()], [clip()], keys("clips/a.mp4", "clips/a.jpg"))).toEqual([]);
    expect(planReconcile([ep({ status: "queued" })], [clip()], keys("clips/a.mp4", "clips/a.jpg"))).toEqual([
      { kind: "fail_episode", id: "e", status: "queued" },
    ]);
  });
  it("removes an episode with no source and nothing left to watch", () => {
    expect(planReconcile([ep()], [clip()], keys("transcript.json"))).toEqual([
      { kind: "delete_clip", id: "c", video_key: "episodes/e/clips/a.mp4" },
      { kind: "delete_episode", id: "e" },
    ]);
  });
  it("resets a full episode whose video is gone; a kept full episode keeps the episode", () => {
    expect(planReconcile([ep({ edit_status: "ready", edit_generation: 2 })], [], keys("source.mp4"))).toEqual([
      { kind: "clear_edit", id: "e", generation: 2 },
    ]);
    expect(planReconcile([ep({ edit_status: "ready", edit_generation: 2 })], [], keys("edit/2/episode.mp4"))).toEqual([]);
  });
  it("audio episodes: clips live on the phone, the bundle keeps them", () => {
    const a = ep({ source_kind: "audio" });
    const c = clip({ video_key: "" , has_poster: 0 });
    expect(planReconcile([a], [c], keys("source.m4a", "bundle.json"))).toEqual([]);
    expect(planReconcile([a], [c], keys("bundle.json"))).toEqual([]);
    expect(planReconcile([a], [c], keys("transcript.json"))).toEqual([{ kind: "delete_episode", id: "e" }]);
  });
});

describe("reconcile against R2", () => {
  it("drops clips whose video was deleted and clears missing posters", async () => {
    const id = await readyEpisode();
    await E.BUCKET.delete([`episodes/${id}/clips/a.mp4`, `episodes/${id}/clips/b.jpg`]);
    const d = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(d.clips.map((c: any) => c.key)).toEqual(["b"]);
    expect(d.clips[0].has_poster).toBe(false);
    expect(d.episode.source_missing).toBe(false);
  });

  it("keeps clips when only the source is gone, and blocks work that needs it", async () => {
    const id = await readyEpisode();
    await E.BUCKET.delete(`episodes/${id}/source.mp4`);
    const d = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(d.episode.source_missing).toBe(true);
    expect(d.clips).toHaveLength(2);
    const list = (await (await call("/api/episodes")).json()) as any;
    expect(list.episodes.find((e: any) => e.id === id).source_missing).toBe(true);
    let r = await jpost(`/api/episodes/${id}/reprocess`, { mode: "render" });
    expect(r.status).toBe(409);
    expect(((await r.json()) as any).error).toBe(SOURCE_GONE);
    expect((await jpost(`/api/episodes/${id}/edit`, {})).status).toBe(409);
    expect((await call(`/api/clips/${d.clips[0].id}/render`, { method: "POST" })).status).toBe(409);
    r = await call(`/api/clips/${d.clips[0].id}/video`);
    expect(r.status).toBe(200);
  });

  it("removes an episode whose files were all deleted", async () => {
    const id = await readyEpisode();
    const l = await E.BUCKET.list({ prefix: `episodes/${id}/` });
    await E.BUCKET.delete(l.objects.map((o) => o.key));
    await cron();
    expect(await row(id)).toBeNull();
    expect(await clipRows(id)).toEqual([]);
    expect((await call(`/api/episodes/${id}`)).status).toBe(404);
  });

  it("removes an episode left with only a transcript, and tidies the leftovers", async () => {
    const id = await readyEpisode();
    await E.BUCKET.put(`episodes/${id}/transcript.json`, "{}");
    await E.BUCKET.delete([`episodes/${id}/source.mp4`, `episodes/${id}/clips/a.mp4`, `episodes/${id}/clips/b.mp4`]);
    await cron();
    expect(await row(id)).toBeNull();
    expect((await E.BUCKET.list({ prefix: `episodes/${id}/` })).objects).toEqual([]);
  });

  it("leaves an upload in progress alone", async () => {
    const r = await jpost("/api/episodes", { file_name: "u.mp4", size_bytes: 10 });
    const { id } = (await r.json()) as any;
    await cron();
    expect((await row(id)).status).toBe("uploading");
  });

  it("resets a full episode whose video was deleted", async () => {
    const id = await readyEpisode();
    await E.DB.prepare("UPDATE episodes SET edit_status='ready', edit_generation=3 WHERE id=?").bind(id).run();
    await cron();
    expect((await row(id)).edit_status).toBe("none");
  });

  it("a queued episode whose source was deleted fails at claim instead of reaching the OptiPlex", async () => {
    const id = await uploaded();
    await E.BUCKET.delete(`episodes/${id}/source.mp4`);
    await E.BUCKET.put(`episodes/${id}/transcript.json`, "{}"); // something left, so it isn't removed
    const r = await call("/api/worker/claim", { method: "POST", headers: auth });
    if (r.status === 200) expect(((await r.json()) as any).episode?.id).not.toBe(id);
    const ep = await row(id);
    expect(ep.status).toBe("failed");
    expect(ep.error).toBe(SOURCE_GONE);
  });

  it("a queued clip render fails at claim when the source is gone", async () => {
    const id = await readyEpisode();
    const [a] = await clipRows(id);
    await E.DB.prepare("UPDATE clips SET render_status='queued' WHERE id=?").bind(a.id).run();
    await E.BUCKET.delete(`episodes/${id}/source.mp4`);
    await claimAll();
    const after = await E.DB.prepare("SELECT render_status, render_error FROM clips WHERE id=?").bind(a.id).first<any>();
    expect(after).toEqual({ render_status: "failed", render_error: SOURCE_GONE });
  });
});
