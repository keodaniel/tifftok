import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  editSrtUrl, editVideoUrl, getEdit, patchEdit, startEdit,
  type EditInfo, type EditProfile,
} from '../api';
import {
  changedCount, chapterErrors, clock, cutLabel, descriptionText, draftFromMeta, ESTIMATE_TEXT, groupCuts,
  initialRestored, isDirty, parseClock, restoreNote, rowsToChapters, seekTarget, sortRows, stageLabel,
  stageStep, summaryLine, toEdited, EDIT_STAGES, type ChapterRow, type MetaDraft,
} from '../fullEpisode';

const PROFILES: { id: EditProfile; label: string; note: string }[] = [
  { id: 'light', label: 'Lighter edit', note: 'Only the longest pauses and clear fillers.' },
  { id: 'balanced', label: 'Balanced', note: 'The default.' },
  { id: 'tight', label: 'Tighter edit', note: 'Shorter pauses too. Fastest pace.' },
];

const errText = (e: unknown) => (e instanceof Error ? e.message : String(e));

export default function FullEpisodeTab({ id }: { id: string; episodeStatus?: import("../api").Status }) {
  const [info, setInfo] = useState<EditInfo | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const [tick, setTick] = useState(0);
  const [retrying, setRetrying] = useState(false);

  useEffect(() => {
    let alive = true;
    let timer: number | undefined;
    const load = async () => {
      window.clearTimeout(timer);
      let busy = true;
      try {
        const d = await getEdit(id);
        if (!alive) return;
        setInfo(d);
        setErr(null);
        busy = d.status === 'queued' || d.status === 'processing';
      } catch (e) {
        if (!alive) return;
        setErr(errText(e));
      }
      if (alive && busy) timer = window.setTimeout(load, 10_000);
    };
    const onVis = () => {
      if (document.visibilityState === 'visible') load();
    };
    load();
    document.addEventListener('visibilitychange', onVis);
    return () => {
      alive = false;
      window.clearTimeout(timer);
      document.removeEventListener('visibilitychange', onVis);
    };
  }, [id, tick]);

  const start = useCallback(
    async (profile?: EditProfile) => {
      setRetrying(true);
      try {
        await startEdit(id, profile);
        setErr(null);
        setTick((t) => t + 1);
      } catch (e) {
        setErr(errText(e));
      } finally {
        setRetrying(false);
      }
    },
    [id],
  );

  const status = info?.status;
  return (
    <>
      <a className="back" href={`#/e/${id}`}>← Clips</a>
      <h1 className="ep-title">Full episode</h1>
      {err && <div className="card notice" role="alert"><p>{err}</p></div>}
      {!info && !err && <p className="muted">Loading…</p>}

      {status === 'none' && (
        <div className="card">
          <p>No full episode yet.</p>
          <button className="btn btn-primary" onClick={() => start()} disabled={retrying}>
            {retrying ? 'Starting…' : 'Make the full episode'}
          </button>
        </div>
      )}

      {info && (status === 'queued' || status === 'processing') && <Progress info={info} />}

      {status === 'failed' && (
        <div className="card error-card" role="alert">
          <h2>The full episode failed</h2>
          <p>{info?.error || 'Something went wrong.'}</p>
          <button className="btn btn-primary" onClick={() => start()} disabled={retrying}>
            {retrying ? 'Starting…' : 'Try again'}
          </button>
        </div>
      )}

      {info && status === 'ready' && (
        <ReadyView key={info.generation} id={id} info={info} onRerender={() => setTick((t) => t + 1)} onStart={start} setErr={setErr} />
      )}
    </>
  );
}

function Progress({ info }: { info: EditInfo }) {
  const { step, total } = stageStep(info.stage);
  return (
    <section className="card" aria-live="polite">
      <p className="status-line">
        <span className="spinner" aria-hidden="true" />
        <strong>{stageLabel(info.status, info.stage)}…</strong>
      </p>
      {step > 0 && (
        <>
          <ol className="steps" aria-label={`Step ${step} of ${total}`}>
            {EDIT_STAGES.map((s, i) => (
              <li key={s} className={i + 1 < step ? 'is-done' : i + 1 === step ? 'is-now' : ''} />
            ))}
          </ol>
          <p className="small muted">Step {step} of {total}</p>
        </>
      )}
      <p className="muted small">{ESTIMATE_TEXT}</p>
    </section>
  );
}

