import { describe, expect, it } from 'vitest';
import type { EditCut, Word } from './api';
import {
  changedCount, chapterErrors, clock, cutLabel, descriptionText, groupCuts, initialRestored, parseClock,
  seekTarget, sortRows, transcriptWithCuts, paragraphs, savedText, cutTotals, speakerLabel, stageLabel, stageStep, summaryLine, toEdited, hashtags,
  type TangentToken,
} from './fullEpisode';

const cut = (id: string, start: number, end: number, kind: 'pause' | 'filler' = 'pause', restored = false, text = ''): EditCut => ({
  id, start, end, kind, text, restored,
});

describe('clock', () => {
  it('formats and parses', () => {
    expect(clock(0)).toBe('0:00');
    expect(clock(3492)).toBe('58:12');
    expect(clock(3725)).toBe('1:02:05');
    expect(parseClock('58:12')).toBe(3492);
    expect(parseClock('1:02:05')).toBe(3725);
    expect(parseClock(' 90 ')).toBe(90);
    expect(parseClock('1:75')).toBeNull();
    expect(parseClock('abc')).toBeNull();
    expect(parseClock('')).toBeNull();
  });
});

describe('toEdited', () => {
  const cuts = [cut('a', 10, 12), cut('b', 20, 21, 'filler', false, 'um'), cut('c', 30, 35, 'pause', true)];
  it('subtracts earlier cuts and ignores restored ones', () => {
    expect(toEdited(cuts, 5)).toBe(5);
    expect(toEdited(cuts, 12)).toBe(10);
    expect(toEdited(cuts, 15)).toBe(13);
    expect(toEdited(cuts, 40)).toBe(37);
  });
  it('maps both ends of a cut to the same join', () => {
    expect(toEdited(cuts, 10)).toBe(10);
    expect(toEdited(cuts, 11)).toBe(10);
    expect(toEdited(cuts, 20)).toBe(18);
    expect(toEdited(cuts, 21)).toBe(18);
  });
  it('merges overlapping cuts', () => {
    expect(toEdited([cut('x', 0, 5), cut('y', 3, 8)], 10)).toBe(2);
  });
  it('seeks 3 s before the join', () => {
    expect(seekTarget(10)).toBe(7);
    expect(seekTarget(1)).toBe(0);
  });
});

describe('summary and groups', () => {
  const cuts = [cut('a', 1, 3), cut('b', 5, 6, 'filler', false, 'um'), cut('c', 7, 8, 'filler', true, 'uh'), cut('d', 9, 11)];
  it('counts what is cut', () => {
    expect(summaryLine(3492, 3100, cuts)).toBe('58:12 → 51:40, 7 min shorter: 2 pauses, 1 filler cut');
    expect(summaryLine(100, 80, [])).toBe('1:40 → 1:20, 20 s shorter');
  });
  it('groups with counts and seconds saved', () => {
    const g = groupCuts(cuts);
    expect(g.map((x) => [x.kind, x.count, x.saved])).toEqual([['pause', 2, 4], ['filler', 1, 1]]);
    const g2 = groupCuts(cuts, new Set(['a']));
    expect(g2[0].count).toBe(1);
    expect(g2[1].count).toBe(2);
  });
  it('labels cuts', () => {
    expect(cutLabel(cuts[0])).toBe('2.0 s pause');
    expect(cutLabel(cuts[1])).toBe('“um”');
  });
  it('counts changes against the rendered state', () => {
    const r = initialRestored(cuts, []);
    expect([...r]).toEqual(['c']);
    expect(changedCount(cuts, r)).toBe(0);
    r.add('a');
    r.delete('c');
    expect(changedCount(cuts, r)).toBe(2);
    expect([...initialRestored(cuts, ['a'])].sort()).toEqual(['a', 'c']);
  });
});

