import { env } from "cloudflare:workers";
import { generateKeyPairSync } from "node:crypto";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import { apnsJwt } from "../src/apns";
import worker, { type Env } from "../src/index";
import { msgReady, notifyAll, type NotifyEnv } from "../src/notify";

const E0 = env as unknown as Env;
const ctx = { waitUntil() {}, passThroughOnException() {} } as unknown as ExecutionContext;
const mk = (n: number) => String(n).padStart(2, "0").repeat(32);
const TOKEN = mk(1);

function genKey() {
  const { privateKey, publicKey } = generateKeyPairSync("ec", { namedCurve: "prime256v1" });
  const pem = privateKey.export({ type: "pkcs8", format: "pem" }) as string;
  return { pem, jwk: publicKey.export({ format: "jwk" }) as JsonWebKey };
}
const K = genKey();
const CFG = { APNS_KEY_P8: K.pem, APNS_KEY_ID: "ABC123DEFG", APNS_TEAM_ID: "TEAM123456", APNS_TOPIC: "com.example.tifftok" };

const call = (E: Env, method: string, path: string, body?: unknown) =>
  worker.fetch(
    new Request("http://localhost" + path, {
      method,
      headers: { "Content-Type": "application/json", Authorization: "Bearer test-token" },
      body: body === undefined ? undefined : JSON.stringify(body),
    }),
    E,
    ctx,
  );

function fakeApns(status = 200, reason?: string) {
  const sent: { url: string; headers: Headers; body: any }[] = [];
  const f = vi.fn(async (url: any, init: any) => {
    sent.push({ url: String(url), headers: new Headers(init.headers), body: JSON.parse(init.body) });
    return new Response(reason ? JSON.stringify({ reason }) : null, { status });
  });
  return { sent, f: f as unknown as typeof fetch, mock: f };
}

const row = (t: string) => E0.DB.prepare("SELECT * FROM apns_devices WHERE token=?").bind(t).first<any>();
beforeAll(async () => {
  await E0.DB.prepare("DELETE FROM apns_devices").run();
});
afterEach(async () => {
  vi.unstubAllGlobals();
  await E0.DB.prepare("DELETE FROM apns_devices").run();
});

describe("apnsJwt", () => {
  it("signs ES256 that verifies, and caches for 50 minutes", async () => {
    const jwt = await apnsJwt(CFG, 1000);
    const [h, p, s] = jwt.split(".");
    expect(JSON.parse(Buffer.from(h, "base64url").toString())).toEqual({ alg: "ES256", kid: "ABC123DEFG" });
    expect(JSON.parse(Buffer.from(p, "base64url").toString())).toEqual({ iss: "TEAM123456", iat: 1000 });
    const pub = await crypto.subtle.importKey("jwk", K.jwk, { name: "ECDSA", namedCurve: "P-256" }, false, ["verify"]);
    const sig = Buffer.from(s, "base64url");
    expect(sig.length).toBe(64);
    expect(await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, pub, sig, new TextEncoder().encode(`${h}.${p}`))).toBe(true);
    expect(await apnsJwt(CFG, 1000 + 49 * 60)).toBe(jwt);
    const fresh = await apnsJwt(CFG, 1000 + 51 * 60);
    expect(fresh).not.toBe(jwt);
    expect(JSON.parse(Buffer.from(fresh.split(".")[1], "base64url").toString()).iat).toBe(1000 + 51 * 60);
  });
});

describe("routes", () => {
  it("registers (upsert, validated) and unregisters", async () => {
    expect((await call(E0, "POST", "/api/push/apns", { token: "xyz" })).status).toBe(400);
    expect((await call(E0, "POST", "/api/push/apns", { token: "ab".repeat(10) })).status).toBe(400);
    expect((await call(E0, "POST", "/api/push/apns", { token: TOKEN })).status).toBe(200);
    expect((await call(E0, "POST", "/api/push/apns", { token: TOKEN })).status).toBe(200);
    const n = await E0.DB.prepare("SELECT COUNT(*) n FROM apns_devices").first<{ n: number }>();
    expect(n!.n).toBe(1);
    expect((await row(TOKEN)).last_ok_at).toBeNull();
    expect((await call(E0, "DELETE", `/api/push/apns/${TOKEN}`)).status).toBe(200);
    expect(await row(TOKEN)).toBeNull();
  });
});

