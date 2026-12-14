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
const row = (id: string) => E.DB.prepare("SELECT * FROM episodes WHERE id=?").bind(id).first<any>();
const putScript = (id: string, s: unknown) => jreq("PUT", `/api/worker/episodes/${id}/script`, s, auth);

const script = () => ({
  version: 1,
  status: "proposed",
  title: "Why you stopped",
  chapters: [{ at: 0, title: "Intro" }],
  tangents: [{ id: "t3f2a91c0", start: 100, end: 160, topic: "Dog", reason: "off", decision: "cut" }],
  reels: [
    { id: "r8c1d02aa", start: 300, end: 350, title: "R1", hook: "H1", category: "coaching", score: 87, layout: "split", caption: "C1", decision: "make" },
    { id: "r11111111", start: 500, end: 540, title: "R2", hook: "H2", category: "story", score: 60, decision: "skip",
      skip: [[510, 520]], cold_open: { start: 530, end: 536, mode: "repeat" } },
    { id: "r22222222", start: 600, end: 640, title: "R3", hook: "H3", decision: "skip",
      skip: [[630, 620]], cold_open: { start: 610, end: 610.5, mode: "move" } },
  ],
});

/** Episode that was claimed (processing) as after upload. */
async function claimedEpisode(init: any = {}) {
  await drain();
  const r = await jpost("/api/episodes", { file_name: "ep.mp4", size_bytes: 100, ...init });
  const { id } = (await r.json()) as any;
  await call(`/api/episodes/${id}/parts/1`, { method: "PUT", body: bytes(100, 1) });
  await call(`/api/episodes/${id}/complete`, { method: "POST" });
  expect((await claim()).episode.id).toBe(id);
  return id as string;
}
async function proposed(init: any = {}) {
  const id = await claimedEpisode(init);
  expect((await putScript(id, script())).status).toBe(200);
  return id;
}
async function finish(id: string, keys = ["a"]) {
  for (const k of keys) await call(`/api/worker/episodes/${id}/clips/${k}`, { method: "PUT", headers: auth, body: bytes(50, 3) });
  const r = await wpost(`/api/worker/episodes/${id}/done`, { clips: keys.map((k) => ({ key: k, start: 1, end: 30, title: k })) });
  expect(r.status).toBe(200);
}
const getScript = async (id: string) => (await (await call(`/api/episodes/${id}/script`)).json()) as any;
const patch = (id: string, b: unknown) => jreq("PATCH", `/api/episodes/${id}/script`, b);

