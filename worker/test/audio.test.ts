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
const put = (path: string, body: BodyInit, headers: HeadersInit = {}) => call(path, { method: "PUT", headers, body });
const wpost = (path: string, body: unknown = {}) => jpost(path, body, auth);
const row = (id: string) => E.DB.prepare("SELECT * FROM episodes WHERE id=?").bind(id).first<any>();

const SETUP = {
  frame: [3840, 2160],
  hosts: { left: { box: [0, 0, 0.5, 1], face: [0.1, 0.1, 0.1, 0.2] }, right: { box: [0.5, 0, 0.5, 1], face: [0.7, 0.1, 0.1, 0.2] } },
};
const ASSET = { local_id: "ABC/L0/001", duration: 3721.4, width: 3840, height: 2160, fps: 30 };

async function claimAll() {
  for (let i = 0; i < 20; i++) if ((await call("/api/worker/claim", { method: "POST", headers: auth })).status === 204) return;
}

async function audioEpisode(extra: Record<string, unknown> = {}) {
  const r = await jpost("/api/episodes", { file_name: "ep.m4a", size_bytes: 100, source: "audio", asset: ASSET, ...extra });
  expect(r.status).toBe(201);
  const { id } = (await r.json()) as any;
  await call(`/api/episodes/${id}/parts/1`, { method: "PUT", body: new Uint8Array(100).fill(3) });
  expect((await call(`/api/episodes/${id}/complete`, { method: "POST" })).status).toBe(200);
  return id as string;
}

const BUNDLE = { version: 1, episode: { id: "x", source: "audio" }, clips: [] };
const putBundle = (id: string) => put(`/api/worker/episodes/${id}/bundle`, JSON.stringify(BUNDLE), auth);
const clipBody = { clips: [{ key: "clip01", start: 1, end: 40, title: "T", hook: "H" }] };

/** Audio episode that is ready with one clip and a bundle. */
async function readyAudio() {
  await claimAll();
  const id = await audioEpisode();
  const c = (await (await call("/api/worker/claim", { method: "POST", headers: auth })).json()) as any;
  expect(c.episode.id).toBe(id);
  expect((await putBundle(id)).status).toBe(200);
  expect((await wpost(`/api/worker/episodes/${id}/done`, clipBody)).status).toBe(200);
  return id;
}

