import { describe, expect, it } from 'vitest';
import type { Word } from './api';
import { applyGlossary, glossaryOffer, overridesForEntry, postedLabel } from './memory';

const w = (t0: number, t1: number, text: string, sp: string | null = 'A'): Word => [t0, t1, text, sp];

describe('glossaryOffer', () => {
  it('offers a one-word fix', () => {
    expect(glossaryOffer(['Jonn'], 'John')).toEqual({ heard: 'Jonn', written: 'John' });
  });
  it('counts a change of case', () => {
    expect(glossaryOffer(['jo'], 'Jo')).toEqual({ heard: 'jo', written: 'Jo' });
  });
  it('ignores punctuation around the words', () => {
    expect(glossaryOffer(['jo,'], 'Jo,')).toEqual({ heard: 'jo', written: 'Jo' });
    expect(glossaryOffer(['jo,'], 'jo.')).toBeNull();
  });
  it('takes one to three words, never more', () => {
    expect(glossaryOffer(['a', 'b', 'c'], 'Abc')).toEqual({ heard: 'a b c', written: 'Abc' });
    expect(glossaryOffer(['a', 'b', 'c', 'd'], 'Abcd')).toBeNull();
    expect(glossaryOffer([], 'x')).toBeNull();
  });
  it('needs real, different text', () => {
    expect(glossaryOffer(['x'], '')).toBeNull();
    expect(glossaryOffer(['x'], '  ')).toBeNull();
    expect(glossaryOffer(['x'], 'x')).toBeNull();
    expect(glossaryOffer(['x'], 'y'.repeat(61))).toBeNull();
  });
  it('allows several written words', () => {
    expect(glossaryOffer(['jo'], 'Jo Smith')).toEqual({ heard: 'jo', written: 'Jo Smith' });
  });
});

describe('applyGlossary', () => {
  it('matches whole words, any case, keeping punctuation', () => {
    const out = applyGlossary([w(0, 1, 'hi'), w(1, 2, 'Jo,'), w(2, 3, 'joking')], { jo: 'Joe' });
    expect(out.map((x) => x[2])).toEqual(['hi', 'Joe,', 'joking']);
  });
  it('matches several words and keeps leading and trailing punctuation', () => {
    const out = applyGlossary([w(0, 1, '"acme', 'A'), w(1, 2, 'corp,', 'B'), w(2, 3, 'said')], { 'acme corp': 'AcmeCorp' });
    expect(out).toEqual([[0, 2, '"AcmeCorp,', 'A'], [2, 3, 'said', 'A']]);
  });
  it('lets the longest key win', () => {
    const out = applyGlossary([w(0, 1, 'new'), w(1, 2, 'york')], { new: 'N', 'new york': 'NYC' });
    expect(out.map((x) => x[2])).toEqual(['NYC']);
  });
  it('splits time when more words are written, staying monotonic', () => {
    const out = applyGlossary([w(0, 1, 'jo')], { jo: 'Jo Smith Jr' });
    expect(out.map((x) => x[2])).toEqual(['Jo', 'Smith', 'Jr']);
    expect(out[0][0]).toBe(0);
    expect(out[2][1]).toBe(1);
    for (let i = 1; i < out.length; i++) expect(out[i][0]).toBeGreaterThanOrEqual(out[i - 1][1] - 1e-9);
  });
  it('leaves other words and the original list alone', () => {
    const words = [w(0, 1, 'a')];
    expect(applyGlossary(words, {})).toBe(words);
    expect(applyGlossary(words, { b: 'B' })).toEqual(words);
  });
});

describe('overridesForEntry', () => {
  const words = [w(0, 1, 'jo'), w(1, 2, 'and'), w(2, 3, 'Jo,'), w(3, 4, 'jo'), w(4, 5, 'x')];
  it('fixes the other places, keeping punctuation and existing edits', () => {
    const r = overridesForEntry(words, [0, 3], { '3': 'keep' }, { heard: 'jo', written: 'Joe' });
    expect(r.overrides).toEqual({ '0': 'Joe', '2': 'Joe,', '3': 'keep' });
    expect(r.fixed).toBe(2);
  });
  it('stays inside the clip', () => {
    const r = overridesForEntry(words, [1, 2], {}, { heard: 'jo', written: 'Joe' });
    expect(r.overrides).toEqual({ '2': 'Joe,' });
  });
  it('handles a multi-word heard phrase', () => {
    const ws = [w(0, 1, 'acme'), w(1, 2, 'corp.')];
    expect(overridesForEntry(ws, [0, 1], {}, { heard: 'acme corp', written: 'AcmeCorp' }).overrides).toEqual({ '0': 'AcmeCorp.', '1': '' });
  });
});

describe('postedLabel', () => {
  it('shows the date', () => {
    expect(postedLabel('2026-12-14T12:00:00Z')).toBe('Posted · Dec 14');
    expect(postedLabel('nope')).toBe('Posted');
  });
});
