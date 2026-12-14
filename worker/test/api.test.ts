import { env } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import worker, { type Env } from "../src/index";

const E = env as unknown as Env;
const PS = 5 * 1024 * 1024;
const L = "http://localhost";
const auth = { Authorization: "Bearer test-token" };

const ctx = { waitUntil() {}, passThroughOnException() {} } as unknown as ExecutionContext;
const call = (path: string, init: RequestInit = {}, base = L) =>
  worker.fetch(new Request(base + path, init), E, ctx);
const jpost = (path: string, body: unknown, headers: HeadersInit = {}, method = "POST") =>
  call(path, { method, headers: { "Content-Type": "application/json", ...headers }, body: JSON.stringify(body) });

function bytes(n: number, seed: number): Uint8Array {
  const a = new Uint8Array(n);
  for (let i = 0; i < n; i++) a[i] = (i * 31 + seed) & 255;
  return a;
}
const eq = (a: Uint8Array, b: Uint8Array) => a.length === b.length && a.every((v, i) => v === b[i]);

describe("tifftok API", () => {
  it("runs the whole flow", async () => {
    const size = PS * 2 + 1234;
    const src = bytes(size, 7);

    let r = await jpost("/api/episodes", { file_name: "My Show.mov", size_bytes: size });
    expect(r.status).toBe(201);
    const { id, part_size, part_count } = (await r.json()) as any;
    expect(part_size).toBe(PS);
    expect(part_count).toBe(3);

    // bad part numbers
    r = await call(`/api/episodes/${id}/parts/4`, { method: "PUT", body: bytes(10, 1) });
    expect(r.status).toBe(400);
    r = await call(`/api/episodes/${id}/parts/0`, { method: "PUT", body: bytes(10, 1) });
    expect(r.status).toBe(400);

    // incomplete -> 400
    for (const n of [1, 3]) {
      r = await call(`/api/episodes/${id}/parts/${n}`, { method: "PUT", body: src.slice((n - 1) * PS, n * PS) });
      expect(r.status).toBe(200);
      expect(((await r.json()) as any).etag).toBeTruthy();
    }
    expect(((await (await call(`/api/episodes/${id}/parts`)).json()) as any).parts).toEqual([1, 3]);
    expect((await call(`/api/episodes/${id}/complete`, { method: "POST" })).status).toBe(400);
    r = await call(`/api/episodes/${id}/parts/2`, { method: "PUT", body: src.slice(PS, 2 * PS) });
    expect(r.status).toBe(200);

    r = await call(`/api/episodes/${id}/complete`, { method: "POST" });
    expect(await r.json()).toEqual({ status: "queued" });
    r = await call(`/api/episodes/${id}/complete`, { method: "POST" }); // idempotent
    expect(r.status).toBe(200);
    expect(await r.json()).toEqual({ status: "queued" });
    expect((await call(`/api/episodes/${id}/parts/1`, { method: "PUT", body: bytes(5, 1) })).status).toBe(409);

    let list = (await (await call("/api/episodes")).json()) as any;
    expect(list.episodes[0]).toMatchObject({ id, title: "My Show", status: "queued", clip_count: 0 });

    // worker auth
    expect((await call("/api/worker/claim", { method: "POST" })).status).toBe(401);
    expect((await call("/api/worker/claim", { method: "POST", headers: { Authorization: "Bearer nope" } })).status).toBe(401);

    r = await call("/api/worker/claim", { method: "POST", headers: auth });
    expect(r.status).toBe(200);
    expect(((await r.json()) as any).episode).toMatchObject({ id, size_bytes: size, swap_speakers: 0 });
    expect((await call("/api/worker/claim", { method: "POST", headers: auth })).status).toBe(204);

    // source bytes
    r = await call(`/api/worker/episodes/${id}/source`, { headers: auth });
    expect(r.headers.get("Content-Length")).toBe(String(size));
    expect(eq(new Uint8Array(await r.arrayBuffer()), src)).toBe(true);

    r = await jpost(`/api/worker/episodes/${id}/stage`, { stage: "rendering" }, auth);
    expect(await r.json()).toEqual({ ok: true });

    // done with missing video -> 400
    r = await jpost(`/api/worker/episodes/${id}/done`, { clips: [{ key: "clip01", start: 1, end: 21 }] }, auth);
    expect(r.status).toBe(400);

    const clip = bytes(1000, 99);
    expect((await call(`/api/worker/episodes/${id}/clips/BAD KEY`, { method: "PUT", headers: auth, body: clip })).status).toBe(400);
    r = await call(`/api/worker/episodes/${id}/clips/clip01`, { method: "PUT", headers: auth, body: clip });
    expect(await r.json()).toEqual({ video_key: `episodes/${id}/clips/clip01.mp4` });
    r = await jpost(
      `/api/worker/episodes/${id}/done`,
      { clips: [{ key: "clip01", start: 1, end: 21, title: "T", hook: "H", caption: "C" }] },
      auth,
    );
    expect(await r.json()).toEqual({ ok: true });

    const detail = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(detail.episode.status).toBe("ready");
    expect(detail.clips).toHaveLength(1);
    expect(detail.clips[0]).toMatchObject({ key: "clip01", start_s: 1, end_s: 21, title: "T", hook: "H", caption: "C", decision: null });
    const cid = detail.clips[0].id;

    // ranges
    const get = (range?: string) => call(`/api/clips/${cid}/video`, range ? { headers: { Range: range } } : {});
    r = await get();
    expect(r.status).toBe(200);
    expect(r.headers.get("Accept-Ranges")).toBe("bytes");
    expect(eq(new Uint8Array(await r.arrayBuffer()), clip)).toBe(true);
    r = await get("bytes=10-19");
    expect(r.status).toBe(206);
    expect(r.headers.get("Content-Range")).toBe("bytes 10-19/1000");
    expect(r.headers.get("Content-Length")).toBe("10");
    expect(eq(new Uint8Array(await r.arrayBuffer()), clip.slice(10, 20))).toBe(true);
    r = await get("bytes=990-");
    expect(r.status).toBe(206);
    expect(r.headers.get("Content-Range")).toBe("bytes 990-999/1000");
    r = await get("bytes=-5");
    expect(r.status).toBe(206);
    expect(eq(new Uint8Array(await r.arrayBuffer()), clip.slice(995))).toBe(true);
    r = await get("bytes=2000-");
    expect(r.status).toBe(416);
    expect(r.headers.get("Content-Range")).toBe("bytes */1000");

    // decision
    expect((await jpost(`/api/clips/${cid}/decision`, { decision: "maybe" })).status).toBe(400);
    expect((await jpost(`/api/clips/${cid}/decision`, { decision: "approved" })).status).toBe(200);
    let d = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(d.clips[0].decision).toBe("approved");
    await jpost(`/api/clips/${cid}/decision`, { decision: null });
    d = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(d.clips[0].decision).toBeNull();

    // fail + swap
    r = await jpost(`/api/worker/episodes/${id}/fail`, { error: "x".repeat(3000) }, auth);
    expect(r.status).toBe(200);
    d = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(d.episode.status).toBe("failed");
    expect(d.episode.error).toHaveLength(2000);

    r = await call(`/api/episodes/${id}/swap`, { method: "POST" });
    expect(await r.json()).toEqual({ status: "queued" });
    d = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(d.episode).toMatchObject({ status: "queued", swap_speakers: 1, error: null });

    // claim -> processing -> swap 409
    r = await call("/api/worker/claim", { method: "POST", headers: auth });
    expect(((await r.json()) as any).episode.swap_speakers).toBe(1);
    expect((await call(`/api/episodes/${id}/swap`, { method: "POST" })).status).toBe(409);

    // stale processing is reclaimed
    await E.DB.prepare("UPDATE episodes SET claimed_at=? WHERE id=?")
      .bind(new Date(Date.now() - 3 * 3600_000).toISOString(), id).run();
    r = await call("/api/worker/claim", { method: "POST", headers: auth });
    expect(r.status).toBe(200);
  });

  it("validates episode creation", async () => {
    expect((await jpost("/api/episodes", { file_name: "a.mp4", size_bytes: 0 })).status).toBe(400);
    expect((await jpost("/api/episodes", { file_name: "a.mp4", size_bytes: 6 * 1024 ** 3 + 1 })).status).toBe(400);
    const r = await jpost("/api/episodes", { title: "Custom", file_name: "a.mp4", size_bytes: 100 });
    expect(r.status).toBe(201);
  });

  it("stores clip fields, normalises bad values, orders by score then start", async () => {
    let r = await jpost("/api/episodes", { file_name: "x.mp4", size_bytes: 10 });
    const { id } = (await r.json()) as any;
    for (const k of ["a", "b", "c", "d"]) {
      await call(`/api/worker/episodes/${id}/clips/${k}`, { method: "PUT", headers: auth, body: bytes(20, 1) });
    }
    r = await jpost(
      `/api/worker/episodes/${id}/done`,
      {
        clips: [
          { key: "a", start: 5, end: 30, title: "A", hook: "HA" },
          { key: "b", start: 40, end: 70, title: "B", hook: "HB", caption: "CB", category: "Funny", score: 87.4, layout: "split", reason: "why" },
          { key: "c", start: 80, end: 99, category: "nonsense", score: 500, layout: "diagonal" },
          { key: "d", start: 1, end: 20, score: "40", layout: "wide", category: "story" },
        ],
      },
      auth,
    );
    expect(r.status).toBe(200);
    const clips = ((await (await call(`/api/episodes/${id}`)).json()) as any).clips;
    expect(clips.map((c: any) => c.key)).toEqual(["c", "b", "a", "d"]);
    expect(clips[0]).toMatchObject({ category: "other", score: 100, layout: "active_speaker", reason: "" });
    expect(clips[1]).toMatchObject({ category: "funny", score: 87, layout: "split", reason: "why", caption: "CB" });
    expect(clips[2]).toMatchObject({ category: "other", score: 50, layout: "active_speaker", caption: "HA" });
    expect(clips[3]).toMatchObject({ category: "story", score: 40, layout: "wide" });
    // old payload without fields
    await jpost(`/api/worker/episodes/${id}/done`, { clips: [{ key: "a", start: 1, end: 2 }] }, auth);
    const again = ((await (await call(`/api/episodes/${id}`)).json()) as any).clips;
    expect(again[0]).toMatchObject({ category: "other", score: 50, layout: "active_speaker" });
  });

  it("reels v2: skip and cold_open on PATCH, upload upsert and claim", async () => {
    const r0 = await jpost("/api/episodes", { file_name: "e.mp4", size_bytes: 10 });
    const { id } = (await r0.json()) as any;
    await E.BUCKET.put(`episodes/${id}/source.mp4`, "src"); // as if the upload finished
    await call(`/api/worker/episodes/${id}/clips/a`, { method: "PUT", headers: auth, body: bytes(20, 1) });
    const done = (clips: unknown[]) => jpost(`/api/worker/episodes/${id}/done`, { clips }, auth);
    const get = async () => ((await (await call(`/api/episodes/${id}`)).json()) as any).clips.find((c: any) => c.key === "a");
    const patch = (cid: string, body: unknown) => jpost(`/api/clips/${cid}`, body, {}, "PATCH");
    expect((await done([{ key: "a", start: 100, end: 160 }])).status).toBe(200);
    const a = await get();
    expect(a).toMatchObject({ skip: [], cold_open: null });
    for (const bad of [
      { skip: "x" }, { skip: [[1, 2]] }, { skip: [[110, 110]] }, { skip: [[120, 110]] }, { skip: [[99, 110]] }, { skip: [[110, 161]] },
      { skip: [[110, "a"]] }, { skip: [[110]] }, { skip: [[110, 1e999]] },
      { skip: [[110, 115], [112, 120]] },
      { skip: [[101, 102], [103, 104], [105, 106], [107, 108], [109, 110]] },
      { cold_open: {} }, { cold_open: [] }, { cold_open: { start: 110, end: 120, mode: "x" } },
      { cold_open: { start: 110, end: 110.5, mode: "repeat" } }, { cold_open: { start: 110, end: 126, mode: "repeat" } },
      { cold_open: { start: 90, end: 100, mode: "repeat" } }, { cold_open: { start: 150, end: 161, mode: "move" } },
      { cold_open: { start: "a", end: 120, mode: "move" } },
      { start_s: 130, skip: [[110, 120]] }, // skip must sit inside the clip after this patch
    ]) {
      expect((await patch(a.id, bad)).status, JSON.stringify(bad)).toBe(400);
    }
    let r = await patch(a.id, { skip: [[140, 145], [110, 120]], cold_open: { start: 125, end: 131, mode: "repeat" } });
    expect(r.status).toBe(200);
    expect(await r.json()).toMatchObject({ skip: [[110, 120], [140, 145]], cold_open: { start: 125, end: 131, mode: "repeat" } });
    expect(await get()).toMatchObject({ skip: [[110, 120], [140, 145]], cold_open: { start: 125, end: 131, mode: "repeat" } });
    r = await patch(a.id, { cold_open: null, skip: [] });
    expect(await r.json()).toMatchObject({ skip: [], cold_open: null });
    await patch(a.id, { skip: [[110, 120]], cold_open: { start: 125, end: 131, mode: "move" } });

    // re-render, then the claim carries both
    expect((await call(`/api/clips/${a.id}/render`, { method: "POST" })).status).toBe(200);
    r = await call("/api/worker/claim", { method: "POST", headers: auth });
    expect(((await r.json()) as any).clip).toMatchObject({ skip: [[110, 120]], cold_open: { start: 125, end: 131, mode: "move" } });
    await call(`/api/worker/clips/${a.id}/rendered`, { method: "POST", headers: auth });

    // upload upsert: absent keeps, malformed is ignored, null clears the cold open
    await done([{ key: "a", start: 100, end: 160 }]);
    expect(await get()).toMatchObject({ skip: [[110, 120]], cold_open: { start: 125, end: 131, mode: "move" } });
    await done([{ key: "a", start: 100, end: 160, skip: [[130, 120]], cold_open: { start: 1 } }]);
    expect(await get()).toMatchObject({ skip: [[110, 120]], cold_open: { start: 125, end: 131, mode: "move" } });
    await done([{ key: "a", start: 100, end: 160, skip: [[105, 108]], cold_open: { start: 140, end: 150, mode: "repeat" } }]);
    expect(await get()).toMatchObject({ skip: [[105, 108]], cold_open: { start: 140, end: 150, mode: "repeat" } });
    await done([{ key: "a", start: 100, end: 160, cold_open: null }]);
    expect(await get()).toMatchObject({ skip: [[105, 108]], cold_open: null });
    // a new clip inserted by upload stores them
    await call(`/api/worker/episodes/${id}/clips/b`, { method: "PUT", headers: auth, body: bytes(20, 1) });
    await done([{ key: "a", start: 100, end: 160 }, { key: "b", start: 10, end: 60, skip: [[20, 30]], cold_open: { start: 40, end: 45, mode: "repeat" } }]);
    const b = ((await (await call(`/api/episodes/${id}`)).json()) as any).clips.find((c: any) => c.key === "b");
    expect(b).toMatchObject({ skip: [[20, 30]], cold_open: { start: 40, end: 45, mode: "repeat" } });
  });

  it("clip editor: PATCH, render queue, transcript, rendered/fail, done upsert", async () => {
    let r = await jpost("/api/episodes", { file_name: "e.mp4", size_bytes: 10 });
    const { id } = (await r.json()) as any;
    await E.BUCKET.put(`episodes/${id}/source.mp4`, "src"); // as if the upload finished
    for (const k of ["a", "b"]) await call(`/api/worker/episodes/${id}/clips/${k}`, { method: "PUT", headers: auth, body: bytes(20, 1) });
    const done = (clips: unknown[]) => jpost(`/api/worker/episodes/${id}/done`, { clips }, auth);
    // episode not ready yet: nothing to patch; mark ready via done
    r = await done([{ key: "a", start: 10, end: 40, hook: "H" }, { key: "b", start: 50, end: 80 }]);
    expect(r.status).toBe(200);
    let d = (await (await call(`/api/episodes/${id}`)).json()) as any;
    const a = d.clips.find((c: any) => c.key === "a");
    const b = d.clips.find((c: any) => c.key === "b");
    expect(a).toMatchObject({ subtitle_overrides: {}, render_status: null, render_error: null, version: 1 });

    // transcript
    expect((await call(`/api/episodes/${id}/transcript`)).status).toBe(404);
    const tr = { words: [[0, 1, "hi", null]] };
    r = await call(`/api/worker/episodes/${id}/transcript`, { method: "PUT", headers: { ...auth, "Content-Type": "application/json" }, body: JSON.stringify(tr) });
    expect(await r.json()).toEqual({ ok: true });
    r = await call(`/api/episodes/${id}/transcript`);
    expect(r.headers.get("Content-Type")).toContain("application/json");
    expect(await r.json()).toEqual(tr);
    expect((await call(`/api/worker/episodes/${id}/transcript`, { method: "PUT", body: "{}" })).status).toBe(401);

    // PATCH validation
    const patch = (cid: string, body: unknown) => jpost(`/api/clips/${cid}`, body, {}, "PATCH");
    for (const bad of [
      { start_s: "1" }, { start_s: -1 }, { start_s: 40 }, { end_s: 12 }, { end_s: 131 }, { start_s: 10, end_s: 1e999 },
      { layout: "diag" }, { hook: "x".repeat(121) }, { caption: "x".repeat(2201) },
      { subtitle_overrides: [] }, { subtitle_overrides: { a: "x" } }, { subtitle_overrides: { "1": 5 } },
      { subtitle_overrides: { "1": "x".repeat(61) } },
      { subtitle_overrides: Object.fromEntries(Array.from({ length: 2001 }, (_, i) => [String(i), "x"])) },
    ]) {
      expect((await patch(a.id, bad)).status, JSON.stringify(bad).slice(0, 60)).toBe(400);
    }
    expect((await patch("nope", { layout: "wide" })).status).toBe(404);
    r = await patch(a.id, { start_s: 12.5, end_s: 45, layout: "wide", hook: "New", caption: "Cap", subtitle_overrides: { "3": "yo", "4": "" } });
    expect(r.status).toBe(200);
    expect(await r.json()).toMatchObject({ start_s: 12.5, end_s: 45, layout: "wide", hook: "New", caption: "Cap", subtitle_overrides: { "3": "yo", "4": "" }, version: 1 });
    d = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(d.clips.find((c: any) => c.key === "a").subtitle_overrides).toEqual({ "3": "yo", "4": "" });

    // render queue
    r = await call(`/api/clips/${a.id}/render`, { method: "POST" });
    expect(await r.json()).toEqual({ render_status: "queued" });
    expect((await call(`/api/clips/${a.id}/render`, { method: "POST" })).status).toBe(409);
    expect((await patch(a.id, { layout: "split" })).status).toBe(409);

    // a queued episode (swap) is claimed before the clip, and the clip then isn't claimable
    await call(`/api/episodes/${id}/swap`, { method: "POST" });
    expect((await call(`/api/clips/${b.id}/render`, { method: "POST" })).status).toBe(409);
    r = await call("/api/worker/claim", { method: "POST", headers: auth });
    expect(((await r.json()) as any).episode.id).toBe(id);
    expect((await call("/api/worker/claim", { method: "POST", headers: auth })).status).toBe(204); // episode processing
    await done([{ key: "a", start: 12.5, end: 45, hook: "New", layout: "wide" }, { key: "b", start: 50, end: 80 }]);
    d = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(d.clips.find((c: any) => c.key === "a")).toMatchObject({ id: a.id, version: 2, render_status: null });

    // claim a clip job
    expect((await call(`/api/clips/${a.id}/render`, { method: "POST" })).status).toBe(200);
    r = await call("/api/worker/claim", { method: "POST", headers: auth });
    expect(r.status).toBe(200);
    const cj = ((await r.json()) as any).clip;
    expect(cj.show).toMatchObject({ id: "default", name: "My podcast" });
    expect(cj.episode.show).toEqual(cj.show);
    delete cj.show;
    delete cj.episode.show;
    expect(cj).toEqual({
      id: a.id, episode_id: id, key: "a", start: 12.5, end: 45, layout: "wide", hook: "New",
      subtitle_overrides: { "3": "yo", "4": "" },
      skip: [], cold_open: null,
      episode: { id, title: "e", size_bytes: 10, swap_speakers: 1 },
    });
    expect((await call("/api/worker/claim", { method: "POST", headers: auth })).status).toBe(204);
    // stale rendering is reclaimed
    await E.DB.prepare("UPDATE clips SET render_claimed_at=? WHERE id=?").bind(new Date(Date.now() - 31 * 60_000).toISOString(), a.id).run();
    expect(((await (await call("/api/worker/claim", { method: "POST", headers: auth })).json()) as any).clip.id).toBe(a.id);

    // rendered bumps version
    r = await call(`/api/worker/clips/${a.id}/rendered`, { method: "POST", headers: auth });
    expect(await r.json()).toEqual({ version: 3 });
    d = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(d.clips.find((c: any) => c.key === "a")).toMatchObject({ version: 3, render_status: null, render_error: null });
    // rendered without video -> 400
    await E.DB.prepare("UPDATE clips SET video_key='episodes/x/missing.mp4' WHERE id=?").bind(b.id).run();
    expect((await call(`/api/worker/clips/${b.id}/rendered`, { method: "POST", headers: auth })).status).toBe(400);
    expect((await call(`/api/worker/clips/${a.id}/rendered`, { method: "POST" })).status).toBe(401);

    // fail
    await call(`/api/clips/${a.id}/render`, { method: "POST" });
    r = await jpost(`/api/worker/clips/${a.id}/fail`, { error: "boom" }, auth);
    expect(await r.json()).toEqual({ ok: true });
    d = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(d.clips.find((c: any) => c.key === "a")).toMatchObject({ render_status: "failed", render_error: "boom" });
    expect((await call(`/api/clips/${a.id}/render`, { method: "POST" })).status).toBe(200); // Try again

    // done upsert: keeps id/decision/overrides unless payload carries them; deletes missing; inserts new
    await call(`/api/worker/episodes/${id}/clips/c`, { method: "PUT", headers: auth, body: bytes(20, 1) });
    await jpost(`/api/clips/${a.id}/decision`, { decision: "approved" });
    await E.DB.prepare("UPDATE clips SET video_key=? WHERE id=?").bind(`episodes/${id}/clips/b.mp4`, b.id).run();
    await done([{ key: "a", start: 1, end: 30 }, { key: "c", start: 5, end: 25, subtitle_overrides: { "9": "z" } }]);
    d = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(d.clips.map((c: any) => c.key).sort()).toEqual(["a", "c"]);
    const a2 = d.clips.find((c: any) => c.key === "a");
    expect(a2).toMatchObject({ id: a.id, decision: "approved", start_s: 1, subtitle_overrides: { "3": "yo", "4": "" }, version: 4 });
    expect(d.clips.find((c: any) => c.key === "c")).toMatchObject({ subtitle_overrides: { "9": "z" }, version: 1 });
    await done([{ key: "a", start: 1, end: 30, subtitle_overrides: {} }]);
    d = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(d.clips).toHaveLength(1);
    expect(d.clips[0].subtitle_overrides).toEqual({});
  });

  it("403 on non-local host without Access config, 404 on unknown route", async () => {
    const r = await call("/api/episodes", {}, "https://tifftok.example.com");
    expect(r.status).toBe(403);
    expect(await r.json()).toEqual({ error: "Access is not configured" });
    expect((await call("/api/nope")).status).toBe(404);
    // worker routes skip the Access check
    const w = await call("/api/worker/claim", { method: "POST", headers: auth }, "https://tifftok.example.com");
    expect([200, 204]).toContain(w.status);
  });

  it("403 when Access is configured and no valid token", async () => {
    const r = await worker.fetch(new Request("http://localhost/api/episodes"), {
      ...E,
      ACCESS_TEAM_DOMAIN: "https://t.cloudflareaccess.com",
      ACCESS_AUD: "aud",
    }, ctx);
    expect(r.status).toBe(403);
  });
});

