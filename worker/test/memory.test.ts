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
const wpost = (path: string, body: unknown = {}) => jreq("POST", path, body, auth);
const bytes = (n: number) => new Uint8Array(n).fill(7);
const claim = async () => {
  const r = await call("/api/worker/claim", { method: "POST", headers: auth });
  return r.status === 204 ? null : ((await r.json()) as any);
};
async function drain() {
  while (await claim()) {}
}
async function newShow(body: Record<string, unknown> = { name: "Show" }) {
  const r = await jreq("POST", "/api/shows", body);
  expect(r.status).toBe(201);
  return (await r.json()) as any;
}
async function upload(showId: string) {
  const r = await jreq("POST", "/api/episodes", { file_name: "ep.mp4", size_bytes: 100, show_id: showId });
  expect(r.status).toBe(201);
  const { id } = (await r.json()) as any;
  await call(`/api/episodes/${id}/parts/1`, { method: "PUT", body: bytes(100) });
  await call(`/api/episodes/${id}/complete`, { method: "POST" });
  return id as string;
}
/** An episode in `showId` that has been processed into one clip. */
async function readyEpisode(showId: string) {
  await drain();
  const id = await upload(showId);
  expect((await claim()).episode.id).toBe(id);
  await call(`/api/worker/episodes/${id}/clips/a`, { method: "PUT", headers: auth, body: bytes(50) });
  const r = await wpost(`/api/worker/episodes/${id}/done`, { clips: [{ key: "a", start: 1, end: 30, title: "Clip A", hook: "Hook A", caption: "Cap A" }] });
  expect(r.status).toBe(200);
  const j = (await (await call(`/api/episodes/${id}`)).json()) as any;
  return { id, clip: j.clips[0] as any };
}

describe("glossary", () => {
  it("defaults, upserts case-insensitively, deletes", async () => {
    const s = await newShow();
    expect(s.glossary).toEqual({});
    expect(s.ai).toMatchObject({ audience: "", banned_words: [], title_examples: [], avoid: "" });
    let r = await jreq("POST", `/api/shows/${s.id}/glossary`, { heard: " jo smith ", written: "Jo Smyth" });
    expect(r.status).toBe(200);
    expect(((await r.json()) as any).glossary).toEqual({ "jo smith": "Jo Smyth" });
    r = await jreq("POST", `/api/shows/${s.id}/glossary`, { heard: "JO SMITH", written: "Jo Smythe" });
    expect(((await r.json()) as any).glossary).toEqual({ "JO SMITH": "Jo Smythe" });
    await jreq("POST", `/api/shows/${s.id}/glossary`, { heard: "a b", written: "AB" });
    expect(((await (await call(`/api/shows/${s.id}`)).json()) as any).glossary).toEqual({ "JO SMITH": "Jo Smythe", "a b": "AB" });
    r = await call(`/api/shows/${s.id}/glossary/${encodeURIComponent("jo smith")}`, { method: "DELETE" });
    expect(((await r.json()) as any).glossary).toEqual({ "a b": "AB" });
    expect((await call(`/api/shows/nope/glossary/x`, { method: "DELETE" })).status).toBe(404);
    expect((await jreq("POST", `/api/shows/nope/glossary`, { heard: "a", written: "b" })).status).toBe(404);
  });

  it("PATCH replaces the map; last case-insensitive key wins; POST accepts it", async () => {
    const s = await newShow({ name: "G", glossary: { " x y ": " One ", "X Y": "Two", z: "Z" } });
    expect(s.glossary).toEqual({ "X Y": "Two", z: "Z" });
    const r = await jreq("PATCH", `/api/shows/${s.id}`, { glossary: { q: "Q" } });
    expect(((await r.json()) as any).glossary).toEqual({ q: "Q" });
    const r2 = await jreq("PATCH", `/api/shows/${s.id}`, { name: "G2" });
    expect(((await r2.json()) as any).glossary).toEqual({ q: "Q" });
  });

  it("validation 400s", async () => {
    const s = await newShow();
    const bad = async (m: string, p: string, b: unknown) => expect((await jreq(m, p, b)).status, JSON.stringify(b)).toBe(400);
    const patch = (b: unknown) => bad("PATCH", `/api/shows/${s.id}`, b);
    await patch({ glossary: [] });
    await patch({ glossary: { a: 5 } });
    await patch({ glossary: { "": "x" } });
    await patch({ glossary: { a: "  " } });
    await patch({ glossary: { a: "x".repeat(61) } });
    await patch({ glossary: { ["k".repeat(61)]: "x" } });
    await patch({ glossary: Object.fromEntries(Array.from({ length: 201 }, (_, i) => [`k${i}`, "v"])) });
    await bad("POST", `/api/shows/${s.id}/glossary`, { heard: "a" });
    await bad("POST", `/api/shows/${s.id}/glossary`, { heard: "", written: "b" });
    await patch({ ai: { audience: "x".repeat(501) } });
    await patch({ ai: { avoid: "x".repeat(501) } });
    await patch({ ai: { banned_words: "x" } });
    await patch({ ai: { banned_words: [""] } });
    await patch({ ai: { banned_words: ["x".repeat(41)] } });
    await patch({ ai: { banned_words: Array.from({ length: 31 }, (_, i) => `w${i}`) } });
    await patch({ ai: { title_examples: Array.from({ length: 6 }, (_, i) => `t${i}`) } });
    await patch({ ai: { title_examples: [""] } });
    await patch({ ai: { title_examples: ["x".repeat(101)] } });
  });

  it("ai voice fields are cleaned and merged", async () => {
    const s = await newShow();
    const r = await jreq("PATCH", `/api/shows/${s.id}`, {
      ai: { audience: " Busy parents ", banned_words: [" Foo ", "foo", "bar baz"], title_examples: ["One", " Two "], avoid: "politics" },
    });
    const j = (await r.json()) as any;
    expect(j.ai).toMatchObject({ audience: "Busy parents", banned_words: ["Foo", "bar baz"], title_examples: ["One", "Two"], avoid: "politics" });
    const r2 = await jreq("PATCH", `/api/shows/${s.id}`, { ai: { tone: "dry" } });
    expect(((await r2.json()) as any).ai).toMatchObject({ audience: "Busy parents", tone: "dry" });
  });
});

