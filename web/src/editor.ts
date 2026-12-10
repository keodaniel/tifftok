import type { Clip, Layout, Word } from './api';

export const STEP = 0.5;
export const MIN_LEN = 5;
export const MAX_LEN = 120;
const EPS = 1e-6;

/** Pick the word edge nearest `target`; if it equals `current`, step to the next edge in `dir`. */
function snap(edges: number[], current: number, target: number, dir: 1 | -1): number | null {
  if (edges.length === 0) return null;
  let best = edges[0];
  for (const e of edges) if (Math.abs(e - target) < Math.abs(best - target) - EPS) best = e;
  if (Math.abs(best - current) > EPS) return best;
  let next: number | null = null;
  for (const e of edges) {
    if (dir > 0 && e > current + EPS && (next === null || e < next)) next = e;
    if (dir < 0 && e < current - EPS && (next === null || e > next)) next = e;
  }
  return next;
}

const lengthOk = (s: number, e: number) => e - s >= MIN_LEN - EPS && e - s <= MAX_LEN + EPS;

/** New start after a nudge, or null when it can't move (limits). */
export function nudgeStart(words: Word[], start: number, end: number, dir: 1 | -1): number | null {
  const last = words.length ? Math.max(...words.map((w) => w[1])) : 0;
  const edges = words.map((w) => w[0]).filter((t) => t >= 0 && t <= last);
  const next = snap(edges, start, start + dir * STEP, dir);
  if (next === null || next < 0 || next >= end || !lengthOk(next, end)) return null;
  return next;
}

/** New end after a nudge, or null when it can't move (limits). */
export function nudgeEnd(words: Word[], start: number, end: number, dir: 1 | -1): number | null {
  const last = words.length ? Math.max(...words.map((w) => w[1])) : 0;
  const edges = words.map((w) => w[1]).filter((t) => t > 0 && t <= last);
  const next = snap(edges, end, end + dir * STEP, dir);
  if (next === null || next > last + EPS || next <= start || !lengthOk(start, next)) return null;
  return next;
}

export interface ClipWord {
  i: number;
  text: string;
  original: string;
  speaker: string | null;
  edited: boolean;
  hidden: boolean;
}

/** Words inside [start, end] (by midpoint), with overrides applied. `i` indexes the full list. */
export function clipWords(
  words: Word[],
  start: number,
  end: number,
  overrides: Record<string, string> = {},
): ClipWord[] {
  const out: ClipWord[] = [];
  words.forEach((w, i) => {
    const mid = (w[0] + w[1]) / 2;
    if (mid < start || mid > end) return;
    const has = Object.prototype.hasOwnProperty.call(overrides, String(i));
    const ov = has ? overrides[String(i)] : undefined;
    const hidden = has && ov === '';
    out.push({
      i,
      text: has && !hidden ? (ov as string) : w[2],
      original: w[2],
      speaker: w[3],
      edited: has && !hidden && ov !== w[2],
      hidden,
    });
  });
  return out;
}

export interface RenderFields {
  start_s: number;
  end_s: number;
  layout: Layout;
  hook: string;
  subtitle_overrides: Record<string, string>;
}

export const renderFields = (c: Clip): RenderFields => ({
  start_s: c.start_s,
  end_s: c.end_s,
  layout: c.layout,
  hook: c.hook ?? '',
  subtitle_overrides: c.subtitle_overrides ?? {},
});

export function isRenderDirty(a: RenderFields, b: RenderFields): boolean {
  if (Math.abs(a.start_s - b.start_s) > EPS || Math.abs(a.end_s - b.end_s) > EPS) return true;
  if (a.layout !== b.layout || a.hook !== b.hook) return true;
  const ka = Object.keys(a.subtitle_overrides);
  const kb = Object.keys(b.subtitle_overrides);
  if (ka.length !== kb.length) return true;
  return ka.some((k) => a.subtitle_overrides[k] !== b.subtitle_overrides[k]);
}

/** Quote of the first (or last) few visible words. */
export function edgeQuote(words: ClipWord[], which: 'first' | 'last', n = 6): string {
  const vis = words.filter((w) => !w.hidden);
  if (!vis.length) return '';
  const pick = which === 'first' ? vis.slice(0, n) : vis.slice(-n);
  const t = pick.map((w) => w.text).join(' ');
  return which === 'first' ? `“${t}…”` : `“…${t}”`;
}
