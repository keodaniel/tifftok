import type { EditStatus } from '../api';
import { editDot } from '../project';
import '../styles/project.css';

export default function ProjectTabs({ id, tab, clipCount, editStatus }: {
  id: string; tab: 'clips' | 'full'; clipCount: number; editStatus?: EditStatus;
}) {
  const dot = editDot(editStatus);
  const go = (t: 'clips' | 'full') => {
    window.location.hash = t === 'full' ? `#/e/${id}/full` : `#/e/${id}`;
  };
  return (
    <div className="pj-tabs" role="tablist" aria-label="Project">
      <button role="tab" className="pj-tab" aria-selected={tab === 'clips'} onClick={() => go('clips')}>
        Clips · {clipCount}
      </button>
      <button role="tab" className="pj-tab" aria-selected={tab === 'full'} onClick={() => go('full')}>
        Full episode
        {dot && <span className={`pj-dot ${dot}`} role="img" aria-label={`Full episode ${editStatus}`} />}
      </button>
    </div>
  );
}
