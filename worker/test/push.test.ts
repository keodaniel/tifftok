import { env } from "cloudflare:workers";
import { createECDH, createDecipheriv, createHmac, randomBytes } from "node:crypto";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import worker, { type Env } from "../src/index";
import { buildMime, emailFactory, encodeHeader } from "../src/notify";
import { sendPush, vapidJwt } from "../src/push";

const b64u = (b: Uint8Array | Buffer) => Buffer.from(b).toString("base64url");
const E0 = env as unknown as Env;
const auth = { Authorization: "Bearer test-token" };

// A browser's subscription key pair, and a VAPID key pair (generated once).
const ua = createECDH("prime256v1");
ua.generateKeys();
const uaAuth = randomBytes(16);
const vapid = createECDH("prime256v1");
vapid.generateKeys();
const VAPID = {
  VAPID_PUBLIC_KEY: b64u(vapid.getPublicKey()),
  VAPID_PRIVATE_KEY: b64u(vapid.getPrivateKey()),
  VAPID_SUBJECT: "mailto:test@example.com",
};
const sub = (n = 1) => ({
  endpoint: `https://push.example.com/send/${n}`,
  p256dh: b64u(ua.getPublicKey()),
  auth: b64u(uaAuth),
});

/** Independent RFC 8291 receiver (node:crypto). */
function decrypt(body: Uint8Array): any {
  const b = Buffer.from(body);
  const salt = b.subarray(0, 16);
  expect(b.readUInt32BE(16)).toBe(4096);
  const idlen = b[20];
  expect(idlen).toBe(65);
  const asPublic = b.subarray(21, 21 + idlen);
  const cipher = b.subarray(21 + idlen);
  const secret = ua.computeSecret(asPublic);
  const hk = (salt: Buffer | Uint8Array, ikm: Buffer, info: Buffer, len: number) => {
    const prk = createHmac("sha256", salt).update(ikm).digest();
    return createHmac("sha256", prk).update(Buffer.concat([info, Buffer.from([1])])).digest().subarray(0, len);
  };
  const ikm = hk(uaAuth, secret, Buffer.concat([Buffer.from("WebPush: info\0"), ua.getPublicKey(), asPublic]), 32);
  const cek = hk(salt, ikm, Buffer.from("Content-Encoding: aes128gcm\0"), 16);
  const nonce = hk(salt, ikm, Buffer.from("Content-Encoding: nonce\0"), 12);
  const d = createDecipheriv("aes-128-gcm", cek, nonce);
  d.setAuthTag(cipher.subarray(cipher.length - 16));
  const plain = Buffer.concat([d.update(cipher.subarray(0, cipher.length - 16)), d.final()]);
  expect(plain[plain.length - 1]).toBe(2);
  return JSON.parse(plain.subarray(0, plain.length - 1).toString());
}

async function verifyJwt(jwt: string) {
  const [h, p, sg] = jwt.split(".");
  expect(JSON.parse(Buffer.from(h, "base64url").toString())).toEqual({ typ: "JWT", alg: "ES256" });
  const pub = await crypto.subtle.importKey(
    "jwk",
    { kty: "EC", crv: "P-256", x: b64u(vapid.getPublicKey().subarray(1, 33)), y: b64u(vapid.getPublicKey().subarray(33)) },
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["verify"],
  );
  const sig = Buffer.from(sg, "base64url");
  expect(sig.length).toBe(64);
  const ok = await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, pub, sig, new TextEncoder().encode(`${h}.${p}`));
  return { ok, claims: JSON.parse(Buffer.from(p, "base64url").toString()) };
}

const ctxs: Promise<unknown>[] = [];
const ctx = { waitUntil: (p: Promise<unknown>) => void ctxs.push(p), passThroughOnException() {} } as unknown as ExecutionContext;
const flush = async () => {
  await Promise.all(ctxs.splice(0));
};
const jpost = (E: Env, path: string, body: unknown, headers: HeadersInit = {}) =>
  worker.fetch(
    new Request("http://localhost" + path, { method: "POST", headers: { "Content-Type": "application/json", ...headers }, body: JSON.stringify(body) }),
    E,
    ctx,
  );

interface Sent {
  url: string;
  headers: Headers;
  body: Uint8Array;
}
function fakePush(status: number | ((u: string) => number) = 201) {
  const sent: Sent[] = [];
  const f = vi.fn(async (url: any, init: any) => {
    sent.push({ url: String(url), headers: new Headers(init.headers), body: new Uint8Array(init.body) });
    return new Response(null, { status: typeof status === "function" ? status(String(url)) : status });
  });
  vi.stubGlobal("fetch", f);
  return sent;
}

afterEach(() => vi.unstubAllGlobals());
beforeAll(async () => {
  await E0.DB.prepare("DELETE FROM push_subscriptions").run();
});

