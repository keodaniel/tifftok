import type { GlossaryRow, Hosts, Layout, Seat, Show, ShowDraft, ShowHost, ShowPayload } from './api';

export const MAX_HOSTS = 6;
export const NAME_MAX = 40;
export const END_TEXT_MAX = 80;
export const TEXT_MAX = 500;
export const CATEGORY_MAX = 20;
export const CATEGORIES_MIN = 2;
export const CATEGORIES_MAX = 8;
export const HASHTAGS_MAX = 10;
export const BANNED_MAX = 30;
export const BANNED_LEN = 40;
export const TITLE_EXAMPLES_MAX = 5;
export const TITLE_EXAMPLE_LEN = 100;
export const GLOSSARY_MAX = 200;
export const GLOSSARY_LEN = 60;
export const COUNT_RANGE = [1, 15] as const;
export const MIN_LEN_RANGE = [10, 90] as const;
export const MAX_LEN_LIMIT = 120;

export const DEFAULT_CATEGORIES = ['advice', 'opinion', 'story', 'funny', 'other'];

/** Shown until (or if) the shows fail to load. Same defaults as the API. */
export const DEFAULT_SHOW: Show = {
  id: 'default',
  name: 'My podcast',
  hosts: [
    { name: 'Host 1', seat: 'left' },
    { name: 'Host 2', seat: 'right' },
  ],
  brand: {
    caption_font: 'Anton',
    caption_color: 'FFFFFF',
    caption_highlight: 'FFD60A',
    caption_uppercase: true,
    hook_title: true,
    hook_font: 'Anton',
    hook_color: 'FFFFFF',
    hook_box: '1C1C1E',
    end_text: '',
  },
  ai: {
    about: '', tone: '', categories: DEFAULT_CATEGORIES, hashtags: [], keep: '', cut: '',
    audience: '', banned_words: [], title_examples: [], avoid: '',
  },
  clips: { count: 5, min_len: 20, max_len: 60, layout: 'active_speaker' },
  glossary: {},
};

export const LAYOUT_CHOICES: { value: Layout; label: string }[] = [
  { value: 'active_speaker', label: 'Speaker' },
  { value: 'split', label: 'Split' },
  { value: 'wide', label: 'Wide' },
];

export const SEAT_CHOICES: { value: Seat | null; label: string }[] = [
  { value: 'left', label: 'Left' },
  { value: 'right', label: 'Right' },
  { value: null, label: 'Off camera' },
];

export const COLOR_PRESETS = {
  text: ['FFFFFF', 'FFD60A', 'F2F2F7', '30D158', '64D2FF', 'FF9F0A'],
  highlight: ['FFD60A', 'FF453A', '30D158', '0A84FF', 'BF5AF2', 'FF9F0A', 'FF375F'],
  box: ['1C1C1E', '000000', 'FFFFFF', '9B1FF2', '0A84FF', 'FF453A'],
} as const;

// ---- colours ------------------------------------------------------------------------------

const HEX6 = /^[0-9a-fA-F]{6}$/;

