import { useEffect, useSyncExternalStore } from 'react';
import { listShows, type Show } from './api';
import { DEFAULT_SHOW } from './showModel';

export interface ShowsState {
  shows: Show[];
  defaultId: string | null;
  /** The list has arrived (or failed; then shows is empty and the built-in defaults are used). */
  loaded: boolean;
}

const EMPTY: ShowsState = { shows: [], defaultId: null, loaded: false };
let state: ShowsState = EMPTY;
let inflight: Promise<void> | null = null;
const listeners = new Set<() => void>();

function set(next: ShowsState) {
  state = next;
  listeners.forEach((l) => l());
}

export const getShowsState = () => state;
export function subscribeShows(l: () => void) {
  listeners.add(l);
  return () => void listeners.delete(l);
}

/** Replace the whole list (after a fetch). */
export function setShows(shows: Show[], defaultId: string | null) {
  set({ shows, defaultId: defaultId ?? shows[0]?.id ?? null, loaded: true });
}

/** Add or replace one show (after save or create). */
export function upsertShow(show: Show) {
  const has = state.shows.some((s) => s.id === show.id);
  const shows = has ? state.shows.map((s) => (s.id === show.id ? show : s)) : [...state.shows, show];
  set({ shows, defaultId: state.defaultId ?? show.id, loaded: true });
}

export function removeShowFromStore(id: string) {
  const shows = state.shows.filter((s) => s.id !== id);
  set({ shows, defaultId: state.defaultId === id ? shows[0]?.id ?? null : state.defaultId, loaded: true });
}

export function setDefaultInStore(id: string) {
  set({ ...state, defaultId: id });
}

/** Fetch once per page load (force to refetch). A failure leaves the defaults in place and allows a retry. */
export function loadShows(force = false): Promise<void> {
  if (inflight) return inflight;
  if (state.loaded && !force) return Promise.resolve();
  inflight = listShows()
    .then((r) => setShows(r.shows ?? [], r.default_id ?? null))
    .catch(() => { /* keep defaults; the next screen retries */ })
    .finally(() => { inflight = null; });
  return inflight;
}

/** Test helper. */
export function resetShows() {
  state = EMPTY;
  inflight = null;
  listeners.clear();
}

/** The show with this id, else the default show, else the first, else the built-in defaults. */
export function pickShow(s: ShowsState, showId?: string | null): Show {
  return (
    (showId ? s.shows.find((x) => x.id === showId) : undefined) ??
    s.shows.find((x) => x.id === s.defaultId) ??
    s.shows[0] ??
    DEFAULT_SHOW
  );
}

export function useShows(): ShowsState {
  const s = useSyncExternalStore(subscribeShows, getShowsState, getShowsState);
  useEffect(() => {
    if (!s.loaded) void loadShows();
  }, [s.loaded]);
  return s;
}

/** The show of an episode (pass its show_id), or the default show. */
export function useShow(showId?: string | null): Show {
  return pickShow(useShows(), showId);
}
