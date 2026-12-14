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

/** A claimed (processing) episode of the given kind. */
async function claimed(kind: "video" | "audio" = "video") {
  await drain();
  const { id } = (await (await jpost("/api/episodes", { file_name: "ep.mp4", size_bytes: 100 })).json()) as any;
  await call(`/api/episodes/${id}/parts/1`, { method: "PUT", body: bytes(100, 1) });
  await call(`/api/episodes/${id}/complete`, { method: "POST" });
  expect((await claim()).episode.id).toBe(id);
  return id as string;
}
async function ready(kind: "video" | "audio" = "video") {
  const id = await claimed(kind);
  await call(`/api/worker/episodes/${id}/clips/a`, { method: "PUT", headers: auth, body: bytes(50, 3) });
  expect((await wpost(`/api/worker/episodes/${id}/done`, { clips: [{ key: "a", start: 1, end: 30, title: "A" }] })).status).toBe(200);
  // Flipped after the fact: the clips route only looks at source_kind.
  if (kind === "audio") await E.DB.prepare("UPDATE episodes SET source_kind='audio' WHERE id=?").bind(id).run();
  return id as string;
}
const getEdit = async (id: string) => (await (await call(`/api/episodes/${id}/edit`)).json()) as any;
const patchEdit = (id: string, b: unknown) => jreq("PATCH", `/api/episodes/${id}/edit`, b);

describe("manual cuts (edit.added)", () => {
  it("defaults to [] and round-trips sorted by start", async () => {
    const id = await ready();
    expect((await getEdit(id)).added).toEqual([]);
    const added = [
      { id: "mbbbb", start: 50, end: 60 },
      { id: "maaaa", start: 10, end: 12.5 },
    ];
    const r = await patchEdit(id, { added });
    expect(r.status).toBe(200);
    const j = (await r.json()) as any;
    expect(j.added.map((c: any) => c.id)).toEqual(["maaaa", "mbbbb"]);
    expect(j.restored).toEqual([]);
    expect((await getEdit(id)).added).toEqual(j.added);
    // Other fields leave added alone; an empty list clears it.
    await patchEdit(id, { restored: ["c1"] });
    expect((await getEdit(id)).added).toHaveLength(2);
    expect(((await (await patchEdit(id, { added: [] })).json()) as any).added).toEqual([]);
  });

  it("rejects invalid cuts", async () => {
    const id = await ready();
    const ok = { id: "mabcd", start: 1, end: 2 };
    const bad: unknown[] = [
      "x",
      [{ ...ok, id: "abcde" }],
      [{ ...ok, id: "mab" }],
      [{ ...ok, id: "mABCD" }],
      [{ ...ok, start: -1 }],
      [{ ...ok, start: 2, end: 2 }],
      [{ ...ok, end: "3" }],
      [{ ...ok, end: 1 + 1801 }],
      [ok, { ...ok, start: 5, end: 6 }],
      Array.from({ length: 501 }, (_, i) => ({ id: `m${String(i).padStart(5, "0")}`, start: i, end: i + 1 })),
    ];
    for (const added of bad) {
      const r = await patchEdit(id, { added });
      expect(r.status, JSON.stringify(added).slice(0, 80)).toBe(400);
      expect(((await r.json()) as any).error).toMatch(/added/);
    }
    expect((await patchEdit(id, { added: [{ id: "mabcd", start: 0, end: 1800 }] })).status).toBe(200);
  });

  it("reaches the OptiPlex edit job", async () => {
    const id = await ready();
    await patchEdit(id, { added: [{ id: "mabcd", start: 3, end: 4 }] });
    expect((await jpost(`/api/episodes/${id}/edit`, {})).status).toBeLessThan(300);
    const c = await claim();
    expect(c.edit.id).toBe(id);
    expect(c.edit.added).toEqual([{ id: "mabcd", start: 3, end: 4 }]);
  });
});