describe("speaker setup", () => {
  const hdr = { ...auth, "Content-Type": "application/json" };
  const SETUP = {
    frame: [3840, 2160],
    hosts: { left: { box: [192, 216, 1536, 1728], seen: 0.9 }, right: { box: [2112, 216, 1536, 1728], seen: 0.9 } },
    voices: { SPEAKER_00: "right", SPEAKER_01: "left" },
    voice_confidence: 0.8,
    status: "proposed",
    source: "auto",
    previews: { active_left: "previews/active_left.jpg", land_wide: "previews/land_wide.jpg" },
    samples: { SPEAKER_00: "previews/voice_SPEAKER_00.m4a" },
  };
  const mk = async (title = "Ep") => {
    const r = await jpost("/api/episodes", { file_name: "e.mp4", size_bytes: 10, title });
    const id = ((await r.json()) as any).id as string;
    await E.BUCKET.put(`episodes/${id}/source.mp4`, "src"); // as if the upload finished
    await E.DB.prepare("UPDATE episodes SET status='processing', claimed_at=? WHERE id=?").bind(new Date().toISOString(), id).run();
    return id;
  };
  const queue = (id: string) => E.DB.prepare("UPDATE episodes SET status='queued', claimed_at=NULL WHERE id=?").bind(id).run();
  const putSetup = (id: string, setup: unknown, status = "proposed", source = "auto") =>
    call(`/api/worker/episodes/${id}/setup`, { method: "PUT", headers: hdr, body: JSON.stringify({ setup, status, source }) });
  const getW = async (id: string) => (await (await call(`/api/worker/episodes/${id}/setup`, { headers: auth })).json()) as any;
  const detail = async (id: string) => (await (await call(`/api/episodes/${id}`)).json()) as any;
  const drain = async () => {
    for (let i = 0; i < 20; i++) if ((await call("/api/worker/claim", { method: "POST", headers: auth })).status === 204) return;
  };

  it("requires the worker token", async () => {
    const id = await mk();
    expect((await call(`/api/worker/episodes/${id}/setup`)).status).toBe(401);
    expect((await call(`/api/worker/episodes/${id}/wait_setup`, { method: "POST" })).status).toBe(401);
    expect((await call(`/api/worker/episodes/${id}/setup/files/a.jpg`, { method: "PUT", body: "x" })).status).toBe(401);
  });

  it("stores setup files and serves them with Range", async () => {
    const id = await mk();
    const jpg = bytes(300, 3);
    expect((await call(`/api/worker/episodes/${id}/setup/files/Bad.jpg`, { method: "PUT", headers: auth, body: jpg })).status).toBe(400);
    expect((await call(`/api/worker/episodes/${id}/setup/files/a.png`, { method: "PUT", headers: auth, body: jpg })).status).toBe(400);
    expect((await call(`/api/worker/episodes/${id}/setup/files/a.jpg`, { method: "PUT", headers: auth })).status).toBe(400);
    expect((await call(`/api/worker/episodes/nope/setup/files/a.jpg`, { method: "PUT", headers: auth, body: jpg })).status).toBe(404);
    expect((await call(`/api/worker/episodes/${id}/setup/files/active_left.jpg`, { method: "PUT", headers: auth, body: jpg })).status).toBe(200);
    expect((await call(`/api/worker/episodes/${id}/setup/files/voice_speaker_00.m4a`, { method: "PUT", headers: auth, body: bytes(100, 4) })).status).toBe(200);

    const s = (await (await call(`/api/episodes/${id}/setup`)).json()) as any;
    expect(s.files).toEqual({
      "active_left.jpg": `/api/episodes/${id}/setup/files/active_left.jpg`,
      "voice_speaker_00.m4a": `/api/episodes/${id}/setup/files/voice_speaker_00.m4a`,
    });
    let r = await call(s.files["active_left.jpg"]);
    expect(r.headers.get("Content-Type")).toBe("image/jpeg");
    expect(eq(new Uint8Array(await r.arrayBuffer()), jpg)).toBe(true);
    r = await call(s.files["voice_speaker_00.m4a"], { headers: { Range: "bytes=10-19" } });
    expect(r.status).toBe(206);
    expect(r.headers.get("Content-Type")).toBe("audio/mp4");
    expect(r.headers.get("Content-Range")).toBe("bytes 10-19/100");
    expect(eq(new Uint8Array(await r.arrayBuffer()), bytes(100, 4).slice(10, 20))).toBe(true);
    expect((await call(s.files["voice_speaker_00.m4a"], { headers: { Range: "bytes=500-" } })).status).toBe(416);
    expect((await call(`/api/episodes/${id}/setup/files/missing.jpg`)).status).toBe(404);
    expect((await call(`/api/episodes/${id}/setup/files/..%2Fsource.mp4`)).status).toBe(404);
  });

  it("PUT setup validates, stores, and GET returns it", async () => {
    const id = await mk();
    let s = await getW(id);
    expect(s).toMatchObject({ status: "none", source: null, setup: null, swap_speakers: 0 });
    expect((await putSetup(id, SETUP, "bogus")).status).toBe(400);
    expect((await putSetup(id, SETUP, "proposed", "user")).status).toBe(400);
    expect((await putSetup(id, [], "proposed")).status).toBe(400);
    expect((await putSetup("nope", SETUP)).status).toBe(404);
    expect((await putSetup(id, SETUP)).status).toBe(200);
    s = await getW(id);
    expect(s).toMatchObject({ status: "proposed", source: "auto", setup: SETUP });
    expect((await detail(id)).episode).toMatchObject({ setup_status: "proposed" });
    expect((await detail(id)).episode.setup_json).toBeUndefined();
    const list = (await (await call("/api/episodes")).json()) as any;
    expect(list.episodes.find((e: any) => e.id === id).setup_status).toBe("proposed");
    const u = (await (await call(`/api/episodes/${id}/setup`)).json()) as any;
    expect(u).toMatchObject({ status: "proposed", source: "auto", swap_speakers: 0, setup: SETUP });
  });

  it("pushes when the status becomes proposed or needs_review, not on repeats", async () => {
    const id = await mk("Big Show");
    const sent: any[] = [];
    const ctx2 = { waitUntil(p: Promise<unknown>) { sent.push(p); }, passThroughOnException() {} } as unknown as ExecutionContext;
    const E2 = { ...E, VAPID_PUBLIC_KEY: undefined } as Env;
    const put = (status: string) =>
      worker.fetch(new Request(L + `/api/worker/episodes/${id}/setup`, { method: "PUT", headers: hdr, body: JSON.stringify({ setup: SETUP, status, source: "auto" }) }), E2, ctx2);
    await put("proposed");
    expect(sent.length).toBe(1);
    await put("proposed");
    expect(sent.length).toBe(1);
    await put("needs_review");
    expect(sent.length).toBe(2);
    await put("confirmed");
    expect(sent.length).toBe(2);
    const { msgSetup } = await import("../src/notify");
    expect(msgSetup(id, "Big Show")).toMatchObject({ title: "Check the framing for Big Show", url: `/#/e/${id}/setup` });
  });

  it("merge rules: confirmed is never lowered, the user's hosts are kept", async () => {
    const id = await mk();
    await putSetup(id, SETUP, "proposed");
    expect((await jpost(`/api/episodes/${id}/setup`, { action: "confirm" })).status).toBe(200);
    expect(await getW(id)).toMatchObject({ status: "confirmed", source: "user" });
    await putSetup(id, { ...SETUP, voices: { SPEAKER_00: "left" } }, "proposed");
    let s = await getW(id);
    expect(s.status).toBe("confirmed");
    expect(s.setup.voices).toEqual({ SPEAKER_00: "left" });
    await putSetup(id, SETUP, "needs_review");
    expect((await getW(id)).status).toBe("needs_review");

    // adjust, then the server's re-render PUT carries old boxes: the user's win
    const id2 = await mk();
    await putSetup(id2, SETUP, "proposed");
    await jpost(`/api/episodes/${id2}/setup`, { action: "adjust", hosts: { left: [0.1, 0.1, 0.3, 0.8] } });
    await putSetup(id2, { ...SETUP, previews: { active_left: "new" } }, "proposed", "auto");
    s = await getW(id2);
    expect(s).toMatchObject({ status: "proposed", source: "user" });
    expect(s.setup.hosts.left.box).toEqual([384, 216, 1152, 1728]);
    expect(s.setup.hosts.right.box).toEqual(SETUP.hosts.right.box);
    expect(s.setup.previews).toEqual({ active_left: "new" });
  });

  it("user setup: confirm, validation, waiting_setup re-queue", async () => {
    const id = await mk();
    expect((await jpost(`/api/episodes/${id}/setup`, { action: "confirm" })).status).toBe(409); // none yet
    expect((await jpost(`/api/episodes/${id}/setup`, { action: "nope" })).status).toBe(400);
    expect((await jpost(`/api/episodes/nope/setup`, { action: "confirm" })).status).toBe(404);
    await queue(id);
    await drain();
    await putSetup(id, SETUP, "proposed");
    expect((await call(`/api/worker/episodes/${id}/wait_setup`, { method: "POST", headers: auth })).status).toBe(200);
    let ep = (await detail(id)).episode;
    expect(ep).toMatchObject({ status: "waiting_setup", stage: "waiting_setup", claimed_at: null });
    // not claimed as an episode
    expect((await call("/api/worker/claim", { method: "POST", headers: auth })).status).toBe(204);
    const r = await jpost(`/api/episodes/${id}/setup`, { action: "confirm" });
    expect(await r.json()).toMatchObject({ setup_status: "confirmed", status: "queued" });
    ep = (await detail(id)).episode;
    expect(ep).toMatchObject({ status: "queued", stage: null, setup_status: "confirmed" });
    expect(await getW(id)).toMatchObject({ source: "user" });
    // confirming again keeps the source (here user) and status
    expect((await jpost(`/api/episodes/${id}/setup`, { action: "confirm" })).status).toBe(200);
    {
      const c = (await (await call("/api/worker/claim", { method: "POST", headers: auth })).json()) as any;
      expect(c.episode.id).toBe(id);
      // an auto-confirmed episode keeps its source
      const id3 = await mk();
      await putSetup(id3, SETUP, "confirmed", "previous");
      await jpost(`/api/episodes/${id3}/setup`, { action: "confirm" });
      expect(await getW(id3)).toMatchObject({ status: "confirmed", source: "previous" });
    }
  });

  it("wait_setup does not park an already confirmed episode", async () => {
    const id = await mk();
    await queue(id);
    await putSetup(id, SETUP, "confirmed", "previous");
    const r = await call(`/api/worker/episodes/${id}/wait_setup`, { method: "POST", headers: auth });
    expect(await r.json()).toEqual({ ok: true, status: "queued" });
  });

  it("swap: flips the mapping, re-queues ready, leaves waiting/processing alone; old route still works", async () => {
    const id = await mk();
    await putSetup(id, SETUP, "proposed");
    await call(`/api/worker/episodes/${id}/clips/a`, { method: "PUT", headers: auth, body: bytes(20, 1) });
    await jpost(`/api/worker/episodes/${id}/done`, { clips: [{ key: "a", start: 1, end: 21 }] }, auth);
    let r = await jpost(`/api/episodes/${id}/setup`, { action: "swap" });
    expect(await r.json()).toMatchObject({ swap_speakers: 1, status: "queued" });
    expect((await getW(id)).swap_speakers).toBe(1);
    expect((await detail(id)).episode.status).toBe("queued");
    // waiting_setup: only the flag changes
    await drain();
    await call(`/api/worker/episodes/${id}/wait_setup`, { method: "POST", headers: auth });
    r = await jpost(`/api/episodes/${id}/setup`, { action: "swap" });
    expect(await r.json()).toMatchObject({ swap_speakers: 0, status: "waiting_setup" });
    r = await call(`/api/episodes/${id}/swap`, { method: "POST" });
    expect(r.status).toBe(200);
    expect(await r.json()).toEqual({ status: "waiting_setup" });
    expect((await getW(id)).swap_speakers).toBe(1);
    expect((await call(`/api/episodes/${id}/swap`, { method: "POST" })).status).toBe(200);
    // processing: flag flips, status stays
    const id2 = await mk();
    await queue(id2);
    await drain();
    r = await jpost(`/api/episodes/${id2}/setup`, { action: "swap" });
    expect(await r.json()).toMatchObject({ swap_speakers: 1, status: "processing" });
  });

  it("adjust: validates fractions, converts to pixels, queues a preview job", async () => {
    const id = await mk();
    const adj = (hosts: unknown) => jpost(`/api/episodes/${id}/setup`, { action: "adjust", hosts });
    expect((await adj({ left: [0.1, 0.1, 0.3, 0.8] })).status).toBe(409); // no setup yet
    await putSetup(id, SETUP, "proposed");
    for (const bad of [undefined, [], { up: [0, 0, 1, 1] }, { left: [0, 0, 1] }, { left: [0, 0, 1.2, 1] }, { left: [0.9, 0, 0.3, 1] },
      { left: [0, 0, 0, 1] }, { left: [-0.1, 0, 0.5, 0.5] }, { left: ["a", 0, 0.5, 0.5] }, { left: [0, 0, null, 0.5] }]) {
      expect((await adj(bad)).status, JSON.stringify(bad)).toBe(400);
    }
    const r = await adj({ left: [0.1, 0.1, 0.25, 0.75], right: [0.6, 0.1, 0.3, 0.8] });
    expect(r.status).toBe(200);
    const s = await getW(id);
    expect(s).toMatchObject({ status: "proposed", source: "user" });
    expect(s.setup.hosts.left.box).toEqual([384, 216, 960, 1620]);
    expect(s.setup.hosts.left.seen).toBe(0.9);
    expect(s.setup.hosts.right.box).toEqual([2304, 216, 1152, 1728]);

    // claimed first, once, with the new setup
    const c = (await (await call("/api/worker/claim", { method: "POST", headers: auth })).json()) as any;
    expect(c.setup_preview).toMatchObject({ id, title: "Ep", size_bytes: 10, swap_speakers: 0 });
    expect(c.setup_preview.setup.hosts.left.box).toEqual([384, 216, 960, 1620]);
    const c2 = await call("/api/worker/claim", { method: "POST", headers: auth });
    expect(c2.status === 204 || !((await c2.json()) as any).setup_preview).toBe(true);
  });

  it("claim: setup_preview wins over queued episodes; episode reply carries setup and last_setup", async () => {
    await drain();
    const old = await mk("Old");
    await putSetup(old, SETUP, "confirmed", "previous");
    await queue(old);
    const a = await mk("A");
    await queue(a);
    const b = await mk("B");
    await putSetup(b, SETUP, "proposed");
    await jpost(`/api/episodes/${b}/setup`, { action: "adjust", hosts: { left: [0, 0, 0.5, 0.5] } });
    let c = (await (await call("/api/worker/claim", { method: "POST", headers: auth })).json()) as any;
    expect(c.setup_preview.id).toBe(b);
    c = (await (await call("/api/worker/claim", { method: "POST", headers: auth })).json()) as any;
    expect(c.episode.id).toBe(old);
    expect(c.episode).toMatchObject({ setup_status: "confirmed", setup: SETUP });
    c = (await (await call("/api/worker/claim", { method: "POST", headers: auth })).json()) as any;
    expect(c.episode).toMatchObject({ id: a, setup_status: "none", setup: null, last_setup: SETUP });
    expect((await call("/api/worker/claim", { method: "POST", headers: auth })).status).toBe(204);
  });
});
