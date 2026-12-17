import { describe, expect, it } from 'vitest';
import type { Word } from './api';
import {
  approveText, buildBlocks, collapseStretch, countScript, expanderText, layoutItems, nextItemId,
  paragraphsFromWords, speakerNames, summaryLines, tangentKind, withDecision, type Script,
} from './script';

const w = (s: number, e: number, t: string, spk: string | null = 'SPEAKER_00'): Word => [s, e, t, spk];

const script = (): Script => ({
  title: 'T', alternatives: [], chapters: [],
  tangents: [
    { id: 't1', start: 100, end: 160, topic: 'Dog', reason: 'r', decision: 'cut' },
    { id: 't2', start: 400, end: 520, topic: 'Cars', reason: 'r', decision: 'keep' },
  ],
  reels: [
    { id: 'r1', start: 200, end: 250, title: 'A', hook: 'h', score: 87, decision: 'make' },
    { id: 'r2', start: 300, end: 340, title: 'B', hook: 'h', score: 70, decision: 'skip' },
  ],
});

describe('paragraphsFromWords', () => {
  it('splits on speaker turns and gaps', () => {
    const p = paragraphsFromWords([
      w(0, 1, 'Hi'), w(1, 2, 'there.'), w(2.2, 3, 'Yo', 'SPEAKER_01'), w(3, 4, 'ok', 'SPEAKER_01'), w(8, 9, 'Later', 'SPEAKER_01'),
    ]);
    expect(p.map((x) => x.text)).toEqual(['Hi there.', 'Yo ok', 'Later']);
    expect(p[1].speaker).toBe('SPEAKER_01');
    expect(p[2].i).toBe(2);
  });
  it('splits long monologues at a sentence end', () => {
    const ws = Array.from({ length: 100 }, (_, i) => w(i, i + 0.9, i === 70 ? 'end.' : 'word'));
    expect(paragraphsFromWords(ws).length).toBe(2);
  });
  it('skips blank words', () => {
    expect(paragraphsFromWords([w(0, 1, ' '), w(1, 2, 'a')])[0].text).toBe('a');
  });
});

describe('blocks', () => {
  const paras = Array.from({ length: 60 }, (_, i) => ({ i, start: i * 10, end: i * 10 + 9, speaker: 'a', text: `p${i}` }));
  it('attaches tangents and reels to paragraphs, in order', () => {
    const b = buildBlocks(paras, script());
    expect(b.map((x) => x.type)).toEqual(['text', 'tangent', 'text', 'reel', 'text', 'reel', 'text', 'tangent', 'text']);
    const t = b[1];
    expect(t.type === 'tangent' && t.paras.map((p) => p.text)).toEqual(['p10', 'p11', 'p12', 'p13', 'p14', 'p15']);
    expect(b.flatMap((x) => x.paras).length).toBe(60);
  });
  it('drops an overlapping item from the layout', () => {
    const s = script();
    s.reels[0] = { ...s.reels[0], start: 120, end: 180 };
    expect(layoutItems(s).map((i) => i.v.id)).toEqual(['t1', 'r2', 't2']);
  });
  it('collapses long plain stretches only', () => {
    const c = collapseStretch(paras.slice(0, 20));
    expect(c.head.length).toBe(1);
    expect(c.tail.length).toBe(1);
    expect(c.hidden.length).toBe(18);
    expect(expanderText(c.hidden)).toBe('Show 3 min of conversation');
    expect(collapseStretch(paras.slice(0, 5)).hidden).toEqual([]);
    expect(collapseStretch(paras.slice(0, 3)).hidden).toEqual([]);
  });
});

