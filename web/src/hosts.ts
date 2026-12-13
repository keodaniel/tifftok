import { useEffect, useState } from 'react';
import { getSettings, type Hosts } from './api';
import { effectiveVoices } from './setup';

export const DEFAULT_HOSTS: Hosts = { left: 'Wes', right: 'Tiff' };

let cache: Hosts = DEFAULT_HOSTS;
let fetched = false;
const listeners = new Set<(h: Hosts) => void>();

/** Replace the cached names (SettingsPage calls this after saving). */
export function setHostsCache(h: Hosts) {
  cache = h;
  fetched = true;
  listeners.forEach((l) => l(h));
}

/** Test helper. */
export function resetHostsCache() {
  cache = DEFAULT_HOSTS;
  fetched = false;
  listeners.clear();
}

/** Host names, fetched once per page load. Shows the defaults until (or if) the fetch fails. */
export function useHosts(): Hosts {
  const [h, setH] = useState<Hosts>(cache);
  useEffect(() => {
    listeners.add(setH);
    setH(cache);
    if (!fetched) {
      fetched = true;
      getSettings()
        .then((s) => {
          if (s?.hosts?.left && s?.hosts?.right) setHostsCache(s.hosts);
        })
        .catch(() => { fetched = false; });
    }
    return () => { listeners.delete(setH); };
  }, []);
  return h;
}

/** "Speaker 2" for a diarization label: by position among the known voices, else by its number. */
function fallbackName(label: string, voices: Record<string, string> | undefined): string {
  const keys = Object.keys(voices ?? {}).sort();
  const i = keys.indexOf(label);
  if (i >= 0) return `Speaker ${i + 1}`;
  const m = /^speaker[_ ]?0*(\d+)$/i.exec(label);
  return m ? `Speaker ${Number(m[1]) + 1}` : label;
}

/** Diarization label (SPEAKER_00) to the host's name, with Tiff's swap applied. */
export function hostNameFor(
  label: string | null,
  voices: Record<string, string> | undefined,
  swap: boolean | number,
  hosts: Hosts,
): string {
  if (!label) return '';
  const side = effectiveVoices(voices, swap)[label];
  return side ? hosts[side] : fallbackName(label, voices);
}
