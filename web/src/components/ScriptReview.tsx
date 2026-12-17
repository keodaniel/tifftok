import { memo, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import '../styles/script.css';
import {
  approveScript, getEpisode, getScript, getSetup, getTranscript, makeReels, patchScript, reviseScript,
  type Episode, type ScriptInfo, type SetupInfo, type Word,
} from '../api';
import { mmss } from '../format';
import { useShow } from '../shows';
import {
  approveText, buildBlocks, collapseStretch, countScript, expanderText, isWriting, nextItemId,
  paragraphsFromWords, speakerNames, summaryLines, withDecision,
  type Block, type Para, type Reel, type Script, type ScriptDecision, type Tangent, tangentKind,
} from '../script';

const ALSO_KEY = 'tt-also-full';
const readAlso = () => {
  try {
    return localStorage.getItem(ALSO_KEY) !== '0';
  } catch {
    return true;
  }
};
const errText = (e: unknown) => (e instanceof Error ? e.message : String(e));

type Namer = (label: string | null) => string;

export default function ScriptReview({ id }: { id: string }) {
  const [info, setInfo] = useState<ScriptInfo | null>(null);
  const [ep, setEp] = useState<Episode | null>(null);
  const [words, setWords] = useState<Word[] | null>(null);
  const [setup, setSetup] = useState<SetupInfo | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const [toast, setToast] = useState<string | null>(null);
  const [tick, setTick] = useState(0);
  const [feedback, setFeedback] = useState('');
  const [focused, setFocused] = useState(false);
  const [revising, setRevising] = useState(false);
  const [confirm, setConfirm] = useState(false);
  const [also, setAlso] = useState(readAlso);
  const [approving, setApproving] = useState(false);
  const [rendering, setRendering] = useState<Set<string>>(() => new Set());
  const cursor = useRef<{ tangent: string | null; reel: string | null }>({ tangent: null, reel: null });
  const toastTimer = useRef<number | undefined>(undefined);

  const flash = useCallback((msg: string) => {
    setToast(msg);
    window.clearTimeout(toastTimer.current);
    toastTimer.current = window.setTimeout(() => setToast(null), 4000);
  }, []);
  useEffect(() => () => window.clearTimeout(toastTimer.current), []);

  // Script and episode state; poll every 5 s while the script is being written.
  useEffect(() => {
    let alive = true;
    let timer: number | undefined;
    const load = async () => {
      window.clearTimeout(timer);
      let busy = true;
      try {
        const [s, e] = await Promise.all([getScript(id), getEpisode(id)]);
        if (!alive) return;
        setInfo(s);
        setEp(e.episode);
        setErr(null);
        busy = isWriting(s.status, e.episode.stage) || (s.status === 'none' && (e.episode.status === 'processing' || e.episode.status === 'queued'));
      } catch (e) {
        if (!alive) return;
        setErr(errText(e));
      }
      if (alive && busy) timer = window.setTimeout(load, 5_000);
    };
    const onVis = () => document.visibilityState === 'visible' && load();
    load();
    document.addEventListener('visibilitychange', onVis);
    return () => {
      alive = false;
      window.clearTimeout(timer);
      document.removeEventListener('visibilitychange', onVis);
    };
  }, [id, tick]);

  const ready = info?.status === 'proposed' || info?.status === 'approved';
  useEffect(() => {
    if (!ready || words) return;
    let alive = true;
    getTranscript(id).then((t) => alive && setWords(t?.words ?? []), (e) => alive && setErr(errText(e)));
    getSetup(id).then((s) => alive && setSetup(s), () => undefined);
    return () => {
      alive = false;
    };
  }, [id, ready, words]);

  const script = info?.script ?? null;
  const approved = info?.status === 'approved';

  const decide = useCallback(
    async (itemId: string, d: ScriptDecision) => {
      const before = info;
      if (!before?.script) return;
      setInfo({ ...before, script: withDecision(before.script, itemId, d) });
      try {
        await patchScript(id, { decisions: { [itemId]: d } });
      } catch (e) {
        setInfo((cur) => (cur?.script ? { ...cur, script: withDecision(cur.script, itemId, before.script!.tangents.find((t) => t.id === itemId)?.decision ?? before.script!.reels.find((r) => r.id === itemId)!.decision) } : cur));
        flash(`Couldn’t save that. ${errText(e)}`);
      }
    },
    [id, info, flash],
  );
  const decideRef = useRef(decide);
  decideRef.current = decide;
  const onDecide = useCallback((itemId: string, d: ScriptDecision) => void decideRef.current(itemId, d), []);

  const pickTitle = async (title: string) => {
    if (!info?.script || info.script.title === title) return;
    const prev = info;
    setInfo({ ...info, script: { ...info.script, title } });
    try {
      await patchScript(id, { title });
    } catch (e) {
      setInfo(prev);
      flash(`Couldn’t save the title. ${errText(e)}`);
    }
  };

  const revise = async () => {
    const text = feedback.trim();
    if (!text) return;
    setRevising(true);
    try {
      await reviseScript(id, text);
      setFeedback('');
      setFocused(false);
      setInfo((cur) => (cur ? { status: 'writing', script: cur.script } : cur));
      setTick((t) => t + 1);
    } catch (e) {
      flash(errText(e));
    } finally {
      setRevising(false);
    }
  };

  const hasFull = !!ep && !!ep.edit_status && ep.edit_status !== 'none';
  const fullOn = hasFull || also;
  const setAlsoFull = (v: boolean) => {
    setAlso(v);
    try {
      localStorage.setItem(ALSO_KEY, v ? '1' : '0');
    } catch {
      /* ignore */
    }
  };
  const approve = async () => {
    setApproving(true);
    try {
      await approveScript(id, hasFull ? undefined : also);
      window.location.hash = `#/e/${id}`;
    } catch (e) {
      setApproving(false);
      setConfirm(false);
      flash(errText(e));
    }
  };

  const makeOne = async (reelId: string) => {
    setRendering((s) => new Set(s).add(reelId));
    try {
      await makeReels(id, [reelId]);
    } catch (e) {
      setRendering((s) => {
        const n = new Set(s);
        n.delete(reelId);
        return n;
      });
      flash(errText(e));
    }
  };

  const jump = (kind: 'tangent' | 'reel') => {
    if (!script) return;
    const next = nextItemId(script, kind, cursor.current[kind]);
    if (!next) return;
    cursor.current[kind] = next;
    document.getElementById(`sr-${next}`)?.scrollIntoView({ behavior: 'smooth', block: 'center' });
  };

  const show = useShow(ep?.show_id);
  const names = useMemo<Namer>(
    () => speakerNames(setup?.setup?.voices, setup?.swap_speakers ?? ep?.swap_speakers ?? 0, (words ?? []).map((w) => w[3]), show),
    [setup, ep, words, show],
  );
  const blocks = useMemo(
    () => (script && words ? buildBlocks(paragraphsFromWords(words), script) : null),
    [script, words],
  );
  const counts = script ? countScript(script) : null;
  const lines = counts ? summaryLines(counts) : null;

  const writing = isWriting(info?.status, ep?.stage);
  const none = info?.status === 'none' && !writing;
  const waitingUpstream = info?.status === 'none' && (ep?.status === 'processing' || ep?.status === 'queued');

  return (
    <div className={`sr${script && !approved && !writing ? ' has-bar' : ''}`}>
      <div className="pj-head">
        <a className="pj-back" href={`#/e/${id}`}>‹ {ep?.title ?? 'Project'}</a>
      </div>
      <h1 className="pj-title">{approved ? 'The script' : 'Review the script'}</h1>

      {err && <div className="card notice" role="alert"><p>{err}</p></div>}
      {!info && !err && <p className="muted">Loading…</p>}

      {(writing || waitingUpstream) && (
        <section className="card" aria-live="polite">
          <p className="status-line">
            <span className="spinner" aria-hidden="true" />
            <strong>{info?.script ? 'Rewriting the script…' : 'Writing the script…'}</strong>
          </p>
          <p className="muted small">Usually a minute or two. You can leave this page; we’ll let you know when it’s ready.</p>
        </section>
      )}

      {none && !waitingUpstream && (
        <section className="card">
          <h2 className="flush">No script for this episode</h2>
          <p className="muted">This episode was processed before scripts existed. Its Reels are on the project page.</p>
          <a className="btn btn-block" href={`#/e/${id}`}>Back to the project</a>
        </section>
      )}

      {script && !writing && lines && (
        <>
          <p className="sr-sum"><strong>{lines[0]}</strong><br /><span className="muted">{lines[1]}</span></p>
          {script.warning && <div className="card notice"><p>{script.warning}</p></div>}

          <section className="card sr-meta" aria-label="Title and chapters">
            <p className="sr-label">Title</p>
            <h2 className="sr-title">{script.title}</h2>
            {!approved && script.alternatives.length > 0 && (
              <div className="sr-alts" role="group" aria-label="Other titles">
                {script.alternatives.filter((a) => a !== script.title).map((a) => (
                  <button key={a} className="sr-alt" onClick={() => pickTitle(a)}>{a}</button>
                ))}
              </div>
            )}
            {script.chapters.length > 0 && (
              <>
                <p className="sr-label">Chapters</p>
                <ol className="sr-chapters">
                  {script.chapters.map((c) => (
                    <li key={`${c.at}-${c.title}`}><span className="sr-time">{mmss(c.at)}</span>{c.title}</li>
                  ))}
                </ol>
              </>
            )}
          </section>

          {approved && (
            <p className="muted small sr-note">
              Approved. Off-topic cuts can be put back in the Full episode tab. Skipped Reels can still be made below.
            </p>
          )}

          {counts && (counts.tangents > 0 || counts.reels > 0) && (
            <div className="pj-filters" role="group" aria-label="Jump to">
              {counts.tangents > 0 && (
                <button className="pj-chip" onClick={() => jump('tangent')}>Off-topic {counts.tangents}</button>
              )}
              {counts.reels > 0 && <button className="pj-chip" onClick={() => jump('reel')}>Reels {counts.reels}</button>}
            </div>
          )}

          {!blocks && !err && <p className="muted">Loading the transcript…</p>}
          {blocks && (
            <div className="sr-doc">
              {blocks.map((b) => (
                <BlockView
                  key={b.key}
                  block={b}
                  names={names}
                  readOnly={approved}
                  onDecide={onDecide}
                  onMake={makeOne}
                  rendering={b.type === 'reel' && rendering.has(b.reel.id)}
                />
              ))}
            </div>
          )}
        </>
      )}

      {script && info?.status === 'proposed' && !writing && (
        <div className="sr-bar">
          <div className="sr-fb">
            <textarea
              className={`sr-input${focused ? ' is-open' : ''}`}
              rows={focused ? 3 : 1}
              value={feedback}
              placeholder="Tell the AI what to change…"
              aria-label="Feedback for the AI"
              maxLength={2000}
              onChange={(e) => setFeedback(e.target.value)}
              onFocus={() => setFocused(true)}
              onBlur={() => !feedback && setFocused(false)}
            />
            <button className="btn sr-revise" onClick={revise} disabled={!feedback.trim() || revising}>
              {revising ? 'Sending…' : 'Revise'}
            </button>
          </div>
          <button className="btn btn-primary btn-block sr-approve" onClick={() => setConfirm(true)}>
            {approveText(counts?.picked ?? 0, fullOn)}
          </button>
        </div>
      )}

      {confirm && counts && (
        <div className="sheet-wrap" role="dialog" aria-modal="true" aria-labelledby="sr-ok-h">
          <div className="sheet-backdrop" onClick={() => !approving && setConfirm(false)} />
          <div className="sheet">
            <h2 id="sr-ok-h">Make these now?</h2>
            <p className="muted">
              {counts.picked} {counts.picked === 1 ? 'Reel' : 'Reels'}
              {counts.cut > 0 ? `, with ${counts.cut} off-topic ${counts.cut === 1 ? 'stretch' : 'stretches'} cut from the full episode` : ''}.
            </p>
            <div className="us-card sr-also">
              <span className="us-card-text" id="sr-also-l">
                <strong>Also make the full episode</strong>
                <span className="small muted">
                  {hasFull ? 'Already on for this episode.' : 'Fillers, pauses and off-topic stretches cut.'}
                </span>
              </span>
              {hasFull ? (
                <span className="us-fixed">Included</span>
              ) : (
                <button type="button" role="switch" aria-checked={also} aria-labelledby="sr-also-l" className="us-switch" onClick={() => setAlsoFull(!also)} />
              )}
            </div>
            <div className="btn-row">
              <button className="btn" onClick={() => setConfirm(false)} disabled={approving}>Back</button>
              <button className="btn btn-primary" onClick={approve} disabled={approving}>
                {approving ? 'Starting…' : approveText(counts.picked, fullOn)}
              </button>
            </div>
          </div>
        </div>
      )}

      {toast && <div className="sr-toast" role="alert">{toast}</div>}
    </div>
  );
}

const ParaView = memo(function ParaView({ para, names, struck = false }: { para: Para; names: Namer; struck?: boolean }) {
  return (
    <p className="sr-p">
      <span className="tx-spk">
        {names(para.speaker) || 'Speaker'} <span className="sr-time">{mmss(para.start)}</span>
      </span>
      <span className={struck ? 'sr-struck' : undefined}>{para.text}</span>
    </p>
  );
});

const BlockView = memo(function BlockView({
  block, names, readOnly, onDecide, onMake, rendering,
}: {
  block: Block;
  names: Namer;
  readOnly: boolean;
  onDecide: (id: string, d: ScriptDecision) => void;
  onMake: (id: string) => void;
  rendering: boolean;
}) {
  if (block.type === 'text') return <PlainStretch paras={block.paras} names={names} />;
  if (block.type === 'tangent') return <TangentView t={block.tangent} paras={block.paras} names={names} readOnly={readOnly} onDecide={onDecide} />;
  return <ReelView r={block.reel} paras={block.paras} names={names} readOnly={readOnly} onDecide={onDecide} onMake={onMake} rendering={rendering} />;
});

function PlainStretch({ paras, names }: { paras: Para[]; names: Namer }) {
  const c = useMemo(() => collapseStretch(paras), [paras]);
  const [open, setOpen] = useState(false);
  return (
    <div className="sr-text">
      {c.head.map((p) => <ParaView key={p.i} para={p} names={names} />)}
      {c.hidden.length > 0 &&
        (open ? (
          c.hidden.map((p) => <ParaView key={p.i} para={p} names={names} />)
        ) : (
          <button className="sr-more" onClick={() => setOpen(true)}>{expanderText(c.hidden)}</button>
        ))}
      {c.tail.map((p) => <ParaView key={p.i} para={p} names={names} />)}
    </div>
  );
}

function Seg({ label, value, a, b, onPick, disabled }: {
  label: string;
  value: string;
  a: [string, string];
  b: [string, string];
  onPick: (v: string) => void;
  disabled?: boolean;
}) {
  return (
    <div className="seg sr-seg" role="radiogroup" aria-label={label}>
      {[a, b].map(([v, text]) => (
        <button key={v} type="button" role="radio" aria-checked={value === v} className="seg-btn" disabled={disabled} onClick={() => onPick(v)}>
          {text}
        </button>
      ))}
    </div>
  );
}

const TangentView = memo(function TangentView({ t, paras, names, readOnly, onDecide }: {
  t: Tangent;
  paras: Para[];
  names: Namer;
  readOnly: boolean;
  onDecide: (id: string, d: ScriptDecision) => void;
}) {
  const [open, setOpen] = useState(false);
  return (
    <section id={`sr-${t.id}`} className={`sr-tan is-${t.decision}`} aria-label={`Off-topic: ${t.topic}`}>
      <div className="sr-tan-head">
        <span className="sr-tan-text">
          <strong>{tangentKind(t)} · {mmss(t.end - t.start)}{t.topic ? ` · ${t.topic}` : ''}</strong>
          {t.reason && <span className="small muted">{t.reason}</span>}
        </span>
        {readOnly ? (
          <span className="sr-badge">{t.decision === 'cut' ? 'Cut' : 'Kept'}</span>
        ) : (
          <Seg label="Off-topic stretch" value={t.decision} a={['cut', 'Cut']} b={['keep', 'Keep']} onPick={(v) => onDecide(t.id, v as ScriptDecision)} />
        )}
      </div>
      {paras.length > 0 && (
        <button className="sr-link" aria-expanded={open} onClick={() => setOpen(!open)}>{open ? 'Hide text' : 'Show text'}</button>
      )}
      {open && paras.map((p) => <ParaView key={p.i} para={p} names={names} struck={t.decision === 'cut'} />)}
    </section>
  );
});

const ReelView = memo(function ReelView({ r, paras, names, readOnly, onDecide, onMake, rendering }: {
  r: Reel;
  paras: Para[];
  names: Namer;
  readOnly: boolean;
  onDecide: (id: string, d: ScriptDecision) => void;
  onMake: (id: string) => void;
  rendering: boolean;
}) {
  return (
    <section id={`sr-${r.id}`} className={`sr-reel is-${r.decision}`} aria-label={`Reel: ${r.title}`}>
      <div className="sr-reel-head">
        <span className="sr-tan-text">
          <strong>Reel{r.score !== null ? ` · ${r.score}` : ''} · {r.title}</strong>
          {r.hook && <span className="small">“{r.hook}”</span>}
          <span className="small muted">{mmss(r.end - r.start)} long</span>
        </span>
        {!readOnly && (
          <Seg label="Reel" value={r.decision} a={['make', 'Make']} b={['skip', 'Skip']} onPick={(v) => onDecide(r.id, v as ScriptDecision)} />
        )}
        {readOnly && r.decision === 'make' && <span className="sr-badge">Made</span>}
        {readOnly && r.decision === 'skip' && (
          rendering ? (
            <span className="sr-badge"><span className="spinner" aria-hidden="true" /> Rendering…</span>
          ) : (
            <button className="btn small-btn" onClick={() => onMake(r.id)}>Make this Reel</button>
          )
        )}
      </div>
      {paras.map((p) => <ParaView key={p.i} para={p} names={names} />)}
    </section>
  );
});
