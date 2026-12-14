import type { Word } from './api';

export const GLOSSARY_KEY_MAX = 60;

const LEAD = /^[^\p{L}\p{N}]+/u;
const TRAIL = /[^\p{L}\p{N}]+$/u;

/** A word without the punctuation around it ("Jo," becomes "Jo"). */
export const core = (t: string): string => t.replace(LEAD, '').replace(TRAIL, '');
const lead = (t: string): string => t.match(LEAD)?.[0] ?? '';
const trail = (t: string): string => (core(t) ? t.match(TRAIL)?.[0] ?? '' : '');
const tokens = (s: string): string[] => s.trim().split(/\s+/).filter(Boolean);

export interface GlossaryEntry { heard: string; written: string }

/**
 * After a caption fix: should we offer "always write it this way"? Yes when 1 to 3 words changed into
 * non-empty text that differs (a change of case counts). Punctuation around the words is ignored.
 */
export function glossaryOffer(beforeWords: string[], afterText: string): GlossaryEntry | null {
  if (beforeWords.length < 1 || beforeWords.length > 3) return null;
  const heard = tokens(beforeWords.map(core).join(' ')).join(' ');
  const written = tokens(afterText.split(/\s+/).map(core).join(' ')).join(' ');
  if (!heard || !written || heard === written) return null;
  if (heard.length > GLOSSARY_KEY_MAX || written.length > GLOSSARY_KEY_MAX) return null;
  return { heard, written };
}

type Compiled = { key: string[]; written: string[] };

function compile(glossary: Record<string, string>): Compiled[] {
  const byKey = new Map<string, Compiled>();
  for (const [k, v] of Object.entries(glossary)) {
    const key = tokens(k).map((t) => core(t).toLowerCase());
    const written = tokens(v);
    if (!key.length || key.some((t) => !t) || !written.length) continue;
    byKey.set(key.join(' '), { key, written });
  }
  // longest key first, so it wins on overlap
  return [...byKey.values()].sort((a, b) => b.key.length - a.key.length);
}

/** How many words starting at `i` match this key, or 0. */
function matchAt(texts: string[], i: number, key: string[]): number {
  if (i + key.length > texts.length) return 0;
  return key.every((k, j) => core(texts[i + j]).toLowerCase() === k) ? key.length : 0;
}

/**
 * Same rules as the pipeline's glossary step: whole-word, case-insensitive, one or more words, punctuation
 * around the match is kept, the longest key wins. Timing: same count maps one-to-one; fewer words end at the
 * last matched word; more words share the last matched word's time. Speaker is the first matched word's.
 */
export function applyGlossary(words: Word[], glossary: Record<string, string>): Word[] {
  const entries = compile(glossary);
  if (!entries.length) return words;
  const texts = words.map((w) => w[2]);
  const out: Word[] = [];
  let i = 0;
  while (i < words.length) {
    let hit: { n: number; e: Compiled } | null = null;
    for (const e of entries) {
      const n = matchAt(texts, i, e.key);
      if (n) { hit = { n, e }; break; }
    }
    if (!hit) { out.push(words[i]); i++; continue; }
    const { n, e } = hit;
    const matched = words.slice(i, i + n);
    const m = e.written.length;
    const lp = lead(matched[0][2]);
    const tp = trail(matched[n - 1][2]);
    const speaker = matched[0][3];
    const text = (j: number) => (j === 0 ? lp : '') + e.written[j] + (j === m - 1 ? tp : '');
    for (let j = 0; j < m; j++) {
      let t0: number, t1: number;
      if (m <= n) {
        t0 = matched[j][0];
        t1 = j === m - 1 ? matched[n - 1][1] : matched[j][1];
      } else if (j < n - 1) {
        [t0, t1] = [matched[j][0], matched[j][1]];
      } else {
        const last = matched[n - 1];
        const parts = m - n + 1;
        const step = (last[1] - last[0]) / parts;
        const k = j - (n - 1);
        t0 = last[0] + step * k;
        t1 = k === parts - 1 ? last[1] : last[0] + step * (k + 1);
      }
      out.push([t0, t1, text(j), speaker]);
    }
    i += n;
  }
  return out;
}

/**
 * Subtitle overrides for the other places in a clip where `heard` appears. `range` is the [first, last] word
 * index of the clip; words that already have an override are left alone. The first word of a match gets the
 * new text (with its punctuation); any further matched words are hidden.
 */
export function overridesForEntry(
  words: Word[],
  range: [number, number],
  overrides: Record<string, string>,
  entry: GlossaryEntry,
): { overrides: Record<string, string>; fixed: number } {
  const key = tokens(entry.heard).map((t) => core(t).toLowerCase());
  const next = { ...overrides };
  if (!key.length || !entry.written.trim()) return { overrides, fixed: 0 };
  const texts = words.map((w) => w[2]);
  let fixed = 0;
  let i = range[0];
  while (i <= range[1] && i < words.length) {
    const n = matchAt(texts, i, key);
    const free = n > 0 && Array.from({ length: n }, (_, j) => String(i + j)).every((k) => !(k in next));
    if (!free) { i++; continue; }
    next[String(i)] = lead(texts[i]) + entry.written.trim() + trail(texts[i + n - 1]);
    for (let j = 1; j < n; j++) next[String(i + j)] = '';
    fixed++;
    i += n;
  }
  return { overrides: next, fixed };
}

/** "Dec 14" for a posted time; empty when it cannot be read. */
export function postedDate(iso: string | null | undefined): string {
  if (!iso) return '';
  const d = new Date(iso);
  return Number.isNaN(d.getTime()) ? '' : d.toLocaleDateString('en-US', { month: 'short', day: 'numeric' });
}

export const postedLabel = (iso: string | null | undefined): string => {
  const d = postedDate(iso);
  return d ? `Posted · ${d}` : 'Posted';
};
