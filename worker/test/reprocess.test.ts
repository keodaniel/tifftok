import { env } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import worker, { type Env } from "../src/index";

const E = env as unknown as Env;
const L = "http://localhost";
const auth = { Authorization: "Bearer test-token" };
const ctx = { waitUntil() {}, passThroughOnException() {} } as unknown as ExecutionContext;
const call = (path: string, init: RequestInit = {}) => worker.fetch(new Request(L + path, init), E, ctx);
const jpost = (path: string, body: unknown, headers: HeadersInit = {}) =>
  call(path, { method: "POST", headers: { "Content-Type": "application/json", ...headers }, body: JSON.stringify(body) });
const wpost = (path: string, body: unknown = {}) => jpost(path, body, auth);
const bytes = (n: number, seed: number) => Uint8Array.from({ length: n }, (_, i) => (i * 7 + seed) & 255);
const same = (a: Uint8Array, b: Uint8Array) => a.length === b.length && a.every((v, i) => v === b[i]);

async function claimAll() {
  for (let i = 0; i < 20; i++) {
    const r = await call("/api/worker/claim", { method: "POST", headers: auth });
    if (r.status === 204) return;
  }
}

/** An episode that is ready with two clips (a, b), all videos at generation 0. */
async function readyEpisode() {
  await claimAll();
  let r = await jpost("/api/episodes", { file_name: "ep.mp4", size_bytes: 100 });
  const { id } = (await r.json()) as any;
  await call(`/api/episodes/${id}/parts/1`, { method: "PUT", body: bytes(100, 1) });
  await call(`/api/episodes/${id}/complete`, { method: "POST" });
  r = await call("/api/worker/claim", { method: "POST", headers: auth });
  expect(((await r.json()) as any).episode.id).toBe(id);
  for (const k of ["a", "b"]) await call(`/api/worker/episodes/${id}/clips/${k}`, { method: "PUT", headers: auth, body: bytes(50, k.charCodeAt(0)) });
  r = await wpost(`/api/worker/episodes/${id}/done`, {
    clips: [{ key: "a", start: 1, end: 30, title: "A" }, { key: "b", start: 40, end: 70, title: "B" }],
  });
  expect(r.status).toBe(200);
  return id as string;
}
const detail = async (id: string) => (await (await call(`/api/episodes/${id}`)).json()) as any;
const reprocess = (id: string, mode: unknown) => jpost(`/api/episodes/${id}/reprocess`, { mode });
const row = (id: string) => E.DB.prepare("SELECT * FROM episodes WHERE id=?").bind(id).first<any>();

