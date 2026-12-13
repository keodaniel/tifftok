import { describe, expect, it } from 'vitest';
import { countDecisions, editDot, filterClips, isStalledUpload, stepIndex, summaryText } from './project';

const clips = [
  { id: 'a', decision: null }, { id: 'b', decision: 'approved' as const },
  { id: 'c', decision: 'rejected' as const }, { id: 'd', decision: null }, { id: 'e', decision: 'approved' as const },
];

describe('project helpers', () => {
  it('counts by decision', () => {
    expect(countDecisions(clips)).toEqual({ total: 5, review: 2, kept: 2, skipped: 1 });
    expect(countDecisions([])).toEqual({ total: 0, review: 0, kept: 0, skipped: 0 });
  });
  it('filters', () => {
    expect(filterClips(clips, 'all')).toHaveLength(5);
    expect(filterClips(clips, 'review').map((c) => c.id)).toEqual(['a', 'd']);
    expect(filterClips(clips, 'kept').map((c) => c.id)).toEqual(['b', 'e']);
    expect(filterClips(clips, 'skipped').map((c) => c.id)).toEqual(['c']);
  });
  it('summary text', () => {
    expect(summaryText(countDecisions(clips))).toBe('2 to review · 2 kept · 1 skipped');
    expect(summaryText(countDecisions([]))).toBe('Nothing to review');
  });
  it('step index', () => {
    expect(stepIndex('downloading')).toBe(0);
    expect(stepIndex('rendering')).toBe(6);
    expect(stepIndex('uploading')).toBe(7);
    expect(stepIndex('waiting_setup')).toBe(-1);
    expect(stepIndex(null)).toBe(-1);
  });
  it('edit dot', () => {
    expect(editDot('processing')).toBe('amber');
    expect(editDot('ready')).toBe('green');
    expect(editDot('failed')).toBe('red');
    expect(editDot('none')).toBeNull();
  });
  it('stalled uploads', () => {
    const now = Date.parse('2026-12-13T12:00:00Z');
    const old = { id: 'a', status: 'uploading', created_at: '2026-12-12 11:00:00' };
    expect(isStalledUpload(old, now, null)).toBe(true);
    expect(isStalledUpload(old, now, 'a')).toBe(false);
    expect(isStalledUpload({ ...old, created_at: '2026-12-12T13:00:00Z' }, now, null)).toBe(false);
    expect(isStalledUpload({ ...old, status: 'ready' }, now, null)).toBe(false);
    expect(isStalledUpload({ ...old, created_at: 'junk' }, now, null)).toBe(false);
  });
});
