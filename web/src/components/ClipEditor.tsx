import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import '../styles/editor.css';
import { SOURCE_GONE_SHORT } from '../sourceMissing';
import {
  addGlossaryEntry, clipVideoUrl, getEpisode, getSetup, getTranscript, patchClip, renderClip,
  type Clip, type ColdOpen, type Episode, type Layout, type Word,
} from '../api';
import {
  addSkipForSentence, buildPatch, clipWords, coldOpenQuote, contextWords, edgeQuote, endAt, isRenderDirty, keptLength,
  nudgeEnd, nudgeStart, removeSkip, renderFields, skipIndexOf, startAt,
  type ClipWord, type Range, type SkipResult, type TrimResult,
} from '../editor';
import { hostNameFor } from '../hosts';
import { glossaryOffer, overridesForEntry, type GlossaryEntry } from '../memory';
import { upsertShow, useShow } from '../shows';
import PostedControl from './PostedControl';
import '../styles/memory.css';
import { LAYOUT_NAMES, mmssd } from '../format';
import ReelsOverlay, { ReelsToggle, useReelsOverlay } from './ReelsOverlay';

const LAYOUTS: Layout[] = ['active_speaker', 'split', 'wide'];
const LAYOUT_SHORT: Record<Layout, string> = { active_speaker: 'Active', split: 'Split', wide: 'Wide' };
const rendering = (c: Clip) => c.render_status === 'queued' || c.render_status === 'rendering';
const errMsg = (e: unknown) => (e instanceof Error ? e.message : String(e));

