import { describe, expect, it } from 'vitest';
import type { EditCut } from './api';
import {
  changedCount, chapterErrors, clock, cutLabel, descriptionText, groupCuts, initialRestored, parseClock,
  seekTarget, sortRows, stageLabel, stageStep, summaryLine, toEdited, hashtags,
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
