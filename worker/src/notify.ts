import { apnsConfigured, apnsTokenDead, sendApns, type ApnsEnv } from "./apns";
import { sendPush, pushConfigured, type PushEnv, type PushPayload } from "./push";

export interface NotifyEnv extends PushEnv, ApnsEnv {
  DB: D1Database;
  EMAIL?: { send(message: unknown): Promise<void> };
  NOTIFY_EMAILS?: string;
  NOTIFY_FROM?: string;
  APP_URL?: string;
}

export interface Message extends PushPayload {
  /** Hash route, e.g. "#/e/<id>"; the push url is this (relative to the app). */
  route: string;
}

const trunc = (s: string, n: number) => (s.length > n ? s.slice(0, n) : s);
const plural = (n: number, w: string) => `${n} ${w}${n === 1 ? "" : "s"}`;

export const msgReady = (episodeId: string, title: string, clips: number): Message => ({
  title: "Clips ready",
  body: `${title} · ${plural(clips, "clip")}`,
  url: `/#/e/${episodeId}`,
  route: `#/e/${episodeId}`,
});
export const msgFailed = (episodeId: string, title: string, error: string): Message => ({
  title: "Couldn't make clips",
  body: `${title}: ${trunc(error, 120)}`,
  url: `/#/e/${episodeId}`,
  route: `#/e/${episodeId}`,
});
export const msgSetup = (episodeId: string, title: string): Message => ({
  title: `Check the framing for ${trunc(title, 80)}`,
  body: "Confirm who is on screen before the clips are made.",
  url: `/#/e/${episodeId}/setup`,
  route: `#/e/${episodeId}/setup`,
});
export const msgScript = (episodeId: string, title: string): Message => ({
  title: "Script ready to review",
  body: trunc(title, 120),
  url: `/#/e/${episodeId}/script`,
  route: `#/e/${episodeId}/script`,
});
export const msgEditReady = (episodeId: string, title: string): Message => ({
  title: "Full episode ready",
  body: trunc(title, 120),
  url: `/#/e/${episodeId}/full`,
  route: `#/e/${episodeId}/full`,
});
export const msgEditFailed = (episodeId: string, title: string, error: string): Message => ({
  title: "Couldn't make the full episode",
  body: `${title}: ${trunc(error, 120)}`,
  url: `/#/e/${episodeId}/full`,
  route: `#/e/${episodeId}/full`,
});
export const msgClipUpdated = (episodeId: string, clipId: string, clipTitle: string): Message => ({
  title: "Clip updated",
  body: clipTitle,
  url: `/#/e/${episodeId}/c/${clipId}`,
  route: `#/e/${episodeId}/c/${clipId}`,
});
export const msgClipFailed = (episodeId: string, clipId: string, clipTitle: string): Message => ({
  title: "Re-render failed",
  body: clipTitle,
  url: `/#/e/${episodeId}/c/${clipId}`,
  route: `#/e/${episodeId}/c/${clipId}`,
});

// ---------- email ----------

export function encodeHeader(s: string): string {
  if (/^[\x20-\x7e]*$/.test(s)) return s;
  const bytes = new TextEncoder().encode(s);
  let bin = "";
  for (const b of bytes) bin += String.fromCharCode(b);
  return `=?UTF-8?B?${btoa(bin)}?=`;
}

function b64Lines(s: string): string {
  const bytes = new TextEncoder().encode(s);
  let bin = "";
  for (const b of bytes) bin += String.fromCharCode(b);
  return (btoa(bin).match(/.{1,76}/g) ?? []).join("\r\n");
}

export function buildMime(from: string, to: string, subject: string, text: string): string {
  const domain = from.split("@")[1]?.replace(/[^\w.-]/g, "") || "localhost";
  const headers = [
    `From: ${from}`,
    `To: ${to}`,
    `Subject: ${encodeHeader(subject.replace(/[\r\n]+/g, " "))}`,
    `Date: ${new Date().toUTCString()}`,
    `Message-ID: <${crypto.randomUUID()}@${domain}>`,
    "MIME-Version: 1.0",
    "Content-Type: text/plain; charset=UTF-8",
    "Content-Transfer-Encoding: base64",
  ];
  return headers.join("\r\n") + "\r\n\r\n" + b64Lines(text) + "\r\n";
}

