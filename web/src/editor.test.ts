import { describe, expect, it } from 'vitest';
import type { Word } from './api';
import { clipWords, edgeQuote, isRenderDirty, nudgeEnd, nudgeStart, type RenderFields } from './editor';

// a word every 0.4 s, 0.3 s long, 0..~200 s
const W: Word[] = Array.from({ length: 500 }, (_, i) => [i * 0.4, i * 0.4 + 0.3, `w${i}`, i < 250 ? 'SPEAKER_00' : 'SPEAKER_01']);
const near = (a: number | null, b: number) => { expect(a).not.toBeNull(); expect(a!).toBeCloseTo(b, 6); };

describe('nudge', () => {
  it('snaps start to nearest word start', () => {
    near(nudgeStart(W, 10, 40, 1), 10.4); // target 10.5 -> 10.4 (|0.1|) vs 10.8 (0.3)
    near(nudgeStart(W, 10, 40, -1), 9.6);
  });
  it('always moves at least one word', () => {
    const sparse: Word[] = [[0, 1, 'a', null], [1.2, 2, 'b', null], [2.1, 3, 'c', null], [20, 21, 'd', null], [30, 31, 'e', null], [40, 41, 'f', null]];
    // target 1.7 -> nearest 1.2 vs 2.1 : 2.1 (0.4) vs 1.2(0.5) -> 2.1 moves; try start 2.1 -> target 2.6 snaps to 2.1 -> next is 20
    near(nudgeStart(sparse, 2.1, 40, 1), 20);
  });
  it('end snaps to word ends', () => {
    near(nudgeEnd(W, 0, 40, 1), 40.3);
    near(nudgeEnd(W, 0, 40.3, -1), 39.9);
  });
  it('respects length limits', () => {
    expect(nudgeStart(W, 35, 40, 1)).toBeNull(); // would shrink below 5 s
    expect(nudgeEnd(W, 0, 5.1, -1)).toBeNull();
    expect(nudgeEnd(W, 0, 120, 1)).toBeNull();
    expect(nudgeStart(W, 0, 120, -1)).toBeNull();
  });
  it('stops at 0 and the end of the transcript', () => {
    expect(nudgeStart(W, 0, 40, -1)).toBeNull();
    const lastEnd = W[W.length - 1][1];
    expect(nudgeEnd(W, 100, lastEnd, 1)).toBeNull();
  });
});

describe('clipWords', () => {
  it('applies overrides and keeps absolute indices', () => {
    const r = clipWords(W, 4, 6, { '10': 'Ten', '11': '', '12': 'w12' });
    expect(r[0].i).toBe(10);
    expect(r[0]).toMatchObject({ text: 'Ten', edited: true, hidden: false, original: 'w10' });
    expect(r[1]).toMatchObject({ hidden: true, edited: false, text: 'w11' });
    expect(r[2].edited).toBe(false);
    expect(r.at(-1)!.i).toBe(14);
    expect(edgeQuote(r, 'first', 2)).toBe('“Ten w12…”');
  });
});

describe('isRenderDirty', () => {
  const a: RenderFields = { start_s: 1, end_s: 30, layout: 'wide', hook: 'h', subtitle_overrides: { '1': 'x' } };
  it('compares fields', () => {
    expect(isRenderDirty(a, { ...a, subtitle_overrides: { '1': 'x' } })).toBe(false);
    expect(isRenderDirty(a, { ...a, start_s: 1.4 })).toBe(true);
    expect(isRenderDirty(a, { ...a, layout: 'split' })).toBe(true);
    expect(isRenderDirty(a, { ...a, hook: 'H' })).toBe(true);
    expect(isRenderDirty(a, { ...a, subtitle_overrides: {} })).toBe(true);
    expect(isRenderDirty(a, { ...a, subtitle_overrides: { '1': 'y' } })).toBe(true);
  });
});
