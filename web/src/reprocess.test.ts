import { describe, expect, it } from 'vitest';
import { confirmText, modesFor, needsConfirm, replacesClips, REPROCESS_MODES } from './reprocess';

describe('reprocess', () => {
  it('lists three modes', () => {
    expect(REPROCESS_MODES.map((m) => m.mode)).toEqual(['render', 'clips', 'full']);
  });
  it('hides re-render for audio episodes', () => {
    expect(modesFor(true).map((m) => m.mode)).toEqual(['clips', 'full']);
    expect(modesFor(false)).toEqual(REPROCESS_MODES);
  });
  it('knows which modes replace clips', () => {
    expect(replacesClips('render')).toBe(false);
    expect(replacesClips('clips')).toBe(true);
    expect(replacesClips('full')).toBe(true);
  });
  it('confirms only when clips would be lost', () => {
    expect(needsConfirm('render', 5)).toBe(false);
    expect(needsConfirm('clips', 0)).toBe(false);
    expect(needsConfirm('full', 3)).toBe(true);
  });
  it('words the confirm', () => {
    expect(confirmText(1)).toBe('Tap again to replace 1 clip');
    expect(confirmText(7)).toBe('Tap again to replace 7 clips');
  });
});
