import { memo, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import '../styles/full.css';
import ReviewQueue from './ReviewQueue';
import { cardSummary } from '../cutReview';
import { hostNameFor } from '../hosts';
import { useShow } from '../shows';
import {
  editSrtUrl, editVideoUrl, getEdit, getSetup, getTranscript, patchEdit, startEdit,
  type EditCut, type EditInfo, type EditProfile, type Status, type Word,
} from '../api';
import {
  changedCount, chapterErrors, clock, cutLabel, descriptionText, draftFromMeta, ESTIMATE_TEXT, groupCuts,
  initialRestored, isDirty, parseClock, restoreNote, rowsToChapters, seekTarget, sortRows, stageLabel,
  stageStep, summaryLine, toEdited, EDIT_STAGES, cutTotals, paragraphs, savedText,
  transcriptWithCuts, type ChapterRow, type MetaDraft, type Paragraph, type TranscriptToken,
} from '../fullEpisode';

const PROFILES: { id: EditProfile; label: string; note: string }[] = [
  { id: 'light', label: 'Light', note: 'Only the longest pauses and clear fillers.' },
  { id: 'balanced', label: 'Balanced', note: 'The default.' },
  { id: 'tight', label: 'Tight', note: 'Shorter pauses too. Fastest pace.' },
];

const WAITING: Status[] = ['uploading', 'queued', 'processing', 'waiting_setup'];

const errText = (e: unknown) => (e instanceof Error ? e.message : String(e));

export default function FullEpisodeTab({ id, episodeStatus, showId, sourceMissing = false }: { id: string; episodeStatus?: Status; showId?: string; sourceMissing?: boolean }) {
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
      {err && <div className="card notice" role="alert"><p>{err}</p></div>}
      {!info && !err && <p className="muted">Loading…</p>}

      {status === 'none' && sourceMissing && (
        <p className="muted">The full episode can't be made because the original recording was deleted.</p>
      )}

      {status === 'none' && !sourceMissing && (
        <section className="card fe-intro" aria-labelledby="fe-intro-h">
          <h2 id="fe-intro-h" className="flush">Full episode</h2>
          <p>
            A landscape version of the whole recording with the fillers and long pauses taken out. The title, summary
            and chapters are written for you.
          </p>
          <p className="small muted">Takes about an hour.{episodeStatus && WAITING.includes(episodeStatus) ? ' Starts after the clips are done.' : ''}</p>
          <button className="btn btn-primary btn-block" onClick={() => start()} disabled={retrying}>
            {retrying ? 'Starting…' : 'Make the full episode'}
          </button>
        </section>
      )}

      {info && (status === 'queued' || status === 'processing') && <Progress info={info} />}

      {status === 'failed' && (
        <div className="card error-card" role="alert">
          <h2>The full episode failed</h2>
          <p>{info?.error || 'Something went wrong.'}</p>
          <button className="btn btn-primary" onClick={() => start()} disabled={retrying || sourceMissing}>
            {retrying ? 'Starting…' : 'Try again'}
          </button>
        </div>
      )}

      {info && status === 'ready' && (
        <ReadyView key={info.generation} id={id} showId={showId} info={info} sourceMissing={sourceMissing} onRerender={() => setTick((t) => t + 1)} onStart={start} setErr={setErr} />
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
  id, showId, info, sourceMissing, onRerender, onStart, setErr,
}: {
  sourceMissing: boolean;
  id: string;
  showId?: string;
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
      {cutsData && (
        <CutsView
          showId={showId}
          id={id}
          info={info}
          videoRef={videoRef}
          onRerender={onRerender}
          sourceMissing={sourceMissing}
          setErr={setErr}
        />
      )}
      {info.meta && <MetaEditor id={id} meta={info.meta} duration={duration} setErr={setErr} />}
      {!sourceMissing && <More onStart={onStart} current={info.profile} />}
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
  id, showId, info, videoRef, onRerender, sourceMissing, setErr,
}: {
  sourceMissing: boolean;
  id: string;
  showId?: string;
  info: EditInfo;
  videoRef: React.RefObject<HTMLVideoElement | null>;
  onRerender: () => void;
  setErr: (m: string | null) => void;
}) {
  const cuts = info.cuts!.cuts;
  const flags = info.cuts!.flags ?? [];
  const [restored, setRestored] = useState<Set<string>>(() => initialRestored(cuts, info.restored));
  const [reviewed, setReviewed] = useState<Set<string>>(() => new Set(info.reviewed ?? []));
  const [reviewing, setReviewing] = useState(false);
  const [open, setOpen] = useState<Record<string, boolean>>({});
  const [busy, setBusy] = useState(false);
  const [words, setWords] = useState<Word[] | null | undefined>(undefined);
  const changed = changedCount(cuts, restored);
  const groups = groupCuts(cuts, restored);
  const totals = cutTotals(cuts, restored);

  useEffect(() => {
    let alive = true;
    getTranscript(id)
      .then((t) => alive && setWords(t && t.words.length ? t.words : null))
      .catch(() => alive && setWords(null));
    return () => {
      alive = false;
    };
  }, [id]);

  const play = (editedAt: number) => {
    const v = videoRef.current;
    if (!v) return;
    v.currentTime = seekTarget(editedAt);
    v.scrollIntoView?.({ block: 'center', behavior: 'smooth' });
    void v.play().catch(() => undefined);
  };
  const toggle = useCallback(
    (cid: string) =>
      setRestored((s) => {
        const n = new Set(s);
        if (n.has(cid)) n.delete(cid);
        else n.add(cid);
        return n;
      }),
    [],
  );

  const rerender = async () => {
    setBusy(true);
    try {
      await patchEdit(id, { restored: [...restored], reviewed: [...reviewed] });
      await startEdit(id);
      setErr(null);
      onRerender();
    } catch (e) {
      setErr(errText(e));
    } finally {
      setBusy(false);
    }
  };

  const byId = useMemo(() => new Map(cuts.map((c) => [c.id, c])), [cuts]);
  const summary = cardSummary(cuts, { reviewed, restored });
  const onCutTap = (cid: string) => {
    toggle(cid);
    const c = byId.get(cid);
    if (c) play(toEdited(cuts, c.start));
  };

  return (
    <section aria-labelledby="cuts-h">
      {cuts.length > 0 && (
        <section className="card rv-card" aria-label="Review cuts">
          {summary.allChecked ? (
            <>
              <p className="rv-head"><span className="rv-tick" aria-hidden="true">✓</span> All checked</p>
              <p className="rv-sub">{cuts.length} cuts · saves {summary.saved}</p>
              <button className="btn rv-btn" onClick={() => setReviewing(true)}>Look again</button>
            </>
          ) : (
            <>
              <p className="rv-head"><strong>{summary.toCheck} {summary.toCheck === 1 ? 'cut' : 'cuts'} to check</strong></p>
              <p className="rv-sub">{summary.auto} applied automatically · saves {summary.saved}</p>
              <button className="btn btn-primary rv-btn" onClick={() => setReviewing(true)}>Review cuts</button>
            </>
          )}
        </section>
      )}
      {reviewing && (
        <ReviewQueue
          id={id}
          info={info}
          cuts={cuts}
          words={words}
          restored={restored}
          setRestored={setRestored}
          reviewed={reviewed}
          setReviewed={setReviewed}
          changed={changed}
          rerendering={busy}
          onRerender={() => { void rerender().then(() => setReviewing(false)); }}
          onClose={() => setReviewing(false)}
          setErr={setErr}
        />
      )}
      <h2 id="cuts-h">What was cut</h2>

      {words === undefined && <p className="muted">Loading the transcript…</p>}

      {words && (
        <Transcript episodeId={id} showId={showId} words={words} cuts={cuts} restored={restored} totals={totals} onTap={onCutTap} />
      )}

      {words === null && (
        <>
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
        </>
      )}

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
          <button className="btn btn-primary" onClick={rerender} disabled={busy || sourceMissing}>
            {busy ? 'Starting…' : 'Re-render'}
          </button>
          <p className="small muted">{sourceMissing ? 'Needs the original recording, which was deleted.' : 'Only the changed parts are re-rendered. A few minutes.'}</p>
        </div>
      )}
    </section>
  );
}

