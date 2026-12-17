import { describe, expect, it } from 'vitest';
import { showFailureCard, sourceGone, SOURCE_GONE_ERROR } from './sourceMissing';

describe('sourceMissing', () => {
  it('reads the flag', () => {
    expect(sourceGone({ source_missing: true })).toBe(true);
    expect(sourceGone({})).toBe(false);
    expect(sourceGone(null)).toBe(false);
  });
  it('hides a failure card that repeats the notice', () => {
    expect(showFailureCard({ status: 'failed', error: SOURCE_GONE_ERROR, source_missing: true })).toBe(false);
    expect(showFailureCard({ status: 'failed', error: null, source_missing: true })).toBe(false);
  });
  it('keeps real failures', () => {
    expect(showFailureCard({ status: 'failed', error: 'ffmpeg died', source_missing: true })).toBe(true);
    expect(showFailureCard({ status: 'failed', error: SOURCE_GONE_ERROR })).toBe(true);
    expect(showFailureCard({ status: 'ready', error: null })).toBe(false);
  });
});
