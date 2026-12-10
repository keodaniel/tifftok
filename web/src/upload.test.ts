import { describe, expect, it, vi } from 'vitest';
import { BACKOFF_MS, partCount, partRange, STORAGE_KEY, uploadFile, type UploadDeps } from './upload';

const PS = 10;
function mkFile(size: number) {
  return new File([new Uint8Array(size)], 'a.mov', { type: 'video/quicktime', lastModified: 123 });
}
function store() {
  const m = new Map<string, string>();
  return {
    getItem: (k: string) => m.get(k) ?? null,
    setItem: (k: string, v: string) => void m.set(k, v),
    removeItem: (k: string) => void m.delete(k),
    m,
  };
}
// eslint-disable-next-line @typescript-eslint/no-explicit-any
function deps(over: Partial<UploadDeps> = {}): any {
  const storage = store();
  const d = {
    createEpisode: vi.fn(async () => ({ id: 'e1', part_size: PS, part_count: 3 })),
    listParts: vi.fn(async () => ({ parts: [] as number[] })),
    completeEpisode: vi.fn(async () => ({ status: 'queued' as const })),
    putPart: vi.fn(async (_u: string, _b: Blob, p: (n: number) => void) => p(1)),
    sleep: vi.fn(async () => {}),
    storage,
    wakeLock: null,
    ...over,
  } satisfies Partial<UploadDeps>;
  return d;
}

describe('part math', () => {
  it('splits sizes', () => {
    expect(partCount(25, 10)).toBe(3);
    expect(partCount(20, 10)).toBe(2);
    expect(partRange(1, 10, 25)).toEqual([0, 10]);
    expect(partRange(3, 10, 25)).toEqual([20, 25]);
  });
});

describe('uploadFile', () => {
  it('uploads all parts, completes, clears storage', async () => {
    const d = deps();
    const progress: number[] = [];
    const id = await uploadFile(mkFile(25), { deps: d, onProgress: (s) => progress.push(s) });
    expect(id).toBe('e1');
    const urls = d.putPart.mock.calls.map((c: any[]) => c[0]).sort();
    expect(urls).toEqual(['/api/episodes/e1/parts/1', '/api/episodes/e1/parts/2', '/api/episodes/e1/parts/3']);
    expect(d.putPart.mock.calls.find((c: any[]) => c[0].endsWith('/3'))![1].size).toBe(5);
    expect(d.completeEpisode).toHaveBeenCalledWith('e1');
    expect(d.storage.getItem(STORAGE_KEY)).toBeNull();
    expect(progress[progress.length - 1]).toBe(25);
  });

  it('resumes: only missing parts are sent', async () => {
    const d = deps({ listParts: vi.fn(async () => ({ parts: [1, 3] })) });
    d.storage.setItem(
      STORAGE_KEY,
      JSON.stringify({ id: 'e1', name: 'a.mov', size: 25, lastModified: 123, part_count: 3, part_size: PS }),
    );
    await uploadFile(mkFile(25), { deps: d });
    expect(d.createEpisode).not.toHaveBeenCalled();
    expect(d.putPart.mock.calls.map((c: any[]) => c[0])).toEqual(['/api/episodes/e1/parts/2']);
    expect(d.completeEpisode).toHaveBeenCalled();
  });

  it('retries with backoff, then pauses and keeps resume state', async () => {
    const put = vi.fn(async () => {
      throw new Error('boom');
    });
    const d = deps({ putPart: put, createEpisode: vi.fn(async () => ({ id: 'e1', part_size: PS, part_count: 1 })) });
    await expect(uploadFile(mkFile(5), { deps: d })).rejects.toThrow('boom');
    expect(put).toHaveBeenCalledTimes(6);
    expect(d.sleep.mock.calls.map((c: any[]) => c[0])).toEqual(BACKOFF_MS);
    expect(d.completeEpisode).not.toHaveBeenCalled();
    expect(d.storage.getItem(STORAGE_KEY)).not.toBeNull();
  });

  it('recovers when a retry succeeds', async () => {
    let n = 0;
    const d = deps({
      createEpisode: vi.fn(async () => ({ id: 'e1', part_size: PS, part_count: 1 })),
      putPart: vi.fn(async () => {
        if (n++ < 2) throw new Error('flaky');
      }),
    });
    await uploadFile(mkFile(5), { deps: d });
    expect(d.putPart).toHaveBeenCalledTimes(3);
    expect(d.completeEpisode).toHaveBeenCalled();
  });
});
