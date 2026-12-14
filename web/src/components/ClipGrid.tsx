import { useState } from 'react';
import { clipPosterUrl, clipVideoUrl, type Clip } from '../api';
import { mmss } from '../format';
import { countDecisions, filterClips, FILTERS, summaryText, type ClipFilter } from '../project';
import '../styles/project.css';

export default function ClipGrid({ clips, episodeId, audio = false }: { clips: Clip[]; episodeId: string; audio?: boolean }) {
  const [filter, setFilter] = useState<ClipFilter>('all');
  const counts = countDecisions(clips);
  const shown = filterClips(clips, filter);
  return (
    <section>
      <p className="pj-summary">{summaryText(counts)}</p>
      <div className="pj-filters" role="group" aria-label="Filter clips">
        {FILTERS.map((f) => (
          <button key={f.id} className="pj-chip" aria-pressed={filter === f.id} onClick={() => setFilter(f.id)}>
            {f.label}
          </button>
        ))}
      </div>
      {shown.length === 0 && <p className="muted">No clips here.</p>}
      <div className="pj-grid">
        {shown.map((c) => {
          const rendering = c.render_status === 'queued' || c.render_status === 'rendering';
          return (
            <a
              key={c.id}
              className={`pj-tile${c.decision === 'rejected' ? ' is-skipped' : ''}`}
              href={`#/e/${episodeId}/v/${c.id}`}
              aria-label={c.title}
            >
              <div className="pj-thumb">
                {audio ? (
                  <div className="pj-iphone">Rendered on iPhone</div>
                ) : c.has_poster ? (
                  <img src={clipPosterUrl(c.id, c.version)} loading="lazy" alt="" />
                ) : (
                  <video src={clipVideoUrl(c.id, c.version) + '#t=1'} preload="metadata" muted playsInline />
                )}
                {c.score != null && <span className="pj-score">{c.score}</span>}
                {c.decision === 'approved' && <span className="pj-mark kept">Kept ✓</span>}
                {c.decision === 'rejected' && <span className="pj-mark skipped">Skipped</span>}
                {c.posted_at && <span className="pj-posted">Posted</span>}
                <span className="pj-len">{mmss(c.end_s - c.start_s)}</span>
                {rendering && <div className="pj-over">Re-rendering…</div>}
              </div>
              <p className="pj-ctitle">{c.title}</p>
            </a>
          );
        })}
      </div>
    </section>
  );
}
