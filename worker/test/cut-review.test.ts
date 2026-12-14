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
const getEdit = async (id: string) => (await (await call(`/api/episodes/${id}/edit`)).json()) as any;

const CUTS = [
  { id: "caaaaaaa1", kind: "pause", tier: "auto" },
  { id: "caaaaaaa2", kind: "pause", tier: "review" },
  { id: "caaaaaaa3", kind: "retake", tier: "review" },
].map((c) => ({ ...c, id: "c" + c.id.slice(1).padEnd(8, "0").slice(0, 8) }));
const [A, B, C] = CUTS.map((c) => c.id);

async function episode() {
  const r = await jreq("POST", "/api/episodes", { file_name: "x.mp4", size_bytes: 10 });
  const { id } = (await r.json()) as any;
  await E.DB.prepare("UPDATE episodes SET edit_cuts=?, edit_generation=1 WHERE id=?")
    .bind(JSON.stringify({ cuts: CUTS }), id).run();
  return id as string;
}

describe("cut review", () => {
  it("stores reviewed, validates, and writes feedback rows once per change", async () => {
    const id = await episode();
    expect((await getEdit(id)).reviewed).toEqual([]);
    expect((await jreq("PATCH", `/api/episodes/${id}/edit`, { reviewed: ["nope"] })).status).toBe(400);
    let r = await jreq("PATCH", `/api/episodes/${id}/edit`, { reviewed: [A, B] });
    expect(((await r.json()) as any).reviewed).toEqual([A, B]);
    await jreq("PATCH", `/api/episodes/${id}/edit`, { reviewed: [A, B] }); // no change, no new rows
    await jreq("PATCH", `/api/episodes/${id}/edit`, { reviewed: [A, B], restored: [B, C] });
    expect((await getEdit(id)).reviewed).toEqual([A, B]);
    const rows = (await E.DB.prepare("SELECT cut_id, kind, tier, action FROM cut_feedback WHERE episode_id=? ORDER BY id").bind(id).all()).results;
    expect(rows).toEqual([
      { cut_id: A, kind: "pause", tier: "auto", action: "kept" },
      { cut_id: B, kind: "pause", tier: "review", action: "kept" },
      { cut_id: B, kind: "pause", tier: "review", action: "restored" },
      { cut_id: C, kind: "retake", tier: "review", action: "restored" },
    ]);
  });

  it("serves preview audio with ranges, worker-auth upload", async () => {
    const id = await episode();
    expect((await getEdit(id)).audio).toBe(false);
    const body = Uint8Array.from({ length: 2000 }, (_, i) => i & 255);
    expect((await call(`/api/worker/episodes/${id}/edit/audio`, { method: "PUT", body })).status).toBe(401);
    expect((await call(`/api/worker/episodes/${id}/edit/audio`, { method: "PUT", headers: auth, body: new Uint8Array(0) })).status).toBe(400);
    expect((await call(`/api/worker/episodes/${id}/edit/audio`, { method: "PUT", headers: auth, body })).status).toBe(200);
    expect((await getEdit(id)).audio).toBe(true);
    const full = await call(`/api/episodes/${id}/edit/audio`);
    expect(full.headers.get("Content-Type")).toBe("audio/mp4");
    expect((await full.arrayBuffer()).byteLength).toBe(2000);
    const part = await call(`/api/episodes/${id}/edit/audio`, { headers: { Range: "bytes=10-19" } });
    expect(part.status).toBe(206);
    expect(new Uint8Array(await part.arrayBuffer())[0]).toBe(10);
  });

  it("reports cut stats per show", async () => {
    const id = await episode();
    const showId = ((await E.DB.prepare("SELECT show_id FROM episodes WHERE id=?").bind(id).first()) as any).show_id;
    await jreq("PATCH", `/api/episodes/${id}/edit`, { reviewed: [A, B], restored: [C] });
    const r = await call(`/api/shows/${showId}/cut-stats`);
    expect(r.status).toBe(200);
    const { kinds } = (await r.json()) as any;
    expect(kinds.pause.auto.kept).toBeGreaterThanOrEqual(1);
    expect(kinds.pause.review.kept).toBeGreaterThanOrEqual(1);
    expect(kinds.retake.review.restored).toBeGreaterThanOrEqual(1);
    expect((await call("/api/shows/missing/cut-stats")).status).toBe(404);
  });
});
