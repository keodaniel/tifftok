import { describe, expect, it } from 'vitest';
import type { SetupData } from './api';
import {
  askWhoIsThis, boxToFraction, choiceNeedsSwap, dragBox, effectiveVoices, fileUrl, hostFractions, needsReview, sameBoxes,
  stillLabel, voiceFor, voiceName, voiceStatus,
} from './setup';

const SETUP: SetupData = {
  frame: [3840, 2160],
  hosts: { left: { box: [192, 216, 1536, 1728] }, right: { box: [2112, 216, 1536, 1728] } },
  voices: { SPEAKER_00: 'right', SPEAKER_01: 'left' },
  voice_confidence: 0.5,
};

describe('fractions', () => {
  it('converts pixel boxes to fractions', () => {
    expect(boxToFraction([192, 216, 1536, 1728], [3840, 2160])).toEqual([0.05, 0.1, 0.4, 0.8]);
    expect(hostFractions(SETUP)!.right).toEqual([0.55, 0.1, 0.4, 0.8]);
  });
  it('is null without a frame or a box', () => {
    expect(hostFractions(null)).toBeNull();
    expect(hostFractions({ ...SETUP, frame: undefined })).toBeNull();
    expect(hostFractions({ ...SETUP, hosts: { left: { box: [0, 0, 1, 1] } } })).toBeNull();
  });
});

describe('dragBox', () => {
  const b: [number, number, number, number] = [0.1, 0.1, 0.3, 0.5];
  it('moves and clamps to the frame', () => {
    expect(dragBox(b, 'move', 0.2, 0.1)).toEqual([0.3, 0.2, 0.3, 0.5]);
    expect(dragBox(b, 'move', 5, 5)).toEqual([0.7, 0.5, 0.3, 0.5]);
    expect(dragBox(b, 'move', -5, -5)).toEqual([0, 0, 0.3, 0.5]);
  });
  it('resizes from each corner', () => {
    expect(dragBox(b, 'se', 0.1, 0.1)).toEqual([0.1, 0.1, 0.4, 0.6]);
    expect(dragBox(b, 'nw', 0.05, 0.05)).toEqual([0.15, 0.15, 0.25, 0.45]);
    expect(dragBox(b, 'ne', 0.1, -0.05)).toEqual([0.1, 0.05, 0.4, 0.55]);
    expect(dragBox(b, 'sw', -0.05, 0.1)).toEqual([0.05, 0.1, 0.35, 0.6]);
  });
  it('keeps a minimum size and stays inside the frame', () => {
    expect(dragBox(b, 'se', -5, -5)).toEqual([0.1, 0.1, 0.1, 0.1]);
    expect(dragBox(b, 'nw', 5, 5)).toEqual([0.3, 0.5, 0.1, 0.1]);
    expect(dragBox(b, 'se', 5, 5)).toEqual([0.1, 0.1, 0.9, 0.9]);
    expect(dragBox(b, 'nw', -5, -5)).toEqual([0, 0, 0.4, 0.6]);
  });
  it('compares box sets', () => {
    const a = hostFractions(SETUP)!;
    expect(sameBoxes(a, { ...a })).toBe(true);
    expect(sameBoxes(a, { ...a, left: dragBox(a.left, 'move', 0.05, 0) })).toBe(false);
  });
});

describe('voices', () => {
  it('applies swap to the mapping', () => {
    expect(effectiveVoices(SETUP.voices, 0)).toEqual({ SPEAKER_00: 'right', SPEAKER_01: 'left' });
    expect(effectiveVoices(SETUP.voices, 1)).toEqual({ SPEAKER_00: 'left', SPEAKER_01: 'right' });
    expect(effectiveVoices({ A: 'middle' }, 0)).toEqual({});
    expect(effectiveVoices(undefined, 1)).toEqual({});
  });
  it('finds the voice for a host and names voices', () => {
    const eff = effectiveVoices(SETUP.voices, 1);
    expect(voiceFor(eff, 'left')).toBe('SPEAKER_00');
    expect(voiceFor({}, 'left')).toBeNull();
    expect(voiceName(SETUP.voices, 'SPEAKER_01')).toBe('Voice 2');
  });
  it('asks only for low, known confidence', () => {
    expect(askWhoIsThis(0.5, SETUP.voices)).toBe(true);
    expect(askWhoIsThis(0.6, SETUP.voices)).toBe(false);
    expect(askWhoIsThis(null, SETUP.voices)).toBe(false);
    expect(askWhoIsThis(0.2, {})).toBe(false);
  });
  it('a choice swaps only when it opposes the current mapping', () => {
    const eff = effectiveVoices(SETUP.voices, 0);
    expect(choiceNeedsSwap(eff, 'SPEAKER_00', 'right')).toBe(false);
    expect(choiceNeedsSwap(eff, 'SPEAKER_00', 'left')).toBe(true);
    expect(choiceNeedsSwap(effectiveVoices(SETUP.voices, 1), 'SPEAKER_00', 'left')).toBe(false);
    expect(choiceNeedsSwap(eff, 'NOPE', 'left')).toBe(false);
  });
});

describe('files and status', () => {
  const files = { 'active_left.jpg': '/a', 'voice_speaker_00.m4a': '/v' };
  it('maps setup paths to served urls', () => {
    expect(fileUrl(files, 'previews/active_left.jpg')).toBe('/a');
    expect(fileUrl(files, 'previews/voice_SPEAKER_00.m4a')).toBe('/v');
    expect(fileUrl(files, 'previews/wide.jpg')).toBeNull();
    expect(fileUrl(files, undefined)).toBeNull();
  });
  it('flags setups that need a look', () => {
    expect(needsReview('proposed')).toBe(true);
    expect(needsReview('needs_review')).toBe(true);
    expect(needsReview('needs_old_name')).toBe(true); // an older API's name for it
    expect(needsReview('confirmed')).toBe(false);
    expect(needsReview('none')).toBe(false);
  });
});

describe('host names', () => {
  const H = { left: 'Sam', right: 'Jo' };
  it('labels stills', () => {
    expect(stillLabel('active_left', H)).toBe('Sam (left)');
    expect(stillLabel('active_right', H)).toBe('Jo (right)');
    expect(stillLabel('split', H)).toBe('Split screen');
  });
  it('writes the voice status line', () => {
    const eff = effectiveVoices(SETUP.voices, 0);
    expect(voiceStatus(eff, SETUP.voices, H)).toBe('Sam: Voice 2 · Jo: Voice 1');
    expect(voiceStatus(effectiveVoices(SETUP.voices, 1), SETUP.voices, H)).toBe('Sam: Voice 1 · Jo: Voice 2');
    expect(voiceStatus({}, undefined, H)).toBe('Sam: unknown · Jo: unknown');
  });
});
