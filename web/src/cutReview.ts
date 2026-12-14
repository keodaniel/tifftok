import type { EditCut, Word } from './api';

/** Pure logic for the cut review queue: what to check, in what order, what to play, and what was decided. */

export type ReviewKind = 'retake' | 'filler' | 'pause' | 'tangent';
export type ReviewFilter = ReviewKind | 'all' | 'auto';

/** Queue order: the riskiest kinds first. */
export const KIND_ORDER: readonly ReviewKind[] = ['retake', 'filler', 'pause', 'tangent'];

const KIND_LABELS: Record<ReviewKind, [string, string]> = {
  retake: ['Retake', 'Retakes'],
  filler: ['Filler', 'Fillers'],
  pause: ['Pause', 'Pauses'],
  tangent: ['Off-topic', 'Off-topic'],
};
const KIND_NOUNS: Record<ReviewKind, [string, string]> = {
  retake: ['retake', 'retakes'],
  filler: ['filler', 'fillers'],
  pause: ['pause', 'pauses'],
  tangent: ['off-topic stretch', 'off-topic stretches'],
};

export const kindLabel = (k: ReviewKind, plural = false) => KIND_LABELS[k][plural ? 1 : 0];
export const kindNoun = (k: ReviewKind, n: number) => KIND_NOUNS[k][n === 1 ? 0 : 1];

/** Cuts without a tier (older edits) count as review. */
export const isReview = (c: EditCut) => c.tier !== 'auto';

export interface Decisions {
  /** Heard and kept as a cut. */
  reviewed: ReadonlySet<string>;
  /** Put back (by the review queue or the transcript). */
  restored: ReadonlySet<string>;
}

/** A cut counts as checked once it was kept or restored. */
export const isChecked = (id: string, d: Decisions) => d.reviewed.has(id) || d.restored.has(id);

const kindRank = (k: string) => {
  const i = KIND_ORDER.indexOf(k as ReviewKind);
  return i < 0 ? KIND_ORDER.length : i;
};

/** By kind (retakes, fillers, pauses, tangents), then by time within a kind. */
export const queueOrder = (a: EditCut, b: EditCut) => kindRank(a.kind) - kindRank(b.kind) || a.start - b.start;

/**
 * Cut ids to walk through. 'all' and the kinds hold only review-tier cuts not yet checked;
 * 'auto' holds every automatically applied cut so safe ones can be looked at too.
 */
export function buildQueue(cuts: readonly EditCut[], d: Decisions, filter: ReviewFilter = 'all'): string[] {
  return cuts
    .filter((c) => {
      if (filter === 'auto') return !isReview(c);
      if (!isReview(c) || isChecked(c.id, d)) return false;
      return filter === 'all' || c.kind === filter;
    })
    .sort(queueOrder)
    .map((c) => c.id);
}

export interface QueueCounts {
  byKind: Record<ReviewKind, number>;
  /** Review-tier cuts still to check. */
  toCheck: number;
  /** Cuts applied automatically. */
  auto: number;
}

export function queueCounts(cuts: readonly EditCut[], d: Decisions): QueueCounts {
  const byKind: Record<ReviewKind, number> = { retake: 0, filler: 0, pause: 0, tangent: 0 };
  let toCheck = 0;
  let auto = 0;
  for (const c of cuts) {
    if (!isReview(c)) auto++;
    else if (!isChecked(c.id, d) && c.kind in byKind) {
      byKind[c.kind]++;
      toCheck++;
    }
  }
  return { byKind, toCheck, auto };
}

/** "41 min", "35 s", "1 h 12 min". */
export function savedLabel(sec: number): string {
  const s = Math.max(0, Math.round(sec));
  if (s < 60) return `${s} s`;
  const m = Math.round(s / 60);
  return m >= 60 ? `${Math.floor(m / 60)} h${m % 60 ? ` ${m % 60} min` : ''}` : `${m} min`;
}

/** Seconds removed by cuts still in effect. */
export const savedSeconds = (cuts: readonly EditCut[], restored: ReadonlySet<string>) =>
  cuts.reduce((a, c) => (restored.has(c.id) ? a : a + Math.max(0, c.end - c.start)), 0);

export interface ProgressInfo {
  total: number;
  checked: number;
  text: string;
}

/** "18 of 64 checked · 41 min saved". */
export function reviewProgress(cuts: readonly EditCut[], d: Decisions): ProgressInfo {
  const review = cuts.filter(isReview);
  const checked = review.filter((c) => isChecked(c.id, d)).length;
  return {
    total: review.length,
    checked,
    text: `${checked} of ${review.length} checked · ${savedLabel(savedSeconds(cuts, d.restored))} saved`,
  };
}

