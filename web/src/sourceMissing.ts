import type { Status } from './api';

export const SOURCE_GONE_TITLE = 'Original recording deleted';
export const SOURCE_GONE_BODY =
  'Your finished clips are kept. Making new clips, re-rendering or the full episode needs the original recording.';
/** Short reason shown next to a disabled action. */
export const SOURCE_GONE_SHORT = 'Needs the original recording, which was deleted.';
/** The Worker's 409 text; a failed episode carrying it must not get a second card. */
export const SOURCE_GONE_ERROR = "The original recording was deleted, so this step can't run. Finished clips are kept.";

export const sourceGone = (ep?: { source_missing?: boolean } | null): boolean => !!ep?.source_missing;

/** Show the generic failure card unless it only repeats the "recording deleted" notice. */
export const showFailureCard = (ep: { status: Status; error: string | null; source_missing?: boolean }): boolean =>
  ep.status === 'failed' && !(sourceGone(ep) && (!ep.error || ep.error === SOURCE_GONE_ERROR));
