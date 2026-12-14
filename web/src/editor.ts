import type { Clip, ClipPatch, ColdOpen, Layout, Word } from './api';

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
  /** Word timing in source seconds, for trimming. */
  t0: number;
  t1: number;
  /** Set for words outside the clip (shown dimmed, trim only). */
  context?: 'before' | 'after';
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
      t0: w[0],
      t1: w[1],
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
  skip?: [number, number][];
  cold_open?: ColdOpen | null;
}

export const renderFields = (c: Clip): RenderFields => ({
  skip: c.skip ?? [],
  cold_open: c.cold_open ?? null,
  start_s: c.start_s,
  end_s: c.end_s,
  layout: c.layout,
  hook: c.hook ?? '',
  subtitle_overrides: c.subtitle_overrides ?? {},
});

export function skipChanged(a: RenderFields, b: RenderFields): boolean {
  const x = a.skip ?? [];
  const y = b.skip ?? [];
  return x.length !== y.length || x.some((r, i) => Math.abs(r[0] - y[i][0]) > EPS || Math.abs(r[1] - y[i][1]) > EPS);
}

export function coldOpenChanged(a: RenderFields, b: RenderFields): boolean {
  const x = a.cold_open ?? null;
  const y = b.cold_open ?? null;
  if (!x || !y) return x !== y;
  return Math.abs(x.start - y.start) > EPS || Math.abs(x.end - y.end) > EPS || x.mode !== y.mode;
}

/** The PATCH body: today's fields, plus skip / cold_open only when they changed. */
export function buildPatch(orig: RenderFields, draft: RenderFields): ClipPatch {
  const { skip, cold_open, ...rest } = draft;
  const p: ClipPatch = { ...rest };
  if (skipChanged(orig, draft)) p.skip = skip ?? [];
  if (coldOpenChanged(orig, draft)) p.cold_open = cold_open ?? null;
  return p;
}

