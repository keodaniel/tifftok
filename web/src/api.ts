export type Status = 'uploading' | 'queued' | 'processing' | 'ready' | 'failed';
export type Stage = 'downloading' | 'checking' | 'transcribing' | 'selecting' | 'rendering' | 'uploading';

export interface EpisodeSummary {
  id: string;
  title: string;
  status: Status;
  stage: Stage | null;
  error: string | null;
  created_at: string;
  clip_count: number;
}

export interface Episode {
  id: string;
  title: string;
  file_name: string;
  size_bytes: number;
  status: Status;
  stage: Stage | null;
  error: string | null;
  swap_speakers: number;
  created_at: string;
  updated_at: string;
}

export type Decision = 'approved' | 'rejected' | null;

export type Category = 'coaching' | 'opinion' | 'story' | 'funny' | 'other';
export type Layout = 'active_speaker' | 'split' | 'wide';

export interface Clip {
  id: string;
  key: string;
  start_s: number;
  end_s: number;
  title: string;
  hook: string;
  caption: string;
  category: Category;
  score: number | null;
  layout: Layout;
  reason: string;
  decision: Decision;
  subtitle_overrides: Record<string, string>;
  render_status: RenderStatus;
  render_error: string | null;
  version: number;
}

export type RenderStatus = 'queued' | 'rendering' | 'failed' | null;
/** [start, end, text, speaker] */
export type Word = [number, number, string, string | null];
export interface ClipPatch {
  start_s?: number;
  end_s?: number;
  layout?: Layout;
  hook?: string;
  caption?: string;
  subtitle_overrides?: Record<string, string>;
}

async function request<T>(path: string, init?: RequestInit): Promise<T> {
  let res: Response;
  try {
    res = await fetch(path, init);
  } catch {
    throw new Error('Network error. Check your connection.');
  }
  let body: unknown = null;
  try {
    body = await res.json();
  } catch {
    /* no JSON body */
  }
  if (!res.ok) {
    const msg = (body as { error?: string } | null)?.error;
    throw new Error(msg || `Request failed (${res.status})`);
  }
  return body as T;
}

const json = (method: string, data?: unknown): RequestInit => ({
  method,
  headers: { 'Content-Type': 'application/json' },
  body: data === undefined ? undefined : JSON.stringify(data),
});

export const createEpisode = (b: { title?: string; file_name: string; size_bytes: number }) =>
  request<{ id: string; part_size: number; part_count: number }>('/api/episodes', json('POST', b));

export const listParts = (id: string) =>
  request<{ parts: number[] }>(`/api/episodes/${id}/parts`);

export const completeEpisode = (id: string) =>
  request<{ status: Status }>(`/api/episodes/${id}/complete`, json('POST'));

export const listEpisodes = () =>
  request<{ episodes: EpisodeSummary[] }>('/api/episodes').then((r) => r.episodes);

export const getEpisode = (id: string) =>
  request<{ episode: Episode; clips: Clip[] }>(`/api/episodes/${id}`);

export const setDecision = (clipId: string, decision: Decision) =>
  request<{ ok: true }>(`/api/clips/${clipId}/decision`, json('POST', { decision }));

export const swapSpeakers = (id: string) =>
  request<{ status: Status }>(`/api/episodes/${id}/swap`, json('POST'));

export const getTranscript = async (episodeId: string): Promise<{ words: Word[] } | null> => {
  let res: Response;
  try {
    res = await fetch(`/api/episodes/${episodeId}/transcript`);
  } catch {
    throw new Error('Network error. Check your connection.');
  }
  if (res.status === 404) return null;
  if (!res.ok) throw new Error(`Could not load the transcript (${res.status})`);
  return (await res.json()) as { words: Word[] };
};

export const patchClip = (clipId: string, patch: ClipPatch) =>
  request<Clip | { clip: Clip }>(`/api/clips/${clipId}`, json('PATCH', patch)).then((r) =>
    'clip' in r ? r.clip : r,
  );

export const renderClip = (clipId: string) =>
  request<{ render_status: RenderStatus }>(`/api/clips/${clipId}/render`, json('POST'));

export const clipVideoUrl = (clipId: string, version?: number) =>
  `/api/clips/${clipId}/video${version ? `?v=${version}` : ''}`;

export const getPushKey = () =>
  request<{ publicKey: string }>('/api/push/key').then((r) => r.publicKey);

export const pushSubscribe = (sub: PushSubscriptionJSON) =>
  request<{ ok: true }>('/api/push/subscribe', json('POST', { endpoint: sub.endpoint, keys: sub.keys }));

export const pushUnsubscribe = (endpoint: string) =>
  request<{ ok: true }>('/api/push/unsubscribe', json('POST', { endpoint }));

export const pushTest = (endpoint: string) =>
  request<{ ok: true }>('/api/push/test', json('POST', { endpoint }));
