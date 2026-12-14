import '../styles/library.css';
import { useEffect, useRef, useState } from 'react';
import InstallHint from './InstallHint';
import NotifyCard from './NotifyCard';
import EpisodeList from './EpisodeList';
import UploadSheet from './UploadSheet';
import { useUpload } from '../uploadStore';
import { APP_NAME } from '../brand';

/** iOS can deliver the file well after the picker closes; only give up on focus after this long. */
const WAIT_GIVE_UP_MS = 60_000;

export default function Home() {
  const upload = useUpload();
  const [waiting, setWaiting] = useState(false);
  const [file, setFile] = useState<File | null>(null);
  const input = useRef<HTMLInputElement>(null);
  const uploading = upload.kind === 'uploading';

  useEffect(() => {
    const el = input.current;
    if (!el) return;
    const onCancel = () => setWaiting(false);
    el.addEventListener('cancel', onCancel);
    return () => el.removeEventListener('cancel', onCancel);
  }, []);

  useEffect(() => {
    if (!waiting) return;
    let timer: number | undefined;
    const onFocus = () => {
      window.clearTimeout(timer);
      timer = window.setTimeout(() => setWaiting(false), WAIT_GIVE_UP_MS);
    };
    window.addEventListener('focus', onFocus);
    return () => {
      window.removeEventListener('focus', onFocus);
      window.clearTimeout(timer);
    };
  }, [waiting]);

  const onPick = (e: React.ChangeEvent<HTMLInputElement>) => {
    const f = e.target.files?.[0];
    e.target.value = '';
    setWaiting(false);
    if (f && !uploading) setFile(f);
  };

  return (
    <>
      <div className="lib-head">
        <h1>{APP_NAME}</h1>
        <input
          ref={input}
          id="file"
          className="sr-only"
          type="file"
          accept="video/*"
          disabled={uploading}
          onChange={onPick}
        />
        <a className="lib-gear" href="#/settings" aria-label="Settings">
          <svg viewBox="0 0 24 24" width="22" height="22" aria-hidden="true">
            <circle cx="12" cy="12" r="3" fill="none" stroke="currentColor" strokeWidth="2" />
            <path d="M12 2.5l1.6 2.6 3-.6.9 2.9 2.9.9-.6 3 2.6 1.6-2.6 1.6.6 3-2.9.9-.9 2.9-3-.6L12 21.5l-1.6-2.6-3 .6-.9-2.9-2.9-.9.6-3L2.5 12l2.6-1.6-.6-3 2.9-.9.9-2.9 3 .6z" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinejoin="round" />
          </svg>
        </a>
        <label
          htmlFor="file"
          className={`btn btn-primary lib-new${uploading ? ' is-disabled' : ''}`}
          onClick={() => !uploading && setWaiting(true)}
        >
          New episode
        </label>
      </div>

      {waiting && (
        <div className="lib-wait" role="status">
          <span className="lib-spin" aria-hidden="true" />
          <div>
            <p><strong>Waiting for iPhone to prepare the video…</strong></p>
            <p className="small muted">A long video takes a minute or two. Leave this open.</p>
          </div>
        </div>
      )}

      <InstallHint />

      <EpisodeList />

      <NotifyCard />

      {file && <UploadSheet file={file} onClose={() => setFile(null)} />}
    </>
  );
}
