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
const bytes = (n: number) => new Uint8Array(n).fill(7);

async function drain() {
  for (let i = 0; i < 30; i++) if ((await call("/api/worker/claim", { method: "POST", headers: auth })).status === 204) return;
}
async function newShow(body: Record<string, unknown> = { name: "Show" }) {
  const r = await jreq("POST", "/api/shows", body);
  expect(r.status).toBe(201);
  return (await r.json()) as any;
}
async function mkEpisode(extra: Record<string, unknown> = {}) {
  const r = await jreq("POST", "/api/episodes", { file_name: "ep.mp4", size_bytes: 100, ...extra });
  expect(r.status).toBe(201);
  const { id } = (await r.json()) as any;
  return id as string;
}
async function queue(id: string) {
  await call(`/api/episodes/${id}/parts/1`, { method: "PUT", body: bytes(100) });
  await call(`/api/episodes/${id}/complete`, { method: "POST" });
}

describe("shows", () => {
  it("the migration creates the default show", async () => {
    const r = await call("/api/shows");
    const j = (await r.json()) as any;
    expect(j.default_id).toBe("default");
    const d = j.shows.find((s: any) => s.id === "default");
    expect(d.name).toBe("My podcast");
    expect(d.hosts.map((h: any) => h.seat)).toEqual(["left", "right"]);
    expect(d.brand).toMatchObject({ caption_font: "Anton", caption_highlight: "FFD60A", hook_box: "1C1C1E", hook_title: true });
    expect(d.clips).toEqual({ count: 5, min_len: 20, max_len: 60, layout: "active_speaker" });
    expect(d.ai.categories).toEqual(["advice", "opinion", "story", "funny", "other"]);
  });

  it("creates with defaults filled, reads, deletes", async () => {
    const s = await newShow({ name: "  Night Talk " });
    expect(s.name).toBe("Night Talk");
    expect(s.id).not.toBe("default");
    expect(s.hosts).toEqual([{ name: "Host 1", seat: "left" }, { name: "Host 2", seat: "right" }]);
    expect(s.clips.count).toBe(5);
    expect(await (await call(`/api/shows/${s.id}`)).json()).toEqual(s);
    expect((await call("/api/shows/nope")).status).toBe(404);
    expect((await call(`/api/shows/${s.id}`, { method: "DELETE" })).status).toBe(200);
    expect((await call(`/api/shows/${s.id}`)).status).toBe(404);
  });

  it("validates input with 400s", async () => {
    const bad = async (m: string, p: string, b: unknown) => expect((await jreq(m, p, b)).status, JSON.stringify(b)).toBe(400);
    await bad("POST", "/api/shows", {});
    await bad("POST", "/api/shows", { name: "" });
    await bad("POST", "/api/shows", { name: "x".repeat(81) });
    await bad("POST", "/api/shows", { name: "A", hosts: [] });
    await bad("POST", "/api/shows", { name: "A", hosts: Array.from({ length: 7 }, (_, i) => ({ name: "h" + i, seat: null })) });
    await bad("POST", "/api/shows", { name: "A", hosts: [{ name: "a", seat: "left" }, { name: "b", seat: "left" }] });
    await bad("POST", "/api/shows", { name: "A", hosts: [{ name: "a", seat: "middle" }] });
    await bad("POST", "/api/shows", { name: "A", hosts: [{ name: "x".repeat(41), seat: null }] });
    await bad("POST", "/api/shows", { name: "A", brand: { caption_color: "#FFF" } });
    await bad("POST", "/api/shows", { name: "A", brand: { caption_color: "GG0000" } });
    await bad("POST", "/api/shows", { name: "A", brand: { end_text: "x".repeat(81) } });
    await bad("POST", "/api/shows", { name: "A", brand: { hook_title: "yes" } });
    await bad("POST", "/api/shows", { name: "A", brand: { nope: 1 } });
    await bad("POST", "/api/shows", { name: "A", ai: { about: "x".repeat(501) } });
    await bad("POST", "/api/shows", { name: "A", ai: { categories: [] } });
    await bad("POST", "/api/shows", { name: "A", ai: { categories: ["Upper", "b"] } });
    await bad("POST", "/api/shows", { name: "A", ai: { categories: ["a", "b", "c", "d", "e", "f", "g", "h"] } });
    await bad("POST", "/api/shows", { name: "A", ai: { hashtags: Array.from({ length: 11 }, (_, i) => "t" + i) } });
    await bad("POST", "/api/shows", { name: "A", clips: { count: 0 } });
    await bad("POST", "/api/shows", { name: "A", clips: { count: 16 } });
    await bad("POST", "/api/shows", { name: "A", clips: { min_len: 9 } });
    await bad("POST", "/api/shows", { name: "A", clips: { max_len: 121 } });
    await bad("POST", "/api/shows", { name: "A", clips: { min_len: 60, max_len: 60 } });
    await bad("POST", "/api/shows", { name: "A", clips: { layout: "grid" } });
    const r = await jreq("POST", "/api/shows", { name: "A", clips: { count: 99 } });
    expect(((await r.json()) as any).error).toMatch(/Clip count/);
  });

  it("PATCH merges brand/ai/clips key by key and replaces hosts", async () => {
    const s = await newShow({ name: "M", brand: { caption_color: "ff0000" }, ai: { about: "a show", hashtags: ["#One"] } });
    expect(s.brand.caption_color).toBe("FF0000");
    expect(s.ai.hashtags).toEqual(["One"]);
    const r = await jreq("PATCH", `/api/shows/${s.id}`, {
      brand: { hook_box: "000000" }, ai: { tone: "dry", categories: ["tips", "funny"] }, clips: { count: 3 },
      hosts: [{ name: "Sam", seat: "right" }, { name: "Guest", seat: null }],
    });
    const p = (await r.json()) as any;
    expect(p.brand).toMatchObject({ caption_color: "FF0000", hook_box: "000000", caption_font: "Anton" });
    expect(p.ai).toMatchObject({ about: "a show", tone: "dry", hashtags: ["One"], categories: ["tips", "funny", "other"] });
    expect(p.clips).toEqual({ count: 3, min_len: 20, max_len: 60, layout: "active_speaker" });
    expect(p.hosts).toEqual([{ name: "Sam", seat: "right" }, { name: "Guest", seat: null }]);
    expect(p.name).toBe("M");
    // cross-field check against the merged clips
    expect((await jreq("PATCH", `/api/shows/${s.id}`, { clips: { max_len: 20 } })).status).toBe(400);
    expect((await jreq("PATCH", `/api/shows/${s.id}`, { clips: { min_len: 70 } })).status).toBe(400);
    expect((await jreq("PATCH", `/api/shows/${s.id}`, { clips: { min_len: 30, max_len: 90 } })).status).toBe(200);
    expect((await jreq("PATCH", "/api/shows/nope", { name: "x" })).status).toBe(404);
  });

  it("delete: 409 for the last show and for shows with episodes", async () => {
    const s = await newShow();
    const id = await mkEpisode({ show_id: s.id });
    const r = await call(`/api/shows/${s.id}`, { method: "DELETE" });
    expect(r.status).toBe(409);
    expect(((await r.json()) as any).error).toMatch(/episodes/);
    await call(`/api/episodes/${id}`, { method: "DELETE" });
    expect((await call(`/api/shows/${s.id}`, { method: "DELETE" })).status).toBe(200);
    // only the last show left: cannot be deleted
    const all = ((await (await call("/api/shows")).json()) as any).shows as any[];
    for (const x of all.slice(1)) {
      const u = await E.DB.prepare("SELECT COUNT(*) AS n FROM episodes WHERE show_id=?").bind(x.id).first<{ n: number }>();
      if (!u!.n) await call(`/api/shows/${x.id}`, { method: "DELETE" });
    }
    const left = ((await (await call("/api/shows")).json()) as any).shows as any[];
    if (left.length === 1) expect((await call(`/api/shows/${left[0].id}`, { method: "DELETE" })).status).toBe(409);
  });

  it("default show: switch, validate, and reassign when it is deleted", async () => {
    const s = await newShow({ name: "Other" });
    expect((await jreq("PUT", "/api/settings/default_show", { id: "nope" })).status).toBe(400);
    expect((await jreq("PUT", "/api/settings/default_show", {})).status).toBe(400);
    expect((await jreq("PUT", "/api/settings/default_show", { id: s.id })).status).toBe(200);
    expect(((await (await call("/api/shows")).json()) as any).default_id).toBe(s.id);
    const id = await mkEpisode();
    expect(((await (await call(`/api/episodes/${id}`)).json()) as any).episode.show_id).toBe(s.id);
    await call(`/api/episodes/${id}`, { method: "DELETE" });
    expect((await call(`/api/shows/${s.id}`, { method: "DELETE" })).status).toBe(200);
    expect(((await (await call("/api/shows")).json()) as any).default_id).toBe("default");
  });

  it("settings stay a view of the default show's left/right hosts", async () => {
    const s = await newShow({ name: "Pair", hosts: [{ name: "Ann", seat: "left" }, { name: "Ben", seat: "right" }, { name: "Cy", seat: null }] });
    await jreq("PUT", "/api/settings/default_show", { id: s.id });
    expect(await (await call("/api/settings")).json()).toEqual({ hosts: { left: "Ann", right: "Ben" } });
    const r = await jreq("PUT", "/api/settings", { hosts: { left: "Zed", right: "Yan" } });
    expect(await r.json()).toEqual({ hosts: { left: "Zed", right: "Yan" } });
    const after = (await (await call(`/api/shows/${s.id}`)).json()) as any;
    expect(after.hosts).toEqual([{ name: "Zed", seat: "left" }, { name: "Yan", seat: "right" }, { name: "Cy", seat: null }]);
    await jreq("PUT", "/api/settings/default_show", { id: "default" });
    await call(`/api/shows/${s.id}`, { method: "DELETE" });
  });

  it("episodes take show_id on create and patch; list and detail return it", async () => {
    const s = await newShow({ name: "Ep show" });
    expect((await jreq("POST", "/api/episodes", { file_name: "a.mp4", size_bytes: 10, show_id: "nope" })).status).toBe(400);
    const id = await mkEpisode({ show_id: s.id });
    expect(((await (await call(`/api/episodes/${id}`)).json()) as any).episode.show_id).toBe(s.id);
    const list = ((await (await call("/api/episodes")).json()) as any).episodes as any[];
    expect(list.find((e) => e.id === id).show_id).toBe(s.id);
    expect((await jreq("PATCH", `/api/episodes/${id}`, { show_id: "nope" })).status).toBe(400);
    expect((await jreq("PATCH", `/api/episodes/${id}`, { show_id: "default" })).status).toBe(200);
    let d = ((await (await call(`/api/episodes/${id}`)).json()) as any).episode;
    expect(d.show_id).toBe("default");
    expect(d.title).toBe("ep");
    // show_id alone leaves the title; title alone leaves the show
    await jreq("PATCH", `/api/episodes/${id}`, { title: "Renamed" });
    d = ((await (await call(`/api/episodes/${id}`)).json()) as any).episode;
    expect(d).toMatchObject({ title: "Renamed", show_id: "default" });
    await call(`/api/episodes/${id}`, { method: "DELETE" });
    await call(`/api/shows/${s.id}`, { method: "DELETE" });
  });
});

