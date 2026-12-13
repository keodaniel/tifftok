import type { ReprocessMode } from './api';

export const REPROCESS_MODES: { mode: ReprocessMode; label: string; note: string }[] = [
  { mode: 'render', label: 'Re-render', note: 'Keeps the transcript and these clips, including approvals and edits. A few minutes.' },
  { mode: 'clips', label: 'Pick new clips', note: 'Keeps the transcript, picks a new set of clips. Replaces these clips.' },
  {
    mode: 'full',
    label: 'Start over',
    note: 'Transcribes again and finds the hosts again (20–40 minutes). Tiff may need to check the framing again. Replaces these clips.',
  },
];

/** Audio episodes are rendered on the phone, so the server-side "Re-render" does not exist for them. */
export const modesFor = (audio: boolean) => (audio ? REPROCESS_MODES.filter((m) => m.mode !== 'render') : REPROCESS_MODES);

export const replacesClips = (mode: ReprocessMode) => mode === 'clips' || mode === 'full';

/** Confirm is needed only when clips would be replaced and there are clips to lose. */
export const needsConfirm = (mode: ReprocessMode, clipCount: number) => replacesClips(mode) && clipCount > 0;

export const confirmText = (clipCount: number) =>
  `Tap again to replace ${clipCount} ${clipCount === 1 ? 'clip' : 'clips'}`;
