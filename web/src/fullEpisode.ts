import type { EditCut, EditMeta, Word } from './api';

/** Stage order for the step indicator. */
export const EDIT_STAGES = ['downloading', 'transcribing', 'cutting', 'rendering', 'writing', 'uploading'] as const;

const STAGE_WORDS: Record<string, string> = {
  downloading: 'Getting the video',
  transcribing: 'Transcribing the audio',
  cutting: 'Cutting pauses and fillers',
  rendering: 'Rendering the video',
  writing: 'Writing the title and chapters',
  uploading: 'Saving the finished video',
};

export function stageLabel(status: string, stage: string | null): string {
  if (status === 'queued') return 'Waiting for the home computer';
  return (stage && STAGE_WORDS[stage]) || 'Starting';
}

/** 1-based step and total for the step indicator; 0 when not started. */
export function stageStep(stage: string | null): { step: number; total: number } {
  const i = stage ? EDIT_STAGES.indexOf(stage as (typeof EDIT_STAGES)[number]) : -1;
  return { step: i + 1, total: EDIT_STAGES.length };
}

export const ESTIMATE_TEXT =
  'Rendering a 1-hour episode takes about 30 to 75 minutes on the home computer. You can close the app; it sends a notification when the video is ready.';

/** m:ss, or h:mm:ss from one hour. */
export function clock(sec: number): string {
  const s = Math.max(0, Math.round(sec));
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const r = s % 60;
  const ss = String(r).padStart(2, '0');
  return h > 0 ? `${h}:${String(m).padStart(2, '0')}:${ss}` : `${m}:${ss}`;
}

/** Parse "m:ss" or "h:mm:ss" (a bare number counts as seconds). Null when invalid. */
export function parseClock(text: string): number | null {
  const t = text.trim();
  if (!/^\d+(:\d{1,2}){0,2}$/.test(t)) return null;
  const parts = t.split(':').map(Number);
  if (parts.length > 1 && parts.slice(1).some((p) => p > 59)) return null;
  return parts.reduce((acc, p) => acc * 60 + p, 0);
}

/** Merge the cuts that are really removed (not restored) into sorted, non-overlapping ranges. */
export function activeRanges(cuts: EditCut[]): [number, number][] {
  const r = cuts
    .filter((c) => !c.restored && c.end > c.start)
    .map((c): [number, number] => [c.start, c.end])
    .sort((a, b) => a[0] - b[0]);
  const out: [number, number][] = [];
  for (const [s, e] of r) {
    const last = out[out.length - 1];
    if (last && s <= last[1]) last[1] = Math.max(last[1], e);
    else out.push([s, e]);
  }
  return out;
}

/** Source time to time in the edited video: subtract the cut time before t. */
export function toEdited(cuts: EditCut[], t: number): number {
  let removed = 0;
  for (const [s, e] of activeRanges(cuts)) {
    if (t <= s) break;
    removed += Math.min(t, e) - s;
  }
  return Math.max(0, t - removed);
}

/** Where the player should start for a cut: 3 s before the join. */
export const seekTarget = (editedAt: number) => Math.max(0, editedAt - 3);

export type CutKind = 'pause' | 'filler' | 'retake' | 'tangent';

export interface CutGroup {
  kind: CutKind;
  title: string;
  cuts: EditCut[];
  count: number;
  saved: number;
}

const GROUPS: { kind: CutKind; title: string }[] = [
  { kind: 'pause', title: 'Pauses' },
  { kind: 'filler', title: 'Fillers' },
  { kind: 'retake', title: 'Retakes' },
  { kind: 'tangent', title: 'Off-topic stretches' },
];

/** Counts and seconds saved cover cuts that are in effect. `desired` (restored ids) overrides the flags. */
export function groupCuts(cuts: EditCut[], restored?: ReadonlySet<string>): CutGroup[] {
  return GROUPS.map(({ kind, title }) => {
    const list = cuts.filter((c) => c.kind === kind).sort((a, b) => a.start - b.start);
    const active = list.filter((c) => !(restored ? restored.has(c.id) : c.restored));
    return {
      kind,
      title,
      cuts: list,
      count: active.length,
      saved: active.reduce((a, c) => a + (c.end - c.start), 0),
    };
  }).filter((g) => g.cuts.length > 0);
}

export function cutLabel(c: EditCut): string {
  const len = c.end - c.start;
  if (c.kind === 'pause') return `${len.toFixed(1)} s pause`;
  if (c.kind === 'retake') return c.text ? `Retake: “${c.text}”` : `${len.toFixed(1)} s retake`;
  if (c.kind === 'tangent') return `${Math.round(len)} s off-topic${c.text ? `: ${c.text}` : ''}`;
  return c.text ? `“${c.text}”` : `${len.toFixed(1)} s filler`;
}

