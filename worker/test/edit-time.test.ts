import { env } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import worker, { type Env } from "../src/index";

const E = env as unknown as Env;
const ctx = { waitUntil() {}, passThroughOnException() {} } as unknown as ExecutionContext;
const call = (method: string, path: string, body?: unknown) =>
  worker.fetch(new Request("http://localhost" + path, { method, headers: { "Content-Type": "application/json" }, body: body === undefined ? undefined : JSON.stringify(body) }), E, ctx);
async function mk() {
  const r = await call("POST", "/api/episodes", { file_name: "ep.mp4", size_bytes: 100 });
  return ((await r.json()) as any).id as string;
}

describe("edit time", () => {
  it("is empty at first and accumulates per screen", async () => {
    const id = await mk();
    const first = (await (await call("GET", `/api/episodes/${id}`)).json()) as any;
    expect(first.episode.edit_seconds).toEqual({});
    expect(first.episode.capcut_minutes).toBeNull();
    expect(await (await call("POST", `/api/episodes/${id}/edit-time`, { screen: "script", seconds: 30 })).json()).toEqual({ edit_seconds: { script: 30 } });
    await call("POST", `/api/episodes/${id}/edit-time`, { screen: "script", seconds: 45 });
    await call("POST", `/api/episodes/${id}/edit-time`, { screen: "clip_editor", seconds: 3600 });
    const j = (await (await call("GET", `/api/episodes/${id}`)).json()) as any;
    expect(j.episode.edit_seconds).toEqual({ script: 75, clip_editor: 3600 });
  });

  it("validates screen and seconds", async () => {
    const id = await mk();
    for (const b of [{ screen: "nope", seconds: 5 }, { seconds: 5 }, { screen: "clips" }, { screen: "clips", seconds: 0 }, { screen: "clips", seconds: -1 }, { screen: "clips", seconds: 3601 }, { screen: "clips", seconds: "5" }, { screen: "clips", seconds: null }]) {
      expect((await call("POST", `/api/episodes/${id}/edit-time`, b)).status, JSON.stringify(b)).toBe(400);
    }
    expect((await call("POST", "/api/episodes/missing/edit-time", { screen: "clips", seconds: 5 })).status).toBe(404);
    const j = (await (await call("GET", `/api/episodes/${id}`)).json()) as any;
    expect(j.episode.edit_seconds).toEqual({});
  });

  it("accepts every screen", async () => {
    const id = await mk();
    for (const screen of ["script", "clips", "clip_editor", "full_episode", "export", "setup"]) {
      expect((await call("POST", `/api/episodes/${id}/edit-time`, { screen, seconds: 1 })).status, screen).toBe(200);
    }
  });
});

describe("capcut_minutes", () => {
  it("is stored by PATCH without a title and keeps the title", async () => {
    const id = await mk();
    const before = (await (await call("GET", `/api/episodes/${id}`)).json()) as any;
    const r = await call("PATCH", `/api/episodes/${id}`, { capcut_minutes: 90 });
    expect(r.status).toBe(200);
    const j = (await r.json()) as any;
    expect(j.episode.capcut_minutes).toBe(90);
    expect(j.episode.title).toBe(before.episode.title);
    const t = (await (await call("PATCH", `/api/episodes/${id}`, { title: "New" })).json()) as any;
    expect(t.episode.title).toBe("New");
    expect(t.episode.capcut_minutes).toBe(90);
  });

  it("validates the range", async () => {
    const id = await mk();
    for (const v of [0, -5, 1441, 1.5, "30", null, true]) {
      expect((await call("PATCH", `/api/episodes/${id}`, { capcut_minutes: v })).status, String(v)).toBe(400);
    }
    for (const v of [1, 1440]) expect((await call("PATCH", `/api/episodes/${id}`, { capcut_minutes: v })).status).toBe(200);
  });
});
