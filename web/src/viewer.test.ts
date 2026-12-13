import { describe, expect, it } from 'vitest';
import { indexOfClip, nextId, prevId, swipeDirection } from './viewer';

const ids = ['a', 'b', 'c'];

describe('viewer helpers', () => {
  it('finds index', () => {
    expect(indexOfClip(ids, 'b')).toBe(1);
    expect(indexOfClip(ids, 'z')).toBe(-1);
  });
  it('next and prev, null at ends and for unknown', () => {
    expect(nextId(ids, 'a')).toBe('b');
    expect(nextId(ids, 'c')).toBeNull();
    expect(prevId(ids, 'a')).toBeNull();
    expect(prevId(ids, 'c')).toBe('b');
    expect(nextId(ids, 'z')).toBeNull();
    expect(prevId(ids, 'z')).toBeNull();
  });
  it('swipe direction', () => {
    expect(swipeDirection(0, -100)).toBe('next');
    expect(swipeDirection(5, 100)).toBe('prev');
    expect(swipeDirection(0, -30)).toBeNull();
    expect(swipeDirection(120, -80)).toBeNull();
  });
});
