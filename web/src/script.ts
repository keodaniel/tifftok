import type { Show, Word } from './api';
import { hostNameFor } from './hosts';
import { DEFAULT_SHOW } from './showModel';

export type TangentDecision = 'cut' | 'keep';
export type ReelDecision = 'make' | 'skip';
export type ScriptDecision = TangentDecision | ReelDecision;

export interface Tangent {
  id: string;
  start: number;
  end: number;
  topic: string;
  reason: string;
  decision: TangentDecision;
  /** Task 26: why it's off-topic (side_chat, plug, …; pre_show/post_show for the trims). */
  flag?: string;
  /** The producer's call: shown as a question. */
  ask?: boolean;
  /** "start"/"end": the trim before the show starts or after it ends. */
  edge?: 'start' | 'end';
  unsure?: boolean;
}

/** The heading word for a tangent: the trims and the producer's calls read differently from plain cuts. */
export function tangentKind(t: Tangent): string {
  if (t.edge === 'start') return 'Before the show starts';
  if (t.edge === 'end') return 'After the show ends';
  if (t.ask) return t.unsure ? 'Your call (the AI isn’t sure)' : 'Your call: keep this?';
  return 'Off-topic';
}

export interface Reel {
  id: string;
  start: number;
  end: number;
  title: string;
  hook: string;
  category?: string;
  score: number | null;
  layout?: string;
  caption?: string;
  reason?: string;
  decision: ReelDecision;
}

export interface Script {
  version?: number;
  status?: 'proposed' | 'approved';
  title: string;
  alternatives: string[];
  summary?: string;
  tags?: string[];
  chapters: { at: number; title: string }[];
  tangents: Tangent[];
  reels: Reel[];
  feedback?: { at: string; text: string }[];
  warning?: string;
}

export interface Para {
  /** Index in the paragraph list. */
  i: number;
  start: number;
  end: number;
  speaker: string | null;
  text: string;
}

const PARA_GAP = 1.5;
const PARA_MAX_WORDS = 70;

/** Paragraphs per speaker turn; also split on a long gap, or after a sentence end once a paragraph runs long. */
export function paragraphsFromWords(words: readonly Word[]): Para[] {
  const out: Para[] = [];
  let cur: { start: number; end: number; speaker: string | null; parts: string[] } | null = null;
  const flush = () => {
    if (cur) out.push({ i: out.length, start: cur.start, end: cur.end, speaker: cur.speaker, text: cur.parts.join(' ') });
    cur = null;
  };
  for (const [s, e, text, spk] of words) {
    const t = text.trim();
    if (!t) continue;
    if (cur) {
      const turn = spk !== null && cur.speaker !== null && spk !== cur.speaker;
      const gap = s - cur.end > PARA_GAP;
      const long = cur.parts.length >= PARA_MAX_WORDS && /[.?!]$/.test(cur.parts[cur.parts.length - 1]);
      if (turn || gap || long) flush();
    }
    if (!cur) cur = { start: s, end: e, speaker: spk, parts: [] };
    cur.parts.push(t);
    cur.end = e;
    if (cur.speaker === null) cur.speaker = spk;
  }
  flush();
  return out;
}

export type Item = { kind: 'tangent'; v: Tangent } | { kind: 'reel'; v: Reel };

export type Block =
  | { type: 'text'; key: string; paras: Para[] }
  | { type: 'tangent'; key: string; tangent: Tangent; paras: Para[] }
  | { type: 'reel'; key: string; reel: Reel; paras: Para[] };

/** Tangents and Reels in time order. An item overlapping an earlier one is left out of the layout (rules forbid it). */
export function layoutItems(script: Pick<Script, 'tangents' | 'reels'>): Item[] {
  const all: Item[] = [
    ...script.tangents.map((v) => ({ kind: 'tangent', v }) as Item),
    ...script.reels.map((v) => ({ kind: 'reel', v }) as Item),
  ].sort((a, b) => a.v.start - b.v.start);
  const out: Item[] = [];
  let end = -Infinity;
  for (const it of all) {
    if (it.v.start < end) continue;
    out.push(it);
    end = it.v.end;
  }
  return out;
}

/** Attach tangents and Reels to the paragraphs they cover (by paragraph midpoint); the rest become text blocks. */
export function buildBlocks(paras: readonly Para[], script: Pick<Script, 'tangents' | 'reels'>): Block[] {
  const items = layoutItems(script);
  const blocks: Block[] = [];
  let p = 0;
  const pushText = (to: number) => {
    if (to > p) blocks.push({ type: 'text', key: `x${p}`, paras: paras.slice(p, to) });
    p = Math.max(p, to);
  };
  for (const it of items) {
    const mid = (q: Para) => (q.start + q.end) / 2;
    let a = p;
    while (a < paras.length && mid(paras[a]) < it.v.start) a++;
    let b = a;
    while (b < paras.length && mid(paras[b]) < it.v.end) b++;
    pushText(a);
    const slice = paras.slice(a, b);
    if (it.kind === 'tangent') blocks.push({ type: 'tangent', key: it.v.id, tangent: it.v, paras: slice });
    else blocks.push({ type: 'reel', key: it.v.id, reel: it.v, paras: slice });
    p = b;
  }
  pushText(paras.length);
  return blocks;
}

