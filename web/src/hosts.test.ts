import { describe, expect, it } from 'vitest';
import { hostNameFor } from './hosts';

const H = { left: 'Wes', right: 'Tiff' };
const V = { SPEAKER_00: 'left', SPEAKER_01: 'right' };

describe('hostNameFor', () => {
  it('maps a voice to the host on that side', () => {
    expect(hostNameFor('SPEAKER_00', V, 0, H)).toBe('Wes');
    expect(hostNameFor('SPEAKER_01', V, 0, H)).toBe('Tiff');
  });
  it('applies the swap', () => {
    expect(hostNameFor('SPEAKER_00', V, 1, H)).toBe('Tiff');
    expect(hostNameFor('SPEAKER_01', V, true, H)).toBe('Wes');
  });
  it('uses custom names', () => {
    expect(hostNameFor('SPEAKER_00', V, 0, { left: 'Sam', right: 'Jo' })).toBe('Sam');
  });
  it('falls back to Speaker N', () => {
    expect(hostNameFor('SPEAKER_02', V, 0, H)).toBe('Speaker 3');
    expect(hostNameFor('SPEAKER_01', undefined, 0, H)).toBe('Speaker 2');
    expect(hostNameFor('SPEAKER_01', { SPEAKER_00: 'maybe', SPEAKER_01: 'x' }, 0, H)).toBe('Speaker 2');
    expect(hostNameFor('Guest', V, 0, H)).toBe('Guest');
  });
  it('is empty without a label', () => {
    expect(hostNameFor(null, V, 0, H)).toBe('');
  });
});