function ReadyView({
  id, info, onRerender, onStart, setErr,
}: {
  id: string;
  info: EditInfo;
  onRerender: () => void;
  onStart: (p?: EditProfile) => Promise<void>;
  setErr: (m: string | null) => void;
}) {
  const videoRef = useRef<HTMLVideoElement>(null);
  const cutsData = info.cuts;
  const cuts = useMemo(() => cutsData?.cuts ?? [], [cutsData]);
  const duration = cutsData?.duration ?? 0;

  return (
    <>
      <div className="player">
        <video
          ref={videoRef}
          controls
          playsInline
          preload="metadata"
          src={editVideoUrl(id, info.generation)}
          aria-label="Edited episode"
        />
      </div>
      {cutsData && <p className="summary-line">{summaryLine(cutsData.source_duration, cutsData.duration, cuts)}</p>}
      <Downloads id={id} info={info} title={info.meta?.title} />
      {info.meta && <MetaEditor id={id} meta={info.meta} duration={duration} setErr={setErr} />}
      {cutsData && (
        <CutsView
          id={id}
          info={info}
          videoRef={videoRef}
          onRerender={onRerender}
          setErr={setErr}
        />
      )}
      <More onStart={onStart} current={info.profile} />
    </>
  );
}

function Downloads({ id, info, title }: { id: string; info: EditInfo; title?: string }) {
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<string | null>(null);
  const canShare = typeof navigator !== 'undefined' && typeof navigator.canShare === 'function';
  const share = async () => {
    setBusy(true);
    setMsg(null);
    try {
      const res = await fetch(editVideoUrl(id, info.generation));
      if (!res.ok) throw new Error(`Download failed (${res.status})`);
      const blob = await res.blob();
      const name = `${(title || 'episode').replace(/[^\w\- ]+/g, '').trim() || 'episode'}.mp4`;
      const file = new File([blob], name, { type: 'video/mp4' });
      if (!navigator.canShare?.({ files: [file] })) throw new Error('Sharing is not available here. Use Download video.');
      try {
        await navigator.share({ files: [file], title });
      } catch (e) {
        if (!(e instanceof DOMException && e.name === 'AbortError')) throw e;
      }
    } catch (e) {
      setMsg(errText(e));
    } finally {
      setBusy(false);
    }
  };
  return (
    <section className="card" aria-label="Downloads">
      <div className="btn-row wrap">
        {info.video && <a className="btn" href={editVideoUrl(id, info.generation, true)} download>Download video</a>}
        {info.srt && <a className="btn" href={editSrtUrl(id)} download>Download subtitles (.srt)</a>}
        {canShare && info.video && (
          <button className="btn" onClick={share} disabled={busy}>{busy ? 'Preparing…' : 'Share'}</button>
        )}
      </div>
      {msg && <p className="small error-text" role="alert">{msg}</p>}
    </section>
  );
}

