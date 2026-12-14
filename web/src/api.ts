export type Status = 'uploading' | 'queued' | 'processing' | 'waiting_setup' | 'waiting_review' | 'ready' | 'failed';
export type SetupStatus = 'none' | 'proposed' | 'needs_review' | 'confirmed';
export type ScriptStatus = 'none' | 'writing' | 'proposed' | 'approved';
export type EditStatus = 'none' | 'queued' | 'processing' | 'ready' | 'failed';
export type Stage = 'downloading' | 'checking' | 'setup' | 'transcribing' | 'voices' | 'selecting' | 'rendering' | 'uploading' | 'waiting_setup' | 'scripting' | 'waiting_review';

export interface EpisodeSummary {
  id: string;
  title: string;
  status: Status;
  stage: Stage | null;
  error: string | null;
  created_at: string;
  clip_count: number;
  show_id?: string;
  source_kind?: 'video' | 'audio';
  setup_status?: SetupStatus;
  edit_status?: EditStatus;
  script_status?: ScriptStatus;
  /** The original recording was deleted from R2; finished clips remain. */
  source_missing?: boolean;
}

export type ReprocessMode = 'render' | 'clips' | 'full';

export interface Episode {
  id: string;
  title: string;
  file_name: string;
  size_bytes: number;
  status: Status;
  stage: Stage | null;
  error: string | null;
  swap_speakers: number;
  show_id?: string;
  /** 'audio': uploaded from the iPhone app, rendered on the phone, no video in R2. */
  source_kind?: 'video' | 'audio';
  asset?: Record<string, unknown> | null;
  setup_status?: SetupStatus;
  edit_status?: EditStatus;
  script_status?: ScriptStatus;
  /** The original recording was deleted from R2; finished clips remain. */
  source_missing?: boolean;
  edit_stage?: string | null;
  reprocess?: ReprocessMode | null;
  generation?: number;
  created_at: string;
  updated_at: string;
}

export type Decision = 'approved' | 'rejected' | null;

/** Categories come from the show (ai.categories); 'other' always exists. */
export type Category = string;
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
  /** A poster JPEG exists (task 10). */
  has_poster?: boolean;
  /** Source seconds left out, inside start_s..end_s (task 19). Missing on older API responses. */
  skip?: [number, number][];
  /** A line played first, from inside the clip (task 19). */
  cold_open?: ColdOpen | null;
  /** ISO time the Reel was marked as posted (task 22); null or missing = not posted. */
  posted_at?: string | null;
}