export function summaryLine(sourceDuration: number, duration: number, cuts: EditCut[]): string {
  const active = cuts.filter((c) => !c.restored);
  const pauses = active.filter((c) => c.kind === 'pause').length;
  const fillers = active.filter((c) => c.kind === 'filler').length;
  const retakes = active.filter((c) => c.kind === 'retake').length;
  const diff = Math.max(0, sourceDuration - duration);
  const shorter = diff < 60 ? `${Math.round(diff)} s` : `${Math.round(diff / 60)} min`;
  const parts: string[] = [];
  if (pauses) parts.push(`${pauses} ${pauses === 1 ? 'pause' : 'pauses'}`);
  if (fillers) parts.push(`${fillers} ${fillers === 1 ? 'filler' : 'fillers'}`);
  if (retakes) parts.push(`${retakes} ${retakes === 1 ? 'retake' : 'retakes'}`);
  const what = parts.length ? `: ${parts.join(', ')} cut` : '';
  return `${clock(sourceDuration)} → ${clock(duration)}, ${shorter} shorter${what}`;
}

/** Cuts whose restored state differs from what is in the rendered video. */
export function changedCount(cuts: EditCut[], restored: ReadonlySet<string>): number {
  return cuts.filter((c) => restored.has(c.id) !== !!c.restored).length;
}

export function initialRestored(cuts: EditCut[], saved: string[]): Set<string> {
  return new Set([...saved, ...cuts.filter((c) => c.restored).map((c) => c.id)]);
}

export function restoreNote(n: number): string {
  return `${n} ${n === 1 ? 'cut' : 'cuts'} changed`;
}

// Chapters

export interface ChapterRow {
  time: string;
  title: string;
}

export const MIN_CHAPTER_GAP = 10;

export function toRows(chapters: { at: number; title: string }[]): ChapterRow[] {
  return chapters.map((c) => ({ time: clock(c.at), title: c.title }));
}

export function sortRows(rows: ChapterRow[]): ChapterRow[] {
  const key = (r: ChapterRow) => parseClock(r.time) ?? Number.MAX_SAFE_INTEGER;
  return rows.map((r, i) => ({ r, i })).sort((a, b) => key(a.r) - key(b.r) || a.i - b.i).map((x) => x.r);
}

/** One error (or null) per row, in the order given; rows should be sorted first. */
export function chapterErrors(rows: ChapterRow[], duration: number): (string | null)[] {
  let prev: number | null = null;
  return rows.map((r, i) => {
    const at = parseClock(r.time);
    if (at === null) return 'Use m:ss or h:mm:ss';
    if (!r.title.trim()) return 'Add a title';
    if (i === 0 && at !== 0) return 'The first chapter must start at 0:00';
    if (duration > 0 && at >= duration) return `Must be before the end (${clock(duration)})`;
    const err = prev !== null && at - prev < MIN_CHAPTER_GAP ? 'Chapters need to be at least 10 s apart' : null;
    prev = at;
    return err;
  });
}

export function rowsToChapters(rows: ChapterRow[]): { at: number; title: string }[] {
  return rows.map((r) => ({ at: parseClock(r.time) ?? 0, title: r.title.trim() }));
}

export function hashtags(tags: string[]): string {
  return tags
    .map((t) => t.replace(/[^\p{L}\p{N}_]+/gu, ''))
    .filter(Boolean)
    .map((t) => `#${t}`)
    .join(' ');
}

/** Summary, blank line, chapter lines, blank line, hashtags. */
export function descriptionText(summary: string, chapters: { at: number; title: string }[], tags: string[]): string {
  const blocks: string[] = [];
  if (summary.trim()) blocks.push(summary.trim());
  if (chapters.length) blocks.push(chapters.map((c) => `${clock(c.at)} ${c.title}`).join('\n'));
  const h = hashtags(tags);
  if (h) blocks.push(h);
  return blocks.join('\n\n');
}

export interface MetaDraft {
  title: string;
  summary: string;
  rows: ChapterRow[];
}

export function draftFromMeta(m: EditMeta): MetaDraft {
  return { title: m.title, summary: m.summary, rows: toRows(m.chapters) };
}

export function isDirty(a: MetaDraft, b: MetaDraft): boolean {
  return JSON.stringify(a) !== JSON.stringify(b);
}

export function editStatusWord(status: string | undefined, stage?: string | null): string | null {
  switch (status) {
    case 'queued':
      return 'Queued';
    case 'processing':
      return stage ? stageLabel(status, stage) : 'Working';
    case 'ready':
      return 'Ready';
    case 'failed':
      return 'Failed';
    default:
      return null;
  }
}

// Transcript with cuts (text-based review)

export interface WordToken {
  type: 'word';
  i: number;
  text: string;
  start: number;
  end: number;
  speaker: string | null;
  cutId?: string;
  /** Kind of the cut this word belongs to ('filler' or 'retake'). */
  cutKind?: 'filler' | 'retake';
  cut: boolean;
}

export interface PauseToken {
  type: 'pause';
  cutId: string;
  start: number;
  end: number;
  seconds: number;
  cut: boolean;
}

/** An off-topic stretch (kind 'tangent'): its words are grouped so a cut one can collapse into one block. */
export interface TangentToken {
  type: 'tangent';
  cutId: string;
  start: number;
  end: number;
  seconds: number;
  reason: string;
  cut: boolean;
  words: WordToken[];
}

