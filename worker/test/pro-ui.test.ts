import { env } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import worker, { type Env } from "../src/index";

const E = env as unknown as Env;
const L = "http://localhost";
const auth = { Authorization: "Bearer test-token" };
const ctx = { waitUntil() {}, passThroughOnException() {} } as unknown as ExecutionContext;
const call = (path: string, init: RequestInit = {}) => worker.fetch(new Request(L + path, init), E, ctx);
const jreq = (method: string, path: string, body: unknown, headers: HeadersInit = {}) =>
  call(path, { method, headers: { "Content-Type": "application/json", ...headers }, body: JSON.stringify(body) });
const bytes = (n: number, seed: number) => Uint8Array.from({ length: n }, (_, i) => (i * 7 + seed) & 255);

async function claimAll() {
  for (let i = 0; i < 20; i++) if ((await call("/api/worker/claim", { method: "POST", headers: auth })).status === 204) return;
}

async function readyEpisode() {
  await claimAll();
  let r = await jreq("POST", "/api/episodes", { file_name: "ep.mp4", size_bytes: 100 });
  const { id } = (await r.json()) as any;
  await call(`/api/episodes/${id}/parts/1`, { method: "PUT", body: bytes(100, 1) });
  await call(`/api/episodes/${id}/complete`, { method: "POST" });
  await call("/api/worker/claim", { method: "POST", headers: auth });
  await call(`/api/worker/episodes/${id}/clips/a`, { method: "PUT", headers: auth, body: bytes(50, 3) });
  r = await jreq("POST", `/api/worker/episodes/${id}/done`, { clips: [{ key: "a", start: 1, end: 30, title: "A" }] }, auth);
  expect(r.status).toBe(200);
  return id as string;
}
const detail = async (id: string) => (await (await call(`/api/episodes/${id}`)).json()) as any;
const putPoster = (id: string, body: BodyInit, headers: HeadersInit = auth) =>
  call(`/api/worker/episodes/${id}/clips/a/poster`, { method: "PUT", headers, body });
const keys = async (id: string) => (await E.BUCKET.list({ prefix: `episodes/${id}/` })).objects.map((o) => o.key);

describe("rename", () => {
  it("validates and saves", async () => {
    const id = await readyEpisode();
    expect((await jreq("PATCH", `/api/episodes/${id}`, { title: "   " })).status).toBe(400);
    expect((await jreq("PATCH", `/api/episodes/${id}`, { title: "x".repeat(121) })).status).toBe(400);
    expect((await jreq("PATCH", `/api/episodes/${id}`, {})).status).toBe(400);
    expect((await jreq("PATCH", `/api/episodes/nope`, { title: "ok" })).status).toBe(404);
    const r = await jreq("PATCH", `/api/episodes/${id}`, { title: "  New name  " });
    expect(r.status).toBe(200);
    const j = (await r.json()) as any;
    expect(j.episode.title).toBe("New name");
    expect(j.episode.id).toBe(id);
    expect(j.episode.edit_upload_id).toBeUndefined();
    expect((await detail(id)).episode.title).toBe("New name");
  });
});

describe("delete", () => {
  it("removes rows and R2 objects", async () => {
    const id = await readyEpisode();
    await putPoster(id, bytes(10, 1));
    expect((await keys(id)).length).toBeGreaterThan(2);
    const r = await call(`/api/episodes/${id}`, { method: "DELETE" });
    expect(r.status).toBe(200);
    expect(await r.json()).toEqual({ ok: true });
    expect(await keys(id)).toEqual([]);
    for (const t of ["episodes WHERE id", "clips WHERE episode_id", "upload_parts WHERE episode_id"])
      expect(await E.DB.prepare(`SELECT 1 AS x FROM ${t}=?`).bind(id).first()).toBeNull();
    expect((await call(`/api/episodes/${id}`, { method: "DELETE" })).status).toBe(404);
  });

  it("deletes an episode with an open upload", async () => {
    const r = await jreq("POST", "/api/episodes", { file_name: "u.mp4", size_bytes: 10 });
    const { id } = (await r.json()) as any;
    await call(`/api/episodes/${id}/parts/1`, { method: "PUT", body: bytes(10, 1) });
    expect((await call(`/api/episodes/${id}`, { method: "DELETE" })).status).toBe(200);
    expect((await call(`/api/episodes/${id}`)).status).toBe(404);
  });

  it("409 while processing or rendering", async () => {
    const msg = "Episode is being processed. Try again when it's done.";
    const id = await readyEpisode();
    const check = async () => {
      const r = await call(`/api/episodes/${id}`, { method: "DELETE" });
      expect(r.status).toBe(409);
      expect(((await r.json()) as any).error).toBe(msg);
    };
    await E.DB.prepare("UPDATE episodes SET status='processing' WHERE id=?").bind(id).run();
    await check();
    await E.DB.prepare("UPDATE episodes SET status='ready', edit_status='processing' WHERE id=?").bind(id).run();
    await check();
    await E.DB.prepare("UPDATE episodes SET edit_status='none' WHERE id=?").bind(id).run();
    await E.DB.prepare("UPDATE clips SET render_status='rendering' WHERE episode_id=?").bind(id).run();
    await check();
    expect((await keys(id)).length).toBeGreaterThan(0);
    await E.DB.prepare("UPDATE clips SET render_status=NULL WHERE episode_id=?").bind(id).run();
    expect((await call(`/api/episodes/${id}`, { method: "DELETE" })).status).toBe(200);
  });
});