describe("audio episodes", () => {
  it("creates with the m4a key, audio/mp4, setup proposed/auto, asset and claim fields", async () => {
    await claimAll();
    const id = await audioEpisode({ setup: SETUP });
    const e = await row(id);
    expect(e).toMatchObject({ source_kind: "audio", status: "queued", setup_status: "proposed", setup_source: "auto" });
    expect(JSON.parse(e.setup_json)).toEqual(SETUP);
    expect(JSON.parse(e.asset_json)).toEqual(ASSET);
    const head = await E.BUCKET.head(`episodes/${id}/source.m4a`);
    expect(head?.size).toBe(100);
    expect(head?.httpMetadata?.contentType).toBe("audio/mp4");
    expect(await E.BUCKET.head(`episodes/${id}/source.mp4`)).toBeNull();

    const src = await call(`/api/worker/episodes/${id}/source`, { headers: auth });
    expect(src.status).toBe(200);
    expect(src.headers.get("Content-Type")).toBe("audio/mp4");

    const d = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(d.episode).toMatchObject({ source_kind: "audio", asset: ASSET });
    expect(d.episode.asset_json).toBeUndefined();
    const list = (await (await call("/api/episodes")).json()) as any;
    expect(list.episodes.find((x: any) => x.id === id).source_kind).toBe("audio");

    const c = (await (await call("/api/worker/claim", { method: "POST", headers: auth })).json()) as any;
    expect(c.episode).toMatchObject({ id, source_kind: "audio", asset: ASSET, setup_status: "proposed" });
    expect(c.episode.setup.frame).toEqual([3840, 2160]);
  });

  it("video episodes default to video", async () => {
    const r = await jpost("/api/episodes", { file_name: "v.mp4", size_bytes: 10 });
    const { id } = (await r.json()) as any;
    expect(await row(id)).toMatchObject({ source_kind: "video", setup_status: "none" });
  });

  it("validates source, size, asset and setup", async () => {
    const base = { file_name: "ep.m4a", size_bytes: 100, source: "audio" };
    expect((await jpost("/api/episodes", { ...base, source: "tiff" })).status).toBe(400);
    expect((await jpost("/api/episodes", { ...base, size_bytes: 2 * 1024 ** 3 })).status).toBe(201);
    expect((await jpost("/api/episodes", { ...base, size_bytes: 2 * 1024 ** 3 + 1 })).status).toBe(400);
    expect((await jpost("/api/episodes", { ...base, source: "video", size_bytes: 2 * 1024 ** 3 + 1 })).status).toBe(201);
    expect((await jpost("/api/episodes", { ...base, asset: { x: "y".repeat(11_000) } })).status).toBe(413);
    expect((await jpost("/api/episodes", { ...base, asset: [1] })).status).toBe(400);
    expect((await jpost("/api/episodes", { ...base, setup: { frame: [1, 2] } })).status).toBe(400);
    expect((await jpost("/api/episodes", { ...base, setup: { ...SETUP, frame: [0, 5] } })).status).toBe(400);
    const bad = { ...SETUP, hosts: { ...SETUP.hosts, left: { box: [0, 0, 1] } } };
    expect((await jpost("/api/episodes", { ...base, setup: bad })).status).toBe(400);
  });

  it("mouth track put and get", async () => {
    const id = await audioEpisode();
    expect((await call(`/api/worker/episodes/${id}/mouth`, { headers: auth })).status).toBe(404);
    const m = { rate: 5, samples: [{ t: 0, left: 0.1, right: 0.2 }] };
    expect((await put(`/api/episodes/${id}/mouth`, JSON.stringify(m))).status).toBe(200);
    const g = await call(`/api/worker/episodes/${id}/mouth`, { headers: auth });
    expect(g.status).toBe(200);
    expect(await g.json()).toEqual(m);
    expect((await put(`/api/episodes/${id}/mouth`, "not json")).status).toBe(400);
    expect((await put(`/api/episodes/${id}/mouth`, JSON.stringify({ rate: "5", samples: [] }))).status).toBe(400);
    expect((await put(`/api/episodes/${id}/mouth`, JSON.stringify({ rate: 5 }))).status).toBe(400);
    expect((await put(`/api/episodes/${id}/mouth`, JSON.stringify({ rate: 5, samples: [], pad: "x".repeat(5_000_001) }))).status).toBe(413);
    expect((await put(`/api/episodes/missing/mouth`, JSON.stringify(m))).status).toBe(404);
    expect((await call(`/api/worker/episodes/${id}/mouth`)).status).toBe(401);
  });

  it("bundle put and get", async () => {
    const id = await audioEpisode();
    expect((await call(`/api/episodes/${id}/bundle`)).status).toBe(404);
    expect((await put(`/api/worker/episodes/${id}/bundle`, JSON.stringify(BUNDLE))).status).toBe(401);
    expect((await put(`/api/worker/episodes/${id}/bundle`, "nope", auth)).status).toBe(400);
    expect((await put(`/api/worker/episodes/${id}/bundle`, JSON.stringify({ clips: [] }), auth)).status).toBe(400);
    expect((await put(`/api/worker/episodes/${id}/bundle`, JSON.stringify([1]), auth)).status).toBe(400);
    expect((await putBundle(id)).status).toBe(200);
    const g = await call(`/api/episodes/${id}/bundle`);
    expect(g.status).toBe(200);
    expect(g.headers.get("Cache-Control")).toBe("private, no-cache");
    expect(await g.json()).toEqual(BUNDLE);
  });

  it("done needs the bundle, not the videos", async () => {
    await claimAll();
    const id = await audioEpisode();
    await call("/api/worker/claim", { method: "POST", headers: auth });
    expect((await wpost(`/api/worker/episodes/${id}/done`, clipBody)).status).toBe(400);
    await putBundle(id);
    expect((await wpost(`/api/worker/episodes/${id}/done`, clipBody)).status).toBe(200);
    expect(await row(id)).toMatchObject({ status: "ready" });
    const d = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(d.clips).toHaveLength(1);
    expect((await E.DB.prepare("SELECT video_key FROM clips WHERE episode_id=?").bind(id).first<any>()).video_key).toBe("");
    const v = await call(`/api/clips/${d.clips[0].id}/video`);
    expect(v.status).toBe(404);
    // a second done (replace) keeps working and does not try to delete ''
    expect((await wpost(`/api/worker/episodes/${id}/done`, { ...clipBody, replace: true })).status).toBe(200);
  });

  it("409 on clip render, full edit and re-render for audio; clips/full still allowed", async () => {
    const id = await readyAudio();
    const clip = ((await (await call(`/api/episodes/${id}`)).json()) as any).clips[0];
    for (const r of [
      await call(`/api/clips/${clip.id}/render`, { method: "POST" }),
      await jpost(`/api/episodes/${id}/edit`, {}),
      await jpost(`/api/episodes/${id}/reprocess`, { mode: "render" }),
    ]) {
      expect(r.status).toBe(409);
      expect(((await r.json()) as any).error).toBeTruthy();
    }
    expect(((await (await call(`/api/clips/${clip.id}/render`, { method: "POST" })).json()) as any).error).toBe("Rendered on iPhone");
    expect((await call(`/api/clips/${clip.id}`, { method: "PATCH", body: JSON.stringify({ hook: "new" }), headers: { "Content-Type": "application/json" } })).status).toBe(200);
    expect((await jpost(`/api/episodes/${id}/reprocess`, { mode: "full" })).status).toBe(200);
    // the phone's setup is kept on a full re-run
    expect((await row(id)).status).toBe("queued");
  });

  it("claim never hands out preview, clip render or edit jobs for audio", async () => {
    const id = await readyAudio();
    const clip = (await E.DB.prepare("SELECT id FROM clips WHERE episode_id=?").bind(id).first<any>()).id;
    await E.DB.prepare("UPDATE clips SET render_status='queued' WHERE id=?").bind(clip).run();
    await E.DB.prepare("UPDATE episodes SET setup_preview_pending=1, edit_status='queued', edit_updated_at=? WHERE id=?").bind(new Date().toISOString(), id).run();
    await claimAll();
    const r = await call("/api/worker/claim", { method: "POST", headers: auth });
    expect(r.status).toBe(204);
    expect((await row(id)).setup_preview_pending).toBe(1);
  });
});