function Transcript({
  episodeId, showId, words, cuts, restored, totals, onTap,
}: {
  episodeId: string;
  showId?: string;
  words: Word[];
  cuts: EditCut[];
  restored: ReadonlySet<string>;
  totals: { fillers: number; pauses: number; retakes?: number; tangents: number; saved: number };
  onTap: (cutId: string) => void;
}) {
  const rootRef = useRef<HTMLDivElement>(null);
  const next = useRef({ filler: -1, pause: -1, retake: -1, tangent: -1 });
  const paras = useMemo(() => paragraphs(transcriptWithCuts(words, cuts, restored)), [words, cuts, restored]);
  const show = useShow(showId);
  const [who, setWho] = useState<{ voices?: Record<string, string>; swap: number }>({ swap: 0 });
  useEffect(() => {
    let alive = true;
    getSetup(episodeId)
      .then((s) => alive && setWho({ voices: s.setup?.voices, swap: s.swap_speakers }))
      .catch(() => {});
    return () => { alive = false; };
  }, [episodeId]);

  const jump = (kind: 'filler' | 'pause' | 'retake' | 'tangent') => {
    const els = rootRef.current?.querySelectorAll<HTMLElement>(`[data-kind="${kind}"]`);
    if (!els || els.length === 0) return;
    // Next cut below the middle of the screen, else wrap to the first.
    const mid = window.innerHeight / 2;
    let idx = Array.from(els).findIndex((el) => el.getBoundingClientRect().top > mid + 8);
    if (idx < 0) idx = 0;
    next.current[kind] = idx;
    els[idx].scrollIntoView?.({ block: 'center', behavior: 'smooth' });
  };

  const onClick = (e: React.MouseEvent) => {
    const el = (e.target as HTMLElement).closest<HTMLElement>('[data-cut]');
    if (el?.dataset.cut) onTap(el.dataset.cut);
  };

  const none = totals.fillers + totals.pauses === 0 && cuts.length === 0;
  return (
    <div className="tx" ref={rootRef}>
      <div className="tx-chips" role="group" aria-label="Jump to a cut">
        <button className="tx-chip" onClick={() => jump('filler')}>{totals.fillers} {totals.fillers === 1 ? 'filler' : 'fillers'}</button>
        <button className="tx-chip" onClick={() => jump('pause')}>{totals.pauses} {totals.pauses === 1 ? 'pause' : 'pauses'}</button>
        {(totals.retakes ?? 0) > 0 && (
          <button className="tx-chip" onClick={() => jump('retake')}>{totals.retakes} {totals.retakes === 1 ? 'retake' : 'retakes'}</button>
        )}
        {totals.tangents > 0 && (
          <button className="tx-chip" onClick={() => jump('tangent')}>{totals.tangents} off-topic</button>
        )}
        <span className="tx-chip is-static">{savedText(totals.saved)} saved</span>
      </div>
      <p className="small muted tx-hint">
        {none ? 'Nothing was cut.' : 'Tap a struck-through word or a pause to put it back. Tap it again to cut it.'}
      </p>
      <div className="card tx-body" onClick={onClick}>
        {paras.map((p, i) => (
          <ParagraphView key={i} p={p} name={hostNameFor(p.speaker, who.voices, who.swap, show)} />
        ))}
      </div>
    </div>
  );
}

