import { describe, expect, it } from 'vitest';
import type { EditCut, Word } from './api';
import {
  buildQueue, cardSummary, contextWords, decide, initialState, joinPlan, planStep, playbackPlan, playheadFraction,
  queueCounts, reviewProgress, savedLabel, stripLayout, trustPrompt, undo,
} from './cutReview';

const c = (id: string, start: number, end: number, kind: EditCut['kind'] = 'pause', tier?: 'auto' | 'review'): EditCut => ({
  id, start, end, kind, text: '', restored: false, ...(tier ? { tier } : {}),
});
const none = { reviewed: new Set<string>(), restored: new Set<string>() };

describe('queue', () => {
  const cuts = [
    c('p2', 50, 52, 'pause', 'review'), c('t1', 10, 40, 'tangent', 'review'), c('f1', 30, 30.4, 'filler', 'review'),
    c('r1', 70, 72, 'retake', 'review'), c('p1', 5, 7, 'pause', 'review'), c('a1', 1, 2, 'filler', 'auto'), c('old', 90, 91, 'pause'),
  ];
  it('orders retakes, fillers, pauses, tangents, then by time; no tier counts as review', () => {
    expect(buildQueue(cuts, none)).toEqual(['r1', 'f1', 'p1', 'p2', 'old', 't1']);
  });
  it('filters by kind and shows auto cuts on request', () => {
    expect(buildQueue(cuts, none, 'pause')).toEqual(['p1', 'p2', 'old']);
    expect(buildQueue(cuts, none, 'auto')).toEqual(['a1']);
  });
  it('drops checked cuts', () => {
    const d = { reviewed: new Set(['r1']), restored: new Set(['p1']) };
    expect(buildQueue(cuts, d)).toEqual(['f1', 'p2', 'old', 't1']);
  });
  it('counts', () => {
    expect(queueCounts(cuts, none)).toEqual({ byKind: { retake: 1, filler: 1, pause: 3, tangent: 1 }, toCheck: 6, auto: 1 });
  });
});

describe('progress', () => {
  const cuts = [c('a', 0, 600, 'pause', 'review'), c('b', 700, 1900, 'pause', 'review'), c('x', 2000, 2010, 'filler', 'auto')];
  it('reads like the spec', () => {
    const d = { reviewed: new Set(['a']), restored: new Set<string>() };
    expect(reviewProgress(cuts, d)).toMatchObject({ checked: 1, total: 2, text: '1 of 2 checked · 30 min saved' });
  });
  it('restored cuts no longer save time', () => {
    const d = { reviewed: new Set<string>(), restored: new Set(['b']) };
    expect(reviewProgress(cuts, d).text).toBe('1 of 2 checked · 10 min saved');
  });
  it('formats time', () => {
    expect(savedLabel(35)).toBe('35 s');
    expect(savedLabel(4320)).toBe('1 h 12 min');
  });
  it('card summary', () => {
    expect(cardSummary(cuts, none)).toMatchObject({ toCheck: 2, auto: 1, allChecked: false });
    expect(cardSummary(cuts, { reviewed: new Set(['a', 'b']), restored: new Set() }).allChecked).toBe(true);
  });
});

