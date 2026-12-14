import { useCallback, useEffect, useRef, useState } from 'react';
import { getEpisode, getSetup, postSetup, type SetupInfo } from '../api';
import { needsReview } from '../setup';
import { seatNames } from '../showModel';
import { useShow } from '../shows';
import {
  LANDSCAPE_STILLS, VERTICAL_STILLS, askWhoIsThis, choiceNeedsSwap, dragBox, effectiveVoices, fileUrl,
  hostFractions, stillLabel, voiceName, voiceStatus, type FBox, type FBoxes, type Handle, type Side,
} from '../setup';

const REFRESH_MS = 5_000;
const REFRESH_FOR_MS = 3 * 60_000;

const pct = (v: number) => `${(v * 100).toFixed(2)}%`;
const msg = (e: unknown) => (e instanceof Error ? e.message : String(e));

function HostBox({ side, name, box, editable, onDrag, getSize }: {
  side: Side; name: string; box: FBox; editable: boolean; onDrag: (side: Side, start: FBox, h: Handle, dx: number, dy: number) => void;
  getSize: () => { w: number; h: number };
}) {
  const grab = (handle: Handle) => (ev: React.PointerEvent<HTMLElement>) => {
    if (!editable) return;
    ev.preventDefault();
    ev.stopPropagation();
    const el = ev.currentTarget;
    el.setPointerCapture(ev.pointerId);
    const sx = ev.clientX, sy = ev.clientY, start = box;
    const move = (e: PointerEvent) => {
      const { w, h } = getSize();
      onDrag(side, start, handle, (e.clientX - sx) / w, (e.clientY - sy) / h);
    };
    const up = () => {
      el.removeEventListener('pointermove', move);
      el.removeEventListener('pointerup', up);
      el.removeEventListener('pointercancel', up);
    };
    el.addEventListener('pointermove', move);
    el.addEventListener('pointerup', up);
    el.addEventListener('pointercancel', up);
  };
  return (
    <div
      className={`hbox hbox-${side}${editable ? ' is-editable' : ''}`}
      style={{ left: pct(box[0]), top: pct(box[1]), width: pct(box[2]), height: pct(box[3]) }}
      onPointerDown={grab('move')}
    >
      <span className="hbox-label">{name}</span>
      {editable && (['nw', 'ne', 'sw', 'se'] as const).map((h) => (
        <span key={h} className={`hh hh-${h}`} onPointerDown={grab(h)} />
      ))}
    </div>
  );
}

