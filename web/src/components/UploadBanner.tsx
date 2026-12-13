import '../styles/library.css';
import { sizeLabel } from '../format';
import { useUpload } from '../uploadStore';

/** Slim bar on every page while an upload runs, and for a few seconds after it ends. */
export default function UploadBanner() {
  const s = useUpload();
  if (s.kind === 'idle') return null;

  if (s.kind === 'uploading') {
    const pct = Math.floor((s.sent / Math.max(1, s.total)) * 100);
    return (
      <>
        <a className="ub" href="#/" role="status" aria-label={`Uploading ${s.title}, ${pct}%. Open library`}>
          <span className="ub-in">
            <span className="ub-name">{s.title}</span>
            <strong>{pct}%</strong>
            <span className="ub-meta">{sizeLabel(s.sent, s.total)}</span>
          </span>
          <div className="ub-bar"><div style={{ width: `${pct}%` }} /></div>
        </a>
        <div className="ub-spacer" aria-hidden="true" />
      </>
    );
  }

  if (s.kind === 'done') {
    return (
      <>
        <div className="ub" role="status">
          <span className="ub-in">
            <span className="ub-name">Uploaded. Processing started.</span>
            <a className="ub-link" href={`#/e/${s.id}`}>Open</a>
          </span>
        </div>
        <div className="ub-spacer" aria-hidden="true" />
      </>
    );
  }

  return (
    <>
      <a className="ub is-error" href="#/" role="alert">
        <span className="ub-in">
          <span className="ub-name">Upload paused. Pick the same video to resume.</span>
        </span>
      </a>
      <div className="ub-spacer" aria-hidden="true" />
    </>
  );
}