describe("settings", () => {
  it("defaults, saves, validates", async () => {
    let r = await call("/api/settings");
    // the migration turns the seeded legacy hosts row into the default show
    expect(await r.json()).toEqual({ hosts: { left: "Wes", right: "Tiff" } });
    expect((await jreq("PUT", "/api/settings", { hosts: { left: "", right: "T" } })).status).toBe(400);
    expect((await jreq("PUT", "/api/settings", { hosts: { left: "A", right: "x".repeat(31) } })).status).toBe(400);
    expect((await jreq("PUT", "/api/settings", { hosts: { left: "A" } })).status).toBe(400);
    expect((await jreq("PUT", "/api/settings", {})).status).toBe(400);
    r = await jreq("PUT", "/api/settings", { hosts: { left: " Sam ", right: "Jo" } });
    expect(await r.json()).toEqual({ hosts: { left: "Sam", right: "Jo" } });
    expect(await (await call("/api/settings")).json()).toEqual({ hosts: { left: "Sam", right: "Jo" } });
    // a broken or missing show falls back to neutral names
    await E.DB.prepare("UPDATE shows SET hosts_json='not json'").run();
    expect(await (await call("/api/settings")).json()).toEqual({ hosts: { left: "Host 1", right: "Host 2" } });
    await E.DB.prepare("DELETE FROM shows").run();
    await E.DB.prepare("DELETE FROM settings").run();
    expect(await (await call("/api/settings")).json()).toEqual({ hosts: { left: "Host 1", right: "Host 2" } });
  });
});

describe("posters", () => {
  it("put, get, has_poster, reset on video upload", async () => {
    const id = await readyEpisode();
    let d = await detail(id);
    const clipId = d.clips[0].id;
    expect(d.clips[0].has_poster).toBe(false);
    expect((await call(`/api/clips/${clipId}/poster`)).status).toBe(404);

    expect((await putPoster(id, bytes(10, 1), {})).status).toBe(401);
    expect((await call(`/api/worker/episodes/${id}/clips/zzz/poster`, { method: "PUT", headers: auth, body: bytes(5, 1) })).status).toBe(404);
    expect((await putPoster(id, new Uint8Array(2_000_001))).status).toBe(413);

    const jpg = bytes(1000, 9);
    expect((await putPoster(id, jpg)).status).toBe(200);
    d = await detail(id);
    expect(d.clips[0].has_poster).toBe(true);
    const r = await call(`/api/clips/${clipId}/poster`);
    expect(r.status).toBe(200);
    expect(r.headers.get("Content-Type")).toBe("image/jpeg");
    expect(r.headers.get("Cache-Control")).toBe("private, max-age=31536000, immutable");
    expect(new Uint8Array(await r.arrayBuffer())).toEqual(jpg);
    expect((await keys(id)).some((k) => k.endsWith("/clips/a.jpg"))).toBe(true);

    const p = await jreq("PATCH", `/api/clips/${clipId}`, { title: "T2" });
    expect(((await p.json()) as any).clip?.has_poster ?? true).toBe(true);

    await call(`/api/worker/episodes/${id}/clips/a`, { method: "PUT", headers: auth, body: bytes(50, 5) });
    d = await detail(id);
    expect(d.clips[0].has_poster).toBe(false);
    expect((await call(`/api/clips/${clipId}/poster`)).status).toBe(404);
  });
});

describe("posters sent before done (the OptiPlex order)", () => {
  it("first run and a reprocess both end with has_poster true", async () => {
    await claimAll();
    let r = await jreq("POST", "/api/episodes", { file_name: "ep.mp4", size_bytes: 100 });
    const { id } = (await r.json()) as any;
    await call(`/api/episodes/${id}/parts/1`, { method: "PUT", body: bytes(100, 1) });
    await call(`/api/episodes/${id}/complete`, { method: "POST" });
    await call("/api/worker/claim", { method: "POST", headers: auth });
    // video, then poster, then done: the clip row doesn't exist yet when the poster arrives
    await call(`/api/worker/episodes/${id}/clips/a`, { method: "PUT", headers: auth, body: bytes(50, 3) });
    expect((await putPoster(id, bytes(10, 1))).status).toBe(200);
    r = await jreq("POST", `/api/worker/episodes/${id}/done`, { clips: [{ key: "a", start: 1, end: 30, title: "A" }] }, auth);
    expect(r.status).toBe(200);
    expect((await detail(id)).clips[0].has_poster).toBe(true);

    // Re-render everything: a new generation, the same order again
    expect((await jreq("POST", `/api/episodes/${id}/reprocess`, { mode: "render" })).status).toBe(200);
    await claimAll();
    await call(`/api/worker/episodes/${id}/clips/a`, { method: "PUT", headers: auth, body: bytes(50, 4) });
    expect((await putPoster(id, bytes(10, 2))).status).toBe(200);
    r = await jreq("POST", `/api/worker/episodes/${id}/done`, { clips: [{ key: "a", start: 1, end: 30, title: "A" }] }, auth);
    expect(r.status).toBe(200);
    const d = await detail(id);
    expect(d.clips[0].has_poster).toBe(true);
    const got = await call(`/api/clips/${d.clips[0].id}/poster`);
    expect(new Uint8Array(await got.arrayBuffer())).toEqual(bytes(10, 2));
  });
});
