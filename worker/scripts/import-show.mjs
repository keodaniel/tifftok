// Loads a show profile (shows/*.json) into D1, replacing the show with the same id.
//   node scripts/import-show.mjs ../shows/p2p.json [--id default] [--remote | --local | --print] [--db tifftok]
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const args = process.argv.slice(2);
const opt = (name, dflt) => {
  const i = args.indexOf(name);
  return i >= 0 ? args[i + 1] : dflt;
};
const file = args.find((a, i) => !a.startsWith("--") && !["--id", "--db"].includes(args[i - 1]));
if (!file) {
  console.error("usage: node scripts/import-show.mjs <show.json> [--id default] [--remote | --local | --print] [--db tifftok]");
  process.exit(2);
}
const id = opt("--id", "default");
const db = opt("--db", "tifftok");
const show = JSON.parse(readFileSync(file, "utf8"));

const fail = (msg) => {
  console.error(`${file}: ${msg}`);
  process.exit(1);
};
const obj = (v) => v && typeof v === "object" && !Array.isArray(v);
if (typeof show.name !== "string" || !show.name.trim()) fail("name is required");
if (!Array.isArray(show.hosts) || show.hosts.length < 1 || show.hosts.length > 6) fail("hosts must list 1 to 6 hosts");
const seats = new Set();
for (const h of show.hosts) {
  if (!obj(h) || typeof h.name !== "string" || !h.name.trim()) fail("every host needs a name");
  if (h.seat !== null && h.seat !== undefined && h.seat !== "left" && h.seat !== "right") fail(`seat must be left, right or null (${h.name})`);
  if (h.seat && seats.has(h.seat)) fail(`two hosts in the ${h.seat} seat`);
  if (h.seat) seats.add(h.seat);
}
for (const k of ["brand", "ai", "clips"]) if (show[k] !== undefined && !obj(show[k])) fail(`${k} must be an object`);
for (const [k, v] of Object.entries(show.brand ?? {})) {
  if (/color|highlight|box/.test(k) && v !== "" && !/^[0-9A-Fa-f]{6}$/.test(String(v))) fail(`brand.${k} must be a 6-digit hex colour`);
}

const q = (v) => `'${String(v).replace(/'/g, "''")}'`;
const t = new Date().toISOString();
const hosts = show.hosts.map((h) => ({ name: h.name.trim(), seat: h.seat ?? null }));
const vals = [id, show.name.trim(), JSON.stringify(hosts), JSON.stringify(show.brand ?? {}), JSON.stringify(show.ai ?? {}), JSON.stringify(show.clips ?? {}), t, t];
const sql = `INSERT INTO shows (id, name, hosts_json, brand_json, ai_json, clips_json, created_at, updated_at)
VALUES (${vals.map(q).join(", ")})
ON CONFLICT(id) DO UPDATE SET name=excluded.name, hosts_json=excluded.hosts_json, brand_json=excluded.brand_json,
  ai_json=excluded.ai_json, clips_json=excluded.clips_json, updated_at=excluded.updated_at;
`;

if (args.includes("--print")) {
  process.stdout.write(sql);
  process.exit(0);
}
const where = args.includes("--remote") ? "--remote" : "--local";
const out = join(mkdtempSync(join(tmpdir(), "show-")), "show.sql");
writeFileSync(out, sql);
execFileSync("npx", ["wrangler", "d1", "execute", db, where, "--file", out], { stdio: "inherit" });
console.log(`Show "${show.name}" loaded as id ${id} (${where.slice(2)}).`);
