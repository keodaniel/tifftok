import type { Show } from './api';
import { offCameraNames, seatNames } from './showModel';
import { effectiveVoices } from './setup';

/** "Speaker 2" for a diarization label: by position among the known voices, else by its number. */
function fallbackName(label: string, voices: Record<string, string> | undefined): string {
  const keys = Object.keys(voices ?? {}).sort();
  const i = keys.indexOf(label);
  if (i >= 0) return `Speaker ${i + 1}`;
  const m = /^speaker[_ ]?0*(\d+)$/i.exec(label);
  return m ? `Speaker ${Number(m[1]) + 1}` : label;
}

/**
 * Display name for a diarization label (SPEAKER_00) under a show.
 * Voices on a seat get that seat's host; the other voices, in label order, get the off-camera hosts in order;
 * anyone left over is "Speaker N".
 */
export function hostNameFor(
  label: string | null,
  voices: Record<string, string> | undefined,
  swap: boolean | number,
  show: Pick<Show, 'hosts'> | null | undefined,
  extraLabels: Iterable<string> = [],
): string {
  if (!label) return '';
  const eff = effectiveVoices(voices, swap);
  const side = eff[label];
  if (side) return seatNames(show)[side];
  const unseated = Array.from(new Set([...Object.keys(voices ?? {}), ...extraLabels, label]))
    .filter((l) => !eff[l])
    .sort();
  const off = offCameraNames(show)[unseated.indexOf(label)];
  return off ?? fallbackName(label, voices);
}