describe('chapters', () => {
  const ok = [{ time: '0:00', title: 'Intro' }, { time: '1:00', title: 'Deloads' }];
  it('accepts valid chapters', () => {
    expect(chapterErrors(ok, 3000)).toEqual([null, null]);
  });
  it('flags problems inline', () => {
    expect(chapterErrors([{ time: '0:05', title: 'A' }], 100)[0]).toMatch(/0:00/);
    expect(chapterErrors([{ time: 'x', title: 'A' }], 100)[0]).toMatch(/m:ss/);
    expect(chapterErrors([{ time: '0:00', title: ' ' }], 100)[0]).toMatch(/title/);
    expect(chapterErrors([...ok, { time: '1:05', title: 'C' }], 3000)[2]).toMatch(/10 s/);
    expect(chapterErrors([...ok, { time: '1:00:00', title: 'C' }], 3000)[2]).toMatch(/end/);
  });
  it('sorts by time, invalid last', () => {
    expect(sortRows([{ time: '2:00', title: 'b' }, { time: '??', title: 'x' }, { time: '0:00', title: 'a' }]).map((r) => r.title)).toEqual(['a', 'b', 'x']);
  });
});

describe('description', () => {
  it('builds summary, chapters, hashtags', () => {
    const t = descriptionText('Hello there.', [{ at: 0, title: 'Intro' }, { at: 3725, title: 'End' }], ['strength', 'big lifts']);
    expect(t).toBe('Hello there.\n\n0:00 Intro\n1:02:05 End\n\n#strength #biglifts');
    expect(hashtags([])).toBe('');
    expect(descriptionText('', [], [])).toBe('');
  });
});

describe('stages', () => {
  it('words and steps', () => {
    expect(stageLabel('processing', 'cutting')).toBe('Cutting pauses and fillers');
    expect(stageLabel('processing', 'rendering')).toBe('Rendering the video');
    expect(stageLabel('queued', null)).toMatch(/Waiting/);
    expect(stageStep('rendering')).toEqual({ step: 4, total: 6 });
    expect(stageStep(null).step).toBe(0);
  });
});

describe('transcriptWithCuts', () => {
  const W = (s: number, e: number, t: string, sp: string | null = 'A') => [s, e, t, sp] as [number, number, string, string | null];
  const words = [W(0, 0.4, 'so'), W(0.5, 0.8, 'um'), W(0.9, 1.3, 'yes'), W(3.4, 3.8, 'ok')];
  const cuts = [cut('f1', 0.45, 0.85, 'filler', false, 'um'), cut('p1', 1.3, 3.3, 'pause')];

  it('marks words inside a filler cut and leaves the rest', () => {
    const t = transcriptWithCuts(words, cuts, new Set());
    const w = t.filter((x) => x.type === 'word');
    expect(w.map((x) => x.type === 'word' && x.cut)).toEqual([false, true, false, false]);
    expect(w[1]).toMatchObject({ cutId: 'f1' });
    expect(w[0]).not.toHaveProperty('cutId');
  });
  it('uses the midpoint', () => {
    const t = transcriptWithCuts([W(0.8, 1.2, 'x')], [cut('f', 0.5, 0.9, 'filler')], new Set());
    expect(t[0]).toMatchObject({ cut: false });
  });
  it('restored clears cut', () => {
    const t = transcriptWithCuts(words, cuts, new Set(['f1', 'p1']));
    expect(t.every((x) => !x.cut)).toBe(true);
    expect(t.find((x) => x.type === 'word' && x.i === 1)).toMatchObject({ cutId: 'f1', cut: false });
  });
  it('places a pause at its start between words', () => {
    const t = transcriptWithCuts(words, cuts, new Set());
    expect(t.map((x) => x.type === 'word' ? x.text : 'PAUSE')).toEqual(['so', 'um', 'yes', 'PAUSE', 'ok']);
    expect(t[3]).toMatchObject({ type: 'pause', cutId: 'p1', cut: true });
    expect((t[3] as { seconds: number }).seconds).toBeCloseTo(2);
  });
  it('keeps trailing pauses and handles empty inputs', () => {
    const t = transcriptWithCuts([W(0, 1, 'a')], [cut('p', 5, 6)], new Set());
    expect(t.map((x) => x.type)).toEqual(['word', 'pause']);
    expect(transcriptWithCuts([], [], new Set())).toEqual([]);
    expect(transcriptWithCuts(words, [], new Set()).every((x) => !x.cut)).toBe(true);
    expect(paragraphs([])).toEqual([]);
  });
  it('breaks paragraphs on speaker change and long gaps', () => {
    const ws = [W(0, 1, 'a', 'A'), W(1.2, 2, 'b', 'A'), W(2.1, 3, 'c', 'B'), W(5, 6, 'd', 'B'), W(6.1, 7, 'e', null)];
    const ps = paragraphs(transcriptWithCuts(ws, [], new Set()));
    expect(ps.map((p) => [p.speaker, p.tokens.length])).toEqual([['A', 2], ['B', 1], ['B', 2]]);
  });
  it('keeps a pause inside the paragraph it follows', () => {
    const ps = paragraphs(transcriptWithCuts([W(0, 1, 'a'), W(1.5, 2, 'b')], [cut('p', 1, 1.5)], new Set()));
    expect(ps).toHaveLength(1);
    expect(ps[0].tokens.map((x) => x.type)).toEqual(['word', 'pause', 'word']);
  });
});