export default function ClipEditor({ episodeId, clipId }: { episodeId: string; clipId: string }) {
  const [episode, setEpisode] = useState<Episode | null>(null);
  const [clip, setClip] = useState<Clip | null>(null);
  const [words, setWords] = useState<Word[] | null>(null);
  const [loaded, setLoaded] = useState(false);
  const [err, setErr] = useState<string | null>(null);

  // draft of the fields that need a re-render
  const [start, setStart] = useState(0);
  const [end, setEnd] = useState(0);
  const [layout, setLayout] = useState<Layout>('active_speaker');
  const [hook, setHook] = useState('');
  const [overrides, setOverrides] = useState<Record<string, string>>({});
  const [skip, setSkip] = useState<Range[]>([]);
  const [coldOpen, setColdOpen] = useState<ColdOpen | null>(null);
  const [caption, setCaption] = useState('');
  const [captionState, setCaptionState] = useState<'idle' | 'saving' | 'saved'>('idle');
  const [sheet, setSheet] = useState<ClipWord | null>(null);
  const show = useShow(episode?.show_id);
  const [igView, setIgView] = useReelsOverlay();
  const [who, setWho] = useState<{ voices?: Record<string, string>; swap: number }>({ swap: 0 });
  const [busy, setBusy] = useState(false);
  const [offer, setOffer] = useState<(GlossaryEntry & { state: 'ask' | 'saving' | 'done'; msg?: string }) | null>(null);
  const [videoKey, setVideoKey] = useState(0);
  const savedCaption = useRef('');
  const wasRendering = useRef(false);

  const adopt = useCallback((c: Clip) => {
    setClip(c);
    setStart(c.start_s);
    setEnd(c.end_s);
    setLayout(c.layout);
    setHook(c.hook ?? '');
    setOverrides(c.subtitle_overrides ?? {});
    setSkip(c.skip ?? []);
    setColdOpen(c.cold_open ?? null);
  }, []);

  // initial load
  useEffect(() => {
    let alive = true;
    (async () => {
      try {
        const [d, t, su] = await Promise.all([
          getEpisode(episodeId),
          getTranscript(episodeId).catch(() => null),
          getSetup(episodeId).catch(() => null),
        ]);
        if (!alive) return;
        if (su) setWho({ voices: su.setup?.voices, swap: su.swap_speakers });
        const c = d.clips.find((x) => x.id === clipId);
        if (!c) throw new Error('Clip not found');
        setEpisode(d.episode);
        adopt(c);
        setCaption(c.caption ?? '');
        savedCaption.current = c.caption ?? '';
        setWords(t?.words ?? null);
      } catch (e) {
        if (alive) setErr(errMsg(e));
      } finally {
        if (alive) setLoaded(true);
      }
    })();
    return () => { alive = false; };
  }, [episodeId, clipId, adopt]);

  // poll while re-rendering
  const isRendering = clip ? rendering(clip) : false;
  useEffect(() => {
    if (!isRendering) return;
    const t = window.setInterval(async () => {
      try {
        const d = await getEpisode(episodeId);
        const c = d.clips.find((x) => x.id === clipId);
        if (c) setClip((prev) => (prev && prev.render_status === c.render_status && prev.version === c.version ? prev : c));
      } catch { /* try again next tick */ }
    }, 5_000);
    return () => window.clearInterval(t);
  }, [isRendering, episodeId, clipId]);

  // when a render finishes: adopt the server's fields and reload the video
  useEffect(() => {
    if (!clip) return;
    if (wasRendering.current && !rendering(clip)) {
      setVideoKey((k) => k + 1);
      if (clip.render_status === null) adopt(clip);
    }
    wasRendering.current = rendering(clip);
  }, [clip, adopt]);

  // the offer lives until the next edit (or a choice)
  useEffect(() => { setOffer((o) => (o?.state === 'ask' ? null : o)); }, [start, end, layout, hook, skip, coldOpen]);
  useEffect(() => {
    if (offer?.state !== 'done') return;
    const t = window.setTimeout(() => setOffer(null), 3500);
    return () => window.clearTimeout(t);
  }, [offer?.state]);

  const original = useMemo(() => (clip ? renderFields(clip) : null), [clip]);
  const draft = useMemo(
    () => ({ start_s: start, end_s: end, layout, hook, subtitle_overrides: overrides, skip, cold_open: coldOpen }),
    [start, end, layout, hook, overrides, skip, coldOpen],
  );
  const dirty = !!original && isRenderDirty(original, draft);
  const locked = isRendering || busy;
  const audio = episode?.source_kind === 'audio';
  // audio clips render on the phone, so only server renders need the original
  const noSource = !!episode?.source_missing && !audio;

  const cws = useMemo(() => (words ? clipWords(words, start, end, overrides) : []), [words, start, end, overrides]);
  const ctx = useMemo(() => (words ? contextWords(words, start, end, 15) : { before: [], after: [] }), [words, start, end]);
  const firstQ = edgeQuote(cws, 'first');
  const lastQ = edgeQuote(cws, 'last');

  const nStartBack = words ? nudgeStart(words, start, end, -1) : null;
  const nStartFwd = words ? nudgeStart(words, start, end, 1) : null;
  const nEndBack = words ? nudgeEnd(words, start, end, -1) : null;
  const nEndFwd = words ? nudgeEnd(words, start, end, 1) : null;

  const leave = (e: React.MouseEvent) => {
    if (dirty && !window.confirm('Discard changes?')) e.preventDefault();
  };

  useEffect(() => {
    if (!dirty) return;
    const h = (e: BeforeUnloadEvent) => { e.preventDefault(); };
    window.addEventListener('beforeunload', h);
    return () => window.removeEventListener('beforeunload', h);
  }, [dirty]);

  const saveCaption = async () => {
    if (!clip || caption === savedCaption.current) return;
    setCaptionState('saving');
    try {
      await patchClip(clip.id, { caption });
      savedCaption.current = caption;
      setClip((c) => (c ? { ...c, caption } : c));
      setCaptionState('saved');
      setErr(null);
    } catch (e) {
      setCaptionState('idle');
      setErr(errMsg(e));
    }
  };

  const rerender = async () => {
    if (!clip) return;
    setBusy(true);
    setErr(null);
    try {
      if (dirty && original) await patchClip(clip.id, buildPatch(original, draft));
      if (audio) {
        setClip({ ...clip, ...draft });
      } else {
        await renderClip(clip.id);
        setClip({ ...clip, ...draft, render_status: 'queued', render_error: null });
      }
    } catch (e) {
      setErr(errMsg(e));
    } finally {
      setBusy(false);
    }
  };

  const retry = async () => {
    if (!clip) return;
    setBusy(true);
    setErr(null);
    try {
      await renderClip(clip.id);
      setClip({ ...clip, render_status: 'queued', render_error: null });
    } catch (e) {
      setErr(errMsg(e));
    } finally {
      setBusy(false);
    }
  };

  const setOverride = (i: number, text: string | null) => {
    setOverrides((o) => {
      const n = { ...o };
      if (text === null) delete n[String(i)];
      else n[String(i)] = text;
      return n;
    });
  };

  const always = async () => {
    if (!offer || !words || !episode?.show_id) return;
    const entry = { heard: offer.heard, written: offer.written };
    setOffer({ ...entry, state: 'saving' });
    try {
      upsertShow(await addGlossaryEntry(episode.show_id, entry.heard, entry.written));
    } catch (e) {
      setErr(errMsg(e));
      setOffer(null);
      return;
    }
    const first = words.findIndex((w) => (w[0] + w[1]) / 2 >= start);
    let last = -1;
    words.forEach((w, j) => { if ((w[0] + w[1]) / 2 <= end) last = j; });
    const r = overridesForEntry(words, [Math.max(first, 0), last], overrides, entry);
    if (r.fixed) setOverrides(r.overrides);
    setOffer({
      ...entry, state: 'done',
      msg: r.fixed ? `Saved. Fixed ${r.fixed} more in this clip.` : 'Saved. Every new transcript will use it.',
    });
  };

  if (!loaded) return <><a className="back" href={`#/e/${episodeId}`}>← Back to clips</a><p className="muted">Loading…</p></>;
  if (!clip || !episode) {
    return (
      <>
        <a className="back" href={`#/e/${episodeId}`}>← Back to clips</a>
        <div className="card notice" role="alert"><p>{err || 'Clip not found'}</p></div>
      </>
    );
  }

  const len = keptLength(start, end, skip, coldOpen);
  const skipOf = (w: ClipWord) => (w.context || !words?.[w.i] ? -1 : skipIndexOf(words[w.i], skip));
  const skipTry = (w: ClipWord) => (w.context || !words ? null : addSkipForSentence(words, start, end, skip, w.i));
  const allWords = [...ctx.before, ...cws, ...ctx.after];
  const trimFor = (w: ClipWord): { start: TrimResult | null; end: TrimResult | null } => {
    const raw = words?.[w.i];
    if (!raw) return { start: null, end: null };
    return {
      start: w.context === 'after' || raw[0] >= end ? null : startAt(raw, end),
      end: w.context === 'before' || raw[1] <= start ? null : endAt(raw, start),
    };
  };
  const failed = clip.render_status === 'failed';
  const nudge = (label: string, target: number | null, apply: (n: number) => void, text: string) => (
    <button
      type="button"
      className="btn nudge"
      aria-label={label}
      disabled={locked || target === null}
      onClick={() => target !== null && apply(target)}
    >
      {text}
    </button>
  );

  return (
    <div className="editor">
      <a className="back" href={`#/e/${episodeId}`} onClick={leave}>← Back to clips</a>

      {audio && <p className="small muted">Rendered on iPhone. Changes here are saved for the app.</p>}
      {!audio && <div className="video-box ed-video">
        <video
          key={`${clip.id}-${clip.version}-${videoKey}`}
          controls
          playsInline
          preload="metadata"
          src={clipVideoUrl(clip.id, clip.version)}
          aria-label={clip.title || 'Clip video'}
        />
        {igView && <ReelsOverlay />}
        {isRendering && (
          <div className="video-overlay" role="status">
            <span className="spinner" aria-hidden="true" />
            <p>Re-rendering… (about a minute)</p>
          </div>
        )}
      </div>}
      {!audio && <ReelsToggle on={igView} onChange={setIgView} />}

      {failed && (
        <div className="card error-card ed-fail" role="alert">
          <p>Re-render failed: {clip.render_error || 'unknown error'}</p>
          <button className="btn" onClick={retry} disabled={busy || noSource}>Try again</button>
        </div>
      )}
      {err && <div className="card notice" role="alert"><p>{err}</p></div>}

      <h1 className="ed-title">{clip.title || clip.key}</h1>
      <PostedControl clip={clip} onChange={(c) => setClip((p) => (p ? { ...p, posted_at: c.posted_at ?? null } : p))} />

      <fieldset className="ed-fields" disabled={locked}>
        <section className="ed-block" aria-label="Start">
          <div className="ed-trim">
            <span className="ed-label">Start</span>
            <span className="ed-time">{mmssd(start)}</span>
            {words && (
              <>
                {nudge('Start 0.5 seconds earlier', nStartBack, setStart, '−0.5')}
                {nudge('Start 0.5 seconds later', nStartFwd, setStart, '+0.5')}
              </>
            )}
          </div>
          {firstQ && <p className="ed-quote muted small">{firstQ}</p>}
        </section>
        <section className="ed-block" aria-label="End">
          <div className="ed-trim">
            <span className="ed-label">End</span>
            <span className="ed-time">{mmssd(end)}</span>
            {words && (
              <>
                {nudge('End 0.5 seconds earlier', nEndBack, setEnd, '−0.5')}
                {nudge('End 0.5 seconds later', nEndFwd, setEnd, '+0.5')}
              </>
            )}
          </div>
          {lastQ && <p className="ed-quote muted small">{lastQ}</p>}
        </section>
        <p className="ed-length muted">Length <strong>{len.toFixed(1)} s</strong></p>

        <div className="ed-block">
          <span className="ed-label" id="lay-l">Layout</span>
          <div className="seg" role="radiogroup" aria-labelledby="lay-l">
            {LAYOUTS.map((l) => (
              <button
                key={l}
                type="button"
                role="radio"
                aria-checked={layout === l}
                aria-label={LAYOUT_NAMES[l]}
                className="seg-btn"
                onClick={() => setLayout(l)}
              >
                {LAYOUT_SHORT[l]}
              </button>
            ))}
          </div>
        </div>

        <div className="ed-block">
          <label className="ed-label" htmlFor="ed-hook">On-screen title</label>
          <input
            id="ed-hook"
            className="field"
            type="text"
            maxLength={120}
            value={hook}
            onChange={(e) => setHook(e.target.value)}
          />
        </div>

        <div className="ed-block">
          {coldOpen && words && (
            <div className="cold-card">
              <div className="cold-text">
                <span className="cold-label">Opens with</span>
                <span className="cold-quote">“{coldOpenQuote(words, coldOpen)}”</span>
              </div>
              <button type="button" className="btn" onClick={() => setColdOpen(null)}>Remove</button>
            </div>
          )}
          <span className="ed-label" id="sub-l">Subtitles</span>
          {words === null ? (
            <p className="muted">Not available for this video</p>
          ) : cws.length === 0 ? (
            <p className="muted">No words in this range</p>
          ) : (
            <p className="words" aria-labelledby="sub-l">
              {ctx.before.length > 0 && <span className="ctx-label">…before the clip</span>}
              {allWords.map((w, k) => (
                <span key={w.i} className="word-wrap">
                  {w === cws[0] && ctx.before.length > 0 && <span className="ctx-label ctx-rule">Clip starts</span>}
                  {w === ctx.after[0] && <span className="ctx-label ctx-rule">Clip ends · after the clip…</span>}
                  {(k === 0 || allWords[k - 1].speaker !== w.speaker) && w.speaker && (
                    <span className="spk" aria-hidden="true">{hostNameFor(w.speaker, who.voices, who.swap, show)}</span>
                  )}
                  <button
                    type="button"
                    className={`word${skipOf(w) >= 0 ? ' is-skipped' : ''}${skipOf(w) >= 0 && skipOf(allWords[k + 1] ?? w) !== skipOf(w) ? ' skip-end' : ''}${skipOf(w) >= 0 && skipOf(allWords[k - 1] ?? w) !== skipOf(w) ? ' skip-start' : ''}${w.edited ? ' is-edited' : ''}${w.hidden ? ' is-hidden' : ''}${w.context ? ' is-context' : ''}`}
                    data-word={w.i}
                    aria-label={
                      w.context ? `${w.text}, ${w.context === 'before' ? 'before' : 'after'} the clip`
                        : skipOf(w) >= 0 ? `${w.text}, skipped` : w.hidden ? `${w.original}, hidden` : w.edited ? `${w.text}, edited from ${w.original}` : undefined
                    }
                    onClick={() => setSheet(w)}
                  >
                    {w.text}
                  </button>{' '}
                </span>
              ))}
            </p>
          )}
        </div>
      </fieldset>

      {offer && (
        <div className={`mem-bar${offer.state === 'done' ? ' is-done' : ''}`} role="status">
          {offer.state === 'done' ? (
            <span className="mem-bar-text">{offer.msg}</span>
          ) : (
            <>
              <span className="mem-bar-text">Always write “{offer.heard}” as <strong>“{offer.written}”</strong>?</span>
              <span className="mem-bar-actions">
                <button type="button" className="mem-btn" disabled={offer.state === 'saving'} onClick={() => setOffer(null)}>Just this once</button>
                <button type="button" className="mem-btn is-main" disabled={offer.state === 'saving'} onClick={always}>{offer.state === 'saving' ? 'Saving…' : 'Always'}</button>
              </span>
            </>
          )}
        </div>
      )}

      <div className="ed-block">
        <label className="ed-label" htmlFor="ed-cap">Instagram caption</label>
        <textarea
          id="ed-cap"
          className="field"
          rows={5}
          maxLength={2200}
          value={caption}
          onChange={(e) => { setCaption(e.target.value); setCaptionState('idle'); }}
          onBlur={saveCaption}
        />
        <p className="small muted ed-saved" role="status">
          {captionState === 'saving' ? 'Saving…' : captionState === 'saved' ? 'Saved ✓' : ' '}
        </p>
      </div>

      <button className="btn btn-primary btn-big ed-render" disabled={!dirty || locked || noSource} onClick={rerender}>
        {busy ? (audio ? 'Saving…' : 'Starting…') : isRendering ? 'Re-rendering…' : audio ? 'Save changes' : 'Save and re-render'}
      </button>
      {noSource && <p className="small muted ed-hint">{SOURCE_GONE_SHORT} Caption text changes are still saved.</p>}
      {!noSource && !dirty && !isRendering && <p className="small muted ed-hint">Change the trim, layout, title or subtitles to {audio ? 'save' : 're-render'}.</p>}

      {sheet && (
        <WordSheet
          word={sheet}
          trim={trimFor(sheet)}
          skipped={skipOf(sheet) >= 0}
          skipTry={skipTry(sheet)}
          onSkip={(r) => { setSkip(r); setSheet(null); }}
          onBringBack={() => { setSkip((s) => removeSkip(s, skipOf(sheet))); setSheet(null); }}
          onStart={(v) => { setStart(v); setSheet(null); }}
          onEnd={(v) => { setEnd(v); setSheet(null); }}
          onClose={() => setSheet(null)}
          onSave={(text) => {
            setOverride(sheet.i, text === sheet.original ? null : text);
            const o = episode.show_id ? glossaryOffer([sheet.original], text) : null;
            const known = o && Object.entries(show.glossary ?? {}).some(([k, v]) => k.toLowerCase() === o.heard.toLowerCase() && v === o.written);
            setOffer(o && !known ? { ...o, state: 'ask' } : null);
            setSheet(null);
          }}
          onHide={() => { setOverride(sheet.i, ''); setOffer(null); setSheet(null); }}
          onUndo={() => { setOverride(sheet.i, null); setOffer(null); setSheet(null); }}
        />
      )}
    </div>
  );
}