describe("script", () => {
  it("worker PUT stores the script and parks the episode at waiting_review", async () => {
    const id = await claimedEpisode();
    expect((await putScript(id, { tangents: "x", reels: [] })).status).toBe(400);
    expect((await putScript(id, [])).status).toBe(400);
    expect((await putScript(id, { ...script(), pad: "x".repeat(1_100_000) })).status).toBe(413);
    expect((await putScript("missing", script())).status).toBe(404);
    expect((await call(`/api/worker/episodes/${id}/script`, { method: "PUT", body: JSON.stringify(script()) })).status).toBe(401);
    expect((await putScript(id, { ...script(), status: "approved" })).status).toBe(200);
    expect(await row(id)).toMatchObject({ status: "waiting_review", stage: "waiting_review", claimed_at: null, script_status: "proposed", script_feedback: null });
    const g = await getScript(id);
    expect(g.status).toBe("proposed");
    expect(g.script.status).toBe("proposed");
    expect(g.script.reels).toHaveLength(3);
    expect(await claim()).toBeNull(); // not claimable while waiting
    const list = (await (await call("/api/episodes")).json()) as any;
    expect(list.episodes.find((e: any) => e.id === id).script_status).toBe("proposed");
    const d = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(d.episode.script_status).toBe("proposed");
    expect(d.episode).not.toHaveProperty("script_json");
    expect(d.episode).not.toHaveProperty("script_feedback");
  });

  it("GET is empty and PATCH is 409 when there is no script", async () => {
    const id = await claimedEpisode();
    expect(await getScript(id)).toEqual({ status: "none", script: null });
    expect((await patch(id, { title: "x" })).status).toBe(409);
    expect((await jpost(`/api/episodes/${id}/script/approve`, {})).status).toBe(409);
    expect((await jpost(`/api/episodes/${id}/script/revise`, { feedback: "x" })).status).toBe(409);
  });

  it("PATCH validates decisions, title and chapters", async () => {
    const id = await proposed();
    expect((await patch(id, { decisions: { nope: "cut" } })).status).toBe(400);
    expect((await patch(id, { decisions: { t3f2a91c0: "make" } })).status).toBe(400);
    expect((await patch(id, { decisions: { r8c1d02aa: "cut" } })).status).toBe(400);
    expect((await patch(id, { decisions: [] })).status).toBe(400);
    expect((await patch(id, { title: "x".repeat(201) })).status).toBe(400);
    expect((await patch(id, { chapters: [{ at: -1, title: "x" }] })).status).toBe(400);
    expect((await getScript(id)).script.tangents[0].decision).toBe("cut"); // nothing partial saved
    const r = await patch(id, {
      decisions: { t3f2a91c0: "keep", r11111111: "make" },
      title: "New",
      chapters: [{ at: 0, title: "A" }, { at: 60, title: "B" }],
    });
    expect(r.status).toBe(200);
    const s = (await getScript(id)).script;
    expect(s.tangents[0].decision).toBe("keep");
    expect(s.reels[1].decision).toBe("make");
    expect(s.title).toBe("New");
    expect(s.chapters).toHaveLength(2);
  });

  it("revise re-queues with feedback and the next claim carries it", async () => {
    const id = await proposed();
    await patch(id, { decisions: { t3f2a91c0: "keep" } });
    expect((await jpost(`/api/episodes/${id}/script/revise`, { feedback: "" })).status).toBe(400);
    expect((await jpost(`/api/episodes/${id}/script/revise`, { feedback: "x".repeat(2001) })).status).toBe(400);
    expect((await jpost(`/api/episodes/${id}/script/revise`, { feedback: "keep the dog story" })).status).toBe(200);
    expect(await row(id)).toMatchObject({ status: "queued", stage: null, claimed_at: null, script_status: "writing", script_feedback: "keep the dog story" });
    expect((await jpost(`/api/episodes/${id}/script/revise`, { feedback: "again" })).status).toBe(409);
    expect((await patch(id, { title: "x" })).status).toBe(409); // writing
    const c = await claim();
    expect(c.episode).toMatchObject({ id, script: null, script_feedback: "keep the dog story" });
    expect(c.episode.script_draft.tangents[0].decision).toBe("keep");
    await putScript(id, script());
    expect(await row(id)).toMatchObject({ script_status: "proposed", script_feedback: null });
  });

  it("approve re-queues, queues the edit for full, and the claim carries the approved script", async () => {
    const id = await proposed();
    await patch(id, { decisions: { r11111111: "make" } });
    const r = await jpost(`/api/episodes/${id}/script/approve`, { full: true });
    expect(await r.json()).toMatchObject({ script_status: "approved", status: "queued", want_full: true, edit_queued: true });
    expect(await row(id)).toMatchObject({ status: "queued", stage: null, script_status: "approved", want_full: 1, edit_status: "queued" });
    expect((await getScript(id)).script.status).toBe("approved");
    expect((await jpost(`/api/episodes/${id}/script/approve`, {})).status).toBe(409);
    expect((await jpost(`/api/episodes/${id}/script/revise`, { feedback: "x" })).status).toBe(409);

    const c = await claim();
    expect(c.episode.id).toBe(id);
    expect(c.episode.script.status).toBe("approved");
    expect(c.episode.script.reels[1].decision).toBe("make");
    expect(c.episode.script_feedback).toBeNull();
    expect(await claim()).toBeNull(); // edit waits for ready
    await finish(id);
    const e = await claim();
    expect(e.edit.id).toBe(id);
    expect(e.edit.script.status).toBe("approved");
  });

  it("approve without full leaves the edit alone; want_full from upload counts", async () => {
    const id = await proposed();
    await jpost(`/api/episodes/${id}/script/approve`, {});
    expect(await row(id)).toMatchObject({ want_full: 0, edit_status: "none", status: "queued" });

    const id2 = await proposed({ full: true });
    expect((await row(id2)).want_full).toBe(1);
    const r = await jpost(`/api/episodes/${id2}/script/approve`, {});
    expect(await r.json()).toMatchObject({ want_full: true, edit_queued: true });
  });

  it("only Reel decisions change after approval", async () => {
    const id = await proposed();
    await jpost(`/api/episodes/${id}/script/approve`, {});
    expect((await patch(id, { decisions: { t3f2a91c0: "keep" } })).status).toBe(409);
    expect((await patch(id, { title: "x" })).status).toBe(409);
    expect((await patch(id, { decisions: { r11111111: "make" } })).status).toBe(200);
  });

  it("reels route adds queued clips the clip claim returns", async () => {
    const id = await proposed();
    await jpost(`/api/episodes/${id}/script/approve`, {});
    expect((await jpost(`/api/episodes/${id}/script/reels`, { ids: ["r11111111"] })).status).toBe(409); // not ready
    await claim();
    await finish(id);
    expect((await jpost(`/api/episodes/${id}/script/reels`, { ids: [] })).status).toBe(400);
    expect((await jpost(`/api/episodes/${id}/script/reels`, { ids: Array(16).fill("r11111111") })).status).toBe(400);
    expect((await jpost(`/api/episodes/${id}/script/reels`, { ids: ["rnope"] })).status).toBe(400);
    const r = await jpost(`/api/episodes/${id}/script/reels`, { ids: ["r11111111"] });
    expect(r.status).toBe(201);
    const { clips } = (await r.json()) as any;
    expect(clips).toHaveLength(1);
    expect((await jpost(`/api/episodes/${id}/script/reels`, { ids: ["r11111111"] })).status).toBe(409); // already a clip
    expect((await getScript(id)).script.reels[1].decision).toBe("make");

    const d = (await (await call(`/api/episodes/${id}`)).json()) as any;
    const c = d.clips.find((x: any) => x.key === "r11111111");
    expect(c).toMatchObject({ id: clips[0].id, start_s: 500, end_s: 540, title: "R2", render_status: "queued" });

    expect(c).toMatchObject({ skip: [[510, 520]], cold_open: { start: 530, end: 536, mode: "repeat" } });
    const w = await claim();
    expect(w.clip).toMatchObject({ id: clips[0].id, key: "r11111111", start: 500, end: 540, hook: "H2", skip: [[510, 520]], cold_open: { start: 530, end: 536, mode: "repeat" } });
    // malformed skip/cold_open on a reel are dropped
    const r3 = await jpost(`/api/episodes/${id}/script/reels`, { ids: ["r22222222"] });
    expect(r3.status).toBe(201);
    const c3 = ((await (await call(`/api/episodes/${id}`)).json()) as any).clips.find((x: any) => x.key === "r22222222");
    expect(c3).toMatchObject({ skip: [], cold_open: null });
    await call(`/api/worker/episodes/${id}/clips/r11111111`, { method: "PUT", headers: auth, body: bytes(40, 5) });
    expect((await wpost(`/api/worker/clips/${clips[0].id}/rendered`)).status).toBe(200);
    const d2 = (await (await call(`/api/episodes/${id}`)).json()) as any;
    expect(d2.clips.find((x: any) => x.key === "r11111111").render_status).toBeNull();
  });

  it("reprocess clips and full clear the script; render keeps it", async () => {
    const id = await proposed();
    await jpost(`/api/episodes/${id}/script/approve`, {});
    await claim();
    await finish(id);
    await jpost(`/api/episodes/${id}/reprocess`, { mode: "render" });
    expect((await row(id)).script_status).toBe("approved");
    await claim();
    await wpost(`/api/worker/episodes/${id}/reprocessed`);
    await finish(id);
    for (const mode of ["clips", "full"]) {
      expect((await jpost(`/api/episodes/${id}/reprocess`, { mode })).status).toBe(200);
      expect(await row(id)).toMatchObject({ script_status: "none", script_json: null, script_feedback: null });
      expect(await getScript(id)).toEqual({ status: "none", script: null });
      await claim();
      await wpost(`/api/worker/episodes/${id}/reprocessed`);
      await finish(id);
    }
  });
});
