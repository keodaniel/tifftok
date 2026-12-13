export function indexOfClip(ids: string[], clipId: string): number {
  return ids.indexOf(clipId);
}

export function nextId(ids: string[], clipId: string): string | null {
  const i = ids.indexOf(clipId);
  return i >= 0 && i < ids.length - 1 ? ids[i + 1] : null;
}

export function prevId(ids: string[], clipId: string): string | null {
  const i = ids.indexOf(clipId);
  return i > 0 ? ids[i - 1] : null;
}

/** Swipe up (finger moves up, dy < 0) shows the next clip. Null if too short or mostly horizontal. */
export function swipeDirection(dx: number, dy: number, threshold = 60): 'next' | 'prev' | null {
  if (Math.abs(dy) < threshold || Math.abs(dx) > Math.abs(dy)) return null;
  return dy < 0 ? 'next' : 'prev';
}
