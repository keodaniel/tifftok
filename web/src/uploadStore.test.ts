import { afterEach, describe, expect, it, vi } from 'vitest';
import {
  DONE_MS,
  getUploadState,
  resetUploadStore,
  startUpload,
  subscribeUpload,
  titleFromFileName,
} from './uploadStore';

const file = new File([new Uint8Array(100)], 'IMG_2601.MOV');

afterEach(() => {
  vi.useRealTimers();
  resetUploadStore();
});

describe('uploadStore', () => {
  it('derives a title from the file name', () => {
    expect(titleFromFileName('IMG_2601.MOV')).toBe('IMG_2601');
    expect(titleFromFileName('a.b.mp4')).toBe('a.b');
  });

  it('reports progress, then done, and clears after 4 s', async () => {
    vi.useFakeTimers();
    const seen: number[] = [];
    const unsub = subscribeUpload(() => {
      const s = getUploadState();
      if (s.kind === 'uploading') seen.push(s.sent);
    });
    const startEdit = vi.fn(async () => {});
    await startUpload(file, {
      alsoFull: true,
      startEdit,
      upload: async (_f, o) => {
        o.onProgress?.(40, 100);
        expect(getUploadState()).toMatchObject({ kind: 'uploading', sent: 40, total: 100, title: 'IMG_2601' });
        o.onProgress?.(100, 100);
        return 'ep1';
      },
    });
    unsub();
    expect(seen).toContain(40);
    expect(startEdit).toHaveBeenCalledWith('ep1');
    expect(getUploadState()).toMatchObject({ kind: 'done', id: 'ep1' });
    vi.advanceTimersByTime(DONE_MS + 1);
    expect(getUploadState().kind).toBe('idle');
  });

  it('turns an error into the paused state', async () => {
    await startUpload(file, {
      upload: async () => {
        throw new Error('Network error');
      },
    });
    expect(getUploadState()).toMatchObject({ kind: 'paused', detail: 'Network error', name: 'IMG_2601.MOV' });
  });

  it('keeps going with no subscribers', async () => {
    let finish!: (id: string) => void;
    const p = startUpload(file, { upload: () => new Promise<string>((r) => (finish = r)) });
    expect(getUploadState().kind).toBe('uploading');
    finish('ep2');
    await p;
    expect(getUploadState()).toMatchObject({ kind: 'done', id: 'ep2' });
  });

  it('sends the chosen show with the new episode', async () => {
    const fetchMock = vi.fn(async () => new Response(JSON.stringify({ id: 'e9', part_size: 5, part_count: 1 }), { status: 200 }));
    vi.stubGlobal('fetch', fetchMock);
    try {
      await startUpload(file, {
        showId: 'show-b',
        upload: async (f, o) => {
          const r = await o.deps!.createEpisode!({ file_name: f.name, size_bytes: f.size });
          return r.id;
        },
      });
    } finally {
      vi.unstubAllGlobals();
    }
    const init = fetchMock.mock.calls[0] as unknown as [string, RequestInit];
    expect(init[0]).toBe('/api/episodes');
    expect(JSON.parse(init[1].body as string)).toMatchObject({ show_id: 'show-b' });
    expect(getUploadState()).toMatchObject({ kind: 'done', id: 'e9' });
  });
});