const sameTokens = (a: TranscriptToken[], b: TranscriptToken[]) =>
  a.length === b.length && a.every((t, i) => t.cut === b[i].cut && t.start === b[i].start);

const ParagraphView = memo(
  function ParagraphView({ p, name }: { p: Paragraph; name: string }) {
    return (
      <p className="tx-p">
        {p.speaker && <span className="tx-spk">{name}</span>}
        {p.tokens.map((t, i) => {
          if (t.type === 'tangent') {
            const mins = t.seconds >= 60 ? `${Math.floor(t.seconds / 60)} min ${Math.round(t.seconds % 60)} s` : `${Math.round(t.seconds)} s`;
            return (
              <span key={i} className={`tx-tangent${t.cut ? ' is-cut' : ' is-restored'}`}>
                <span className="tx-tangent-head">
                  <span className="tx-tangent-what">
                    <strong>{t.cut ? 'Cut: off-topic' : 'Kept: off-topic'}</strong>
                    {` · ${mins}`}
                    {t.reason && <span className="tx-tangent-why">{t.reason}</span>}
                  </span>
                  <button type="button" className="btn tx-tangent-btn" data-cut={t.cutId} data-kind="tangent" aria-pressed={!t.cut}>
                    {t.cut ? 'Keep' : 'Cut'}
                  </button>
                </span>
                {!t.cut && <span className="tx-tangent-words">{t.words.map((w) => w.text).join(' ')} </span>}
              </span>
            );
          }
          if (t.type === 'pause') {
            return (
              <button
                key={i}
                type="button"
                className={`tx-pause${t.cut ? ' is-cut' : ' is-restored'}`}
                data-cut={t.cutId}
                data-kind="pause"
                aria-pressed={!t.cut}
                aria-label={`${t.cut ? 'Cut' : 'Restored'} pause of ${t.seconds.toFixed(1)} seconds`}
              >
                ⏸ {t.seconds.toFixed(1)} s
              </button>
            );
          }
          const cls = t.cutId ? (t.cut ? 'tx-w is-cut' : 'tx-w is-restored') : 'tx-w';
          return t.cutId ? (
            <span key={i} className={cls} data-cut={t.cutId} data-kind={t.cutKind ?? 'filler'}>{t.text} </span>
          ) : (
            <span key={i} className={cls}>{t.text} </span>
          );
        })}
      </p>
    );
  },
  (a, b) => a.p.speaker === b.p.speaker && a.name === b.name && sameTokens(a.p.tokens, b.p.tokens),
);