describe("claim payloads carry the show", () => {
  it("episode, setup_preview, clip and edit jobs", async () => {
    await drain();
    const s = await newShow({ name: "Claimed", brand: { caption_color: "00FF00" } });
    const id = await mkEpisode({ show_id: s.id });
    await queue(id);
    let j = (await (await call("/api/worker/claim", { method: "POST", headers: auth })).json()) as any;
    expect(j.episode.id).toBe(id);
    expect(j.episode.show).toMatchObject({ id: s.id, name: "Claimed", brand: { caption_color: "00FF00" } });
    expect(j.episode.show_id).toBeUndefined();

    await call(`/api/worker/episodes/${id}/clips/a`, { method: "PUT", headers: auth, body: bytes(20) });
    const up = await jreq("POST", `/api/worker/episodes/${id}/done`, { clips: [{ key: "a", start: 1, end: 30, title: "A" }] }, auth);
    expect(up.status).toBe(200);

    // setup preview
    await E.DB.prepare("UPDATE episodes SET setup_preview_pending=1 WHERE id=?").bind(id).run();
    j = (await (await call("/api/worker/claim", { method: "POST", headers: auth })).json()) as any;
    expect(j.setup_preview.show.id).toBe(s.id);

    // clip render
    await E.DB.prepare("UPDATE clips SET render_status='queued' WHERE episode_id=?").bind(id).run();
    j = (await (await call("/api/worker/claim", { method: "POST", headers: auth })).json()) as any;
    expect(j.clip.show.id).toBe(s.id);
    expect(j.clip.episode.show.id).toBe(s.id);

    // edit job
    await E.DB.prepare("UPDATE clips SET render_status=NULL WHERE episode_id=?").bind(id).run();
    await E.DB.prepare("UPDATE episodes SET edit_status='queued', edit_updated_at=? WHERE id=?").bind(new Date().toISOString(), id).run();
    j = (await (await call("/api/worker/claim", { method: "POST", headers: auth })).json()) as any;
    expect(j.edit.id).toBe(id);
    expect(j.edit.show.name).toBe("Claimed");
    await E.DB.prepare("DELETE FROM clips WHERE episode_id=?").bind(id).run();
    await E.DB.prepare("DELETE FROM episodes WHERE id=?").bind(id).run();
  });
});

describe("old setup statuses", () => {
  it("maps needs_tiff from an old worker to needs_review", async () => {
    const id = await mkEpisode();
    const put = (status: string) =>
      jreq("PUT", `/api/worker/episodes/${id}/setup`, { setup: { frame: [1, 1] }, status, source: "auto" }, auth);
    expect((await (await put("needs_tiff")).json()) as any).toMatchObject({ status: "needs_review" });
    const g = (await (await call(`/api/worker/episodes/${id}/setup`, { headers: auth })).json()) as any;
    expect(g.status).toBe("needs_review");
    expect((await put("bogus")).status).toBe(400);
  });
});