/** Builds the runtime EmailMessage. Isolated so tests can stub it. */
export const emailFactory = {
  async make(from: string, to: string, raw: string): Promise<unknown> {
    const { EmailMessage } = await import("cloudflare:email");
    return new EmailMessage(from, to, raw);
  },
};

async function sendEmails(env: NotifyEnv, msg: Message): Promise<void> {
  if (!env.EMAIL || !env.NOTIFY_FROM || !env.NOTIFY_EMAILS) return;
  const to = env.NOTIFY_EMAILS.split(",").map((s) => s.trim()).filter(Boolean);
  const link = env.APP_URL ? `\r\n\r\n${env.APP_URL.replace(/\/$/, "")}/${msg.route}` : "";
  const text = `${msg.body}${link}\r\n`;
  const subject = `${msg.title}: ${msg.body}`;
  const results = await Promise.allSettled(
    to.map(async (addr) => {
      const m = await emailFactory.make(env.NOTIFY_FROM!, addr, buildMime(env.NOTIFY_FROM!, addr, subject, text));
      await env.EMAIL!.send(m);
    }),
  );
  for (const r of results) if (r.status === "rejected") console.error("email failed", r.reason);
}

// ---------- push ----------

interface SubRow {
  endpoint: string;
  p256dh: string;
  auth: string;
}

async function sendPushes(env: NotifyEnv, msg: Message, fetchImpl: typeof fetch): Promise<void> {
  if (!pushConfigured(env)) return;
  const subs = await env.DB.prepare("SELECT endpoint, p256dh, auth FROM push_subscriptions").all<SubRow>();
  const payload: PushPayload = { title: msg.title, body: msg.body, url: msg.url };
  const results = await Promise.allSettled(
    subs.results.map(async (s) => {
      const { status } = await sendPush(s, payload, env, fetchImpl);
      if (status === 404 || status === 410) {
        await env.DB.prepare("DELETE FROM push_subscriptions WHERE endpoint=?").bind(s.endpoint).run();
      } else if (status >= 400) {
        console.error("push refused", status, new URL(s.endpoint).origin);
      }
    }),
  );
  for (const r of results) if (r.status === "rejected") console.error("push failed", r.reason);
}

// ---------- APNs (iPhone app) ----------

async function sendApnsAll(env: NotifyEnv, msg: Message, fetchImpl: typeof fetch): Promise<void> {
  if (!apnsConfigured(env)) return;
  const devices = await env.DB.prepare("SELECT token FROM apns_devices").all<{ token: string }>();
  const episodeId = /^#?\/e\/([^/]+)/.exec(msg.route)?.[1];
  const m = { title: msg.title, body: msg.body, url: msg.url, episodeId };
  const results = await Promise.allSettled(
    devices.results.map(async (d) => {
      const r = await sendApns(d.token, m, env, fetchImpl);
      if (apnsTokenDead(r)) {
        await env.DB.prepare("DELETE FROM apns_devices WHERE token=?").bind(d.token).run();
      } else if (r.status === 200) {
        await env.DB.prepare("UPDATE apns_devices SET last_ok_at=? WHERE token=?").bind(new Date().toISOString(), d.token).run();
      } else {
        console.error("apns refused", r.status, r.reason);
      }
    }),
  );
  for (const r of results) if (r.status === "rejected") console.error("apns failed", r.reason);
}

/** Never throws. */
export async function notifyAll(
  env: NotifyEnv,
  msg: Message,
  opts: { email: boolean },
  fetchImpl: typeof fetch = fetch,
): Promise<void> {
  const jobs: Promise<void>[] = [sendPushes(env, msg, fetchImpl), sendApnsAll(env, msg, fetchImpl)];
  if (opts.email) jobs.push(sendEmails(env, msg));
  const results = await Promise.allSettled(jobs);
  for (const r of results) if (r.status === "rejected") console.error("notify failed", r.reason);
}
