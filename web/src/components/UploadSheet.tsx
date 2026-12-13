import '../styles/library.css';
import { useEffect, useRef, useState } from 'react';
import { startUpload, titleFromFileName } from '../uploadStore';
import { useShows } from '../shows';

const ALSO_KEY = 'tt-also-full';
const readAlso = () => {
  try {
    return localStorage.getItem(ALSO_KEY) === '1';
  } catch {
    return false;
  }
};

function fileSize(bytes: number): string {
  return bytes >= 1024 ** 3 ? `${(bytes / 1024 ** 3).toFixed(1)} GB` : `${Math.max(1, Math.round(bytes / 1024 ** 2))} MB`;
}

/** Bottom sheet shown after a video is picked: title and which outputs to make. */
export default function UploadSheet({ file, onClose }: { file: File; onClose: () => void }) {
  const [title, setTitle] = useState(() => titleFromFileName(file.name));
  const [also, setAlso] = useState(readAlso);
  const ref = useRef<HTMLDivElement>(null);
  const { shows, defaultId } = useShows();
  const [showPick, setShowPick] = useState<string | null>(null);
  const showId = shows.find((s) => s.id === showPick)?.id ?? defaultId ?? shows[0]?.id;

  useEffect(() => {
    const prev = document.activeElement as HTMLElement | null;
    ref.current?.focus();
    return () => prev?.focus?.();
  }, []);

  const setFull = (v: boolean) => {
    setAlso(v);
    try {
      localStorage.setItem(ALSO_KEY, v ? '1' : '0');
    } catch {
      /* ignore */
    }
  };

  const start = () => {
    void startUpload(file, { title, alsoFull: also, showId });
    onClose();
  };

  const onKeyDown = (e: React.KeyboardEvent) => {
    if (e.key === 'Escape') return onClose();
    if (e.key !== 'Tab' || !ref.current) return;
    const items = Array.from(ref.current.querySelectorAll<HTMLElement>('button, input, [tabindex="0"]')).filter(
      (el) => !el.hasAttribute('disabled'),
    );
    if (items.length === 0) return;
    const first = items[0];
    const last = items[items.length - 1];
    if (e.shiftKey && (document.activeElement === first || document.activeElement === ref.current)) {
      e.preventDefault();
      last.focus();
    } else if (!e.shiftKey && document.activeElement === last) {
      e.preventDefault();
      first.focus();
    }
  };

  return (
    <div className="sheet-wrap" role="dialog" aria-modal="true" aria-labelledby="us-h" onKeyDown={onKeyDown}>
      <div className="sheet-backdrop" onClick={onClose} />
      <div className="sheet us-sheet" ref={ref} tabIndex={-1}>
        <h2 id="us-h">New episode</h2>
        <p className="small muted us-file">{file.name} · {fileSize(file.size)}</p>

        <label className="us-label" htmlFor="us-title">Title</label>
        <input
          id="us-title"
          className="us-input"
          value={title}
          onChange={(e) => setTitle(e.target.value)}
          autoComplete="off"
        />

        {shows.length > 1 && (
          <>
            <span className="us-label" id="us-show-l">Show</span>
            <div className="us-shows" role="radiogroup" aria-labelledby="us-show-l">
              {shows.map((s) => (
                <button key={s.id} type="button" role="radio" aria-checked={s.id === showId} className="us-show" onClick={() => setShowPick(s.id)}>
                  {s.name}
                </button>
              ))}
            </div>
          </>
        )}

        <div className="us-outputs">
          <div className="us-card is-on">
            <span className="us-card-text">
              <strong>Reels clips</strong>
              <span className="small muted">Vertical clips with captions, picked for you.</span>
            </span>
            <span className="us-fixed">Included</span>
          </div>
          <div className={`us-card${also ? ' is-on' : ''}`}>
            <span className="us-card-text" id="us-full-l">
              <strong>Full episode</strong>
              <span className="small muted">Fillers and pauses cut, with title and chapters.</span>
            </span>
            <button
              type="button"
              role="switch"
              aria-checked={also}
              aria-labelledby="us-full-l"
              className="us-switch"
              onClick={() => setFull(!also)}
            />
          </div>
        </div>

        <div className="us-actions">
          <button className="btn btn-primary btn-block" onClick={start}>Start upload</button>
          <button className="btn btn-block" onClick={onClose}>Cancel</button>
        </div>
        <p className="hint">Keep the app open until the upload finishes.</p>
      </div>
    </div>
  );
}
