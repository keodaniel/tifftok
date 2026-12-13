import { useCallback, useEffect, useState } from 'react';
import { getEpisode, reprocessEpisode, swapSpeakers, type Clip, type Episode, type ReprocessMode } from '../api';
import { isBusy, statusWord } from '../format';
import { needsTiff } from '../setup';
import { confirmText, modesFor, needsConfirm } from '../reprocess';
import ClipCard from './ClipCard';
import FullEpisodeCard from './FullEpisodeCard';

export default function EpisodePage({ id }: { id: string }) {
  const [data, setData] = useState<{ episode: Episode; clips: Clip[] } | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const [swapping, setSwapping] = useState(false);
  const [tick, setTick] = useState(0);
  const [mode, setMode] = useState<ReprocessMode | null>(null);
  const [confirming, setConfirming] = useState(false);
  const [sending, setSending] = useState(false);

  useEffect(() => {
    let alive = true;
    let timer: number | undefined;
    const load = async () => {
      let busy = true;
      try {
        const d = await getEpisode(id);
        if (!alive) return;
        setData(d);
        setErr(null);
        busy = isBusy(d.episode.status) || d.clips.some((c) => c.render_status === 'queued' || c.render_status === 'rendering');
      } catch (e) {
        if (!alive) return;
        setErr(e instanceof Error ? e.message : String(e));
      }
      if (alive && busy) timer = window.setTimeout(load, 5_000);
    };
    load();
    return () => {
      alive = false;
      window.clearTimeout(timer);
    };
  }, [id, tick]);

  const swap = useCallback(async () => {
    setSwapping(true);
    try {
      await swapSpeakers(id);
      setErr(null);
      setTick((t) => t + 1);
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    } finally {
      setSwapping(false);
    }
  }, [id]);

  const clipCount = data?.clips.length ?? 0;
  const audio = data?.episode.source_kind === 'audio';
  const curMode: ReprocessMode = mode ?? (audio ? 'clips' : 'render');
  const runAgain = useCallback(async () => {
    if (needsConfirm(curMode, clipCount) && !confirming) {
      setConfirming(true);
      return;
    }
    setSending(true);
    try {
      await reprocessEpisode(id, curMode);
      setErr(null);
      setConfirming(false);
      setTick((t) => t + 1);
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    } finally {
      setSending(false);
    }
  }, [id, curMode, clipCount, confirming]);

  const ep = data?.episode;
  const modes = modesFor(audio);
  const processing = ep?.status === 'processing' || ep?.status === 'uploading';

  return (
    <>
      <a className="back" href="#/">← All videos</a>
      <h1 className="ep-title">{ep?.title ?? (err ? 'Episode' : 'Loading…')}</h1>

      {err && <div className="card notice" role="alert"><p>{err}</p></div>}

      {ep && (
        <p className="status-line" role="status">
          {processing && <span className="spinner" aria-hidden="true" />}
          <span className={`status status-${ep.status}`}>
            {statusWord(ep.status, ep.stage, data?.clips.length)}
            {processing ? '…' : ''}
          </span>
        </p>
      )}

      {ep && needsTiff(ep.setup_status) && (
        <a className="card setup-banner" href={`#/e/${id}/setup`}>
          <strong>{ep.status === 'waiting_setup' ? 'Waiting for you to check the framing' : 'Check the framing'}</strong>
          <span>Make sure the right host is on the right side. Tap to review.</span>
        </a>
      )}

      {ep && !audio && <FullEpisodeCard id={id} episodeStatus={ep.status} />}

      {ep?.status === 'queued' && (
        <p className="muted">Waiting for the clip computer to pick this up.</p>
      )}

      {ep?.status === 'failed' && (
        <div className="card error-card" role="alert">
          <h2>Something went wrong</h2>
          <p>{ep.error || 'Processing failed.'}</p>
        </div>
      )}

      {data && ep?.status === 'ready' && data.clips.length === 0 && (
        <p className="muted">No clips were found in this video.</p>
      )}

      {data && ep && isBusy(ep.status) && data.clips.length > 0 && (
        <p className="muted">Showing the previous clips until the new ones are ready.</p>
      )}

      {data && data.clips.length > 0 && (
        <div className="clips">
          {data.clips.map((c) => (
            <ClipCard key={c.id} clip={c} episodeId={id} editable={ep?.status === 'ready'} audio={audio} />
          ))}
        </div>
      )}

      {data && ep && (ep.status === 'ready' || ep.status === 'failed') && data.clips.length > 0 && (
        <section className="card swap">
          <p>Wrong person on screen?</p>
          <button className="btn" onClick={swap} disabled={swapping}>
            {swapping ? 'Swapping…' : 'Swap speakers'}
          </button>
        </section>
      )}

      {data && ep && (ep.status === 'ready' || ep.status === 'failed') && (
        <section className="card rerun" aria-labelledby="rerun-h">
          <h2 id="rerun-h">Run again</h2>
          <div role="radiogroup" aria-labelledby="rerun-h" className="rerun-modes">
            {modes.map((m) => (
              <label key={m.mode} className={`rerun-opt${curMode === m.mode ? ' is-on' : ''}`}>
                <input
                  type="radio"
                  name="rerun-mode"
                  checked={curMode === m.mode}
                  disabled={sending}
                  onChange={() => {
                    setMode(m.mode);
                    setConfirming(false);
                  }}
                />
                <span>
                  <strong>{m.label}</strong>
                  <span className="muted">{m.note}</span>
                </span>
              </label>
            ))}
          </div>
          <button className="btn btn-primary" onClick={runAgain} disabled={sending}>
            {sending ? 'Starting…' : confirming ? confirmText(clipCount) : 'Run again'}
          </button>
        </section>
      )}
    </>
  );
}
