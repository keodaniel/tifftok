// Apple Push Notification service (token-based auth, HTTP/2) for the iPhone app.
// WebCrypto only; reuses the base64url helpers from push.ts.
import { bytesToB64u } from "./push";

export interface ApnsEnv {
  APNS_KEY_P8?: string;
  APNS_KEY_ID?: string;
  APNS_TEAM_ID?: string;
  APNS_TOPIC?: string;
  /** "1" sends via api.sandbox.push.apple.com (development builds). */
  APNS_SANDBOX?: string;
}

export interface ApnsMessage {
  title: string;
  body: string;
  url: string;
  episodeId?: string;
}

const enc = new TextEncoder();
const TOKEN_TTL_S = 50 * 60;

export function apnsConfigured(env: ApnsEnv): boolean {
  return !!(env.APNS_KEY_P8 && env.APNS_KEY_ID && env.APNS_TEAM_ID && env.APNS_TOPIC);
}

function pemToDer(pem: string): Uint8Array {
  const b64 = pem.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  return Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
}

let cached: { id: string; jwt: string; at: number } | null = null;

/** Provider token (ES256 JWT), cached for 50 minutes (Apple rejects tokens older than 60). */
export async function apnsJwt(env: ApnsEnv, nowS = Math.floor(Date.now() / 1000)): Promise<string> {
  const id = `${env.APNS_KEY_ID}|${env.APNS_TEAM_ID}|${env.APNS_KEY_P8}`;
  if (cached && cached.id === id && nowS - cached.at < TOKEN_TTL_S && nowS >= cached.at) return cached.jwt;
  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemToDer((env.APNS_KEY_P8 ?? "").replace(/\\n/g, "\n")),
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"],
  );
  const part = (o: unknown) => bytesToB64u(enc.encode(JSON.stringify(o)));
  const input = part({ alg: "ES256", kid: env.APNS_KEY_ID }) + "." + part({ iss: env.APNS_TEAM_ID, iat: nowS });
  const sig = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, enc.encode(input)));
  const jwt = `${input}.${bytesToB64u(sig)}`;
  cached = { id, jwt, at: nowS };
  return jwt;
}

/** Sends one alert. Returns the HTTP status and Apple's reason (if any). */
export async function sendApns(
  token: string,
  msg: ApnsMessage,
  env: ApnsEnv,
  fetchImpl: typeof fetch = fetch,
): Promise<{ status: number; reason?: string }> {
  const host = env.APNS_SANDBOX === "1" ? "api.sandbox.push.apple.com" : "api.push.apple.com";
  const jwt = await apnsJwt(env);
  const payload: Record<string, unknown> = {
    aps: { alert: { title: msg.title, body: msg.body }, sound: "default" },
    url: msg.url,
  };
  if (msg.episodeId) payload.episode_id = msg.episodeId;
  const res = await fetchImpl(`https://${host}/3/device/${token}`, {
    method: "POST",
    headers: {
      authorization: `bearer ${jwt}`,
      "apns-topic": env.APNS_TOPIC!,
      "apns-push-type": "alert",
      "apns-priority": "10",
      "content-type": "application/json",
    },
    body: JSON.stringify(payload),
  });
  let reason: string | undefined;
  try {
    const t = await res.text();
    if (t) reason = (JSON.parse(t) as { reason?: string }).reason;
  } catch {
    /* ignore */
  }
  return { status: res.status, reason };
}

export function apnsTokenDead(r: { status: number; reason?: string }): boolean {
  return r.status === 410 || (r.status === 400 && (r.reason === "BadDeviceToken" || r.reason === "DeviceTokenNotForTopic"));
}