describe("push.ts", () => {
  it("encrypts so that an independent receiver decrypts, with a valid VAPID header", async () => {
    const sent = fakePush();
    const payload = { title: "Clips ready", body: "Ep · 3 clips", url: "/#/e/1" };
    const r = await sendPush(sub(), payload, VAPID);
    expect(r.status).toBe(201);
    expect(sent).toHaveLength(1);
    const h = sent[0].headers;
    expect(h.get("content-encoding")).toBe("aes128gcm");
    expect(h.get("ttl")).toBe("86400");
    expect(h.get("urgency")).toBe("high");
    expect(decrypt(sent[0].body)).toEqual(payload);
    const m = /^vapid t=([^,]+), k=(.+)$/.exec(h.get("authorization")!)!;
    expect(m[2]).toBe(VAPID.VAPID_PUBLIC_KEY);
    const { ok, claims } = await verifyJwt(m[1]);
    expect(ok).toBe(true);
    expect(claims.aud).toBe("https://push.example.com");
    expect(claims.sub).toBe("mailto:test@example.com");
    expect(claims.exp).toBeGreaterThan(Date.now() / 1000 + 11 * 3600);
    expect(claims.exp).toBeLessThanOrEqual(Date.now() / 1000 + 12 * 3600 + 5);
  });

  it("uses a fresh salt and ephemeral key each time", async () => {
    const sent = fakePush();
    await sendPush(sub(), { title: "a", body: "b", url: "/" }, VAPID);
    await sendPush(sub(), { title: "a", body: "b", url: "/" }, VAPID);
    expect(Buffer.from(sent[0].body.subarray(0, 16)).equals(Buffer.from(sent[1].body.subarray(0, 16)))).toBe(false);
    expect(await vapidJwt("https://x.example/y", VAPID)).toMatch(/^[\w-]+\.[\w-]+\.[\w-]+$/);
  });
});

