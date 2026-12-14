import { describe, expect, it } from 'vitest';
import { hostNameFor } from './hosts';
import { DEFAULT_SHOW } from './showModel';

const SHOW = {
  hosts: [
    { name: 'Sam', seat: 'left' as const },
    { name: 'Jo', seat: 'right' as const },
  ],
};
const V = { SPEAKER_00: 'left', SPEAKER_01: 'right' };

describe('hostNameFor', () => {
  it('maps a voice to the host on that seat', () => {
    expect(hostNameFor('SPEAKER_00', V, 0, SHOW)).toBe('Sam');
    expect(hostNameFor('SPEAKER_01', V, 0, SHOW)).toBe('Jo');
  });
  it('finds the seated host whatever the list order', () => {
    const show = { hosts: [{ name: 'Jo', seat: 'right' as const }, { name: 'Sam', seat: 'left' as const }] };
    expect(hostNameFor('SPEAKER_00', V, 0, show)).toBe('Sam');
  });
  it('applies the swap', () => {
    expect(hostNameFor('SPEAKER_00', V, 1, SHOW)).toBe('Jo');
    expect(hostNameFor('SPEAKER_01', V, true, SHOW)).toBe('Sam');
  });
  it('uses neutral defaults, never real names', () => {
    expect(hostNameFor('SPEAKER_00', V, 0, DEFAULT_SHOW)).toBe('Host 1');
    expect(hostNameFor('SPEAKER_01', V, 0, undefined)).toBe('Host 2');
  });
  it('maps extra voices to off-camera hosts in order', () => {
    const show = { hosts: [...SHOW.hosts, { name: 'Alex', seat: null }, { name: 'Riley', seat: null }] };
    expect(hostNameFor('SPEAKER_02', V, 0, show)).toBe('Alex');
    expect(hostNameFor('SPEAKER_03', { ...V, SPEAKER_02: 'maybe' }, 0, show)).toBe('Riley');
    expect(hostNameFor('SPEAKER_02', { ...V, SPEAKER_02: 'maybe' }, 0, show)).toBe('Alex');
  });
  it('falls back to Speaker N', () => {
    expect(hostNameFor('SPEAKER_02', V, 0, SHOW)).toBe('Speaker 3');
    expect(hostNameFor('SPEAKER_01', undefined, 0, SHOW)).toBe('Speaker 2');
    expect(hostNameFor('SPEAKER_01', { SPEAKER_00: 'maybe', SPEAKER_01: 'x' }, 0, SHOW)).toBe('Speaker 2');
    expect(hostNameFor('Guest', V, 0, SHOW)).toBe('Guest');
  });
  it('is empty without a label', () => {
    expect(hostNameFor(null, V, 0, SHOW)).toBe('');
  });
});
