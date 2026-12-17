export interface AccessEnv {
  ACCESS_TEAM_DOMAIN?: string;
  ACCESS_AUD?: string;
}

interface Jwk extends JsonWebKey {
  kid?: string;
}

let keyCache: { at: number; domain: string; keys: Jwk[] } | null = null;
const KEY_TTL_MS = 3600_000;

function b64urlToBytes(s: string): Uint8Array {
  const b = s.replace(/-/g, "+").replace(/_/g, "/");
  const bin = atob(b + "=".repeat((4 - (b.length % 4)) % 4));
  return Uint8Array.from(bin, (c) => c.charCodeAt(0));
}

function parseJson(bytes: Uint8Array): any {
  return JSON.parse(new TextDecoder().decode(bytes));
}

async function getKeys(domain: string, force = false): Promise<Jwk[]> {
  const now = Date.now();
  if (!force && keyCache && keyCache.domain === domain && now - keyCache.at < KEY_TTL_MS) {
    return keyCache.keys;
  }
  const res = await fetch(`${domain}/cdn-cgi/access/certs`);
  if (!res.ok) throw new Error(`certs fetch failed: ${res.status}`);
  const body = (await res.json()) as { keys: Jwk[] };
  keyCache = { at: now, domain, keys: body.keys };
  return body.keys;
}

function cookie(req: Request, name: string): string | null {
  const h = req.headers.get("Cookie");
  if (!h) return null;
  for (const part of h.split(";")) {
    const [k, ...v] = part.trim().split("=");
    if (k === name) return v.join("=");
  }
  return null;
}

async function verifyJwt(token: string, domain: string, aud: string): Promise<Record<string, any> | null> {
  const parts = token.split(".");
  if (parts.length !== 3) return null;
  const header = parseJson(b64urlToBytes(parts[0]));
  if (header.alg !== "RS256") return null;
  let keys = await getKeys(domain);
  let jwk = keys.find((k) => k.kid === header.kid);
  if (!jwk) {
    keys = await getKeys(domain, true);
    jwk = keys.find((k) => k.kid === header.kid);
  }
  if (!jwk) return null;
  const key = await crypto.subtle.importKey(
    "jwk",
    jwk,
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["verify"],
  );
  const ok = await crypto.subtle.verify(
    "RSASSA-PKCS1-v1_5",
    key,
    b64urlToBytes(parts[2]),
    new TextEncoder().encode(`${parts[0]}.${parts[1]}`),
  );
  if (!ok) return null;
  const p = parseJson(b64urlToBytes(parts[1]));
  const auds: string[] = Array.isArray(p.aud) ? p.aud : [p.aud];
  if (!auds.includes(aud)) return null;
  if (p.iss !== domain.replace(/\/$/, "") && p.iss !== domain) return null;
  if (typeof p.exp !== "number" || p.exp * 1000 <= Date.now()) return null;
  return p;
}

/** Verified identity: a person has an email; an Access service token has only a common_name (its client id). */
export interface Identity {
  email?: string;
  commonName?: string;
}

/** Returns the verified identity when allowed (empty on local dev), else an error Response. */
export async function checkAccess(req: Request, env: AccessEnv): Promise<Response | Identity> {
  // Accept "team.cloudflareaccess.com" as well as "https://team.cloudflareaccess.com/".
  const raw = env.ACCESS_TEAM_DOMAIN?.trim().replace(/\/+$/, "");
  const domain = raw && !/^https?:\/\//.test(raw) ? `https://${raw}` : raw;
  const aud = env.ACCESS_AUD;
  const deny = (error: string) =>
    new Response(JSON.stringify({ error }), {
      status: 403,
      headers: { "Content-Type": "application/json" },
    });
  if (domain && aud) {
    const token = req.headers.get("Cf-Access-Jwt-Assertion") ?? cookie(req, "CF_Authorization");
    if (!token) {
      return deny("Forbidden: no Access login on this request (is the Access application on this exact hostname?)");
    }
    let why = "check ACCESS_AUD and ACCESS_TEAM_DOMAIN";
    try {
      const p = await verifyJwt(token, domain.replace(/\/$/, ""), aud);
      if (p) {
        const id: Identity = {};
        if (typeof p.email === "string" && p.email) id.email = p.email;
        if (typeof p.common_name === "string" && p.common_name) id.commonName = p.common_name;
        return id;
      }
    } catch (e) {
      why = `${e instanceof Error ? e.message : e}; check ACCESS_TEAM_DOMAIN`;
    }
    console.warn(`Access token rejected: ${why}`);
    return deny(`Forbidden: Access login rejected (${why})`);
  }
  const host = new URL(req.url).hostname;
  if (host === "localhost" || host === "127.0.0.1") return {};
  return deny("Access is not configured");
}

export function timingSafeEqual(a: string, b: string): boolean {
  const ea = new TextEncoder().encode(a);
  const eb = new TextEncoder().encode(b);
  let diff = ea.length ^ eb.length;
  const n = Math.max(ea.length, eb.length);
  for (let i = 0; i < n; i++) diff |= (ea[i] ?? 0) ^ (eb[i] ?? 0);
  return diff === 0;
}

/** The Access JWT on this request (the header Access adds, else the app's cookie), the same one checkAccess verifies. */
export function accessToken(req: Request): string | null {
  return req.headers.get("Cf-Access-Jwt-Assertion") ?? cookie(req, "CF_Authorization");
}

/** Email claim of the Access JWT, or null (local dev, no token). Call only after checkAccess passed. */
export function accessEmail(req: Request): string | null {
  const token = req.headers.get("Cf-Access-Jwt-Assertion") ?? cookie(req, "CF_Authorization");
  const parts = token?.split(".");
  if (!parts || parts.length !== 3) return null;
  try {
    const e = parseJson(b64urlToBytes(parts[1])).email;
    return typeof e === "string" && e ? e : null;
  } catch {
    return null;
  }
}
