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
const jpost = (path: string, body: unknown, headers: HeadersInit = {}) => jreq("POST", path, body, headers);
const wpost = (path: string, body: unknown = {}) => jpost(path, body, auth);
const bytes = (n: number, seed: number) => Uint8Array.from({ length: n }, (_, i) => (i * 7 + seed) & 255);
const claim = async () => {
  const r = await call("/api/worker/claim", { method: "POST", headers: auth });
  return r.status === 204 ? null : ((await r.json()) as any);
};
async function drain() {
  while (await claim()) {}
}

async function readyEpisode(setup?: unknown) {
  await drain();
  let r = await jpost("/api/episodes", { file_name: "My Episode.mp4", size_bytes: 100 });
  const { id } = (await r.json()) as any;
  await call(`/api/episodes/${id}/parts/1`, { method: "PUT", body: bytes(100, 1) });
  await call(`/api/episodes/${id}/complete`, { method: "POST" });
  expect((await claim()).episode.id).toBe(id);
  await call(`/api/worker/episodes/${id}/clips/a`, { method: "PUT", headers: auth, body: bytes(50, 3) });
  r = await wpost(`/api/worker/episodes/${id}/done`, { clips: [{ key: "a", start: 1, end: 30, title: "A" }] });
  expect(r.status).toBe(200);
  if (setup) await E.DB.prepare("UPDATE episodes SET setup_json=? WHERE id=?").bind(JSON.stringify(setup), id).run();
  return id as string;
}
const getEdit = async (id: string) => (await (await call(`/api/episodes/${id}/edit`)).json()) as any;
const startEdit = (id: string, b: unknown = {}) => jpost(`/api/episodes/${id}/edit`, b);

/** Run the worker side of a successful edit (2 parts). */
async function runEdit(id: string, meta: any = { title: "T", summary: "S", chapters: [{ at: 0, title: "Intro" }] }) {
  const c = await claim();
  expect(c.edit.id).toBe(id);
  const gen = c.edit.generation;
  expect((await wpost(`/api/worker/episodes/${id}/edit/stage`, { stage: "rendering" })).status).toBe(200);
  const { uploadId } = (await (await wpost(`/api/worker/episodes/${id}/edit/upload`)).json()) as any;
  const parts: any[] = [];
  for (const n of [1, 2]) {
    const r = await call(`/api/worker/episodes/${id}/edit/upload/${n}?uploadId=${uploadId}`, {
      method: "PUT",
      headers: auth,
      body: bytes(5 * 1024 * 1024 + (n === 2 ? 0 : 0), n),
    });
    expect(r.status).toBe(200);
    parts.push({ partNumber: n, etag: ((await r.json()) as any).etag });
  }
  expect((await wpost(`/api/worker/episodes/${id}/edit/upload/complete`, { uploadId, parts })).status).toBe(200);
  expect((await call(`/api/worker/episodes/${id}/edit/srt`, { method: "PUT", headers: auth, body: "1\n00:00:00,000 --> 00:00:01,000\nhi\n" })).status).toBe(200);
  const r = await wpost(`/api/worker/episodes/${id}/edit/done`, {
    meta,
    edit: { profile: "balanced", keep: [[0, 5]], cuts: [{ id: "c00000001", kind: "filler" }] },
  });
  expect(r.status).toBe(200);
  return gen as number;
}

