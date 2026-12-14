import { beforeEach, describe, expect, it } from 'vitest';
import type { Show } from './api';
import { getShowsState, pickShow, removeShowFromStore, resetShows, setDefaultInStore, setShows, upsertShow } from './shows';
import { DEFAULT_SHOW } from './showModel';

const mk = (id: string, name: string): Show => ({ ...DEFAULT_SHOW, id, name });

describe('shows store', () => {
  beforeEach(resetShows);

  it('starts empty and falls back to the built-in defaults', () => {
    expect(getShowsState().loaded).toBe(false);
    expect(pickShow(getShowsState(), 'nope')).toBe(DEFAULT_SHOW);
  });
  it('picks the episode show, else the default, else the first', () => {
    setShows([mk('a', 'A'), mk('b', 'B')], 'b');
    const s = getShowsState();
    expect(pickShow(s, 'a').name).toBe('A');
    expect(pickShow(s, undefined).name).toBe('B');
    expect(pickShow(s, 'gone').name).toBe('B');
    setShows([mk('a', 'A')], null);
    expect(pickShow(getShowsState(), null).name).toBe('A');
  });
  it('updates after a save', () => {
    setShows([mk('a', 'A')], 'a');
    upsertShow(mk('a', 'Renamed'));
    upsertShow(mk('c', 'C'));
    expect(getShowsState().shows.map((s) => s.name)).toEqual(['Renamed', 'C']);
  });
  it('notifies subscribers and moves the default on delete', async () => {
    const { subscribeShows } = await import('./shows');
    let n = 0;
    subscribeShows(() => n++);
    setShows([mk('a', 'A'), mk('b', 'B')], 'a');
    setDefaultInStore('b');
    removeShowFromStore('b');
    expect(getShowsState().defaultId).toBe('a');
    expect(n).toBe(3);
  });
});