export default function SetupPage({ id }: { id: string }) {
  const [showId, setShowId] = useState<string | undefined>();
  const hosts = seatNames(useShow(showId));
  const [info, setInfo] = useState<SetupInfo | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [editing, setEditing] = useState(false);
  const [boxes, setBoxes] = useState<FBoxes | null>(null);
  const [stamp, setStamp] = useState(0);
  const [refreshUntil, setRefreshUntil] = useState(0);
  const frameRef = useRef<HTMLDivElement>(null);

  const load = useCallback(async () => {
    try {
      const d = await getSetup(id);
      setInfo(d);
      setErr(null);
      return d;
    } catch (e) {
      setErr(msg(e));
      return null;
    }
  }, [id]);

  useEffect(() => {
    load();
    getEpisode(id).then((d) => setShowId(d.episode.show_id)).catch(() => {});
  }, [load, id]);

  // Poll while the setup isn't ready, and for a while after an adjust (new stills render later).
  useEffect(() => {
    const waiting = !info || info.status === 'none';
    const refreshing = Date.now() < refreshUntil;
    if (!waiting && !refreshing) return;
    const t = window.setTimeout(async () => {
      await load();
      setStamp((s) => s + 1);
    }, REFRESH_MS);
    return () => window.clearTimeout(t);
  }, [info, refreshUntil, stamp, load]);

  const setup = info?.setup ?? null;
  const stored = hostFractions(setup);
  const shown = boxes ?? stored;
  const frame = setup?.frame;
  const aspect = frame ? frame[0] / frame[1] : 16 / 9;
  const swap = info?.swap_speakers ?? 0;
  const eff = effectiveVoices(setup?.voices, swap);
  const question = askWhoIsThis(setup?.voice_confidence, setup?.voices);
  const url = (path?: string) => {
    const u = fileUrl(info?.files, path);
    return u ? `${u}?v=${stamp}` : null;
  };

  const run = async (fn: () => Promise<unknown>, after?: () => void) => {
    setBusy(true);
    try {
      await fn();
      setErr(null);
      after?.();
      await load();
    } catch (e) {
      setErr(msg(e));
    } finally {
      setBusy(false);
    }
  };

  const confirm = () => run(() => postSetup(id, { action: 'confirm' }), () => { window.location.hash = `#/e/${id}`; });
  const swapHosts = () => run(() => postSetup(id, { action: 'swap' }), () => setStamp((s) => s + 1));
  const chooseVoice = (label: string, side: Side) =>
    choiceNeedsSwap(eff, label, side) ? swapHosts() : Promise.resolve();

  const startAdjust = () => {
    setBoxes(stored);
    setEditing(true);
  };
  const saveAdjust = async () => {
    if (!boxes) return;
    setBusy(true);
    try {
      const r = await postSetup(id, { action: 'adjust', hosts: { left: boxes.left, right: boxes.right } });
      // Draw the moved boxes right away; the new stills arrive when the clip computer is free.
      if (r.setup) setInfo((i) => (i ? { ...i, setup: r.setup!, status: 'proposed', source: 'user' } : i));
      setEditing(false);
      setRefreshUntil(Date.now() + REFRESH_FOR_MS);
      setErr(null);
    } catch (e) {
      setErr(msg(e));
    } finally {
      setBusy(false);
    }
  };
  const onDrag = (side: Side, start: FBox, h: Handle, dx: number, dy: number) => {
    setBoxes((b) => (b ? { ...b, [side]: dragBox(start, h, dx, dy) } : b));
  };
  const getSize = () => {
    const r = frameRef.current?.getBoundingClientRect();
    return { w: r?.width || 1, h: r?.height || 1 };
  };

  useEffect(() => {
    if (!editing) setBoxes(null);
  }, [editing]);

  const landName = LANDSCAPE_STILLS[0];
  const landUrl = url(setup?.previews?.[landName]);
  const refreshing = Date.now() < refreshUntil;
  const voiceLabels = Object.keys(setup?.voices ?? {}).sort();

  return (
    <div className="setup">
      <a className="back" href={`#/e/${id}`}>← Back</a>
      <h1 className="ep-title">Check the framing</h1>
      {err && <div className="card notice" role="alert"><p>{err}</p></div>}

      {info && info.status === 'none' && <p className="muted" role="status">Still looking for the hosts. This page updates by itself.</p>}
      {!info && !err && <p className="muted">Loading…</p>}

      {info && info.status !== 'none' && (
        <>
          {needsReview(info.status) && info.status !== 'proposed' && (
            <div className="card notice" role="status">
              <p>We could not tell the hosts apart for sure. Please check the boxes and who is who.</p>
            </div>
          )}
          <p className="muted">Is each host in the right place? Left and right are as seen on camera.</p>

          <div className="still-grid">
            {VERTICAL_STILLS.map((n) => {
              const u = url(setup?.previews?.[n]);
              return (
                <figure className="still" key={n}>
                  <div className="still-box">
                    {u ? <img src={u} alt={stillLabel(n, hosts)} /> : <span className="muted small">Rendering…</span>}
                  </div>
                  <figcaption>{stillLabel(n, hosts)}</figcaption>
                </figure>
              );
            })}
          </div>

          <h2>Whole frame</h2>
          <div className="land">
            <div
              ref={frameRef}
              className={`land-frame${editing ? ' is-editing' : ''}`}
              style={{ aspectRatio: String(aspect), backgroundImage: landUrl ? `url(${landUrl})` : undefined, backgroundColor: landUrl ? undefined : '#1a1a1a' }}
              role="img"
              aria-label="Whole frame with a box around each host"
            >
              {shown && (['left', 'right'] as Side[]).map((s) => (
                <HostBox key={s} side={s} name={hosts[s]} box={shown[s]} editable={editing} onDrag={onDrag} getSize={getSize} />
              ))}
            </div>
            {!landUrl && <p className="muted small">The picture is still rendering. You can still move the boxes.</p>}
            {refreshing && !editing && <p className="muted small" role="status">New pictures are rendering. They appear here when ready, but you can confirm now.</p>}
            {editing && <p className="muted small">Drag a box to move it. Drag a white corner to resize it.</p>}
          </div>

          {question && (
            <section className="card" aria-labelledby="who-h">
              <h2 id="who-h" style={{ marginTop: 0 }}>Who is this?</h2>
              <p className="muted small">We are not sure which voice is which host. Listen and choose.</p>
              {voiceLabels.map((label) => {
                const a = url(setup?.samples?.[label]);
                const side = eff[label];
                return (
                  <div className="voice-row" key={label}>
                    <strong>{voiceName(setup?.voices, label)}</strong>
                    {a ? <audio controls preload="none" src={a} /> : <span className="muted small">No sample yet</span>}
                    <div className="seg" role="radiogroup" aria-label="Who is this?">
                      {(['left', 'right'] as Side[]).map((s) => (
                        <button key={s} className="seg-btn" role="radio" aria-checked={side === s} disabled={busy || editing} onClick={() => chooseVoice(label, s)}>
                          {hosts[s]}
                        </button>
                      ))}
                    </div>
                  </div>
                );
              })}
            </section>
          )}

          {voiceLabels.length > 0 && (
            <p className="muted small" role="status">
              {voiceStatus(eff, setup?.voices, hosts)}
            </p>
          )}

          {editing ? (
            <div className="setup-actions">
              <button className="btn btn-primary" onClick={saveAdjust} disabled={busy || !boxes}>{busy ? 'Saving…' : 'Save boxes'}</button>
              <button className="btn" onClick={() => setEditing(false)} disabled={busy}>Cancel</button>
            </div>
          ) : (
            <div className="setup-actions">
              <button className="btn btn-primary" onClick={confirm} disabled={busy}>Looks right</button>
              <button className="btn" onClick={swapHosts} disabled={busy}>Swap hosts</button>
              <button className="btn" onClick={startAdjust} disabled={busy || !stored}>Adjust</button>
            </div>
          )}
        </>
      )}
    </div>
  );
}