describe("routes", () => {
  const withVapid = { ...E0, ...VAPID } as Env;

  it("key / subscribe / unsubscribe / test", async () => {
    expect(await (await worker.fetch(new Request("http://localhost/api/push/key"), E0, ctx)).json()).toEqual({ publicKey: "" });
    expect(await (await worker.fetch(new Request("http://localhost/api/push/key"), withVapid, ctx)).json()).toEqual({ publicKey: VAPID.VAPID_PUBLIC_KEY });

    const s = sub(10);
    expect((await jpost(E0, "/api/push/subscribe", { endpoint: "http://x.example/a", keys: { p256dh: s.p256dh, auth: s.auth } })).status).toBe(400);
    expect((await jpost(E0, "/api/push/subscribe", { endpoint: s.endpoint, keys: { p256dh: s.p256dh } })).status).toBe(400);
    expect((await jpost(E0, "/api/push/subscribe", { endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } })).status).toBe(200);
    expect((await jpost(E0, "/api/push/subscribe", { endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } })).status).toBe(200); // upsert
    const n = await E0.DB.prepare("SELECT COUNT(*) n FROM push_subscriptions WHERE endpoint=?").bind(s.endpoint).first<{ n: number }>();
    expect(n!.n).toBe(1);

    expect((await jpost(E0, "/api/push/test", { endpoint: "https://nope.example/" })).status).toBe(404);
    let sent = fakePush();
    let r = await jpost(withVapid, "/api/push/test", { endpoint: s.endpoint });
    expect(r.status).toBe(200);
    expect(decrypt(sent[0].body).title).toBe("Notifications are on");
    vi.unstubAllGlobals();
    sent = fakePush(403);
    r = await jpost(withVapid, "/api/push/test", { endpoint: s.endpoint });
    expect(r.status).toBe(502);
    expect(((await r.json()) as any).error).toContain("403");

    expect((await jpost(E0, "/api/push/unsubscribe", { endpoint: s.endpoint })).status).toBe(200);
    expect((await jpost(withVapid, "/api/push/test", { endpoint: s.endpoint })).status).toBe(404);
  });

  async function seedEpisode(E: Env, title = "My Ep") {
    const id = crypto.randomUUID();
    await E.DB.prepare("INSERT INTO episodes (id,title,file_name,size_bytes,status,created_at,updated_at) VALUES (?,?,?,?,'processing',?,?)")
      .bind(id, title, "f.mp4", 1, "t", "t").run();
    return id;
  }
  async function seedSubs(E: Env, ...ns: number[]) {
    await E.DB.prepare("DELETE FROM push_subscriptions").run();
    for (const n of ns) {
      const s = sub(n);
      await E.DB.prepare("INSERT INTO push_subscriptions VALUES (?,?,?,NULL,'t')").bind(s.endpoint, s.p256dh, s.auth).run();
    }
  }

  it("done / fail / rendered / clip fail send pushes; 410 deletes; errors never change the reply", async () => {
    await seedSubs(withVapid, 1, 2);
    const id = await seedEpisode(withVapid);
    await withVapid.BUCKET.put(`episodes/${id}/clips/a.mp4`, "x");
    await withVapid.BUCKET.put(`episodes/${id}/clips/b.mp4`, "x");
    const sent = fakePush((u) => (u.endsWith("/2") ? 410 : 201));

    let r = await jpost(withVapid, `/api/worker/episodes/${id}/done`, { clips: [{ key: "a", start: 1, end: 9, title: "Alpha" }, { key: "b", start: 1, end: 9 }] }, auth);
    expect(r.status).toBe(200);
    await flush();
    expect(sent).toHaveLength(2);
    const m = decrypt(sent.find((s) => s.url.endsWith("/1"))!.body);
    expect(m).toEqual({ title: "Clips ready", body: "My Ep · 2 clips", url: `/#/e/${id}` });
    const left = await withVapid.DB.prepare("SELECT endpoint FROM push_subscriptions").all<{ endpoint: string }>();
    expect(left.results.map((x) => x.endpoint)).toEqual([sub(1).endpoint]);

    const clip = await withVapid.DB.prepare("SELECT id FROM clips WHERE episode_id=? AND key='a'").bind(id).first<{ id: string }>();
    sent.length = 0;
    r = await worker.fetch(new Request(`http://localhost/api/worker/clips/${clip!.id}/rendered`, { method: "POST", headers: auth }), withVapid, ctx);
    expect(r.status).toBe(200);
    await flush();
    expect(decrypt(sent[0].body)).toEqual({ title: "Clip updated", body: "Alpha", url: `/#/e/${id}/c/${clip!.id}` });

    sent.length = 0;
    r = await jpost(withVapid, `/api/worker/clips/${clip!.id}/fail`, { error: "boom" }, auth);
    expect(r.status).toBe(200);
    await flush();
    expect(decrypt(sent[0].body)).toMatchObject({ title: "Re-render failed", body: "Alpha" });

    sent.length = 0;
    r = await jpost(withVapid, `/api/worker/episodes/${id}/fail`, { error: "e".repeat(300) }, auth);
    expect(r.status).toBe(200);
    await flush();
    const f = decrypt(sent[0].body);
    expect(f.title).toBe("Couldn't make clips");
    expect(f.body).toBe("My Ep: " + "e".repeat(120));

    // fetch that throws: reply unchanged
    vi.unstubAllGlobals();
    vi.stubGlobal("fetch", async () => {
      throw new Error("network down");
    });
    const spy = vi.spyOn(console, "error").mockImplementation(() => {});
    r = await jpost(withVapid, `/api/worker/episodes/${id}/fail`, { error: "again" }, auth);
    expect(r.status).toBe(200);
    await flush();
    spy.mockRestore();
  });

  it("no push without VAPID config", async () => {
    await seedSubs(E0, 1);
    const id = await seedEpisode(E0);
    const sent = fakePush();
    expect((await jpost(E0, `/api/worker/episodes/${id}/fail`, { error: "x" }, auth)).status).toBe(200);
    await flush();
    expect(sent).toHaveLength(0);
  });

  it("email: skipped without EMAIL, sent to each address with the title in the subject", async () => {
    await seedSubs(E0);
    const id = await seedEpisode(E0, "Café Ep");
    const base = { ...E0, NOTIFY_EMAILS: "a@x.com, b@y.com", NOTIFY_FROM: "clips@z.com", APP_URL: "https://clips.z.com" } as Env;
    expect((await jpost(base, `/api/worker/episodes/${id}/fail`, { error: "x" }, auth)).status).toBe(200);
    await flush(); // no EMAIL binding: nothing happens, no throw

    const raws: { from: string; to: string; raw: string }[] = [];
    const make = vi.spyOn(emailFactory, "make").mockImplementation(async (from, to, raw) => ({ from, to, raw }));
    const sends: any[] = [];
    const withEmail = { ...base, EMAIL: { send: async (m: any) => void sends.push(m) } } as Env;
    expect((await jpost(withEmail, `/api/worker/episodes/${id}/fail`, { error: "bad thing" }, auth)).status).toBe(200);
    await flush();
    expect(sends.map((s) => s.to).sort()).toEqual(["a@x.com", "b@y.com"]);
    for (const s of sends) {
      raws.push(s);
      expect(s.from).toBe("clips@z.com");
      const [head, bodyB64] = s.raw.split("\r\n\r\n");
      expect(head).toMatch(/^Subject: =\?UTF-8\?B\?/m);
      const subj = /^Subject: =\?UTF-8\?B\?(.+)\?=$/m.exec(head)![1];
      expect(Buffer.from(subj, "base64").toString()).toContain("Café Ep");
      expect(head).toMatch(/^Message-ID: <.+@z\.com>$/m);
      expect(head).toMatch(/^MIME-Version: 1\.0$/m);
      expect(Buffer.from(bodyB64.replace(/\r\n/g, ""), "base64").toString()).toContain(`https://clips.z.com/#/e/${id}`);
    }
    // clip events: push only, no email
    sends.length = 0;
    await worker.fetch(new Request(`http://localhost/api/worker/clips/none/rendered`, { method: "POST", headers: auth }), withEmail, ctx);
    expect(sends).toHaveLength(0);
    make.mockRestore();
  });

  it("MIME helpers", () => {
    expect(encodeHeader("plain")).toBe("plain");
    expect(encodeHeader("é")).toBe("=?UTF-8?B?w6k=?=");
    expect(buildMime("a@b.c", "d@e.f", "Hi", "x")).toMatch(/^From: a@b\.c\r\nTo: d@e\.f\r\nSubject: Hi\r\nDate: /);
  });
});