export interface CardSummary {
  toCheck: number;
  auto: number;
  saved: string;
  allChecked: boolean;
}

/** Numbers for the review card above the transcript. */
export function cardSummary(cuts: readonly EditCut[], d: Decisions): CardSummary {
  const { toCheck, auto } = queueCounts(cuts, d);
  return { toCheck, auto, saved: savedLabel(savedSeconds(cuts, d.restored)), allChecked: toCheck === 0 };
}

// Playback plan

export const CONTEXT_SECONDS = 2;
/** The cut is played at this volume when "Hear what's cut" is on. */
export const CUT_VOLUME = 0.25;
/** A long cut (an off-topic stretch) is auditioned for this long, then skipped. */
export const CUT_AUDITION_MAX = 6;

export interface PlanSegment {
  from: number;
  to: number;
  volume: number;
  part: 'before' | 'cut' | 'after';
}

/**
 * What to play for a cut, in source time: 2 s before, the cut (skipped, or at 25% volume), 2 s after.
 * `duration` clips the tail at the end of the recording.
 */
export function playbackPlan(
  cut: Pick<EditCut, 'start' | 'end'>,
  opts: { hearCut?: boolean; duration?: number } = {},
): PlanSegment[] {
  const plan: PlanSegment[] = [];
  const bFrom = Math.max(0, cut.start - CONTEXT_SECONDS);
  if (cut.start - bFrom > 0.01) plan.push({ from: bFrom, to: cut.start, volume: 1, part: 'before' });
  if (opts.hearCut && cut.end > cut.start) {
    plan.push({ from: cut.start, to: Math.min(cut.end, cut.start + CUT_AUDITION_MAX), volume: CUT_VOLUME, part: 'cut' });
  }
  const aTo = opts.duration && opts.duration > cut.end ? Math.min(cut.end + CONTEXT_SECONDS, opts.duration) : cut.end + CONTEXT_SECONDS;
  if (aTo - cut.end > 0.01) plan.push({ from: cut.end, to: aTo, volume: 1, part: 'after' });
  return plan;
}

/** Without preview audio: the edited video around the join, one segment in edited time. */
export function joinPlan(editedAt: number, duration?: number): PlanSegment[] {
  const from = Math.max(0, editedAt - CONTEXT_SECONDS);
  const to = duration && duration > editedAt ? Math.min(editedAt + CONTEXT_SECONDS, duration) : editedAt + CONTEXT_SECONDS;
  return [{ from, to, volume: 1, part: 'before' }];
}

export type PlanStep =
  | { type: 'play'; index: number; volume: number }
  | { type: 'seek'; index: number; to: number; volume: number }
  | { type: 'end' };

const EARLY = 0.05;

/**
 * Decide what the player does at time `t`: keep playing (with the segment's volume), jump to the next segment,
 * or stop. `lead` ends a segment slightly early to make up for polling latency.
 */
export function planStep(plan: readonly PlanSegment[], t: number, lead = 0): PlanStep {
  for (let i = 0; i < plan.length; i++) {
    const s = plan[i];
    if (t >= s.to - lead) continue;
    if (t < s.from - EARLY) return { type: 'seek', index: i, to: s.from, volume: s.volume };
    return { type: 'play', index: i, volume: s.volume };
  }
  return { type: 'end' };
}

export interface StripLayout {
  before: number;
  cut: number;
  after: number;
}

/** Widths of the before / cut / after strip as fractions of 1. The cut always gets a visible share. */
export function stripLayout(cut: Pick<EditCut, 'start' | 'end'>, duration?: number): StripLayout {
  const before = Math.min(CONTEXT_SECONDS, cut.start);
  const after = duration && duration > cut.end ? Math.min(CONTEXT_SECONDS, duration - cut.end) : CONTEXT_SECONDS;
  const mid = Math.min(4, Math.max(1.2, cut.end - cut.start));
  const sum = before + mid + after;
  return { before: before / sum, cut: mid / sum, after: after / sum };
}

/** Playhead position (0..1) along the strip for source time `t`. */
export function playheadFraction(
  plan: readonly PlanSegment[],
  layout: StripLayout,
  cut: Pick<EditCut, 'start' | 'end'>,
  t: number,
): number {
  if (t < cut.start) {
    const from = Math.max(0, cut.start - CONTEXT_SECONDS);
    const span = cut.start - from;
    return span > 0 ? layout.before * Math.min(1, Math.max(0, (t - from) / span)) : 0;
  }
  if (t < cut.end) {
    const heard = plan.find((s) => s.part === 'cut');
    const span = heard ? heard.to - heard.from : cut.end - cut.start;
    return layout.before + layout.cut * Math.min(1, Math.max(0, (t - cut.start) / (span || 1)));
  }
  const span = CONTEXT_SECONDS;
  return layout.before + layout.cut + layout.after * Math.min(1, Math.max(0, (t - cut.end) / span));
}

