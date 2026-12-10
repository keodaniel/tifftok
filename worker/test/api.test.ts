import { env } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import worker, { type Env } from "../src/index";

const E = env as unknown as Env;
const PS = 5 * 1024 * 1024;
const L = "http://localhost";
const auth = { Authorization: "Bearer test-token" };

const call = (path: string, init: RequestInit = {}, base = L) =>
  worker.fetch(new Request(base + path, init), E);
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
    });
    expect(r.status).toBe(403);
  });
});
