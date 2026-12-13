import type { Stage, Status } from './api';

const STAGE_WORDS: Record<Stage, string> = {
  downloading: 'Downloading',
  checking: 'Checking video',
  setup: 'Finding the hosts',
  transcribing: 'Transcribing',
  voices: 'Matching voices',
  selecting: 'Picking clips',
  rendering: 'Rendering clips',
  uploading: 'Saving clips',
  waiting_setup: 'Waiting for you to check the framing',
  scripting: 'Writing the script',
  waiting_review: 'Ready for your review',
};

export function statusWord(status: Status, stage: Stage | null, clipCount = 0): string {
  switch (status) {
    case 'uploading':
      return 'Uploading';
    case 'queued':
      return 'Waiting';
    case 'processing':
      return (stage && STAGE_WORDS[stage]) || 'Processing';
    case 'waiting_setup':
      return 'Waiting for you to check the framing';
    case 'waiting_review':
      return 'Ready for your review';
    case 'ready':
      return `Ready · ${clipCount} ${clipCount === 1 ? 'clip' : 'clips'}`;
    case 'failed':
      return 'Failed';
  }
}

export const isBusy = (s: Status) => s === 'uploading' || s === 'queued' || s === 'processing' || s === 'waiting_setup';

export function mmss(sec: number): string {
  const s = Math.max(0, Math.round(sec));
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;
}

export function gb(bytes: number): string {
  return (bytes / 1024 ** 3).toFixed(2).replace(/(\.\d)0$/, '$1');
}

export function sizeLabel(sent: number, total: number): string {
  const unit = total >= 1024 ** 3 ? 'GB' : 'MB';
  const div = unit === 'GB' ? 1024 ** 3 : 1024 ** 2;
  const f = (n: number) => (n / div).toFixed(1);
  return `${f(sent)} / ${f(total)} ${unit}`;
}

export const LAYOUT_NAMES: Record<string, string> = {
  active_speaker: 'Active speaker',
  split: 'Split screen',
  wide: 'Wide',
};

export const CATEGORY_NAMES: Record<string, string> = {
  coaching: 'Coaching',
  opinion: 'Opinion',
  story: 'Story',
  funny: 'Funny',
  other: 'Other',
};

/** 0:13.2 */
export function mmssd(sec: number): string {
  const t = Math.max(0, Math.round(sec * 10) / 10);
  const m = Math.floor(t / 60);
  return `${m}:${(t - m * 60).toFixed(1).padStart(4, '0')}`;
}