describe("full episode edit", () => {
  it("validates start and returns 409s", async () => {
    const id = await readyEpisode();
    expect((await startEdit(id, { profile: "nope" })).status).toBe(400);
    expect((await startEdit("missing")).status).toBe(404);
    const up = ((await (await jpost("/api/episodes", { file_name: "u.mp4", size_bytes: 10 })).json()) as any).id;
    expect((await startEdit(up)).status).toBe(409);
    const r = await startEdit(id, { profile: "tight" });
    expect(r.status).toBe(200);
    expect(await getEdit(id)).toMatchObject({ status: "queued", profile: "tight", generation: 1, video: false });
    await E.DB.prepare("UPDATE episodes SET edit_status='processing', edit_claimed_at=? WHERE id=?").bind(new Date().toISOString(), id).run();
    expect((await startEdit(id)).status).toBe(409);
    await E.DB.prepare("UPDATE episodes SET edit_claimed_at=? WHERE id=?").bind(new Date(Date.now() - 4 * 3600_000).toISOString(), id).run();
    expect((await startEdit(id)).status).toBe(200);
    expect((await getEdit(id)).generation).toBe(2);
  });

  it("claims edits last, only for ready episodes, with restored and setup", async () => {
    await drain();
    const setup = { frame: [1920, 1080], hosts: { left: { box: [1, 2, 3, 4] } } };
    const id = await readyEpisode(setup);
    for (const bad of [["c0123abc"], ["c0123abcd1"], ["cZ123abcd"], "x"])
      expect((await jreq("PATCH", `/api/episodes/${id}/edit`, { restored: bad })).status).toBe(400);
    expect((await jreq("PATCH", `/api/episodes/${id}/edit`, { restored: ["cdeadbeef"] })).status).toBe(200);
    await startEdit(id, { profile: "light" });

    // a queued clip render comes first
    const clip = ((await (await call(`/api/episodes/${id}`)).json()) as any).clips[0];
    await call(`/api/clips/${clip.id}/render`, { method: "POST" });
    const first = await claim();
    expect(first.clip?.id).toBe(clip.id);
    const second = await claim();
    expect(second.edit.show).toMatchObject({ id: "default" });
    delete second.edit.show;
    expect(second.edit).toEqual({
      id, title: "My Episode", size_bytes: 100, swap_speakers: 0, profile: "light",
      restored: ["cdeadbeef"], added: [], generation: 1, setup, script: null,
    });
    expect(await claim()).toBeNull();

    // not ready episodes are not claimed
    const id2 = await readyEpisode();
    await startEdit(id2);
    await E.DB.prepare("UPDATE episodes SET status='waiting_setup' WHERE id=?").bind(id2).run();
    expect(await claim()).toBeNull();
    await E.DB.prepare("UPDATE episodes SET status='ready' WHERE id=?").bind(id2).run();
    expect((await claim()).edit.id).toBe(id2);
  });

  it("worker flow: stage, upload, srt, done; then GET shows ready", async () => {
    await drain();
    const id = await readyEpisode();
    await startEdit(id);
    const gen = await runEdit(id);
    const e = await getEdit(id);
    expect(e).toMatchObject({ status: "ready", stage: null, video: true, srt: true, generation: gen, meta: { title: "T" } });
    expect(e.cuts.keep).toBeUndefined();
    expect(e.cuts.cuts[0].id).toBe("c00000001");
    const d = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(d.episode).toMatchObject({ edit_status: "ready", edit_stage: null });
    const list = (await (await call("/api/episodes")).json()) as any;
    expect(list.episodes.find((x: any) => x.id === id).edit_status).toBe("ready");

    const s = await call(`/api/episodes/${id}/edit/srt`);
    expect(s.headers.get("Content-Type")).toBe("text/plain; charset=utf-8");
    expect(await s.text()).toContain("hi");
    const v = await call(`/api/episodes/${id}/edit/video?download=1`);
    expect(v.headers.get("Content-Disposition")).toContain("My-Episode.mp4");
    await v.arrayBuffer();
    const rg = await call(`/api/episodes/${id}/edit/video`, { headers: { Range: "bytes=10-19" } });
    expect(rg.status).toBe(206);
    expect(rg.headers.get("Content-Type")).toBe("video/mp4");
    expect((await rg.arrayBuffer()).byteLength).toBe(10);
  });

  it("keeps the user's meta on the next done, and cleans old generations", async () => {
    await drain();
    const id = await readyEpisode();
    await startEdit(id);
    await runEdit(id);
    expect((await jreq("PATCH", `/api/episodes/${id}/edit`, { meta: { title: "x".repeat(201) } })).status).toBe(400);
    expect((await jreq("PATCH", `/api/episodes/${id}/edit`, { meta: { chapters: [{ at: -1, title: "a" }] } })).status).toBe(400);
    expect((await jreq("PATCH", `/api/episodes/${id}/edit`, { meta: { tags: [1] } })).status).toBe(400);
    const mine = { title: "Mine", summary: "My words", chapters: [{ at: 3, title: "Hello" }], tags: ["a"] };
    expect((await jreq("PATCH", `/api/episodes/${id}/edit`, { meta: mine })).status).toBe(200);
    expect((await getEdit(id)).status).toBe("ready"); // no re-render queued
    await startEdit(id);
    const e1 = await getEdit(id);
    expect(e1).toMatchObject({ status: "queued", meta: mine });
    await runEdit(id, { title: "Auto", summary: "Auto", chapters: [] });
    const e2 = await getEdit(id);
    expect(e2.meta).toEqual(mine);
    expect(e2.generation).toBe(2);
    const l = await E.BUCKET.list({ prefix: `episodes/${id}/edit/` });
    expect(l.objects.every((o) => o.key.startsWith(`episodes/${id}/edit/2/`))).toBe(true);
  });

  it("fail marks the edit failed and upload checks the upload id", async () => {
    await drain();
    const id = await readyEpisode();
    await startEdit(id);
    await claim();
    const r = await call(`/api/worker/episodes/${id}/edit/upload/1?uploadId=bogus`, { method: "PUT", headers: auth, body: "x" });
    expect(r.status).toBe(409);
    expect((await wpost(`/api/worker/episodes/${id}/edit/fail`, { error: "boom" })).status).toBe(200);
    expect(await getEdit(id)).toMatchObject({ status: "failed", error: "boom" });
    // main episode status untouched
    expect(((await (await call(`/api/episodes/${id}`)).json()) as any).episode.status).toBe("ready");
  });

  it("reprocess full leaves edit columns alone", async () => {
    await drain();
    const id = await readyEpisode();
    await startEdit(id);
    await runEdit(id);
    await jpost(`/api/episodes/${id}/reprocess`, { mode: "full" });
    expect(await getEdit(id)).toMatchObject({ status: "ready", video: true });
  });
});
