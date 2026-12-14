import { useEffect, useMemo, useRef, useState } from 'react';
import '../styles/show.css';
import { createShow, deleteShow, patchShow, setDefaultShow, type Layout, type ShowDraft } from '../api';
import {
  addBannedWord, addCategory, addHashtag, addHost, assignSeat, contrastText, COLOR_PRESETS, COUNT_RANGE, draftOf, END_TEXT_MAX, LAYOUT_CHOICES,
  lengthSummary, MAX_HOSTS, MAX_LEN_LIMIT, MIN_LEN_RANGE, NAME_MAX, removeCategory, removeHost, sameDraft, SEAT_CHOICES, TEXT_MAX,
  toPayload, validateShow,
} from '../showModel';
import { removeShowFromStore, setDefaultInStore, upsertShow, useShows } from '../shows';
import { ChipEditor, ColorField, Field, Section, Segmented, Stepper, Switch } from './show/controls';
import { GlossaryEditor, TitleExamples } from './show/memoryFields';
import PhonePreview from './show/PhonePreview';

const errMsg = (e: unknown) => (e instanceof Error ? e.message : String(e));

type Drafts = Record<string, ShowDraft>;

export default function ShowSettings() {
  const { shows, defaultId, loaded } = useShows();
  const [picked, setPicked] = useState<string | null>(null);
  const [drafts, setDrafts] = useState<Drafts>({});
  const [saving, setSaving] = useState(false);
  const [saved, setSaved] = useState<string | null>(null);
  const [saveErr, setSaveErr] = useState<string | null>(null);
  const [creating, setCreating] = useState(false);
  const [newName, setNewName] = useState('');
  const [createErr, setCreateErr] = useState<string | null>(null);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const [deleteErr, setDeleteErr] = useState<string | null>(null);
  const [working, setWorking] = useState(false);
  const savedTimer = useRef<number | undefined>(undefined);
  useEffect(() => () => window.clearTimeout(savedTimer.current), []);

  const id = shows.find((s) => s.id === picked)?.id ?? defaultId ?? shows[0]?.id ?? null;
  const show = shows.find((s) => s.id === id) ?? null;
  const base = useMemo(() => (show ? draftOf(show) : null), [show]);
  const draft = (id && drafts[id]) || base;
  const dirty = !!draft && !!base && !sameDraft(draft, base);
  const errors = useMemo(() => (draft ? validateShow(draft) : {}), [draft]);
  const invalid = Object.keys(errors).length > 0;

  const edit = (fn: (d: ShowDraft) => ShowDraft) => {
    if (!id || !draft) return;
    setDrafts((all) => ({ ...all, [id]: fn(draft) }));
    setSaved(null);
    setSaveErr(null);
  };
  const setBrand = <K extends keyof ShowDraft['brand']>(k: K, v: ShowDraft['brand'][K]) =>
    edit((d) => ({ ...d, brand: { ...d.brand, [k]: v } }));
  const setAi = <K extends keyof ShowDraft['ai']>(k: K, v: ShowDraft['ai'][K]) =>
    edit((d) => ({ ...d, ai: { ...d.ai, [k]: v } }));
  const setClips = <K extends keyof ShowDraft['clips']>(k: K, v: ShowDraft['clips'][K]) =>
    edit((d) => ({ ...d, clips: { ...d.clips, [k]: v } }));

  const pick = (next: string) => {
    setPicked(next);
    setConfirmDelete(false);
    setDeleteErr(null);
    setSaved(null);
    setSaveErr(null);
  };

  const save = async () => {
    if (!id || !draft || invalid || saving) return;
    setSaving(true);
    setSaveErr(null);
    try {
      const next = await patchShow(id, toPayload(draft));
      upsertShow(next);
      setDrafts((all) => {
        const { [id]: _gone, ...rest } = all;
        return rest;
      });
      setSaved('Saved');
      window.clearTimeout(savedTimer.current);
      savedTimer.current = window.setTimeout(() => setSaved(null), 2500);
    } catch (e) {
      setSaveErr(errMsg(e));
    } finally {
      setSaving(false);
    }
  };

  const discard = () => {
    if (!id) return;
    setDrafts(({ [id]: _gone, ...rest }) => rest);
    setSaveErr(null);
  };

  const create = async (e: React.FormEvent) => {
    e.preventDefault();
    const name = newName.trim();
    if (!name) return setCreateErr('Give the show a name.');
    if (name.length > NAME_MAX) return setCreateErr(`Keep the name to ${NAME_MAX} characters.`);
    setWorking(true);
    setCreateErr(null);
    try {
      const s = await createShow({ name });
      upsertShow(s);
      pick(s.id);
      setCreating(false);
      setNewName('');
    } catch (x) {
      setCreateErr(errMsg(x));
    } finally {
      setWorking(false);
    }
  };

  const makeDefault = async () => {
    if (!id) return;
    setWorking(true);
    try {
      await setDefaultShow(id);
      setDefaultInStore(id);
    } catch (x) {
      setSaveErr(errMsg(x));
    } finally {
      setWorking(false);
    }
  };

  const remove = async () => {
    if (!id) return;
    setWorking(true);
    setDeleteErr(null);
    try {
      await deleteShow(id);
      removeShowFromStore(id);
      setDrafts(({ [id]: _gone, ...rest }) => rest);
      setPicked(null);
      setConfirmDelete(false);
    } catch (x) {
      setDeleteErr(errMsg(x));
    } finally {
      setWorking(false);
    }
  };

  const isDefault = id === defaultId;
  const dirtyIds = new Set(Object.keys(drafts).filter((k) => {
    const s = shows.find((x) => x.id === k);
    return s && !sameDraft(drafts[k], draftOf(s));
  }));

  return (
    <div className="sh">
      <a className="back" href="#/">‹ Library</a>

      <nav className="sh-switch-bar" aria-label="Shows">
        {shows.map((s) => (
          <button key={s.id} type="button" className="sh-pill" aria-pressed={s.id === id} onClick={() => pick(s.id)}>
            {(drafts[s.id]?.name ?? s.name) || 'Untitled'}
            {dirtyIds.has(s.id) && <i className="sh-dirty-dot" aria-label="Unsaved changes" />}
          </button>
        ))}
        <button type="button" className="sh-pill sh-pill-new" onClick={() => { setCreating((v) => !v); setCreateErr(null); }} aria-expanded={creating}>
          + New show
        </button>
      </nav>

      {creating && (
        <form className="sh-card sh-new" onSubmit={create}>
          <Field label="Name your new show" error={createErr ?? undefined} htmlFor="sh-new-name">
            <input id="sh-new-name" className="sh-input" value={newName} maxLength={NAME_MAX + 10} autoFocus placeholder="e.g. The Weekly Take" autoComplete="off" enterKeyHint="done" onChange={(e) => setNewName(e.target.value)} />
          </Field>
          <div className="sh-row-actions">
            <button type="button" className="btn" onClick={() => { setCreating(false); setCreateErr(null); }}>Cancel</button>
            <button type="submit" className="btn btn-primary" disabled={working}>{working ? 'Creating…' : 'Create show'}</button>
          </div>
        </form>
      )}

      {!draft || !show ? (
        <p className="muted sh-loading" role="status">{loaded ? 'No shows yet.' : 'Loading your show…'}</p>
      ) : (
        <>
          <header className="sh-head">
            <input
              className="sh-title-input"
              aria-label="Show name"
              aria-invalid={!!errors.name}
              value={draft.name}
              placeholder="Show name"
              autoComplete="off"
              enterKeyHint="done"
              onChange={(e) => edit((d) => ({ ...d, name: e.target.value }))}
            />
            {errors.name && <p className="sh-err" role="alert">{errors.name}</p>}
            <div className="sh-head-meta">
              {isDefault ? (
                <span className="sh-badge">Default for new episodes</span>
              ) : (
                <button type="button" className="sh-link" onClick={makeDefault} disabled={working}>Make default</button>
              )}
            </div>
          </header>

          <Section title="About" hint="A short description helps the AI understand who this show is for.">
            <Field label="What it's about" error={errors['ai.about']} count={`${draft.ai.about.length}/${TEXT_MAX}`} htmlFor="sh-about">
              <textarea id="sh-about" className="sh-input sh-area" rows={3} value={draft.ai.about} placeholder="Two friends talk through career and money questions from listeners." onChange={(e) => setAi('about', e.target.value)} />
            </Field>
          </Section>

          <Section title="Hosts" hint="Left and right are the people on camera. Off camera hosts are named in the transcript but never framed.">
            {errors.hosts && <p className="sh-err" role="alert">{errors.hosts}</p>}
            <ul className="sh-hosts">
              {draft.hosts.map((h, i) => (
                <li key={i} className="sh-host">
                  <div className="sh-host-top">
                    <span className="sh-avatar" aria-hidden="true" data-seat={h.seat ?? 'off'}>{(h.name.trim()[0] ?? '?').toUpperCase()}</span>
                    <input
                      className="sh-input"
                      aria-label={`Host ${i + 1} name`}
                      aria-invalid={!!errors[`hosts.${i}.name`]}
                      value={h.name}
                      placeholder={`Host ${i + 1}`}
                      autoComplete="off"
                      onChange={(e) => edit((d) => ({ ...d, hosts: d.hosts.map((x, j) => (j === i ? { ...x, name: e.target.value } : x)) }))}
                    />
                    {draft.hosts.length > 1 && (
                      <button type="button" className="sh-icon-btn" aria-label={`Remove ${h.name.trim() || `host ${i + 1}`}`} onClick={() => edit((d) => ({ ...d, hosts: removeHost(d.hosts, i) }))}>×</button>
                    )}
                  </div>
                  <Segmented size="sm" label={`${h.name.trim() || `Host ${i + 1}`} seat`} value={h.seat} options={SEAT_CHOICES} onChange={(seat) => edit((d) => ({ ...d, hosts: assignSeat(d.hosts, i, seat) }))} />
                  {(errors[`hosts.${i}.name`] || errors[`hosts.${i}.seat`]) && (
                    <p className="sh-err" role="alert">{errors[`hosts.${i}.name`] ?? errors[`hosts.${i}.seat`]}</p>
                  )}
                </li>
              ))}
            </ul>
            <button type="button" className="btn sh-add-host" disabled={draft.hosts.length >= MAX_HOSTS} onClick={() => edit((d) => ({ ...d, hosts: addHost(d.hosts) }))}>
              + Add host
            </button>
          </Section>

          <Section title="Look" hint="How captions and the hook title appear on every clip.">
            <PhonePreview brand={draft.brand} />
            <ColorField label="Caption colour" value={draft.brand.caption_color} presets={COLOR_PRESETS.text} error={errors['brand.caption_color']} onChange={(v) => setBrand('caption_color', v)} />
            <ColorField label="Highlight colour" value={draft.brand.caption_highlight} presets={COLOR_PRESETS.highlight} error={errors['brand.caption_highlight']} onChange={(v) => setBrand('caption_highlight', v)} />
            <Switch label="ALL CAPS captions" checked={draft.brand.caption_uppercase} onChange={(v) => setBrand('caption_uppercase', v)} />
            <Switch label="Hook title" hint="A short title over the first seconds." checked={draft.brand.hook_title} onChange={(v) => setBrand('hook_title', v)} />
            {draft.brand.hook_title && (
              <ColorField
                label="Hook box colour"
                value={draft.brand.hook_box}
                presets={COLOR_PRESETS.box}
                error={errors['brand.hook_box']}
                onChange={(v) => edit((d) => ({
                  ...d,
                  brand: { ...d.brand, hook_box: v, hook_color: v.length === 6 ? contrastText(v) : d.brand.hook_color },
                }))}
              />
            )}
            <Field label="End card text" hint="Optional line shown at the very end, like a call to follow." error={errors['brand.end_text']} count={`${draft.brand.end_text.length}/${END_TEXT_MAX}`} htmlFor="sh-end">
              <input id="sh-end" className="sh-input" value={draft.brand.end_text} placeholder="Follow for more" autoComplete="off" onChange={(e) => setBrand('end_text', e.target.value)} />
            </Field>
          </Section>

          <Section title="AI editor" hint="Tell the AI how you like your clips picked.">
            <Field label="Tone" error={errors['ai.tone']} count={`${draft.ai.tone.length}/${TEXT_MAX}`} htmlFor="sh-tone">
              <textarea id="sh-tone" className="sh-input sh-area" rows={2} value={draft.ai.tone} placeholder="Warm, funny, a little irreverent." onChange={(e) => setAi('tone', e.target.value)} />
            </Field>
            <Field label="Always keep" error={errors['ai.keep']} count={`${draft.ai.keep.length}/${TEXT_MAX}`} htmlFor="sh-keep">
              <textarea id="sh-keep" className="sh-input sh-area" rows={2} value={draft.ai.keep} placeholder="Personal stories, strong opinions, anything that makes us laugh." onChange={(e) => setAi('keep', e.target.value)} />
            </Field>
            <Field label="Always cut" error={errors['ai.cut']} count={`${draft.ai.cut.length}/${TEXT_MAX}`} htmlFor="sh-cut">
              <textarea id="sh-cut" className="sh-input sh-area" rows={2} value={draft.ai.cut} placeholder="Sponsor reads, housekeeping, long tangents." onChange={(e) => setAi('cut', e.target.value)} />
            </Field>
            <Field label="Who it's for" error={errors['ai.audience']} count={`${draft.ai.audience.length}/${TEXT_MAX}`} htmlFor="sh-aud" hint="Who listens, and what they're hoping to get.">
              <textarea id="sh-aud" className="sh-input sh-area" rows={2} value={draft.ai.audience} placeholder="Busy parents who want quick, honest advice." onChange={(e) => setAi('audience', e.target.value)} />
            </Field>
            <TitleExamples items={draft.ai.title_examples} errors={errors} onChange={(l) => setAi('title_examples', l)} />
            <ChipEditor label="Words to never use" items={draft.ai.banned_words} placeholder="Add a word or phrase" error={errors['ai.banned_words']} add={addBannedWord} onChange={(l) => setAi('banned_words', l)} />
            <Field label="Steer clear of" error={errors['ai.avoid']} count={`${draft.ai.avoid.length}/${TEXT_MAX}`} htmlFor="sh-avoid" hint="Topics or phrasings to stay away from.">
              <textarea id="sh-avoid" className="sh-input sh-area" rows={2} value={draft.ai.avoid} placeholder="Politics, medical claims, anything about exes." onChange={(e) => setAi('avoid', e.target.value)} />
            </Field>
            <ChipEditor label="Categories" items={draft.ai.categories} locked={['other']} placeholder="Add a category" error={errors['ai.categories']} add={addCategory} onChange={(l) => setAi('categories', l)} />
            <ChipEditor label="Hashtags" items={draft.ai.hashtags} prefix="#" placeholder="Add a hashtag" error={errors['ai.hashtags']} add={addHashtag} onChange={(l) => setAi('hashtags', l)} />
          </Section>

          <Section title="Names & spellings" hint="Fixes every new transcript and any re-render.">
            <GlossaryEditor rows={draft.glossary} errors={errors} onChange={(r) => edit((d) => ({ ...d, glossary: r }))} />
          </Section>

          <Section title="Clips" hint="What the AI aims for when it finds clips.">
            <div className="sh-pair">
              <div className="sh-pair-text">
                <strong>How many clips</strong>
                <span className="sh-hint">Per episode</span>
              </div>
              <Stepper label="Clips" value={draft.clips.count} min={COUNT_RANGE[0]} max={COUNT_RANGE[1]} onChange={(v) => setClips('count', v)} />
            </div>
            <div className="sh-pair">
              <div className="sh-pair-text">
                <strong>Shortest</strong>
                <span className="sh-hint">{MIN_LEN_RANGE[0]} to {MIN_LEN_RANGE[1]} seconds</span>
              </div>
              <Stepper label="Shortest clip" value={draft.clips.min_len} min={MIN_LEN_RANGE[0]} max={MIN_LEN_RANGE[1]} step={5} unit="s" onChange={(v) => setClips('min_len', v)} />
            </div>
            <div className="sh-pair">
              <div className="sh-pair-text">
                <strong>Longest</strong>
                <span className="sh-hint">Up to {MAX_LEN_LIMIT} seconds</span>
              </div>
              <Stepper label="Longest clip" value={draft.clips.max_len} min={MIN_LEN_RANGE[0] + 5} max={MAX_LEN_LIMIT} step={5} unit="s" onChange={(v) => setClips('max_len', v)} />
            </div>
            {errors['clips.min_len'] || errors['clips.max_len'] || errors['clips.count'] ? (
              <p className="sh-err" role="alert">{errors['clips.min_len'] ?? errors['clips.max_len'] ?? errors['clips.count']}</p>
            ) : (
              <p className="sh-summary">Clips run {lengthSummary(draft.clips.min_len, draft.clips.max_len)}.</p>
            )}
            <Field label="Default layout" hint={
              draft.clips.layout === 'active_speaker' ? 'Cuts to whoever is talking.'
                : draft.clips.layout === 'split' ? 'Both hosts on screen, stacked.'
                : 'The whole frame, centred.'
            }>
              <Segmented<Layout> label="Default layout" value={draft.clips.layout} options={LAYOUT_CHOICES} onChange={(v) => setClips('layout', v)} />
            </Field>
          </Section>

          {shows.length > 1 && (
            <Section title="Delete show">
              {confirmDelete ? (
                <div className="sh-confirm" role="alertdialog" aria-label={`Delete ${show.name}?`}>
                  <p><strong>Delete “{show.name}”?</strong></p>
                  <p className="sh-hint">Its look and AI settings are removed. A show that still has episodes can't be deleted; move them first.</p>
                  {deleteErr && <p className="sh-err" role="alert">{deleteErr}</p>}
                  <div className="sh-row-actions">
                    <button type="button" className="btn" onClick={() => { setConfirmDelete(false); setDeleteErr(null); }} disabled={working}>Keep it</button>
                    <button type="button" className="btn sh-danger" onClick={remove} disabled={working}>{working ? 'Deleting…' : 'Delete show'}</button>
                  </div>
                </div>
              ) : (
                <button type="button" className="btn sh-danger-ghost" onClick={() => setConfirmDelete(true)}>Delete this show</button>
              )}
            </Section>
          )}

          <div className={`sh-save${dirty || saved || saveErr ? ' is-open' : ''}`} role="status" aria-live="polite">
            <div className="sh-save-in">
              <span className="sh-save-msg">
                {saveErr ? <span className="sh-err-inline">{saveErr}</span>
                  : saved && !dirty ? 'All changes saved'
                  : invalid ? 'Fix the highlighted fields to save'
                  : 'Unsaved changes'}
              </span>
              {dirty && <button type="button" className="btn" onClick={discard} disabled={saving}>Discard</button>}
              {dirty && <button type="button" className="btn btn-primary" onClick={save} disabled={saving || invalid}>{saving ? 'Saving…' : 'Save'}</button>}
            </div>
          </div>
        </>
      )}
    </div>
  );
}