function More({ onStart, current }: { onStart: (p: EditProfile) => Promise<void>; current: EditProfile }) {
  const [open, setOpen] = useState(false);
  const [pick, setPick] = useState<EditProfile>(current);
  const [sure, setSure] = useState(false);
  const [busy, setBusy] = useState(false);
  const note = PROFILES.find((p) => p.id === pick)?.note;
  const close = () => {
    setOpen(false);
    setSure(false);
    setPick(current);
  };
  const go = async () => {
    if (!sure) return setSure(true);
    setBusy(true);
    try {
      await onStart(pick);
    } finally {
      setBusy(false);
    }
  };
  return (
    <section className="card">
      <button className="group-head" aria-haspopup="dialog" onClick={() => setOpen(true)}>
        <span className="row-title">Edit style</span>
        <span className="muted small">{PROFILES.find((p) => p.id === current)?.label}</span>
        <span className="chev" aria-hidden="true">›</span>
      </button>
      {open && (
        <div className="sheet-wrap">
          <div className="sheet-backdrop" onClick={close} />
          <div className="sheet" role="dialog" aria-modal="true" aria-label="Edit style">
            <h2>Edit style</h2>
            <p className="small muted">How much to cut. Starting over replaces the current video and your restored cuts.</p>
            <div className="seg" role="radiogroup" aria-label="Edit style">
              {PROFILES.map((p) => (
                <button
                  key={p.id}
                  type="button"
                  role="radio"
                  aria-checked={pick === p.id}
                  className="seg-btn"
                  onClick={() => { setPick(p.id); setSure(false); }}
                >
                  {p.label}
                </button>
              ))}
            </div>
            <p className="small muted">{note} {ESTIMATE_TEXT}</p>
            <div className="btn-row">
              <button className="btn" onClick={close}>Cancel</button>
              <button className="btn btn-primary" onClick={go} disabled={busy || pick === current}>
                {pick === current ? 'Current style' : busy ? 'Starting…' : sure ? 'Tap again to replace' : 'Start over'}
              </button>
            </div>
          </div>
        </div>
      )}
    </section>
  );
}