// Decisions and undo

export interface HistoryEntry {
  ids: string[];
  prev: Record<string, { reviewed: boolean; restored: boolean }>;
}

export interface ReviewState extends Decisions {
  history: HistoryEntry[];
}

export const initialState = (d: Decisions): ReviewState => ({ reviewed: d.reviewed, restored: d.restored, history: [] });

/** Keep (heard, stays cut) or restore (put back) one or more cuts. A cut is in at most one of the two sets. */
export function decide(state: ReviewState, ids: string[], action: 'keep' | 'restore'): ReviewState {
  const reviewed = new Set(state.reviewed);
  const restored = new Set(state.restored);
  const prev: HistoryEntry['prev'] = {};
  for (const id of ids) {
    prev[id] = { reviewed: reviewed.has(id), restored: restored.has(id) };
    if (action === 'keep') {
      reviewed.add(id);
      restored.delete(id);
    } else {
      restored.add(id);
      reviewed.delete(id);
    }
  }
  return { reviewed, restored, history: [...state.history, { ids, prev }] };
}

/** Reverse the last decision. Null when there is nothing to undo. */
export function undo(state: ReviewState): { state: ReviewState; ids: string[] } | null {
  const last = state.history[state.history.length - 1];
  if (!last) return null;
  const reviewed = new Set(state.reviewed);
  const restored = new Set(state.restored);
  for (const id of last.ids) {
    const p = last.prev[id];
    if (p.reviewed) reviewed.add(id);
    else reviewed.delete(id);
    if (p.restored) restored.add(id);
    else restored.delete(id);
  }
  return { state: { reviewed, restored, history: state.history.slice(0, -1) }, ids: last.ids };
}

// Trust prompt

export const TRUST_AFTER = 3;

export interface TrustPrompt {
  kind: ReviewKind;
  ids: string[];
  text: string;
}

/**
 * After 3 kept in a kind with none restored, offer to keep the rest of that kind in one tap.
 * Only offered when at least 2 are left and the kind was not dismissed.
 */
export function trustPrompt(
  cuts: readonly EditCut[],
  d: Decisions,
  kind: ReviewKind,
  dismissed: ReadonlySet<string> = new Set(),
): TrustPrompt | null {
  if (dismissed.has(kind)) return null;
  const ofKind = cuts.filter((c) => c.kind === kind);
  const kept = ofKind.filter((c) => d.reviewed.has(c.id) && !d.restored.has(c.id)).length;
  const restored = ofKind.filter((c) => d.restored.has(c.id)).length;
  const ids = ofKind.filter((c) => isReview(c) && !isChecked(c.id, d)).sort(queueOrder).map((c) => c.id);
  if (kept < TRUST_AFTER || restored > 0 || ids.length < 2) return null;
  return { kind, ids, text: `Keep the other ${ids.length} ${kindNoun(kind, ids.length)}` };
}

// Transcript context

export interface CutContext {
  before: string[];
  cut: string[];
  /** Words left out between `cut` and `cutTail` for a long cut. */
  hidden: number;
  cutTail: string[];
  after: string[];
}

const CUT_HEAD = 24;
const CUT_TAIL = 6;

/** The words around a cut: `n` before and after, the cut's own words (shortened when very long). */
export function contextWords(words: readonly Word[] | null | undefined, cut: Pick<EditCut, 'start' | 'end'>, n = 10): CutContext {
  const out: CutContext = { before: [], cut: [], hidden: 0, cutTail: [], after: [] };
  if (!words || words.length === 0) return out;
  // First word whose midpoint is at or after the cut start.
  let lo = 0;
  let hi = words.length;
  while (lo < hi) {
    const m = (lo + hi) >> 1;
    if ((words[m][0] + words[m][1]) / 2 < cut.start) lo = m + 1;
    else hi = m;
  }
  const first = lo;
  let last = first;
  while (last < words.length && (words[last][0] + words[last][1]) / 2 < cut.end) last++;
  out.before = words.slice(Math.max(0, first - n), first).map((w) => w[2]);
  const inside = words.slice(first, last).map((w) => w[2]);
  if (inside.length > CUT_HEAD + CUT_TAIL) {
    out.cut = inside.slice(0, CUT_HEAD);
    out.hidden = inside.length - CUT_HEAD - CUT_TAIL;
    out.cutTail = inside.slice(-CUT_TAIL);
  } else {
    out.cut = inside;
  }
  out.after = words.slice(last, last + n).map((w) => w[2]);
  return out;
}
