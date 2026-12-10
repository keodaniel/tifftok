import { completeEpisode, createEpisode, listParts } from './api';

export const STORAGE_KEY = 'tt-upload';
export const CONCURRENCY = 3;
export const MAX_RETRIES = 5; // backoff 1,2,4,8,16 s
export const BACKOFF_MS = [1000, 2000, 4000, 8000, 16000];

export interface SavedUpload {
  id: string;
  name: string;
  size: number;
  lastModified: number;
  part_count: number;
  part_size?: number;
}

export interface UploadDeps {
  createEpisode: typeof createEpisode;
  listParts: typeof listParts;
  completeEpisode: typeof completeEpisode;
  putPart: (url: string, body: Blob, onProgress: (loaded: number) => void, signal?: AbortSignal) => Promise<void>;
  sleep: (ms: number) => Promise<void>;
  storage: Pick<Storage, 'getItem' | 'setItem' | 'removeItem'> | null;
  wakeLock: { request(type: 'screen'): Promise<{ release(): Promise<void> }> } | null;
}

export interface UploadOptions {
  onProgress?: (sent: number, total: number) => void;
  signal?: AbortSignal;
  deps?: Partial<UploadDeps>;
}

/** Part boundaries for part n (1-based). */
export function partRange(n: number, partSize: number, total: number): [number, number] {
  const start = (n - 1) * partSize;
  return [start, Math.min(start + partSize, total)];
}

export function partCount(total: number, partSize: number): number {
  return Math.max(1, Math.ceil(total / partSize));
}

export function putPartXhr(
  url: string,
  body: Blob,
  onProgress: (loaded: number) => void,
  signal?: AbortSignal,
): Promise<void> {
  return new Promise((resolve, reject) => {
    const xhr = new XMLHttpRequest();
    xhr.open('PUT', url);
    xhr.upload.onprogress = (e) => onProgress(e.loaded);
    xhr.onload = () => {
      if (xhr.status >= 200 && xhr.status < 300) return resolve();
      let msg = `Part upload failed (${xhr.status})`;
      try {
        const j = JSON.parse(xhr.responseText);
        if (j?.error) msg = j.error;
      } catch {
        /* ignore */
      }
      reject(new Error(msg));
    };
    xhr.onerror = () => reject(new Error('Network error'));
    xhr.ontimeout = () => reject(new Error('Network timeout'));
    xhr.onabort = () => reject(new Error('Upload cancelled'));
    signal?.addEventListener('abort', () => xhr.abort(), { once: true });
    xhr.send(body);
  });
}

function defaultDeps(): UploadDeps {
  return {
    createEpisode,
    listParts,
    completeEpisode,
    putPart: putPartXhr,
    sleep: (ms) => new Promise((r) => setTimeout(r, ms)),
    storage: typeof localStorage !== 'undefined' ? localStorage : null,
    wakeLock:
      typeof navigator !== 'undefined' && 'wakeLock' in navigator
        ? (navigator as unknown as { wakeLock: UploadDeps['wakeLock'] }).wakeLock
        : null,
  };
}

function readSaved(d: UploadDeps): SavedUpload | null {
  try {
    const raw = d.storage?.getItem(STORAGE_KEY);
    return raw ? (JSON.parse(raw) as SavedUpload) : null;
  } catch {
    return null;
  }
}

/** Uploads a file; resolves with the episode id once the server has queued it. */
export async function uploadFile(file: File, opts: UploadOptions = {}): Promise<string> {
  const d: UploadDeps = { ...defaultDeps(), ...opts.deps };
  const { signal } = opts;
  const total = file.size;

  let lock: { release(): Promise<void> } | null = null;
  try {
    lock = (await d.wakeLock?.request('screen')) ?? null;
  } catch {
    lock = null;
  }

  try {
    // Resume if the picked file matches the saved one.
    let id: string;
    let partSize: number;
    let count: number;
    let done = new Set<number>();
    const saved = readSaved(d);
    let resumed = false;
    if (
      saved &&
      saved.name === file.name &&
      saved.size === file.size &&
      saved.lastModified === file.lastModified
    ) {
      try {
        const r = await d.listParts(saved.id);
        id = saved.id;
        count = saved.part_count;
        partSize = saved.part_size ?? Math.ceil(total / count);
        done = new Set(r.parts);
        resumed = true;
      } catch {
        resumed = false; // server forgot it: start fresh
      }
    }
    if (!resumed) {
      const created = await d.createEpisode({ file_name: file.name, size_bytes: file.size });
      id = created.id;
      partSize = created.part_size;
      count = created.part_count;
      const s: SavedUpload = {
        id,
        name: file.name,
        size: file.size,
        lastModified: file.lastModified,
        part_count: count,
        part_size: partSize,
      };
      d.storage?.setItem(STORAGE_KEY, JSON.stringify(s));
    }
    id = id!;
    partSize = partSize!;
    count = count!;

    // Progress accounting: finished bytes + in-flight bytes per part.
    const finished = new Map<number, number>();
    const inflight = new Map<number, number>();
    for (const n of done) {
      const [a, b] = partRange(n, partSize, total);
      finished.set(n, b - a);
    }
    const report = () => {
      let sent = 0;
      for (const v of finished.values()) sent += v;
      for (const v of inflight.values()) sent += v;
      opts.onProgress?.(Math.min(sent, total), total);
    };
    report();

    const pending: number[] = [];
    for (let n = 1; n <= count; n++) if (!done.has(n)) pending.push(n);

    const sendPart = async (n: number) => {
      const [a, b] = partRange(n, partSize, total);
      const blob = file.slice(a, b);
      let lastErr: unknown;
      for (let attempt = 0; attempt < MAX_RETRIES + 1; attempt++) {
        if (signal?.aborted) throw new Error('Upload cancelled');
        try {
          inflight.set(n, 0);
          await d.putPart(
            `/api/episodes/${id}/parts/${n}`,
            blob,
            (loaded) => {
              inflight.set(n, Math.min(loaded, b - a));
              report();
            },
            signal,
          );
          inflight.delete(n);
          finished.set(n, b - a);
          report();
          return;
        } catch (e) {
          inflight.delete(n);
          report();
          lastErr = e;
          if (attempt < MAX_RETRIES) await d.sleep(BACKOFF_MS[attempt]);
        }
      }
      throw lastErr instanceof Error ? lastErr : new Error('Part upload failed');
    };

    let next = 0;
    let failure: Error | null = null;
    const runner = async () => {
      while (!failure && next < pending.length) {
        const n = pending[next++];
        try {
          await sendPart(n);
        } catch (e) {
          failure = failure ?? (e instanceof Error ? e : new Error(String(e)));
        }
      }
    };
    await Promise.all(Array.from({ length: Math.min(CONCURRENCY, pending.length) }, runner));
    if (failure) throw failure;

    await d.completeEpisode(id);
    d.storage?.removeItem(STORAGE_KEY);
    return id;
  } finally {
    try {
      await lock?.release();
    } catch {
      /* ignore */
    }
  }
}