export interface ColdOpen {
  start: number;
  end: number;
  mode: 'repeat' | 'move';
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
  skip?: [number, number][];
  cold_open?: ColdOpen | null;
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

export const createEpisode = (b: { title?: string; file_name: string; size_bytes: number; show_id?: string }) =>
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

export const reprocessEpisode = (id: string, mode: ReprocessMode) =>
  request<{ status: Status; mode: ReprocessMode }>(`/api/episodes/${id}/reprocess`, json('POST', { mode }));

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

export interface SetupData {
  /** Source frame in pixels. */
  frame?: [number, number];
  hosts?: Partial<Record<'left' | 'right', { box: number[]; face?: number[]; seen?: number }>>;
  /** Diarization label to host; swap_speakers is not applied here. */
  voices?: Record<string, string>;
  voice_confidence?: number | null;
  /** Paths relative to work/, e.g. "previews/active_left.jpg". */
  previews?: Record<string, string>;
  samples?: Record<string, string>;
}

export interface SetupInfo {
  status: SetupStatus;
  source: 'auto' | 'previous' | 'user' | null;
  setup: SetupData | null;
  swap_speakers: number;
  /** File name to URL. */
  files: Record<string, string>;
}

export const getSetup = (id: string) => request<SetupInfo>(`/api/episodes/${id}/setup`);

export type SetupAction =
  | { action: 'confirm' }
  | { action: 'swap' }
  | { action: 'adjust'; hosts: Partial<Record<'left' | 'right', [number, number, number, number]>> };

export const postSetup = (id: string, a: SetupAction) =>
  request<{ setup?: SetupData }>(`/api/episodes/${id}/setup`, json('POST', a));

export type EditProfile = 'light' | 'balanced' | 'tight';

export interface EditCut {
  id: string;
  start: number;
  end: number;
  /** 'tangent': an off-topic stretch the AI script cut (text = its reason; task 11). */
  kind: 'filler' | 'pause' | 'retake' | 'tangent';
  text: string;
  restored: boolean;
  /** 'auto': safe, applied and not queued. 'review': worth an ear. Missing on older edits (treated as review). */
  tier?: 'auto' | 'review';
  /** One plain sentence for the review card. */
  why?: string;
}

export interface EditMeta {
  title: string;
  alternatives: string[];
  summary: string;
  chapters: { at: number; title: string }[];
  tags: string[];
  warning?: string;
}

export interface EditInfo {
  status: EditStatus;
  stage: string | null;
  error: string | null;
  profile: EditProfile;
  meta: EditMeta | null;
  cuts: {
    profile: string;
    source_duration: number;
    duration: number;
    cuts: EditCut[];
    hidden?: unknown[];
    flags?: { at: number; why: string }[];
  } | null;
  restored: string[];
  /** Cut ids heard and kept as cuts in the review queue. */
  reviewed?: string[];
  /** A preview audio file exists (source timeline). */
  audio?: boolean;
  video: boolean;
  srt: boolean;
  generation: number;
  updated_at: string;
}

export const getEdit = (id: string) => request<EditInfo>(`/api/episodes/${id}/edit`);

export const startEdit = (id: string, profile?: EditProfile) =>
  request<{ status: 'queued' }>(`/api/episodes/${id}/edit`, json('POST', profile ? { profile } : {}));

export const patchEdit = (id: string, body: { meta?: Partial<EditMeta>; restored?: string[]; reviewed?: string[] }) =>
  request<unknown>(`/api/episodes/${id}/edit`, json('PATCH', body));

export const editVideoUrl = (id: string, generation?: number, download = false) =>
  `/api/episodes/${id}/edit/video?${download ? 'download=1&' : ''}v=${generation ?? 0}`;

/** Preview audio on the source timeline, for the cut review queue. */
export const editAudioUrl = (id: string, generation?: number) => `/api/episodes/${id}/edit/audio?v=${generation ?? 0}`;

export const editSrtUrl = (id: string) => `/api/episodes/${id}/edit/srt`;

import type { Script, ScriptDecision } from './script';

export interface ScriptInfo {
  status: ScriptStatus;
  script: Script | null;
}

export const getScript = (id: string) => request<ScriptInfo>(`/api/episodes/${id}/script`);

export const patchScript = (
  id: string,
  body: { decisions?: Record<string, ScriptDecision>; title?: string; chapters?: { at: number; title: string }[] },
) => request<unknown>(`/api/episodes/${id}/script`, json('PATCH', body));

export const reviseScript = (id: string, feedback: string) =>
  request<unknown>(`/api/episodes/${id}/script/revise`, json('POST', { feedback }));

export const approveScript = (id: string, full?: boolean) =>
  request<unknown>(`/api/episodes/${id}/script/approve`, json('POST', full === undefined ? {} : { full }));

export const makeReels = (id: string, ids: string[]) =>
  request<{ clips: Clip[] }>(`/api/episodes/${id}/script/reels`, json('POST', { ids }));
// Task 10: posters, rename and delete, settings.
export const clipPosterUrl = (clipId: string, version?: number) =>
  `/api/clips/${clipId}/poster${version ? `?v=${version}` : ''}`;

export const renameEpisode = (id: string, title: string) =>
  request<{ episode: Episode }>(`/api/episodes/${id}`, json('PATCH', { title })).then((r) => r.episode);

export const deleteEpisode = (id: string) =>
  request<{ ok: true }>(`/api/episodes/${id}`, { method: 'DELETE' });

export interface Hosts { left: string; right: string }
export interface Settings { hosts: Hosts }

/** Old clients: the default show's left and right host names. */
export const getSettings = () => request<Settings>('/api/settings');

export const putSettings = (s: Settings) => request<Settings>('/api/settings', json('PUT', s));

export const moveEpisode = (id: string, show_id: string) =>
  request<{ episode: Episode }>(`/api/episodes/${id}`, json('PATCH', { show_id })).then((r) => r.episode);

// Shows (task 13): one record per podcast.
export type Seat = 'left' | 'right';
export interface ShowHost { name: string; seat: Seat | null }
export interface ShowBrand {
  caption_font: string;
  /** 6-digit RGB hex without "#". */
  caption_color: string;
  caption_highlight: string;
  caption_uppercase: boolean;
  hook_title: boolean;
  hook_font: string;
  hook_color: string;
  hook_box: string;
  end_text: string;
}
export interface ShowAi {
  about: string;
  tone: string;
  categories: string[];
  hashtags: string[];
  keep: string;
  cut: string;
  /** Show memory (task 22). Older API responses may lack these. */
  audience: string;
  banned_words: string[];
  title_examples: string[];
  avoid: string;
}
export interface ShowClips { count: number; min_len: number; max_len: number; layout: Layout }
export interface Show {
  id: string;
  name: string;
  hosts: ShowHost[];
  brand: ShowBrand;
  ai: ShowAi;
  clips: ShowClips;
  /** What the transcript hears (lower case) to how it is written. */
  glossary: Record<string, string>;
  created_at?: string;
  updated_at?: string;
}
/** What a save sends: everything the settings page edits. */
export type ShowPayload = Pick<Show, 'name' | 'hosts' | 'brand' | 'ai' | 'clips' | 'glossary'>;
/** The settings page keeps the glossary as editable rows (blank rows allowed); a save sends the map. */
export interface GlossaryRow { heard: string; written: string }
export type ShowDraft = Omit<ShowPayload, 'glossary'> & { glossary: GlossaryRow[] };

export const listShows = () => request<{ shows: Show[]; default_id: string }>('/api/shows');
export const getShow = (id: string) => request<Show>(`/api/shows/${id}`);
export const createShow = (b: Partial<ShowPayload> & { name: string }) => request<Show>('/api/shows', json('POST', b));
export const patchShow = (id: string, b: Partial<ShowPayload>) => request<Show>(`/api/shows/${id}`, json('PATCH', b));
export const deleteShow = (id: string) => request<{ ok: true }>(`/api/shows/${id}`, { method: 'DELETE' });
export const setDefaultShow = (id: string) =>
  request<{ ok?: true; default_id?: string }>('/api/settings/default_show', json('PUT', { id }));

// Show memory (task 22): names and spellings, posted list.
export const addGlossaryEntry = (showId: string, heard: string, written: string) =>
  request<Show>(`/api/shows/${showId}/glossary`, json('POST', { heard, written }));

export const removeGlossaryEntry = (showId: string, heard: string) =>
  request<Show>(`/api/shows/${showId}/glossary/${encodeURIComponent(heard)}`, { method: 'DELETE' });

const asClip = (r: Clip | { clip: Clip }): Clip => ('clip' in r ? r.clip : r);

export const markPosted = (clipId: string, posted_at?: string) =>
  request<Clip | { clip: Clip }>(`/api/clips/${clipId}/posted`, json('POST', posted_at ? { posted_at } : {})).then(asClip);

export const unmarkPosted = (clipId: string) =>
  request<Clip | { clip: Clip }>(`/api/clips/${clipId}/posted`, { method: 'DELETE' }).then(asClip);