describe("reprocess", () => {
  it("rejects bad modes and busy episodes", async () => {
    const id = await readyEpisode();
    expect((await reprocess(id, "nope")).status).toBe(400);
    expect((await reprocess(id, undefined)).status).toBe(400);
    expect((await reprocess("missing", "render")).status).toBe(404);
    expect((await reprocess(id, "render")).status).toBe(200);
    expect((await reprocess(id, "render")).status).toBe(409); // queued
    await call("/api/worker/claim", { method: "POST", headers: auth });
    expect((await reprocess(id, "render")).status).toBe(409); // processing, fresh

    await E.DB.prepare("UPDATE episodes SET claimed_at=? WHERE id=?").bind(new Date(Date.now() - 3 * 3600_000).toISOString(), id).run();
    expect((await reprocess(id, "render")).status).toBe(200); // stale processing

    let r = await jpost("/api/episodes", { file_name: "u.mp4", size_bytes: 10 });
    const up = ((await r.json()) as any).id;
    expect((await reprocess(up, "full")).status).toBe(409); // uploading
  });

  it("render mode: sets fields, clears failed renders, claim carries it, ack clears it", async () => {
    const id = await readyEpisode();
    const clips = (await detail(id)).clips;
    await E.DB.prepare("UPDATE clips SET render_status='failed', render_error='x' WHERE id=?").bind(clips[0].id).run();
    await E.DB.prepare("UPDATE clips SET render_status='queued' WHERE id=?").bind(clips[1].id).run();
    await jpost(`/api/clips/${clips[0].id}/decision`, { decision: "approved" });

    const r = await reprocess(id, "render");
    expect(await r.json()).toEqual({ status: "queued", mode: "render" });
    const e = await row(id);
    expect(e).toMatchObject({ status: "queued", reprocess: "render", generation: 1, stage: null, error: null, claimed_at: null });
    const d = await detail(id);
    expect(d.episode).toMatchObject({ reprocess: "render", generation: 1 });
    expect(d.clips.every((c: any) => c.render_status === null && c.render_error === null)).toBe(true);
    expect(d.clips.find((c: any) => c.id === clips[0].id).decision).toBe("approved");

    const c = (await (await call("/api/worker/claim", { method: "POST", headers: auth })).json()) as any;
    expect(c.episode).toMatchObject({ id, reprocess: "render", swap_speakers: 0 });
    expect(c.episode.setup_status).toBe("none");
    expect((await wpost(`/api/worker/episodes/${id}/reprocessed`)).status).toBe(200);
    expect((await wpost(`/api/worker/episodes/${id}/reprocessed`)).status).toBe(200);
    expect((await row(id)).reprocess).toBeNull();
    expect((await wpost(`/api/worker/episodes/nope/reprocessed`)).status).toBe(404);
  });

  it("claim reports reprocess null for a normal episode", async () => {
    await claimAll();
    const r = await jpost("/api/episodes", { file_name: "n.mp4", size_bytes: 10 });
    const id = ((await r.json()) as any).id;
    await call(`/api/episodes/${id}/parts/1`, { method: "PUT", body: bytes(10, 1) });
    await call(`/api/episodes/${id}/complete`, { method: "POST" });
    const c = (await (await call("/api/worker/claim", { method: "POST", headers: auth })).json()) as any;
    expect(c.episode.reprocess).toBeNull();
  });

  it("render mode keeps clip ids and decisions, moves videos to g1, deletes the old object after done", async () => {
    const id = await readyEpisode();
    const before = (await detail(id)).clips;
    const a = before.find((c: any) => c.key === "a");
    await jpost(`/api/clips/${a.id}/decision`, { decision: "approved" });
    const oldBytes = bytes(50, "a".charCodeAt(0));

    await reprocess(id, "render");
    await call("/api/worker/claim", { method: "POST", headers: auth });
    let r = await call(`/api/worker/episodes/${id}/clips/a`, { method: "PUT", headers: auth, body: bytes(60, 9) });
    expect(await r.json()).toEqual({ video_key: `episodes/${id}/clips/g1/a.mp4` });
    expect(await E.BUCKET.head(`episodes/${id}/clips/g1/a.mp4`)).toBeTruthy();

    // old clip still serves its old bytes until done
    r = await call(`/api/clips/${a.id}/video`);
    expect(same(new Uint8Array(await r.arrayBuffer()), oldBytes)).toBe(true);

    await call(`/api/worker/episodes/${id}/clips/b`, { method: "PUT", headers: auth, body: bytes(60, 8) });
    r = await wpost(`/api/worker/episodes/${id}/done`, {
      clips: [{ key: "a", start: 1, end: 30, title: "A" }, { key: "b", start: 40, end: 70, title: "B" }],
    });
    expect(r.status).toBe(200);
    const after = (await detail(id)).clips;
    expect(after.map((c: any) => c.id).sort()).toEqual(before.map((c: any) => c.id).sort());
    expect(after.find((c: any) => c.key === "a").decision).toBe("approved");
    expect(await E.BUCKET.head(`episodes/${id}/clips/a.mp4`)).toBeNull();
    expect(await E.BUCKET.head(`episodes/${id}/clips/b.mp4`)).toBeNull();
    r = await call(`/api/clips/${a.id}/video`);
    expect(new Uint8Array(await r.arrayBuffer()).length).toBe(60);
  });

  it("clips mode with replace: new ids, decisions reset, old objects deleted", async () => {
    const id = await readyEpisode();
    const before = (await detail(id)).clips;
    await jpost(`/api/clips/${before[0].id}/decision`, { decision: "approved" });

    expect(await (await reprocess(id, "clips")).json()).toEqual({ status: "queued", mode: "clips" });
    expect((await row(id)).setup_status).toBeDefined();
    await call("/api/worker/claim", { method: "POST", headers: auth });
    await call(`/api/worker/episodes/${id}/clips/a`, { method: "PUT", headers: auth, body: bytes(70, 3) });
    await call(`/api/worker/episodes/${id}/clips/c`, { method: "PUT", headers: auth, body: bytes(70, 4) });
    const r = await wpost(`/api/worker/episodes/${id}/done`, {
      replace: true,
      clips: [{ key: "a", start: 5, end: 35 }, { key: "c", start: 50, end: 80 }],
    });
    expect(r.status).toBe(200);
    const after = (await detail(id)).clips;
    expect(after).toHaveLength(2);
    expect(after.map((c: any) => c.key).sort()).toEqual(["a", "c"]);
    const oldIds = new Set(before.map((c: any) => c.id));
    expect(after.every((c: any) => !oldIds.has(c.id) && c.decision === null)).toBe(true);
    expect(await E.BUCKET.head(`episodes/${id}/clips/a.mp4`)).toBeNull();
    expect(await E.BUCKET.head(`episodes/${id}/clips/b.mp4`)).toBeNull();
    expect(await E.BUCKET.head(`episodes/${id}/clips/g1/c.mp4`)).toBeTruthy();
    expect((await detail(id)).episode.status).toBe("ready");
  });

  it("full mode resets setup and deletes setup files", async () => {
    const id = await readyEpisode();
    await E.DB.prepare(
      "UPDATE episodes SET setup_json='{\"frame\":[10,10]}', setup_source='user', setup_status='confirmed', swap_speakers=1, setup_preview_pending=1 WHERE id=?",
    ).bind(id).run();
    await E.BUCKET.put(`episodes/${id}/setup/left.jpg`, bytes(10, 1));
    await E.BUCKET.put(`episodes/${id}/setup/voice.m4a`, bytes(10, 2));

    expect(await (await reprocess(id, "full")).json()).toEqual({ status: "queued", mode: "full" });
    expect(await row(id)).toMatchObject({
      status: "queued", reprocess: "full", generation: 1, setup_json: null, setup_source: null,
      setup_status: "none", swap_speakers: 0, setup_preview_pending: 0,
    });
    expect((await E.BUCKET.list({ prefix: `episodes/${id}/setup/` })).objects).toHaveLength(0);
    expect(await E.BUCKET.head(`episodes/${id}/clips/a.mp4`)).toBeTruthy(); // old clips stay until done

    const c = (await (await call("/api/worker/claim", { method: "POST", headers: auth })).json()) as any;
    expect(c.episode).toMatchObject({ id, reprocess: "full", setup_status: "none", setup: null, swap_speakers: 0 });
  });

  it("allows reprocessing from failed and waiting_setup", async () => {
    for (const st of ["failed", "waiting_setup"]) {
      const id = await readyEpisode();
      await E.DB.prepare("UPDATE episodes SET status=? WHERE id=?").bind(st, id).run();
      expect((await reprocess(id, "clips")).status).toBe(200);
    }
  });
});
