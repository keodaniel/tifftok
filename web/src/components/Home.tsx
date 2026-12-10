import InstallHint from './InstallHint';
import NotifyCard from './NotifyCard';
import { useCallback, useRef, useState } from 'react';
import { sizeLabel } from '../format';
import { uploadFile } from '../upload';
import EpisodeList from './EpisodeList';

type UploadState =
  | { kind: 'idle' }
  | { kind: 'uploading'; sent: number; total: number }
  | { kind: 'paused'; detail: string };

export default function Home() {
  const [state, setState] = useState<UploadState>({ kind: 'idle' });
  const busy = useRef(false);

  const onPick = useCallback(async (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    e.target.value = '';
    if (!file || busy.current) return;
    busy.current = true;
    setState({ kind: 'uploading', sent: 0, total: file.size });
    try {
      const id = await uploadFile(file, {
        onProgress: (sent, total) => setState({ kind: 'uploading', sent, total }),
      });
      setState({ kind: 'idle' });
      window.location.hash = `#/e/${id}`;
    } catch (err) {
      setState({ kind: 'paused', detail: err instanceof Error ? err.message : String(err) });
    } finally {
      busy.current = false;
    }
  }, []);

  const uploading = state.kind === 'uploading';
  const pct = uploading ? Math.floor((state.sent / Math.max(1, state.total)) * 100) : 0;

  return (
    <>
      <header className="top">
        <h1>Tank Clips</h1>
      </header>

      <InstallHint />

      <section className="upload">
        <input
          id="file"
          className="sr-only"
          type="file"
          accept="video/*"
          disabled={uploading}
          onChange={onPick}
        />
        <label htmlFor="file" className={`btn btn-primary btn-big${uploading ? ' is-disabled' : ''}`}>
          {uploading ? 'Uploading…' : 'Upload a video'}
        </label>

        {uploading && (
          <div className="progress-wrap">
            <div
              className="progress"
              role="progressbar"
              aria-label="Upload progress"
              aria-valuemin={0}
              aria-valuemax={100}
              aria-valuenow={pct}
            >
              <div className="progress-bar" style={{ width: `${pct}%` }} />
            </div>
            <div className="progress-text">
              <strong>{pct}%</strong>
              <span>{sizeLabel(state.sent, state.total)}</span>
            </div>
            <p className="hint">Keep Safari open and your phone plugged in until this finishes.</p>
          </div>
        )}

        {state.kind === 'paused' && (
          <div className="card notice" role="alert">
            <p>Upload paused — pick the same video to resume.</p>
            <p className="small muted">{state.detail}</p>
          </div>
        )}
      </section>

      <NotifyCard />

      <EpisodeList />
    </>
  );
}