function WordSheet({
  word, trim, skipped, skipTry, onSkip, onBringBack, onStart, onEnd, onClose, onSave, onHide, onUndo,
}: {
  word: ClipWord;
  trim: { start: TrimResult | null; end: TrimResult | null };
  skipped: boolean;
  skipTry: SkipResult | null;
  onSkip: (r: Range[]) => void;
  onBringBack: () => void;
  onStart: (v: number) => void;
  onEnd: (v: number) => void;
  onClose: () => void;
  onSave: (t: string) => void;
  onHide: () => void;
  onUndo: () => void;
}) {
  const [text, setText] = useState(word.hidden ? word.original : word.text);
  const isCtx = !!word.context;
  const ref = useRef<HTMLDivElement>(null);
  const input = useRef<HTMLInputElement>(null);
  const opener = useRef<Element | null>(document.activeElement);

  useEffect(() => {
    if (input.current) {
      input.current.focus();
      input.current.select();
    } else {
      ref.current?.querySelector<HTMLElement>('button:not(:disabled)')?.focus();
    }
    const back = opener.current as HTMLElement | null;
    return () => {
      // the word button may have been re-rendered: find it again
      const el = document.querySelector<HTMLElement>(`[data-word="${word.i}"]`) ?? back;
      el?.focus();
    };
  }, [word.i]);

  const onKey = (e: React.KeyboardEvent) => {
    if (e.key === 'Escape') {
      e.stopPropagation();
      onClose();
      return;
    }
    if (e.key !== 'Tab' || !ref.current) return;
    const f = Array.from(ref.current.querySelectorAll<HTMLElement>('input, button:not(:disabled)'));
    const first = f[0], last = f[f.length - 1];
    if (e.shiftKey && document.activeElement === first) { e.preventDefault(); last.focus(); }
    else if (!e.shiftKey && document.activeElement === last) { e.preventDefault(); first.focus(); }
  };

  const submit = (e: React.FormEvent) => {
    e.preventDefault();
    const t = text.trim();
    if (t === '') onHide();
    else onSave(t);
  };

  return (
    <div className="sheet-wrap" onKeyDown={onKey}>
      <div className="sheet-backdrop" onClick={onClose} />
      <div className="sheet" role="dialog" aria-modal="true" aria-labelledby="sheet-t" ref={ref}>
        <h2 id="sheet-t">{isCtx ? 'Trim here' : 'Edit word'}</h2>
        <p className="small muted">{isCtx ? `“${word.original}” is ${word.context === 'before' ? 'before' : 'after'} the clip` : `Heard: “${word.original}”`}</p>
        {(trim.start || trim.end) && (
          <div className="trim-actions">
            {trim.start && (
              <button type="button" className="btn trim-btn" disabled={!trim.start.ok} onClick={() => trim.start!.ok && onStart(trim.start!.value)}>
                Start here
              </button>
            )}
            {trim.end && (
              <button type="button" className="btn trim-btn" disabled={!trim.end.ok} onClick={() => trim.end!.ok && onEnd(trim.end!.value)}>
                End here
              </button>
            )}
          </div>
        )}
        {[trim.start, trim.end].map((t, n) => t && !t.ok && (
          <p key={n} className="small muted trim-why">{n === 0 ? 'Start here: ' : 'End here: '}{t.reason}</p>
        ))}
        {skipped && (
          <div className="btn-row">
            <button type="button" className="btn btn-primary" onClick={onBringBack}>Bring back</button>
            <button type="button" className="btn" onClick={onClose}>Cancel</button>
          </div>
        )}
        {!skipped && !isCtx && skipTry && (
          <>
            <div className="btn-row">
              <button type="button" className="btn" disabled={!skipTry.ok} onClick={() => skipTry.ok && onSkip(skipTry.skip)}>
                Skip this sentence
              </button>
            </div>
            {!skipTry.ok && <p className="small muted trim-why">Skip this sentence: {skipTry.reason}</p>}
          </>
        )}
        {skipped ? null : isCtx ? (
          <div className="btn-row">
            <button type="button" className="btn" onClick={onClose}>Cancel</button>
          </div>
        ) : (
        <form onSubmit={submit}>
          <label className="sr-only" htmlFor="sheet-in">Subtitle text</label>
          <input
            id="sheet-in"
            ref={input}
            className="field"
            type="text"
            maxLength={60}
            autoComplete="off"
            autoCapitalize="off"
            value={text}
            onChange={(e) => setText(e.target.value)}
          />
          <div className="btn-row">
            <button type="submit" className="btn btn-primary">Save</button>
            {!word.hidden && <button type="button" className="btn" onClick={onHide}>Hide word</button>}
          </div>
          <div className="btn-row">
            {(word.edited || word.hidden) && <button type="button" className="btn" onClick={onUndo}>Undo edit</button>}
            <button type="button" className="btn" onClick={onClose}>Cancel</button>
          </div>
        </form>
        )}
      </div>
    </div>
  );
}