describe('playback plan', () => {
  it('skips the cut: 2 s before, 2 s after', () => {
    expect(playbackPlan({ start: 10, end: 12 })).toEqual([
      { from: 8, to: 10, volume: 1, part: 'before' },
      { from: 12, to: 14, volume: 1, part: 'after' },
    ]);
  });
  it('plays the cut at 25% when asked', () => {
    const p = playbackPlan({ start: 10, end: 12 }, { hearCut: true });
    expect(p.map((s) => [s.part, s.volume])).toEqual([['before', 1], ['cut', 0.25], ['after', 1]]);
    expect(p[1]).toMatchObject({ from: 10, to: 12 });
  });
  it('handles the very start and a long cut', () => {
    expect(playbackPlan({ start: 1, end: 2 })[0].from).toBe(0);
    const long = playbackPlan({ start: 100, end: 160 }, { hearCut: true });
    expect(long[1].to).toBeLessThan(160);
  });
  it('steps: seek over the cut, then end', () => {
    const p = playbackPlan({ start: 10, end: 12 });
    expect(planStep(p, 7.9)).toMatchObject({ type: 'seek', to: 8 });
    expect(planStep(p, 9)).toMatchObject({ type: 'play', index: 0 });
    expect(planStep(p, 10)).toMatchObject({ type: 'seek', index: 1, to: 12 });
    expect(planStep(p, 13)).toMatchObject({ type: 'play', index: 1 });
    expect(planStep(p, 14)).toEqual({ type: 'end' });
  });
  it('join plan for videos without preview audio', () => {
    expect(joinPlan(50)).toEqual([{ from: 48, to: 52, volume: 1, part: 'before' }]);
  });
  it('playhead runs across the strip', () => {
    const cut = { start: 10, end: 12 };
    const p = playbackPlan(cut, { hearCut: true });
    const l = stripLayout(cut);
    expect(l.before + l.cut + l.after).toBeCloseTo(1);
    expect(playheadFraction(p, l, cut, 8)).toBe(0);
    expect(playheadFraction(p, l, cut, 10)).toBeCloseTo(l.before);
    expect(playheadFraction(p, l, cut, 14)).toBeCloseTo(1);
  });
});

describe('decisions and undo', () => {
  it('keeps and restores, one set each', () => {
    let s = initialState(none);
    s = decide(s, ['a'], 'keep');
    s = decide(s, ['a'], 'restore');
    expect([...s.reviewed]).toEqual([]);
    expect([...s.restored]).toEqual(['a']);
  });
  it('undoes the last decision, including a bulk one', () => {
    let s = initialState({ reviewed: new Set(['z']), restored: new Set<string>() });
    s = decide(s, ['a'], 'restore');
    s = decide(s, ['b', 'c'], 'keep');
    const u = undo(s)!;
    expect(u.ids).toEqual(['b', 'c']);
    expect([...u.state.reviewed]).toEqual(['z']);
    const u2 = undo(u.state)!;
    expect([...u2.state.restored]).toEqual([]);
    expect(undo(u2.state)).toBeNull();
  });
});

describe('trust prompt', () => {
  const cuts = Array.from({ length: 10 }, (_, i) => c(`p${i}`, i * 10, i * 10 + 2, 'pause', 'review'));
  it('after 3 kept and none restored', () => {
    const d = { reviewed: new Set(['p0', 'p1', 'p2']), restored: new Set<string>() };
    const t = trustPrompt(cuts, d, 'pause')!;
    expect(t.ids).toHaveLength(7);
    expect(t.text).toBe('Keep the other 7 pauses');
  });
  it('not with 2 kept, a restore, a dismissal, or one left', () => {
    expect(trustPrompt(cuts, { reviewed: new Set(['p0', 'p1']), restored: new Set() }, 'pause')).toBeNull();
    expect(trustPrompt(cuts, { reviewed: new Set(['p0', 'p1', 'p2']), restored: new Set(['p3']) }, 'pause')).toBeNull();
    expect(trustPrompt(cuts, { reviewed: new Set(['p0', 'p1', 'p2']), restored: new Set() }, 'pause', new Set(['pause']))).toBeNull();
    const nine = new Set(cuts.slice(0, 9).map((x) => x.id));
    expect(trustPrompt(cuts, { reviewed: nine, restored: new Set() }, 'pause')).toBeNull();
  });
});

describe('context words', () => {
  const ws: Word[] = Array.from({ length: 40 }, (_, i) => [i, i + 0.9, `w${i}`, 'A']);
  it('takes 10 words each side and the cut words', () => {
    const x = contextWords(ws, { start: 15, end: 17 });
    expect(x.before).toHaveLength(10);
    expect(x.before[9]).toBe('w14');
    expect(x.cut).toEqual(['w15', 'w16']);
    expect(x.after[0]).toBe('w17');
  });
  it('shortens very long cuts and copes with no transcript', () => {
    const x = contextWords(ws, { start: 2, end: 38 });
    expect(x.hidden).toBeGreaterThan(0);
    expect(contextWords(null, { start: 1, end: 2 }).cut).toEqual([]);
  });
});