describe('transcript helpers', () => {
  it('formats saved time and speakers', () => {
    expect(savedText(372)).toBe('6 min 12 s');
    expect(savedText(45.4)).toBe('45 s');
    expect(speakerLabel('SPEAKER_00')).toBe('Speaker 1');
    expect(speakerLabel('Jo')).toBe('Jo');
    expect(speakerLabel(null)).toBe('');
  });
  it('totals live cuts', () => {
    const cs = [cut('a', 0, 2), cut('b', 5, 5.5, 'filler'), cut('c', 9, 10)];
    expect(cutTotals(cs, new Set(['c']))).toEqual({ fillers: 1, pauses: 1, retakes: 0, tangents: 0, saved: 2.5 });
  });
});

describe('transcriptWithCuts: off-topic stretches', () => {
  const words: Word[] = [
    [0, 0.5, 'hello', 'SPEAKER_00'],
    [1, 1.5, 'random', 'SPEAKER_00'],
    [2, 2.5, 'tangent', 'SPEAKER_00'],
    [3, 3.5, 'back', 'SPEAKER_00'],
  ];
  const cuts: EditCut[] = [{ id: 't1', start: 0.9, end: 2.8, kind: 'tangent', text: 'Talks about lunch', restored: false }];

  it('groups the words of a cut stretch into one block', () => {
    const toks = transcriptWithCuts(words, cuts, new Set());
    expect(toks.map((t) => t.type)).toEqual(['word', 'tangent', 'word']);
    const tg = toks[1] as TangentToken;
    expect(tg.words.map((w) => w.text)).toEqual(['random', 'tangent']);
    expect(tg.cut).toBe(true);
    expect(tg.reason).toBe('Talks about lunch');
  });

  it('marks a kept stretch and counts it in the totals', () => {
    const toks = transcriptWithCuts(words, cuts, new Set(['t1']));
    expect((toks[1] as TangentToken).cut).toBe(false);
    expect(cutTotals(cuts, new Set()).tangents).toBe(1);
    expect(cutTotals(cuts, new Set(['t1'])).tangents).toBe(0);
  });
});

describe('retakes', () => {
  const words: Word[] = [
    [0, 0.4, 'we', 'A'], [0.4, 0.8, 'went', 'A'], [0.8, 1.2, 'we', 'A'], [1.2, 1.6, 'went', 'A'], [1.6, 2, 'home', 'A'],
  ];
  const rc: EditCut = { id: 'r1', start: 0, end: 0.8, kind: 'retake', text: 'we went', restored: false };
  it('strikes retake words and counts them', () => {
    const toks = transcriptWithCuts(words, [rc], new Set());
    const w = toks.filter((t) => t.type === 'word') as { cut: boolean; cutKind?: string }[];
    expect(w.map((t) => t.cut)).toEqual([true, true, false, false, false]);
    expect(w[0].cutKind).toBe('retake');
    expect(cutTotals([rc], new Set()).retakes).toBe(1);
    expect(cutTotals([rc], new Set(['r1'])).retakes).toBe(0);
  });
  it('labels and groups them', () => {
    expect(cutLabel(rc)).toBe('Retake: “we went”');
    expect(groupCuts([rc]).map((g) => g.title)).toEqual(['Retakes']);
  });
});
