import { useState } from 'react';
import { clipVideoUrl, setDecision, type Clip, type Decision } from '../api';
import { CATEGORY_NAMES, LAYOUT_NAMES, mmss } from '../format';

export default function ClipCard({ clip, episodeId, editable, audio = false }: { clip: Clip; episodeId: string; editable: boolean; audio?: boolean }) {
  const [decision, setDec] = useState<Decision>(clip.decision);
  const [copied, setCopied] = useState(false);
  const [msg, setMsg] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  const choose = async (d: 'approved' | 'rejected') => {
    const next: Decision = decision === d ? null : d;
    const prev = decision;
    setDec(next);
    try {
      await setDecision(clip.id, next);
      setMsg(null);
    } catch (e) {
      setDec(prev);
      setMsg(e instanceof Error ? e.message : String(e));
    }
  };

  const copy = async () => {
    try {
      await navigator.clipboard.writeText(clip.caption);
      setCopied(true);
      setTimeout(() => setCopied(false), 2000);
    } catch {
      setMsg('Could not copy. Press and hold the caption to copy it.');
    }
  };

  const save = async () => {
    setSaving(true);
    setMsg(null);
    try {
      const res = await fetch(clipVideoUrl(clip.id));
      if (!res.ok) throw new Error(`Download failed (${res.status})`);
      const blob = await res.blob();
      const name = `${(clip.title || clip.key).replace(/[^\w\- ]+/g, '').trim() || clip.key}.mp4`;
      const file = new File([blob], name, { type: 'video/mp4' });
      if (navigator.canShare?.({ files: [file] })) {
        try {
          await navigator.share({ files: [file], title: clip.title });
        } catch (e) {
          if (!(e instanceof DOMException && e.name === 'AbortError')) throw e;
        }
      } else {
        const url = URL.createObjectURL(blob);
        const a = document.createElement('a');
        a.href = url;
        a.download = name;
        document.body.appendChild(a);
        a.click();
        a.remove();
        setTimeout(() => URL.revokeObjectURL(url), 10_000);
      }
    } catch (e) {
      setMsg(e instanceof Error ? e.message : String(e));
    } finally {
      setSaving(false);
    }
  };

  return (
    <article className={`card clip${decision ? ` is-${decision}` : ''}`}>
      {!audio && (
        <div className="video-box">
          <video
            controls
            playsInline
            preload="metadata"
            src={clipVideoUrl(clip.id, clip.version)}
            aria-label={clip.title || 'Clip video'}
          />
        </div>
      )}
      <div className="clip-body">
        <div className="clip-tags">
          {clip.score != null && (
            <span className="badge score" aria-label={`Score ${clip.score} out of 100`}>
              {clip.score}
            </span>
          )}
          {clip.category && (
            <span className="badge chip">{CATEGORY_NAMES[clip.category] ?? clip.category}</span>
          )}
        </div>
        <p className="clip-time muted small">
          {mmss(clip.start_s)}–{mmss(clip.end_s)}
          {clip.layout && ` · ${LAYOUT_NAMES[clip.layout] ?? clip.layout}`}
        </p>
        <h2>{clip.title || clip.key}</h2>
        {clip.hook && <p className="hook">{clip.hook}</p>}
        {clip.reason && <p className="reason muted small">Why: {clip.reason}</p>}
        {clip.caption && clip.caption !== clip.hook && <p className="caption">{clip.caption}</p>}
        <div className="btn-row">
          {clip.caption && (
            <button className="btn" onClick={copy}>
              {copied ? 'Copied' : 'Copy caption'}
            </button>
          )}
          {editable && (
            <a className="btn" href={`#/e/${episodeId}/c/${clip.id}`}>Edit</a>
          )}
          {!audio && (
            <button className="btn" onClick={save} disabled={saving}>
              {saving ? 'Preparing…' : 'Save / Share'}
            </button>
          )}
        </div>
        {audio && <p className="small muted">Rendered on iPhone</p>}
        <div className="btn-row" role="group" aria-label="Decision">
          <button
            className="btn btn-keep"
            aria-pressed={decision === 'approved'}
            onClick={() => choose('approved')}
          >
            ✓ Keep
          </button>
          <button
            className="btn btn-skip"
            aria-pressed={decision === 'rejected'}
            onClick={() => choose('rejected')}
          >
            ✕ Skip
          </button>
        </div>
        {(clip.render_status === 'queued' || clip.render_status === 'rendering') && (
          <p className="small muted" role="status">Re-rendering…</p>
        )}
        {clip.render_status === 'failed' && (
          <p className="small error-text">Re-render failed{clip.render_error ? `: ${clip.render_error}` : ''}</p>
        )}
        {msg && <p className="small error-text" role="alert">{msg}</p>}
      </div>
    </article>
  );
}
