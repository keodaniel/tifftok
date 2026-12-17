import { env } from "cloudflare:workers";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import worker, { type Env } from "../src/index";

const DOMAIN = "https://team.cloudflareaccess.com";
const AUD = "test-aud";
const CLIENT = "abc123.access";
const ctx = { waitUntil() {}, passThroughOnException() {} } as unknown as ExecutionContext;
const b64u = (b: ArrayBuffer | string) => {
  const bytes = typeof b === "string" ? new TextEncoder().encode(b) : new Uint8Array(b);
  return btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
};

let privKey: CryptoKey;
let jwk: JsonWebKey & { kid: string };
beforeAll(async () => {
  const kp = (await crypto.subtle.generateKey(
    { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
    true,
    ["sign", "verify"],
  )) as CryptoKeyPair;
  privKey = kp.privateKey;
  jwk = { ...((await crypto.subtle.exportKey("jwk", kp.publicKey)) as JsonWebKey), kid: "k1" };
  const real = globalThis.fetch;
  vi.spyOn(globalThis, "fetch").mockImplementation((input: any, init?: any) =>
    String(input?.url ?? input).startsWith(DOMAIN)
      ? Promise.resolve(new Response(JSON.stringify({ keys: [jwk] }), { headers: { "Content-Type": "application/json" } }))
      : real(input, init),
  );
});
afterEach(() => undefined);

async function jwt(claims: Record<string, unknown>) {
  const h = b64u(JSON.stringify({ alg: "RS256", kid: "k1" }));
  const p = b64u(JSON.stringify({ aud: [AUD], iss: DOMAIN, exp: Math.floor(Date.now() / 1000) + 600, ...claims }));
  const sig = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", privKey, new TextEncoder().encode(`${h}.${p}`));
  return `${h}.${p}.${b64u(sig)}`;
}

const base = env as unknown as Env;
const SAMPLE = "ep-sample";
const OTHER = "ep-other";
const cfg = (extra: Partial<Env> = {}): Env => ({ ...base, ACCESS_TEAM_DOMAIN: DOMAIN, ACCESS_AUD: AUD, REVIEW_CLIENT_ID: CLIENT, REVIEW_EPISODE_ID: SAMPLE, ...extra });
const as = async (who: "reviewer" | "editor" | "token", path: string, init: RequestInit = {}, e: Env = cfg()) => {
  const claims = who === "reviewer" ? { common_name: CLIENT } : who === "editor" ? { email: "tiff@example.com" } : { common_name: "other.access" };
  const headers = { "Cf-Access-Jwt-Assertion": await jwt(claims), ...(init.headers as object) };
  return worker.fetch(new Request("https://clips.example.com" + path, { ...init, headers }), e, ctx);
};
const send = (who: "reviewer" | "editor", method: string, path: string, body: unknown = {}) =>
  as(who, path, { method, headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });

beforeAll(async () => {
  for (const id of [SAMPLE, OTHER]) {
    await base.DB.prepare("INSERT INTO episodes (id, title, file_name, size_bytes, status, created_at, updated_at) VALUES (?, ?, 'f.mp4', 1, 'ready', ?, ?)")
      .bind(id, id, new Date().toISOString(), new Date().toISOString()).run();
    await base.DB.prepare("INSERT INTO clips (id, episode_id, key, start_s, end_s, title, video_key, created_at) VALUES (?, ?, 'a', 0, 10, 't', ?, ?)").bind("clip-" + id, id, `episodes/${id}/clips/a.mp4`, new Date().toISOString()).run();
    // Their files, so the R2 reconcile (task 21) sees finished episodes, not deleted ones.
    await base.BUCKET.put(`episodes/${id}/source.mp4`, "src");
    await base.BUCKET.put(`episodes/${id}/clips/a.mp4`, "clip");
  }
});

describe("reviewer", () => {
  it("lists only the sample episode, for any query", async () => {
    for (const q of ["", "?limit=100", "?status=ready", "?x=1&y=2"]) {
      const j = (await (await as("reviewer", "/api/episodes" + q)).json()) as any;
      expect(j.episodes.map((e: any) => e.id)).toEqual([SAMPLE]);
    }
    const all = (await (await as("editor", "/api/episodes")).json()) as any;
    expect(all.episodes.map((e: any) => e.id)).toEqual(expect.arrayContaining([SAMPLE, OTHER]));
  });

  it("can GET the sample and what lives under it", async () => {
    for (const p of [`/api/episodes/${SAMPLE}`, `/api/episodes/${SAMPLE}/edit`, `/api/episodes/${SAMPLE}/script`, `/api/episodes/${SAMPLE}/setup`, "/api/shows", "/api/shows/default", "/api/settings", "/api/me"]) {
      expect((await as("reviewer", p)).status, p).toBe(200);
    }
    // the sample's media is served too
    const v = await as("reviewer", `/api/clips/clip-${SAMPLE}/video`);
    expect(v.status).toBe(200);
    expect(await v.text()).toBe("clip");
  });

  it("gets 404 for another episode, its clips and anything unlisted", async () => {
    for (const p of [`/api/episodes/${OTHER}`, `/api/episodes/${OTHER}/edit`, `/api/episodes/${OTHER}/bundle`, `/api/clips/clip-${OTHER}/video`, `/api/clips/clip-${OTHER}/poster`, "/api/clips/nope/video", "/api/push/key", "/api/episodes/"]) {
      expect((await as("reviewer", p)).status, p).toBe(404);
    }
  });

  it("gets 403 with the exact message on every write", async () => {
    for (const [m, p] of [["POST", "/api/episodes"], ["PATCH", `/api/episodes/${SAMPLE}`], ["DELETE", `/api/episodes/${SAMPLE}`], ["PUT", "/api/settings"], ["POST", `/api/episodes/${SAMPLE}/edit-time`], ["POST", `/api/clips/clip-${SAMPLE}/decision`], ["DELETE", `/api/episodes/${OTHER}`]]) {
      const r = await send("reviewer", m, p);
      expect(r.status, `${m} ${p}`).toBe(403);
      expect(await r.json()).toEqual({ error: "This demo account can't change anything." });
    }
  });

  it("does not touch editors", async () => {
    expect((await as("editor", `/api/episodes/${OTHER}`)).status).toBe(200);
    expect((await send("editor", "PATCH", `/api/episodes/${OTHER}`, { title: "Renamed" })).status).toBe(200);
    expect((await as("token", `/api/episodes/${OTHER}`)).status).toBe(200);
  });

  it("/api/me tells the roles", async () => {
    expect(await (await as("reviewer", "/api/me")).json()).toEqual({ role: "reviewer", read_only: true });
    expect(await (await as("editor", "/api/me")).json()).toEqual({ role: "editor", read_only: false });
    expect(await (await as("token", "/api/me")).json()).toEqual({ role: "editor", read_only: false });
  });

  it("with REVIEW_CLIENT_ID unset there are no reviewers", async () => {
    const e = cfg({ REVIEW_CLIENT_ID: undefined });
    expect(await (await as("reviewer", "/api/me", {}, e)).json()).toEqual({ role: "editor", read_only: false });
    expect((await as("reviewer", `/api/episodes/${OTHER}`, {}, e)).status).toBe(200);
  });

  it("with REVIEW_EPISODE_ID unset the reviewer sees no episodes", async () => {
    const e = cfg({ REVIEW_EPISODE_ID: undefined });
    expect(((await (await as("reviewer", "/api/episodes", {}, e)).json()) as any).episodes).toEqual([]);
    expect((await as("reviewer", `/api/episodes/${SAMPLE}`, {}, e)).status).toBe(404);
  });

  it("local dev without Access config is an editor", async () => {
    const r = await worker.fetch(new Request("http://localhost/api/me"), { ...base, REVIEW_CLIENT_ID: CLIENT } as Env, ctx);
    expect(await r.json()).toEqual({ role: "editor", read_only: false });
  });

  it("a forged token is rejected", async () => {
    const r = await worker.fetch(new Request("https://clips.example.com/api/me", { headers: { "Cf-Access-Jwt-Assertion": "a.b.c" } }), cfg(), ctx);
    expect(r.status).toBe(403);
  });
});

describe("iPhone sign-in callback (/api/auth/app)", () => {
  const STATE = "abcdefghijklmnop0123";
  it("hands a person's Access token back to the app on tifftok://", async () => {
    const token = await jwt({ email: "tiff@example.com" });
    const r = await worker.fetch(
      new Request(`https://clips.example.com/api/auth/app?state=${STATE}`, { headers: { "Cf-Access-Jwt-Assertion": token } }),
      cfg(),
      ctx,
    );
    expect(r.status).toBe(302);
    expect(r.headers.get("Cache-Control")).toBe("no-store");
    const to = new URL(r.headers.get("Location")!);
    expect(to.protocol).toBe("tifftok:");
    expect(to.host).toBe("signed-in");
    expect(to.searchParams.get("token")).toBe(token);
    expect(to.searchParams.get("state")).toBe(STATE);
  });
  it("refuses a missing or odd state", async () => {
    expect((await as("editor", "/api/auth/app")).status).toBe(400);
    expect((await as("editor", "/api/auth/app?state=short")).status).toBe(400);
    expect((await as("editor", `/api/auth/app?state=${STATE}%2F..`)).status).toBe(400);
  });
  it("refuses service tokens, the reviewer and requests without Access", async () => {
    expect((await as("token", `/api/auth/app?state=${STATE}`)).status).toBe(403);
    expect((await as("reviewer", `/api/auth/app?state=${STATE}`)).status).toBe(404);
    const r = await worker.fetch(new Request(`https://clips.example.com/api/auth/app?state=${STATE}`), cfg(), ctx);
    expect(r.status).toBe(403);
    expect(r.headers.get("Location")).toBeNull();
  });
});