/** "#ff0" is not valid; "#FF00AA" or "ff00aa" become "FF00AA". Null when it is not a 6-digit hex. */
export function normalizeHex(raw: string): string | null {
  const t = raw.trim().replace(/^#/, '');
  return HEX6.test(t) ? t.toUpperCase() : null;
}

/** Keep only what could be part of a hex colour while typing. */
export const cleanHexInput = (raw: string) => raw.replace(/[^0-9a-fA-F]/g, '').slice(0, 6).toUpperCase();

export const cssColor = (hex: string) => `#${normalizeHex(hex) ?? '000000'}`;

/** Black or white, whichever reads better on this colour. */
export function contrastText(hex: string): string {
  const h = normalizeHex(hex) ?? '000000';
  const [r, g, b] = [0, 2, 4].map((i) => parseInt(h.slice(i, i + 2), 16));
  return (0.299 * r + 0.587 * g + 0.114 * b) / 255 > 0.6 ? '000000' : 'FFFFFF';
}

// ---- hosts and seats ------------------------------------------------------------------------

/** Names of the two framed seats; the first host on a seat wins, else "Host 1" / "Host 2". */
export function seatNames(show: Pick<Show, 'hosts'> | null | undefined): Hosts {
  const hosts = show?.hosts ?? DEFAULT_SHOW.hosts;
  const on = (seat: Seat, fallback: string) => hosts.find((h) => h.seat === seat)?.name.trim() || fallback;
  return { left: on('left', 'Host 1'), right: on('right', 'Host 2') };
}

/** Hosts who are named but never framed, in the show's order. */
export const offCameraNames = (show: Pick<Show, 'hosts'> | null | undefined): string[] =>
  (show?.hosts ?? []).filter((h) => h.seat === null).map((h) => h.name.trim()).filter(Boolean);

/** Give `seat` to host `i`; whoever held it moves off camera, so a seat never has two hosts. */
export function assignSeat(hosts: ShowHost[], i: number, seat: Seat | null): ShowHost[] {
  return hosts.map((h, j) => {
    if (j === i) return { ...h, seat };
    return seat !== null && h.seat === seat ? { ...h, seat: null } : h;
  });
}

/** A new host takes the first free seat, else sits off camera. */
export function addHost(hosts: ShowHost[]): ShowHost[] {
  if (hosts.length >= MAX_HOSTS) return hosts;
  const seat = (['left', 'right'] as Seat[]).find((s) => !hosts.some((h) => h.seat === s)) ?? null;
  return [...hosts, { name: `Host ${hosts.length + 1}`, seat }];
}

export function removeHost(hosts: ShowHost[], i: number): ShowHost[] {
  return hosts.length <= 1 ? hosts : hosts.filter((_, j) => j !== i);
}

// ---- chips --------------------------------------------------------------------------------

export type ChipResult = { list: string[]; error: string | null };

/** Add a category: lowercase words, at most 20 characters, 2-8 in all, no duplicates. */
export function addCategory(list: string[], raw: string): ChipResult {
  const v = raw.trim().toLowerCase().replace(/\s+/g, ' ');
  if (!v) return { list, error: null };
  if (v.length > CATEGORY_MAX) return { list, error: `Keep it to ${CATEGORY_MAX} characters.` };
  if (list.includes(v)) return { list, error: 'Already in the list.' };
  if (list.length >= CATEGORIES_MAX) return { list, error: `Up to ${CATEGORIES_MAX} categories.` };
  // "other" stays last.
  const rest = list.filter((c) => c !== 'other');
  return { list: [...rest, v, 'other'], error: null };
}

export const removeCategory = (list: string[], c: string): string[] => (c === 'other' ? list : list.filter((x) => x !== c));

/** Add hashtags: "#Growth" becomes "growth"; words only, up to 10. */
export function addHashtag(list: string[], raw: string): ChipResult {
  const v = raw.trim().replace(/^#+/, '').replace(/\s+/g, '').toLowerCase();
  if (!v) return { list, error: null };
  if (!/^[\p{L}\p{N}_]+$/u.test(v)) return { list, error: 'Letters and numbers only.' };
  if (list.includes(v)) return { list, error: 'Already in the list.' };
  if (list.length >= HASHTAGS_MAX) return { list, error: `Up to ${HASHTAGS_MAX} hashtags.` };
  return { list: [...list, v], error: null };
}

/** Words to never use: free text up to 40 characters, no duplicates (any case), up to 30. */
export function addBannedWord(list: string[], raw: string): ChipResult {
  const v = raw.trim().replace(/^#+/, '').replace(/\s+/g, ' ');
  if (!v) return { list, error: null };
  if (v.length > BANNED_LEN) return { list, error: `Keep it to ${BANNED_LEN} characters.` };
  if (list.some((x) => x.toLowerCase() === v.toLowerCase())) return { list, error: 'Already in the list.' };
  if (list.length >= BANNED_MAX) return { list, error: `Up to ${BANNED_MAX} words.` };
  return { list: [...list, v], error: null };
}

// ---- titles you liked, names and spellings ---------------------------------------------------

export const addTitleExample = (list: string[]): string[] => (list.length >= TITLE_EXAMPLES_MAX ? list : [...list, '']);

export const addGlossaryRow = (rows: GlossaryRow[]): GlossaryRow[] =>
  rows.length >= GLOSSARY_MAX ? rows : [...rows, { heard: '', written: '' }];

export const glossaryToRows = (g: Record<string, string> | undefined): GlossaryRow[] =>
  Object.entries(g ?? {}).map(([heard, written]) => ({ heard, written }));

/** Trimmed rows with both sides filled become a map; keys are unique ignoring case (the last row wins). */
export function rowsToGlossary(rows: GlossaryRow[]): Record<string, string> {
  const out: Record<string, string> = {};
  const at = new Map<string, string>();
  for (const r of rows) {
    const heard = r.heard.trim().replace(/\s+/g, ' ');
    const written = r.written.trim();
    if (!heard || !written) continue;
    const lower = heard.toLowerCase();
    const old = at.get(lower);
    if (old !== undefined) delete out[old];
    at.set(lower, heard);
    out[heard] = written;
  }
  return out;
}

// ---- stepper -----------------------------------------------------------------------------

export const clampInt = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, Math.round(v)));

/** "20-60 seconds" style summary for the length range. */
export const lengthSummary = (min: number, max: number) => `${min}–${max} seconds`;

// ---- validation ---------------------------------------------------------------------------

export type ShowErrors = Record<string, string>;

/** Plain-English messages keyed by field path ("name", "hosts.1.name", "clips.max_len"). Empty when valid. */
export function validateShow(d: ShowDraft): ShowErrors {
  const e: ShowErrors = {};
  const name = d.name.trim();
  if (!name) e.name = 'Give the show a name.';
  else if (name.length > NAME_MAX) e.name = `Keep the name to ${NAME_MAX} characters.`;

  if (d.hosts.length < 1) e.hosts = 'Add at least one host.';
  else if (d.hosts.length > MAX_HOSTS) e.hosts = `A show can have up to ${MAX_HOSTS} hosts.`;
  const seen = new Set<string>();
  d.hosts.forEach((h, i) => {
    const n = h.name.trim();
    if (!n) e[`hosts.${i}.name`] = 'Name this host.';
    else if (n.length > NAME_MAX) e[`hosts.${i}.name`] = `Keep it to ${NAME_MAX} characters.`;
    if (h.seat) {
      if (seen.has(h.seat)) e[`hosts.${i}.seat`] = `Someone else is already on the ${h.seat}.`;
      seen.add(h.seat);
    }
  });

  for (const k of ['caption_color', 'caption_highlight', 'hook_box'] as const) {
    if (!normalizeHex(d.brand[k])) e[`brand.${k}`] = 'Use a 6-digit colour like FFD60A.';
  }
  if (d.brand.end_text.length > END_TEXT_MAX) e['brand.end_text'] = `Keep it to ${END_TEXT_MAX} characters.`;

  for (const k of ['about', 'tone', 'keep', 'cut'] as const) {
    if (d.ai[k].length > TEXT_MAX) e[`ai.${k}`] = `Keep it to ${TEXT_MAX} characters (${d.ai[k].length} now).`;
  }
  if (d.ai.categories.length < CATEGORIES_MIN) e['ai.categories'] = `Keep at least ${CATEGORIES_MIN} categories.`;
  else if (d.ai.categories.length > CATEGORIES_MAX) e['ai.categories'] = `Up to ${CATEGORIES_MAX} categories.`;
  if (d.ai.hashtags.length > HASHTAGS_MAX) e['ai.hashtags'] = `Up to ${HASHTAGS_MAX} hashtags.`;
  for (const k of ['audience', 'avoid'] as const) {
    if (d.ai[k].length > TEXT_MAX) e[`ai.${k}`] = `Keep it to ${TEXT_MAX} characters (${d.ai[k].length} now).`;
  }
  if (d.ai.banned_words.length > BANNED_MAX) e['ai.banned_words'] = `Up to ${BANNED_MAX} words.`;
  if (d.ai.banned_words.some((w) => w.trim().length > BANNED_LEN)) e['ai.banned_words'] = `Keep each word to ${BANNED_LEN} characters.`;
  if (d.ai.title_examples.length > TITLE_EXAMPLES_MAX) e['ai.title_examples'] = `Up to ${TITLE_EXAMPLES_MAX} titles.`;
  d.ai.title_examples.forEach((t, i) => {
    if (t.trim().length > TITLE_EXAMPLE_LEN) e[`ai.title_examples.${i}`] = `Keep it to ${TITLE_EXAMPLE_LEN} characters.`;
  });
  if (d.glossary.length > GLOSSARY_MAX) e.glossary = `Up to ${GLOSSARY_MAX} names.`;
  d.glossary.forEach((r, i) => {
    const h = r.heard.trim();
    const w = r.written.trim();
    if (!h && !w) return;
    if (!h) e[`glossary.${i}.heard`] = 'What does the transcript say?';
    else if (h.length > GLOSSARY_LEN) e[`glossary.${i}.heard`] = `Keep it to ${GLOSSARY_LEN} characters.`;
    if (!w) e[`glossary.${i}.written`] = 'How should it be written?';
    else if (w.length > GLOSSARY_LEN) e[`glossary.${i}.written`] = `Keep it to ${GLOSSARY_LEN} characters.`;
  });

  const c = d.clips;
  if (!(c.count >= COUNT_RANGE[0] && c.count <= COUNT_RANGE[1])) e['clips.count'] = `Pick ${COUNT_RANGE[0]} to ${COUNT_RANGE[1]} clips.`;
  if (!(c.min_len >= MIN_LEN_RANGE[0] && c.min_len <= MIN_LEN_RANGE[1])) e['clips.min_len'] = `The shortest clip is ${MIN_LEN_RANGE[0]} to ${MIN_LEN_RANGE[1]} seconds.`;
  if (!(c.max_len > c.min_len)) e['clips.max_len'] = 'The longest clip has to be longer than the shortest.';
  else if (c.max_len > MAX_LEN_LIMIT) e['clips.max_len'] = `Clips can be at most ${MAX_LEN_LIMIT} seconds.`;
  return e;
}

/** What a save sends: trimmed names, upper-case hex. */
export function toPayload(d: ShowDraft): ShowPayload {
  return {
    name: d.name.trim(),
    hosts: d.hosts.map((h) => ({ name: h.name.trim(), seat: h.seat })),
    brand: {
      ...d.brand,
      caption_color: normalizeHex(d.brand.caption_color) ?? d.brand.caption_color,
      caption_highlight: normalizeHex(d.brand.caption_highlight) ?? d.brand.caption_highlight,
      hook_box: normalizeHex(d.brand.hook_box) ?? d.brand.hook_box,
      end_text: d.brand.end_text.trim(),
    },
    ai: {
      ...d.ai,
      about: d.ai.about.trim(),
      tone: d.ai.tone.trim(),
      keep: d.ai.keep.trim(),
      cut: d.ai.cut.trim(),
      audience: d.ai.audience.trim(),
      avoid: d.ai.avoid.trim(),
      banned_words: d.ai.banned_words.map((w) => w.trim()).filter(Boolean),
      title_examples: d.ai.title_examples.map((t) => t.trim()).filter(Boolean),
    },
    clips: d.clips,
    glossary: rowsToGlossary(d.glossary),
  };
}

export const draftOf = (s: Show): ShowDraft => ({
  name: s.name,
  hosts: s.hosts.map((h) => ({ ...h })),
  brand: { ...s.brand },
  ai: {
    ...s.ai,
    audience: s.ai.audience ?? '',
    avoid: s.ai.avoid ?? '',
    categories: [...s.ai.categories],
    hashtags: [...s.ai.hashtags],
    banned_words: [...(s.ai.banned_words ?? [])],
    title_examples: [...(s.ai.title_examples ?? [])],
  },
  clips: { ...s.clips },
  glossary: glossaryToRows(s.glossary),
});

export const sameDraft = (a: ShowDraft, b: ShowDraft) => JSON.stringify(a) === JSON.stringify(b);