export type TranscriptToken = WordToken | PauseToken | TangentToken;

export interface Paragraph {
  speaker: string | null;
  tokens: TranscriptToken[];
}

export const PARAGRAPH_GAP = 1.5;

/**
 * Words and pauses in source-time order. A word inside a filler cut (midpoint within it) carries that cut's id;
 * a pause cut becomes a pause token at its start. `cut` is false once the cut id is in `restored`.
 */
export function transcriptWithCuts(
  words: readonly Word[],
  cuts: readonly EditCut[],
  restored: ReadonlySet<string>,
): TranscriptToken[] {
  const fillers = cuts.filter((c) => c.kind === 'filler' || c.kind === 'retake').sort((a, b) => a.start - b.start);
  const pauses = cuts.filter((c) => c.kind === 'pause').sort((a, b) => a.start - b.start);
  const tangents = cuts.filter((c) => c.kind === 'tangent').sort((a, b) => a.start - b.start);
  const out: TranscriptToken[] = [];
  let p = 0;
  let f = 0;
  let g = 0;
  let open: TangentToken | null = null;
  const pushPause = (c: EditCut) =>
    out.push({ type: 'pause', cutId: c.id, start: c.start, end: c.end, seconds: c.end - c.start, cut: !restored.has(c.id) });
  words.forEach(([start, end, text, speaker], i) => {
    while (p < pauses.length && pauses[p].start <= start) pushPause(pauses[p++]);
    const mid = (start + end) / 2;
    while (g < tangents.length && tangents[g].end <= mid) g++;
    const tg = g < tangents.length && tangents[g].start <= mid && mid < tangents[g].end ? tangents[g] : null;
    while (f < fillers.length && fillers[f].end <= mid) f++;
    const hit = f < fillers.length && fillers[f].start <= mid && mid < fillers[f].end ? fillers[f] : null;
    const t: WordToken = { type: 'word', i, text, start, end, speaker, cut: false };
    if (hit) {
      t.cutId = hit.id;
      t.cutKind = hit.kind === 'retake' ? 'retake' : 'filler';
      t.cut = !restored.has(hit.id);
    }
    if (tg) {
      if (!open || open.cutId !== tg.id) {
        open = {
          type: 'tangent', cutId: tg.id, start: tg.start, end: tg.end, seconds: tg.end - tg.start,
          reason: tg.text, cut: !restored.has(tg.id), words: [],
        };
        out.push(open);
      }
      open.words.push(t);
      return;
    }
    open = null;
    out.push(t);
  });
  while (p < pauses.length) pushPause(pauses[p++]);
  return out;
}

/** New paragraph on a speaker change or a gap over 1.5 s between words. */
export function paragraphs(tokens: readonly TranscriptToken[]): Paragraph[] {
  const out: Paragraph[] = [];
  let cur: Paragraph | null = null;
  let lastEnd = 0;
  for (const t of tokens) {
    if (t.type === 'pause' || t.type === 'tangent') {
      if (t.type === 'tangent') lastEnd = t.end;
      if (!cur) {
        cur = { speaker: null, tokens: [] };
        out.push(cur);
      }
      cur.tokens.push(t);
      continue;
    }
    const spoke = cur !== null && cur.speaker !== null && t.speaker !== null && t.speaker !== cur.speaker;
    const gap = cur !== null && lastWordSeen(cur) && t.start - lastEnd > PARAGRAPH_GAP;
    if (!cur || spoke || gap) {
      cur = { speaker: t.speaker, tokens: [] };
      out.push(cur);
    } else if (cur.speaker === null) {
      cur.speaker = t.speaker;
    }
    cur.tokens.push(t);
    lastEnd = t.end;
  }
  return out;
}

const lastWordSeen = (p: Paragraph) => p.tokens.some((t) => t.type === 'word');

/** "Speaker 1" for diarization labels like SPEAKER_00; other labels are kept. */
export function speakerLabel(s: string | null): string {
  if (!s) return '';
  const m = /^speaker[_ ]?0*(\d+)$/i.exec(s);
  return m ? `Speaker ${Number(m[1]) + 1}` : s;
}

/** "6 min 12 s", "45 s". */
export function savedText(sec: number): string {
  const s = Math.max(0, Math.round(sec));
  const m = Math.floor(s / 60);
  return m > 0 ? `${m} min ${s % 60} s` : `${s} s`;
}

/** Live counts and seconds saved for cuts in effect (not restored). */
export function cutTotals(cuts: readonly EditCut[], restored: ReadonlySet<string>) {
  let fillers = 0;
  let retakes = 0;
  let pauses = 0;
  let tangents = 0;
  let saved = 0;
  for (const c of cuts) {
    if (restored.has(c.id)) continue;
    if (c.kind === 'filler') fillers++;
    else if (c.kind === 'pause') pauses++;
    else if (c.kind === 'retake') retakes++;
    else tangents++;
    saved += Math.max(0, c.end - c.start);
  }
  return { fillers, pauses, retakes, tangents, saved };
}