export interface Collapsed {
  head: Para[];
  hidden: Para[];
  tail: Para[];
}

/** Long plain stretches keep their first and last paragraph; the middle sits behind "Show N min of conversation". */
export function collapseStretch(paras: readonly Para[], minHidden = 90): Collapsed {
  if (paras.length < 4) return { head: [...paras], hidden: [], tail: [] };
  const hidden = paras.slice(1, -1);
  const dur = hidden[hidden.length - 1].end - hidden[0].start;
  if (dur < minHidden) return { head: [...paras], hidden: [], tail: [] };
  return { head: [paras[0]], hidden, tail: [paras[paras.length - 1]] };
}

/** "Show 3 min of conversation" / "Show 45 s of conversation". */
export function expanderText(hidden: readonly Para[]): string {
  if (!hidden.length) return '';
  const sec = hidden[hidden.length - 1].end - hidden[0].start;
  return sec >= 90 ? `Show ${Math.round(sec / 60)} min of conversation` : `Show ${Math.max(1, Math.round(sec))} s of conversation`;
}

const plural = (n: number, one: string, many: string) => `${n} ${n === 1 ? one : many}`;

export interface ScriptCounts {
  tangents: number;
  cut: number;
  cutSeconds: number;
  reels: number;
  picked: number;
}

export function countScript(s: Pick<Script, 'tangents' | 'reels'>): ScriptCounts {
  const cut = s.tangents.filter((t) => t.decision === 'cut');
  return {
    tangents: s.tangents.length,
    cut: cut.length,
    cutSeconds: cut.reduce((a, t) => a + Math.max(0, t.end - t.start), 0),
    reels: s.reels.length,
    picked: s.reels.filter((r) => r.decision === 'make').length,
  };
}

/** "11 min", "45 s", "1 min 20 s" is too fussy for a header: minutes once past a minute. */
export function minutesText(sec: number): string {
  const s = Math.round(sec);
  return s >= 60 ? `${Math.round(s / 60)} min` : `${s} s`;
}

/** Two header lines: "Cut 4 off-topic stretches · 11 min" and "9 Reel ideas · 6 picked". */
export function summaryLines(c: ScriptCounts): [string, string] {
  const a = c.cut === 0
    ? 'No off-topic stretches cut'
    : `Cut ${plural(c.cut, 'off-topic stretch', 'off-topic stretches')} · ${minutesText(c.cutSeconds)}`;
  const b = c.reels === 0 ? 'No Reel ideas' : `${plural(c.reels, 'Reel idea', 'Reel ideas')} · ${c.picked} picked`;
  return [a, b];
}

/** "Approve · 6 Reels + full episode". */
export function approveText(picked: number, full: boolean): string {
  const parts: string[] = [];
  if (picked > 0) parts.push(plural(picked, 'Reel', 'Reels'));
  if (full) parts.push('full episode');
  return parts.length ? `Approve · ${parts.join(' + ')}` : 'Approve';
}

/** A new script with one decision changed (the input is not mutated). Unknown ids leave it unchanged. */
export function withDecision(s: Script, id: string, d: ScriptDecision): Script {
  const tangent = (d === 'cut' || d === 'keep') && s.tangents.some((t) => t.id === id);
  const reel = (d === 'make' || d === 'skip') && s.reels.some((r) => r.id === id);
  if (!tangent && !reel) return s;
  return {
    ...s,
    tangents: tangent ? s.tangents.map((t) => (t.id === id ? { ...t, decision: d as TangentDecision } : t)) : s.tangents,
    reels: reel ? s.reels.map((r) => (r.id === id ? { ...r, decision: d as ReelDecision } : r)) : s.reels,
  };
}

/** Id of the next item of a kind after `afterId` in time order, wrapping to the first. */
export function nextItemId(script: Pick<Script, 'tangents' | 'reels'>, kind: 'tangent' | 'reel', afterId: string | null): string | null {
  const ids = layoutItems(script).filter((i) => i.kind === kind).map((i) => i.v.id);
  if (!ids.length) return null;
  const at = afterId ? ids.indexOf(afterId) : -1;
  return ids[(at + 1) % ids.length];
}

/** Diarization label to display name from the episode's show (seat hosts, then off-camera hosts); "Speaker N" otherwise. */
export function speakerNames(
  voices: Record<string, string> | undefined,
  swap: boolean | number,
  labels: Iterable<string | null>,
  show: Pick<Show, 'hosts'> | null | undefined = DEFAULT_SHOW,
): (label: string | null) => string {
  const sorted = Array.from(new Set(Array.from(labels).filter((l): l is string => !!l))).sort();
  return (label) => {
    if (!label) return '';
    const name = hostNameFor(label, voices, swap, show, sorted);
    if (name !== label && !/^Speaker \d+$/.test(name)) return name;
    const i = sorted.indexOf(label);
    return `Speaker ${i < 0 ? 1 : i + 1}`;
  };
}

/** "Rewriting"/"Writing" state: the script is not there yet. */
export const isWriting = (status: string | undefined, stage: string | null | undefined) =>
  status === 'writing' || stage === 'scripting';