describe('summary and button text', () => {
  it('counts', () => {
    const c = countScript(script());
    expect(c).toMatchObject({ tangents: 2, cut: 1, cutSeconds: 60, reels: 2, picked: 1 });
    expect(summaryLines(c)).toEqual(['Cut 1 off-topic stretch · 1 min', '2 Reel ideas · 1 picked']);
  });
  it('handles empties and seconds', () => {
    expect(summaryLines({ tangents: 0, cut: 0, cutSeconds: 0, reels: 0, picked: 0 })).toEqual(['No off-topic stretches cut', 'No Reel ideas']);
    expect(summaryLines({ tangents: 1, cut: 1, cutSeconds: 40, reels: 1, picked: 1 })[0]).toBe('Cut 1 off-topic stretch · 40 s');
  });
  it('approve text', () => {
    expect(approveText(6, true)).toBe('Approve · 6 Reels + full episode');
    expect(approveText(1, false)).toBe('Approve · 1 Reel');
    expect(approveText(0, true)).toBe('Approve · full episode');
    expect(approveText(0, false)).toBe('Approve');
  });
});

describe('decisions and navigation', () => {
  it('toggles without mutating', () => {
    const s = script();
    const n = withDecision(s, 't1', 'keep');
    expect(n.tangents[0].decision).toBe('keep');
    expect(s.tangents[0].decision).toBe('cut');
    expect(withDecision(s, 'r2', 'make').reels[1].decision).toBe('make');
    expect(withDecision(s, 'nope', 'cut')).toBe(s);
    expect(withDecision(s, 't1', 'make')).toBe(s);
  });
  it('finds the next item, wrapping', () => {
    const s = script();
    expect(nextItemId(s, 'reel', null)).toBe('r1');
    expect(nextItemId(s, 'reel', 'r1')).toBe('r2');
    expect(nextItemId(s, 'reel', 'r2')).toBe('r1');
    expect(nextItemId({ tangents: [], reels: [] }, 'tangent', null)).toBeNull();
  });
});

describe('speakerNames', () => {
  const voices = { SPEAKER_00: 'left', SPEAKER_01: 'right' };
  it('maps seats to host names, honoring swap', () => {
    const show = { hosts: [{ name: 'Sam', seat: 'left' as const }, { name: 'Jo', seat: 'right' as const }] };
    const n = speakerNames(voices, 0, ['SPEAKER_00', 'SPEAKER_01'], show);
    expect([n('SPEAKER_00'), n('SPEAKER_01'), n(null)]).toEqual(['Sam', 'Jo', '']);
    expect(speakerNames(voices, 1, [], show)('SPEAKER_00')).toBe('Jo');
  });
  it('uses the neutral defaults without a show', () => {
    const n = speakerNames(voices, 0, ['SPEAKER_00', 'SPEAKER_01']);
    expect([n('SPEAKER_00'), n('SPEAKER_01')]).toEqual(['Host 1', 'Host 2']);
  });
  it('names a third voice after the first off-camera host', () => {
    const show = { hosts: [{ name: 'Sam', seat: 'left' as const }, { name: 'Jo', seat: 'right' as const }, { name: 'Alex', seat: null }] };
    const n = speakerNames(voices, 0, ['SPEAKER_00', 'SPEAKER_01', 'SPEAKER_02'], show);
    expect(n('SPEAKER_02')).toBe('Alex');
  });
  it('falls back to Speaker N', () => {
    const n = speakerNames(undefined, 0, ['SPEAKER_01', 'SPEAKER_00']);
    expect([n('SPEAKER_00'), n('SPEAKER_01')]).toEqual(['Speaker 1', 'Speaker 2']);
  });
});

describe('tangentKind (task 26)', () => {
  const base = { id: 't1', start: 0, end: 30, topic: 'x', reason: '', decision: 'cut' as const };
  it('names the trims, the producer calls and plain cuts', () => {
    expect(tangentKind({ ...base, edge: 'start' })).toBe('Before the show starts');
    expect(tangentKind({ ...base, edge: 'end' })).toBe('After the show ends');
    expect(tangentKind({ ...base, ask: true })).toBe('Your call: keep this?');
    expect(tangentKind({ ...base, ask: true, unsure: true })).toContain('isn’t sure');
    expect(tangentKind(base)).toBe('Off-topic');
  });
});
