import { describe, expect, it } from 'vitest';
import type { Word } from './api';
import { clipWords, contextWords, endAt, startAt, edgeQuote, isRenderDirty, nudgeEnd, nudgeStart, type RenderFields, inSkip, addSkipForSentence, removeSkip, keptLength, buildPatch, coldOpenQuote } from './editor';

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

describe('contextWords', () => {
  // sentence of 5 words each: every 5th word ends with a period
  const S: Word[] = Array.from({ length: 200 }, (_, i) => [i * 0.4, i * 0.4 + 0.3, `w${i}${i % 5 === 4 ? '.' : ''}`, null]);
  it('takes about two sentences on each side', () => {
    // clip = words 20..59 (starts at a sentence start, ends at a sentence end)
    const { before, after } = contextWords(S, 20 * 0.4, 59 * 0.4 + 0.3, 15);
    expect(before.map((w) => w.i)).toEqual([10, 11, 12, 13, 14, 15, 16, 17, 18, 19]);
    expect(after.map((w) => w.i)).toEqual([60, 61, 62, 63, 64, 65, 66, 67, 68, 69]);
    expect(before[0]).toMatchObject({ context: 'before', t0: 4, edited: false });
    expect(after[0].context).toBe('after');
  });
  it('is capped by seconds and by the transcript edges', () => {
    const r = contextWords(S, 20 * 0.4, 59 * 0.4, 2);
    expect(r.before.length).toBeLessThanOrEqual(6);
    expect(r.after.length).toBeLessThanOrEqual(6);
    const edge = contextWords(S, 0, 4, 15);
    expect(edge.before).toEqual([]);
    expect(contextWords(S, 190 * 0.4, 199 * 0.4 + 0.3, 15).after).toEqual([]);
  });
  it('does not overlap the clip words', () => {
    const cw = clipWords(S, 30, 40).map((w) => w.i);
    const c = contextWords(S, 30, 40, 15);
    for (const w of [...c.before, ...c.after]) expect(cw).not.toContain(w.i);
  });
});

describe('startAt / endAt', () => {
  it('snaps to the word edge', () => {
    expect(startAt(W[10], 40)).toEqual({ ok: true, value: 4 });
    const e = endAt(W[100], 4);
    expect(e.ok && e.value).toBeCloseTo(40.3, 6);
  });
  it('rejects order and length violations with a reason', () => {
    expect(startAt(W[100], 30)).toMatchObject({ ok: false });
    expect(endAt(W[5], 10)).toMatchObject({ ok: false });
    expect(startAt(W[95], 40)).toMatchObject({ ok: false, reason: expect.stringContaining('at least') });
    expect(endAt(W[10], 4)).toMatchObject({ ok: false, reason: expect.stringContaining('at least') });
    expect(startAt(W[0], 125)).toMatchObject({ ok: false, reason: expect.stringContaining('at most') });
    expect(endAt(W[300], 0)).toMatchObject({ ok: false, reason: expect.stringContaining('at most') });
  });
});

describe('skip helpers', () => {
  // 5 sentences of 4 words, 2 s each word-pair... words every 1 s
  const mk = (i: number): Word => [i, i + 0.9, `w${i}${i % 4 === 3 ? '.' : ''}`, null];
  const words: Word[] = Array.from({ length: 40 }, (_, i) => mk(i));
  it('inSkip uses the midpoint', () => {
    expect(inSkip(words[5], [[5, 6]])).toBe(true);
    expect(inSkip(words[7], [[5, 6]])).toBe(false);
  });
  it('skips a middle sentence at gap midpoints', () => {
    const r = addSkipForSentence(words, 0, 40, [], 5);
    expect(r).toEqual({ ok: true, skip: [[3.95, 7.95]] });
  });
  it('refuses first and last sentence', () => {
    expect(addSkipForSentence(words, 0, 40, [], 1).ok).toBe(false);
    expect(addSkipForSentence(words, 0, 40, [], 38).ok).toBe(false);
  });
  it('refuses when the kept length falls under 5 s', () => {
    expect(addSkipForSentence(words, 0, 8.5, [], 5).ok).toBe(false);
  });
  it('merges adjacent skips and caps at 4', () => {
    const a = addSkipForSentence(words, 0, 40, [[3.95, 7.95]], 9);
    expect(a).toEqual({ ok: true, skip: [[3.95, 11.95]] });
    const four: [number, number][] = [[4, 5], [8, 9], [12, 13], [16, 17]];
    expect(addSkipForSentence(words, 0, 40, four, 21).ok).toBe(false);
  });
  it('removes by index and measures kept length', () => {
    expect(removeSkip([[1, 2], [5, 6]], 0)).toEqual([[5, 6]]);
    expect(keptLength(0, 40, [[4, 8]], null)).toBe(36);
    expect(keptLength(0, 40, [[4, 8]], { start: 10, end: 14, mode: 'repeat' })).toBe(40);
    expect(keptLength(0, 40, [[4, 8]], { start: 10, end: 14, mode: 'move' })).toBe(36);
  });
  it('dirty and patch include skip and cold_open only when changed', () => {
    const a: RenderFields = { start_s: 1, end_s: 30, layout: 'wide', hook: 'h', subtitle_overrides: {}, skip: [], cold_open: null };
    expect(isRenderDirty(a, { ...a })).toBe(false);
    expect(isRenderDirty(a, { ...a, skip: [[3, 5]] })).toBe(true);
    expect(isRenderDirty(a, { ...a, cold_open: { start: 4, end: 6, mode: 'move' } })).toBe(true);
    expect('skip' in buildPatch(a, { ...a, hook: 'x' })).toBe(false);
    expect(buildPatch(a, { ...a, skip: [[3, 5]] }).skip).toEqual([[3, 5]]);
    expect(buildPatch({ ...a, cold_open: { start: 4, end: 6, mode: 'move' } }, a).cold_open).toBeNull();
  });
  it('quotes a cold open, trimmed', () => {
    expect(coldOpenQuote(words, { start: 0, end: 3.9, mode: 'repeat' })).toBe('w0 w1 w2 w3.');
    expect(coldOpenQuote(words, { start: 0, end: 39, mode: 'repeat' }, 20).length).toBeLessThanOrEqual(20);
  });
});