export function isRenderDirty(a: RenderFields, b: RenderFields): boolean {
  if (Math.abs(a.start_s - b.start_s) > EPS || Math.abs(a.end_s - b.end_s) > EPS) return true;
  if (a.layout !== b.layout || a.hook !== b.hook) return true;
  if (skipChanged(a, b) || coldOpenChanged(a, b)) return true;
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

const endsSentence = (t: string) => /[.?!…]["')\]”’]*$/.test(t.trim());
const midOf = (w: Word) => (w[0] + w[1]) / 2;

/**
 * Words just outside [start, end]: about two sentences (or `maxSec` seconds) before the start and after the end.
 * Same `i` indexing as clipWords; no overrides (context words can't be edited).
 */
export function contextWords(
  words: Word[],
  start: number,
  end: number,
  maxSec = 15,
): { before: ClipWord[]; after: ClipWord[] } {
  const mk = (j: number, context: 'before' | 'after'): ClipWord => ({
    i: j, text: words[j][2], original: words[j][2], speaker: words[j][3], edited: false, hidden: false,
    t0: words[j][0], t1: words[j][1], context,
  });
  let i0 = words.findIndex((w) => midOf(w) >= start);
  if (i0 < 0) i0 = words.length;
  let i1 = -1;
  words.forEach((w, j) => { if (midOf(w) <= end) i1 = j; });

  const before: ClipWord[] = [];
  let seen = 0;
  for (let j = i0 - 1; j >= 0; j--) {
    if (start - words[j][0] > maxSec) break;
    if (j < i0 - 1 && endsSentence(words[j][2])) {
      seen++;
      if (seen >= 2) break;
    }
    before.unshift(mk(j, 'before'));
  }

  const after: ClipWord[] = [];
  seen = 0;
  for (let j = i1 + 1; j < words.length; j++) {
    if (words[j][1] - end > maxSec) break;
    after.push(mk(j, 'after'));
    if (endsSentence(words[j][2])) {
      seen++;
      if (seen >= 2) break;
    }
  }
  return { before, after };
}

export type TrimResult = { ok: true; value: number } | { ok: false; reason: string };

const checkLen = (s: number, e: number): string | null =>
  e - s < MIN_LEN - EPS ? `Clip must be at least ${MIN_LEN} s` : e - s > MAX_LEN + EPS ? `Clip can be at most ${MAX_LEN} s` : null;

/** Start the clip at this word. Needs the word to begin before the current end, and a 5 to 120 s clip. */
export function startAt(word: Word, end: number): TrimResult {
  const value = word[0];
  if (value >= end - EPS) return { ok: false, reason: 'Start must be before the end' };
  const bad = checkLen(value, end);
  return bad ? { ok: false, reason: bad } : { ok: true, value };
}

/** End the clip after this word. Needs the word to end after the current start, and a 5 to 120 s clip. */
export function endAt(word: Word, start: number): TrimResult {
  const value = word[1];
  if (value <= start + EPS) return { ok: false, reason: 'End must be after the start' };
  const bad = checkLen(start, value);
  return bad ? { ok: false, reason: bad } : { ok: true, value };
}

export const MAX_SKIPS = 4;
export type Range = [number, number];

/** Is this word (by midpoint) inside a skipped stretch? Returns the skip's index or -1. */
export function skipIndexOf(word: Word, skip: Range[]): number {
  const m = midOf(word);
  return skip.findIndex(([a, b]) => m >= a && m <= b);
}
export const inSkip = (word: Word, skip: Range[]): boolean => skipIndexOf(word, skip) >= 0;

/** Seconds of [start, end] that play: the body minus skips, plus a repeated cold open. */
export function keptLength(start: number, end: number, skip: Range[] = [], coldOpen: ColdOpen | null = null): number {
  let body = end - start;
  for (const [a, b] of skip) body -= Math.max(0, Math.min(b, end) - Math.max(a, start));
  if (coldOpen && coldOpen.mode === 'repeat') body += coldOpen.end - coldOpen.start;
  return body;
}

export type SkipResult = { ok: true; skip: Range[] } | { ok: false; reason: string };

/** Leave out the whole sentence around `wordIndex` (index into `words`). */
export function addSkipForSentence(
  words: Word[], start: number, end: number, skip: Range[], wordIndex: number,
): SkipResult {
  const inClip: number[] = [];
  words.forEach((w, i) => { const m = midOf(w); if (m >= start && m <= end) inClip.push(i); });
  const at = inClip.indexOf(wordIndex);
  if (at < 0) return { ok: false, reason: 'That word is not in the clip' };
  let a = at;
  while (a > 0 && !endsSentence(words[inClip[a - 1]][2])) a--;
  let b = at;
  while (b < inClip.length - 1 && !endsSentence(words[inClip[b]][2])) b++;
  if (a === 0) return { ok: false, reason: "The first sentence can't be skipped" };
  if (b === inClip.length - 1) return { ok: false, reason: "The last sentence can't be skipped" };
  const prev = words[inClip[a - 1]];
  const first = words[inClip[a]];
  const last = words[inClip[b]];
  const next = words[inClip[b + 1]];
  const from = Math.min((prev[1] + first[0]) / 2, first[0]);
  const to = Math.max((last[1] + next[0]) / 2, last[1]);
  const merged: Range[] = [];
  for (const r of [...skip, [from, to] as Range].sort((x, y) => x[0] - y[0])) {
    const top = merged[merged.length - 1];
    if (top && r[0] <= top[1] + EPS) top[1] = Math.max(top[1], r[1]);
    else merged.push([r[0], r[1]]);
  }
  if (merged.length > MAX_SKIPS) return { ok: false, reason: `You can skip up to ${MAX_SKIPS} parts` };
  if (keptLength(start, end, merged) < MIN_LEN - EPS) return { ok: false, reason: `The clip would be under ${MIN_LEN} s` };
  return { ok: true, skip: merged };
}

export function removeSkip(skip: Range[], index: number): Range[] {
  return skip.filter((_, i) => i !== index);
}

/** The words of a cold open as a short quote (about `max` characters). */
export function coldOpenQuote(words: Word[], co: ColdOpen, max = 80): string {
  const t = words.filter((w) => { const m = midOf(w); return m >= co.start && m <= co.end; }).map((w) => w[2]).join(' ');
  return t.length > max ? `${t.slice(0, max - 1).trimEnd()}…` : t;
}
