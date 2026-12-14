import { describe, expect, it } from 'vitest';
import { APP_NAME, appNameFrom, DEFAULT_APP_NAME } from './brand';

describe('app name', () => {
  it('defaults to Podclip', () => {
    expect(DEFAULT_APP_NAME).toBe('Podclip');
    expect(appNameFrom(undefined)).toBe('Podclip');
    expect(appNameFrom('  ')).toBe('Podclip');
    expect(appNameFrom(42)).toBe('Podclip');
  });
  it('takes a configured name', () => {
    expect(appNameFrom(' Clipper ')).toBe('Clipper');
  });
  it('is set', () => {
    expect(APP_NAME.length).toBeGreaterThan(0);
  });
});
