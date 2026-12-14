import type { Hosts, SetupData, SetupStatus } from './api';

export type Side = 'left' | 'right';
/** [x, y, w, h] as fractions of the frame. */
export type FBox = [number, number, number, number];
export type FBoxes = Record<Side, FBox>;
export type Handle = 'move' | 'nw' | 'ne' | 'sw' | 'se';

export const MIN_FRAC = 0.1;
export const VOICE_CONFIDENCE_MIN = 0.6;

/** Vertical stills first, then landscape. */
export const VERTICAL_STILLS = ['active_left', 'active_right', 'split', 'wide'] as const;
export const LANDSCAPE_STILLS = ['land_wide'] as const;
export const STILL_NAMES: Record<string, string> = {
  active_left: 'Left host',
  active_right: 'Right host',
  split: 'Split screen',
  wide: 'Wide',
  land_wide: 'Whole frame',
};

/** The framing waits for the user. Any other "needs_*" status (an old API's name for it) counts too. */
export const needsReview = (s: SetupStatus | string | undefined | null) =>
  s === 'proposed' || (typeof s === 'string' && s.startsWith('needs_'));

const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v));
const r4 = (v: number) => Math.round(v * 10000) / 10000;

/** Source-pixel box to fractions of the frame. */
export function boxToFraction(box: number[], frame: [number, number]): FBox {
  const [x, y, w, h] = box;
  return [r4(x / frame[0]), r4(y / frame[1]), r4(w / frame[0]), r4(h / frame[1])];
}

/** Both host boxes as fractions, or null when the setup has no frame or a box is missing. */
export function hostFractions(setup: SetupData | null | undefined): FBoxes | null {
  const f = setup?.frame;
  const l = setup?.hosts?.left?.box;
  const r = setup?.hosts?.right?.box;
  if (!f || !(f[0] > 0) || !(f[1] > 0) || !l || !r) return null;
  return { left: boxToFraction(l, f), right: boxToFraction(r, f) };
}

/** Move or resize a box by a drag of (dx, dy) fractions; stays inside the frame and above MIN_FRAC. */
export function dragBox(start: FBox, handle: Handle, dx: number, dy: number): FBox {
  let [x, y, w, h] = start;
  if (handle === 'move') {
    x = clamp(x + dx, 0, 1 - w);
    y = clamp(y + dy, 0, 1 - h);
    return [r4(x), r4(y), w, h];
  }
  let x0 = x, y0 = y, x1 = x + w, y1 = y + h;
  if (handle === 'nw' || handle === 'sw') x0 = clamp(x0 + dx, 0, x1 - MIN_FRAC);
  else x1 = clamp(x1 + dx, x0 + MIN_FRAC, 1);
  if (handle === 'nw' || handle === 'ne') y0 = clamp(y0 + dy, 0, y1 - MIN_FRAC);
  else y1 = clamp(y1 + dy, y0 + MIN_FRAC, 1);
  return [r4(x0), r4(y0), r4(x1 - x0), r4(y1 - y0)];
}

export const sameBoxes = (a: FBoxes, b: FBoxes) =>
  (['left', 'right'] as Side[]).every((s) => a[s].every((v, i) => Math.abs(v - b[s][i]) < 1e-4));

const other = (s: Side): Side => (s === 'left' ? 'right' : 'left');

/** Voice to host mapping with the swap applied. */
export function effectiveVoices(voices: Record<string, string> | undefined, swap: boolean | number): Record<string, Side> {
  const out: Record<string, Side> = {};
  for (const [k, v] of Object.entries(voices ?? {})) {
    if (v !== 'left' && v !== 'right') continue;
    out[k] = swap ? other(v) : v;
  }
  return out;
}

/** The voice speaking for a host under the effective mapping, or null. */
export function voiceFor(eff: Record<string, Side>, side: Side): string | null {
  return Object.keys(eff).sort().find((k) => eff[k] === side) ?? null;
}

/** "Voice 1", "Voice 2" by sorted label order. */
export function voiceName(voices: Record<string, string> | undefined, label: string): string {
  const i = Object.keys(voices ?? {}).sort().indexOf(label);
  return i < 0 ? label : `Voice ${i + 1}`;
}

/** Low confidence: ask which voice is which. Null (voices not matched yet) is not a question. */
export const askWhoIsThis = (conf: number | null | undefined, voices: Record<string, string> | undefined) =>
  typeof conf === 'number' && conf < VOICE_CONFIDENCE_MIN && Object.keys(voices ?? {}).length > 0;

/** Does choosing `side` for `label` mean swapping? Only when it differs from the current mapping. */
export function choiceNeedsSwap(eff: Record<string, Side>, label: string, side: Side): boolean {
  return eff[label] !== undefined && eff[label] !== side;
}

/** File served under setup.files for a path like "previews/voice_SPEAKER_00.m4a" (worker lower-cases names). */
export function fileUrl(files: Record<string, string> | undefined, path: string | undefined): string | null {
  if (!path) return null;
  const name = path.split('/').pop()!.toLowerCase();
  return files?.[name] ?? null;
}

/** Caption for a still: "Sam (left)" for the host stills, the fixed name otherwise. */
export function stillLabel(name: string, hosts: Hosts): string {
  if (name === 'active_left') return `${hosts.left} (left)`;
  if (name === 'active_right') return `${hosts.right} (right)`;
  return STILL_NAMES[name] ?? name;
}

/** "Sam: Voice 1 · Jo: Voice 2" under the current mapping. */
export function voiceStatus(
  eff: Record<string, Side>,
  voices: Record<string, string> | undefined,
  hosts: Hosts,
): string {
  return (['left', 'right'] as Side[]).map((s) => {
    const v = voiceFor(eff, s);
    return `${hosts[s]}: ${v ? voiceName(voices, v) : 'unknown'}`;
  }).join(' · ');
}