function MetaEditor({
  id, meta, duration, setErr,
}: {
  id: string;
  meta: NonNullable<EditInfo['meta']>;
  duration: number;
  setErr: (m: string | null) => void;
}) {
  const [saved, setSaved] = useState<MetaDraft>(() => draftFromMeta(meta));
  const [draft, setDraft] = useState<MetaDraft>(saved);
  const [saving, setSaving] = useState(false);
  const [copied, setCopied] = useState(false);
  const [note, setNote] = useState<string | null>(null);
  const errors = chapterErrors(draft.rows, duration);
  const invalid = errors.some(Boolean);
  const dirty = isDirty(draft, saved);

  const setRow = (i: number, patch: Partial<ChapterRow>) =>
    setDraft((d) => ({ ...d, rows: d.rows.map((r, j) => (j === i ? { ...r, ...patch } : r)) }));

  const save = async () => {
    const rows = sortRows(draft.rows);
    const next = { ...draft, rows };
    if (chapterErrors(rows, duration).some(Boolean)) return;
    setSaving(true);
    try {
      await patchEdit(id, {
        meta: { title: next.title.trim(), summary: next.summary.trim(), chapters: rowsToChapters(rows) },
      });
      setDraft(next);
      setSaved(next);
      setErr(null);
    } catch (e) {
      setErr(errText(e));
    } finally {
      setSaving(false);
    }
  };

  const copy = async () => {
    const text = descriptionText(draft.summary, rowsToChapters(sortRows(draft.rows)), meta.tags);
    try {
      await navigator.clipboard.writeText(text);
    } catch {
      const ta = document.createElement('textarea');
      ta.value = text;
      ta.setAttribute('readonly', '');
      ta.style.position = 'fixed';
      ta.style.opacity = '0';
      document.body.appendChild(ta);
      ta.select();
      const ok = document.execCommand?.('copy');
      ta.remove();
      if (!ok) {
        setNote('Could not copy. Press and hold the summary to copy it.');
        return;
      }
    }
    setNote(null);
    setCopied(true);
    setTimeout(() => setCopied(false), 2000);
  };

  return (
    <section className="card" aria-labelledby="meta-h">
      <h2 id="meta-h" className="flush">Title and chapters</h2>
      {meta.warning && <p className="small notice-text">{meta.warning}</p>}
      <label className="ed-label" htmlFor="ep-title">Title</label>
      <input id="ep-title" className="field" value={draft.title} onChange={(e) => setDraft({ ...draft, title: e.target.value })} />
      {meta.alternatives.length > 0 && (
        <div className="chips" role="group" aria-label="Other titles">
          {meta.alternatives.map((a) => (
            <button key={a} className={`chip-btn${draft.title === a ? ' is-on' : ''}`} onClick={() => setDraft({ ...draft, title: a })}>
              {a}
            </button>
          ))}
        </div>
      )}
      <label className="ed-label top-gap" htmlFor="ep-summary">Summary</label>
      <textarea id="ep-summary" className="field" rows={4} value={draft.summary} onChange={(e) => setDraft({ ...draft, summary: e.target.value })} />

      <p className="ed-label top-gap">Chapters (time in the edited video)</p>
      <ul className="chapters">
        {draft.rows.map((r, i) => (
          <li key={i}>
            <div className="chapter-row">
              <input
                className="field ch-time"
                inputMode="numeric"
                aria-label={`Chapter ${i + 1} time`}
                aria-invalid={!!errors[i]}
                value={r.time}
                onChange={(e) => setRow(i, { time: e.target.value })}
                onBlur={() => parseClock(r.time) !== null && setDraft((d) => ({ ...d, rows: sortRows(d.rows) }))}
              />
              <input
                className="field ch-title"
                aria-label={`Chapter ${i + 1} title`}
                value={r.title}
                onChange={(e) => setRow(i, { title: e.target.value })}
              />
              <button className="btn ch-del" aria-label={`Remove chapter ${i + 1}`} onClick={() => setDraft((d) => ({ ...d, rows: d.rows.filter((_, j) => j !== i) }))}>
                ✕
              </button>
            </div>
            {errors[i] && <p className="small error-text">{errors[i]}</p>}
          </li>
        ))}
      </ul>
      <button className="btn" onClick={() => setDraft((d) => ({ ...d, rows: [...d.rows, { time: clock(Math.min(duration, (parseClock(d.rows[d.rows.length - 1]?.time ?? '') ?? 0) + 60)), title: '' }] }))}>
        + Add chapter
      </button>

      <div className="btn-row top-gap">
        <button className="btn btn-primary" onClick={save} disabled={!dirty || invalid || saving}>
          {saving ? 'Saving…' : dirty ? 'Save' : 'Saved'}
        </button>
        <button className="btn" onClick={copy}>{copied ? 'Copied' : 'Copy description'}</button>
      </div>
      {dirty && invalid && <p className="small error-text">Fix the chapters above to save.</p>}
      {dirty && !invalid && <p className="small muted">Unsaved changes.</p>}
      {note && <p className="small error-text" role="alert">{note}</p>}
    </section>
  );
}

