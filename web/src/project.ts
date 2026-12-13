import type { Clip, EditStatus, Stage } from './api';

export type ClipFilter = 'all' | 'review' | 'kept' | 'skipped';

export const FILTERS: { id: ClipFilter; label: string }[] = [
  { id: 'all', label: 'All' },
  { id: 'review', label: 'To review' },
  { id: 'kept', label: 'Kept' },
  { id: 'skipped', label: 'Skipped' },
];

/** Stages shown in the step bar, in pipeline order. */
export const STEP_STAGES: Stage[] = ['downloading', 'checking', 'setup', 'transcribing', 'voices', 'selecting', 'rendering', 'uploading'];

export interface DecisionCounts {
  total: number;
  review: number;
  kept: number;
  skipped: number;
}

export function countDecisions(clips: Pick<Clip, 'decision'>[]): DecisionCounts {
  const c = { total: clips.length, review: 0, kept: 0, skipped: 0 };
  for (const k of clips) {
    if (k.decision === 'approved') c.kept++;
    else if (k.decision === 'rejected') c.skipped++;
    else c.review++;
  }
  return c;
}

export function filterClips<T extends Pick<Clip, 'decision'>>(clips: T[], f: ClipFilter): T[] {
  switch (f) {
    case 'review': return clips.filter((c) => !c.decision);
    case 'kept': return clips.filter((c) => c.decision === 'approved');
    case 'skipped': return clips.filter((c) => c.decision === 'rejected');
    default: return clips;
  }
}

/** "4 to review · 3 kept · 1 skipped"; zero parts are left out. */
export function summaryText(c: DecisionCounts): string {
  const parts: string[] = [];
  if (c.review) parts.push(`${c.review} to review`);
  if (c.kept) parts.push(`${c.kept} kept`);
  if (c.skipped) parts.push(`${c.skipped} skipped`);
  return parts.length ? parts.join(' · ') : 'Nothing to review';
}

/** Index of a stage in STEP_STAGES; -1 when unknown (waiting_setup, null). */
export function stepIndex(stage: Stage | null | undefined): number {
  return stage ? STEP_STAGES.indexOf(stage) : -1;
}

export type DotColor = 'amber' | 'green' | 'red' | null;

export function editDot(s: EditStatus | undefined | null): DotColor {
  if (s === 'queued' || s === 'processing') return 'amber';
  if (s === 'ready') return 'green';
  if (s === 'failed') return 'red';
  return null;
}