describe("posted", () => {
  it("round trip: mark, episode GET, show list, undo", async () => {
    const s = await newShow();
    const { id, clip } = await readyEpisode(s.id);
    expect(clip.posted_at).toBeNull();
    expect((await jreq("POST", `/api/clips/${clip.id}/posted`, { posted_at: "nonsense" })).status).toBe(400);
    expect((await jreq("POST", `/api/clips/${clip.id}/posted`, { posted_at: 5 })).status).toBe(400);
    expect((await jreq("POST", `/api/clips/nope/posted`, {})).status).toBe(404);
    let r = await jreq("POST", `/api/clips/${clip.id}/posted`, { posted_at: "2026-12-01T10:00:00Z" });
    expect(r.status).toBe(200);
    const c = (await r.json()) as any;
    expect(c.id).toBe(clip.id);
    expect(c.posted_at).toBe("2026-12-01T10:00:00.000Z");
    expect(Object.keys(c).sort()).toEqual(Object.keys(clip).sort());
    // idempotent
    r = await jreq("POST", `/api/clips/${clip.id}/posted`, { posted_at: "2026-12-02T10:00:00Z" });
    expect(((await r.json()) as any).posted_at).toBe("2026-12-02T10:00:00.000Z");
    const ep = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(ep.clips[0].posted_at).toBe("2026-12-02T10:00:00.000Z");
    const list = (await (await call(`/api/shows/${s.id}/posted`)).json()) as any;
    expect(list.posted).toHaveLength(1);
    expect(list.posted[0]).toMatchObject({ episode_id: id, clip_id: clip.id, title: "Clip A", hook: "Hook A", caption: "Cap A", start: 1, end: 30, posted_at: "2026-12-02T10:00:00.000Z" });
    expect(typeof list.posted[0].id).toBe("string");
    expect((await call(`/api/shows/nope/posted`)).status).toBe(404);
    r = await call(`/api/clips/${clip.id}/posted`, { method: "DELETE" });
    expect(((await r.json()) as any).posted_at).toBeNull();
    expect(((await (await call(`/api/shows/${s.id}/posted`)).json()) as any).posted).toEqual([]);
    expect((await call(`/api/clips/nope/posted`, { method: "DELETE" })).status).toBe(404);
  });

  it("lists newest first and survives clip deletion", async () => {
    const s = await newShow();
    const a = await readyEpisode(s.id);
    await jreq("POST", `/api/clips/${a.clip.id}/posted`, { posted_at: "2026-11-01T00:00:00Z" });
    const b = await readyEpisode(s.id);
    await jreq("POST", `/api/clips/${b.clip.id}/posted`, { posted_at: "2026-11-05T00:00:00Z" });
    let list = ((await (await call(`/api/shows/${s.id}/posted`)).json()) as any).posted;
    expect(list.map((p: any) => p.episode_id)).toEqual([b.id, a.id]);
    await call(`/api/episodes/${a.id}`, { method: "DELETE" });
    list = ((await (await call(`/api/shows/${s.id}/posted`)).json()) as any).posted;
    expect(list.map((p: any) => p.episode_id)).toEqual([b.id, a.id]);
  });

  it("claims carry show.glossary and show.posted (not on the public show)", async () => {
    const s = await newShow();
    await jreq("POST", `/api/shows/${s.id}/glossary`, { heard: "a b", written: "AB" });
    const a = await readyEpisode(s.id);
    await jreq("POST", `/api/clips/${a.clip.id}/posted`, { posted_at: "2026-11-01T00:00:00Z" });
    await drain();
    const id2 = await upload(s.id);
    const c = await claim();
    expect(c.episode.id).toBe(id2);
    expect(c.episode.show.glossary).toEqual({ "a b": "AB" });
    expect(c.episode.show.posted).toEqual([
      { title: "Clip A", hook: "Hook A", episode_id: a.id, start: 1, end: 30, posted_at: "2026-11-01T00:00:00.000Z" },
    ]);
    expect(((await (await call(`/api/shows/${s.id}`)).json()) as any).posted).toBeUndefined();
    expect(((await (await call(`/api/shows`)).json()) as any).shows.some((x: any) => "posted" in x)).toBe(false);
  });
});