function CutsView({
  id, info, videoRef, onRerender, setErr,
}: {
  id: string;
  info: EditInfo;
  videoRef: React.RefObject<HTMLVideoElement | null>;
  onRerender: () => void;
  setErr: (m: string | null) => void;
}) {
  const cuts = info.cuts!.cuts;
  const flags = info.cuts!.flags ?? [];
  const [restored, setRestored] = useState<Set<string>>(() => initialRestored(cuts, info.restored));
  const [open, setOpen] = useState<Record<string, boolean>>({});
  const [busy, setBusy] = useState(false);
  const changed = changedCount(cuts, restored);
  const groups = groupCuts(cuts, restored);

  const play = (editedAt: number) => {
    const v = videoRef.current;
    if (!v) return;
    v.currentTime = seekTarget(editedAt);
    v.scrollIntoView?.({ block: 'center', behavior: 'smooth' });
    void v.play().catch(() => undefined);
  };
  const toggle = (cid: string) =>
    setRestored((s) => {
      const n = new Set(s);
      if (n.has(cid)) n.delete(cid);
      else n.add(cid);
      return n;
    });

  const rerender = async () => {
    setBusy(true);
    try {
      await patchEdit(id, { restored: [...restored] });
      await startEdit(id);
      setErr(null);
      onRerender();
    } catch (e) {
      setErr(errText(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <section aria-labelledby="cuts-h">
      <h2 id="cuts-h">What was cut</h2>
      {groups.map((g) => (
        <div className="card cut-group" key={g.kind}>
          <button className="group-head" aria-expanded={!!open[g.kind]} onClick={() => setOpen((o) => ({ ...o, [g.kind]: !o[g.kind] }))}>
            <span className="row-title">{g.title}</span>
            <span className="muted small">{g.count} cut · {Math.round(g.saved)} s saved</span>
            <span className="chev" aria-hidden="true">{open[g.kind] ? '⌄' : '›'}</span>
          </button>
          {open[g.kind] && (
            <ul className="cut-list">
              {g.cuts.map((c) => {
                const isRestored = restored.has(c.id);
                return (
                  <li key={c.id} className={`cut-row${isRestored ? ' is-restored' : ''}`}>
                    <span className="cut-at">{clock(toEdited(cuts, c.start))}</span>
                    <span className="cut-what">{cutLabel(c)}</span>
                    <button className="btn small-btn" onClick={() => play(toEdited(cuts, c.start))}>Play</button>
                    <button className="btn small-btn" aria-pressed={isRestored} onClick={() => toggle(c.id)}>
                      {isRestored ? 'Undo' : 'Restore'}
                    </button>
                  </li>
                );
              })}
            </ul>
          )}
        </div>
      ))}
      {groups.length === 0 && <p className="muted">Nothing was cut.</p>}

      {flags.length > 0 && (
        <div className="card">
          <h2 className="flush">Check by ear</h2>
          <p className="small muted">The edit kept these on purpose, but they may be worth a listen.</p>
          <ul className="cut-list">
            {flags.map((f, i) => (
              <li key={i} className="cut-row">
                <span className="cut-at">{clock(toEdited(cuts, f.at))}</span>
                <span className="cut-what">{f.why}</span>
                <button className="btn small-btn" onClick={() => play(toEdited(cuts, f.at))}>Play</button>
              </li>
            ))}
          </ul>
        </div>
      )}

      {changed > 0 && (
        <div className="sticky-bar" role="region" aria-label="Re-render">
          <span>{restoreNote(changed)}</span>
          <button className="btn btn-primary" onClick={rerender} disabled={busy}>
            {busy ? 'Starting…' : 'Re-render'}
          </button>
          <p className="small muted">Only the changed parts are re-rendered. A few minutes.</p>
        </div>
      )}
    </section>
  );
}

function More({ onStart, current }: { onStart: (p: EditProfile) => Promise<void>; current: EditProfile }) {
  const [open, setOpen] = useState(false);
  const [confirm, setConfirm] = useState<EditProfile | null>(null);
  return (
    <section className="card">
      <button className="group-head" aria-expanded={open} onClick={() => setOpen(!open)}>
        <span className="row-title">More</span>
        <span className="chev" aria-hidden="true">{open ? '⌄' : '›'}</span>
      </button>
      {open && (
        <>
          <p className="small muted">Start over with a different amount of cutting. This replaces the current edit and your restored cuts.</p>
          <div className="btn-row wrap">
            {PROFILES.map((p) => (
              <button
                key={p.id}
                className="btn"
                aria-pressed={confirm === p.id}
                onClick={() => (confirm === p.id ? onStart(p.id) : setConfirm(p.id))}
              >
                {confirm === p.id ? `Tap again: ${p.label}` : p.label + (p.id === current ? ' (now)' : '')}
              </button>
            ))}
          </div>
          {confirm && <p className="small muted">{PROFILES.find((p) => p.id === confirm)?.note} {ESTIMATE_TEXT}</p>}
        </>
      )}
    </section>
  );
}