describe("notifyAll", () => {
  const msg = msgReady("ep1", "My Ep", 2);

  it("sends to each device with the right URL, headers and body; records last_ok_at", async () => {
    await E0.DB.prepare("INSERT INTO apns_devices (token,created_at) VALUES (?,'t'),(?,'t')").bind(TOKEN, mk(2)).run();
    const { sent, f } = fakeApns(200);
    await notifyAll({ ...E0, ...CFG } as NotifyEnv, msg, { email: false }, f);
    expect(sent).toHaveLength(2);
    const s = sent.find((x) => x.url.endsWith(TOKEN))!;
    expect(s.url).toBe(`https://api.push.apple.com/3/device/${TOKEN}`);
    expect(s.headers.get("authorization")).toMatch(/^bearer [\w-]+\.[\w-]+\.[\w-]+$/);
    expect(s.headers.get("apns-topic")).toBe("com.example.tifftok");
    expect(s.headers.get("apns-push-type")).toBe("alert");
    expect(s.headers.get("apns-priority")).toBe("10");
    expect(s.body).toEqual({
      aps: { alert: { title: "Clips ready", body: "My Ep · 2 clips" }, sound: "default" },
      episode_id: "ep1",
      url: "/#/e/ep1",
    });
    expect((await row(TOKEN)).last_ok_at).toBeTruthy();
  });

  it("removes the token on 410 and on 400 BadDeviceToken, keeps it on other errors", async () => {
    await E0.DB.prepare("INSERT INTO apns_devices (token,created_at) VALUES (?,'t')").bind(TOKEN).run();
    await notifyAll({ ...E0, ...CFG } as NotifyEnv, msg, { email: false }, fakeApns(500, "InternalServerError").f);
    expect(await row(TOKEN)).not.toBeNull();
    await notifyAll({ ...E0, ...CFG } as NotifyEnv, msg, { email: false }, fakeApns(410, "Unregistered").f);
    expect(await row(TOKEN)).toBeNull();
    await E0.DB.prepare("INSERT INTO apns_devices (token,created_at) VALUES (?,'t')").bind(TOKEN).run();
    await notifyAll({ ...E0, ...CFG } as NotifyEnv, msg, { email: false }, fakeApns(400, "BadDeviceToken").f);
    expect(await row(TOKEN)).toBeNull();
  });

  it("uses the sandbox host when APNS_SANDBOX=1", async () => {
    await E0.DB.prepare("INSERT INTO apns_devices (token,created_at) VALUES (?,'t')").bind(TOKEN).run();
    const { sent, f } = fakeApns(200);
    await notifyAll({ ...E0, ...CFG, APNS_SANDBOX: "1" } as NotifyEnv, msg, { email: false }, f);
    expect(sent[0].url).toBe(`https://api.sandbox.push.apple.com/3/device/${TOKEN}`);
  });

  it("skips without fetching when unconfigured, and never throws", async () => {
    await E0.DB.prepare("INSERT INTO apns_devices (token,created_at) VALUES (?,'t')").bind(TOKEN).run();
    const a = fakeApns(200);
    await notifyAll(E0 as NotifyEnv, msg, { email: false }, a.f);
    await notifyAll({ ...E0, ...CFG, APNS_TOPIC: "" } as NotifyEnv, msg, { email: false }, a.f);
    expect(a.mock).not.toHaveBeenCalled();
    const boom = vi.fn(async () => {
      throw new Error("net");
    }) as unknown as typeof fetch;
    await expect(notifyAll({ ...E0, ...CFG } as NotifyEnv, msg, { email: false }, boom)).resolves.toBeUndefined();
    await expect(notifyAll({ ...E0, ...CFG, APNS_KEY_P8: "garbage" } as NotifyEnv, msg, { email: false }, a.f)).resolves.toBeUndefined();
  });
});
