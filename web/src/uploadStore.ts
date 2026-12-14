import { useSyncExternalStore } from 'react';
import { createEpisode, startEdit } from './api';
import { uploadFile, type UploadOptions } from './upload';

export type UploadState =
  | { kind: 'idle' }
  | { kind: 'uploading'; name: string; title: string; sent: number; total: number; id: string | null }
  | { kind: 'done'; name: string; title: string; id: string }
  | { kind: 'paused'; name: string; title: string; detail: string };

export const DONE_MS = 4000;

let state: UploadState = { kind: 'idle' };
let doneTimer: ReturnType<typeof setTimeout> | undefined;
const listeners = new Set<() => void>();

function set(next: UploadState) {
  state = next;
  listeners.forEach((l) => l());
}

export const getUploadState = () => state;
export function subscribeUpload(l: () => void) {
  listeners.add(l);
  return () => void listeners.delete(l);
}
export const useUpload = () => useSyncExternalStore(subscribeUpload, getUploadState, getUploadState);

export function dismissUpload() {
  clearTimeout(doneTimer);
  if (state.kind === 'done' || state.kind === 'paused') set({ kind: 'idle' });
}

/** Test helper. */
export function resetUploadStore() {
  clearTimeout(doneTimer);
  state = { kind: 'idle' };
}

export function titleFromFileName(name: string): string {
  const t = name.replace(/\.[^./\\]+$/, '').trim();
  return t || name;
}

export interface StartOptions {
  title?: string;
  alsoFull?: boolean;
  /** Which show the episode belongs to (default show when omitted). */
  showId?: string;
  upload?: (file: File, opts: UploadOptions) => Promise<string>;
  startEdit?: (id: string) => Promise<unknown>;
}

/** Runs one upload in the module store; it keeps going while the user navigates. */
export async function startUpload(file: File, opts: StartOptions = {}): Promise<void> {
  if (state.kind === 'uploading') return;
  clearTimeout(doneTimer);
  const title = opts.title?.trim() || titleFromFileName(file.name);
  const name = file.name;
  const patch = (p: { sent?: number; total?: number; id?: string }) => {
    if (state.kind === 'uploading') set({ ...state, ...p });
  };
  set({ kind: 'uploading', name, title, sent: 0, total: file.size, id: null });
  try {
    const id = await (opts.upload ?? uploadFile)(file, {
      onProgress: (sent, total) => patch({ sent, total }),
      deps: {
        createEpisode: async (b) => {
          const r = await createEpisode({ ...b, title, ...(opts.showId ? { show_id: opts.showId } : {}) });
          patch({ id: r.id });
          return r;
        },
      },
    });
    if (opts.alsoFull) {
      try {
        await (opts.startEdit ?? startEdit)(id);
      } catch {
        /* the full episode can be started from the episode page */
      }
    }
    set({ kind: 'done', name, title, id });
    doneTimer = setTimeout(() => {
      if (state.kind === 'done') set({ kind: 'idle' });
    }, DONE_MS);
  } catch (err) {
    set({ kind: 'paused', name, title, detail: err instanceof Error ? err.message : String(err) });
  }
}