describe("POST /api/episodes/:id/clips", () => {
  it("makes a clip on a video episode and queues a render", async () => {
    const id = await ready("video");
    const r = await jpost(`/api/episodes/${id}/clips`, { start_s: 100, end_s: 140, title: "Mine" });
    expect(r.status).toBe(201);
    const { clip } = (await r.json()) as any;
    expect(clip.key).toMatch(/^m[0-9a-f]{8}$/);
    expect(clip).toMatchObject({ start_s: 100, end_s: 140, title: "Mine", hook: "", caption: "", reason: "Made from the transcript", score: null, decision: null, render_status: "queued", layout: "active_speaker", skip: [], cold_open: null, subtitle_overrides: {} });
    const row = await E.DB.prepare("SELECT video_key FROM clips WHERE id=?").bind(clip.id).first<any>();
    expect(row.video_key).toContain(`${clip.key}.mp4`);
    const eps = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(eps.clips.some((c: any) => c.key === clip.key)).toBe(true);
  });

  it("does not queue a render for audio episodes, and title defaults to empty", async () => {
    const id = await ready("audio");
    const { clip } = (await (await jpost(`/api/episodes/${id}/clips`, { start_s: 0, end_s: 5 })).json()) as any;
    expect(clip.render_status).toBeNull();
    expect(clip.title).toBe("");
  });

  it("validates status and length", async () => {
    const id = await claimed();
    expect((await jpost(`/api/episodes/${id}/clips`, { start_s: 0, end_s: 30 })).status).toBe(409);
    expect((await jpost(`/api/episodes/nope/clips`, { start_s: 0, end_s: 30 })).status).toBe(404);
    await call(`/api/worker/episodes/${id}/clips/a`, { method: "PUT", headers: auth, body: bytes(50, 3) });
    await wpost(`/api/worker/episodes/${id}/done`, { clips: [{ key: "a", start: 1, end: 30, title: "A" }] });
    for (const b of [
      { start_s: 0, end_s: 4.9 },
      { start_s: 0, end_s: 120.1 },
      { start_s: -1, end_s: 30 },
      { start_s: 30, end_s: 10 },
      { start_s: "0", end_s: 30 },
      { start_s: 0, end_s: 30, title: "x".repeat(121) },
      { start_s: 0, end_s: 30, title: 5 },
      {},
    ]) {
      expect((await jpost(`/api/episodes/${id}/clips`, b)).status, JSON.stringify(b)).toBe(400);
    }
    expect((await jpost(`/api/episodes/${id}/clips`, { start_s: 10, end_s: 130, title: "x".repeat(120) })).status).toBe(201);
  });
});

describe("PATCH script add_reel", () => {
  const script = () => ({
    version: 1,
    status: "proposed",
    title: "T",
    chapters: [],
    tangents: [],
    reels: [{ id: "r8c1d02aa", start: 300, end: 350, title: "R1", hook: "H1", decision: "make" }],
  });
  const putScript = (id: string, s: unknown) => jreq("PUT", `/api/worker/episodes/${id}/script`, s, auth);
  const patch = (id: string, b: unknown) => jreq("PATCH", `/api/episodes/${id}/script`, b);

  it("appends a Reel while proposed", async () => {
    const id = await claimed();
    expect((await putScript(id, script())).status).toBe(200);
    const r = await patch(id, { add_reel: { start: 10, end: 50, title: "Mine" } });
    expect(r.status).toBe(200);
    const j = (await r.json()) as any;
    expect(j.status).toBe("proposed");
    expect(j.script.reels).toHaveLength(2);
    expect(j.script.reels[1]).toMatchObject({ start: 10, end: 50, title: "Mine", hook: "", reason: "Added by you", decision: "make", score: null });
    expect(j.script.reels[1].id).toMatch(/^u[0-9a-f]{8}$/);
    const g = (await (await call(`/api/episodes/${id}/script`)).json()) as any;
    expect(g.script.reels[1].id).toBe(j.script.reels[1].id);
    // Existing behaviour still works in the same call.
    const r2 = await patch(id, { add_reel: { start: 60, end: 70 }, decisions: { r8c1d02aa: "skip" } });
    const j2 = (await r2.json()) as any;
    expect(j2.script.reels[0].decision).toBe("skip");
    expect(j2.script.reels[2].title).toBe("");
  });

  it("validates times and title, and refuses once approved", async () => {
    const id = await claimed();
    await putScript(id, script());
    for (const add_reel of [{ start: 0, end: 4 }, { start: 0, end: 121 }, { start: -1, end: 20 }, { start: "0", end: 20 }, { start: 0, end: 20, title: "x".repeat(121) }, "x"]) {
      expect((await patch(id, { add_reel })).status, JSON.stringify(add_reel)).toBe(400);
    }
    expect((await jpost(`/api/episodes/${id}/script/approve`, {})).status).toBe(200);
    expect((await patch(id, { add_reel: { start: 0, end: 20 } })).status).toBe(409);
    expect((await patch(id, { decisions: { r8c1d02aa: "skip" } })).status).toBe(200);
  });
});
