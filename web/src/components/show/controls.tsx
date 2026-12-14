import { useId, useState } from 'react';
import { cleanHexInput, cssColor, normalizeHex, type ChipResult } from '../../showModel';

/** A titled card, like a section of a Descript settings panel. */
export function Section({ id, title, hint, children }: { id?: string; title: string; hint?: string; children: React.ReactNode }) {
  return (
    <section className="sh-card" id={id} aria-label={title}>
      <h2 className="sh-h">{title}</h2>
      {hint && <p className="sh-sub">{hint}</p>}
      {children}
    </section>
  );
}

export function Field({ label, error, hint, count, htmlFor, children }: {
  label: string; error?: string; hint?: string; count?: string; htmlFor?: string; children: React.ReactNode;
}) {
  return (
    <div className="sh-field">
      <div className="sh-label-row">
        <label className="sh-label" htmlFor={htmlFor}>{label}</label>
        {count && <span className="sh-count">{count}</span>}
      </div>
      {children}
      {error ? <p className="sh-err" role="alert">{error}</p> : hint ? <p className="sh-hint">{hint}</p> : null}
    </div>
  );
}

export function Segmented<T extends string | null>({ label, value, options, onChange, size }: {
  label: string; value: T; options: { value: T; label: string }[]; onChange: (v: T) => void; size?: 'sm';
}) {
  return (
    <div className={`sh-seg${size ? ` is-${size}` : ''}`} role="radiogroup" aria-label={label}>
      {options.map((o) => (
        <button key={String(o.value)} type="button" role="radio" aria-checked={o.value === value} className="sh-seg-btn" onClick={() => onChange(o.value)}>
          {o.label}
        </button>
      ))}
    </div>
  );
}

export function Switch({ label, hint, checked, onChange }: { label: string; hint?: string; checked: boolean; onChange: (v: boolean) => void }) {
  const id = useId();
  return (
    <div className="sh-switch-row">
      <span className="sh-switch-text" id={id}>
        <strong>{label}</strong>
        {hint && <span className="sh-hint">{hint}</span>}
      </span>
      <button type="button" role="switch" aria-checked={checked} aria-labelledby={id} className="sh-switch" onClick={() => onChange(!checked)} />
    </div>
  );
}

export function Stepper({ label, value, min, max, step = 1, unit, onChange }: {
  label: string; value: number; min: number; max: number; step?: number; unit?: string; onChange: (v: number) => void;
}) {
  const set = (v: number) => onChange(Math.min(max, Math.max(min, v)));
  return (
    <div className="sh-stepper" role="group" aria-label={label}>
      <button type="button" className="sh-step-btn" aria-label={`Fewer ${label.toLowerCase()}`} disabled={value <= min} onClick={() => set(value - step)}>−</button>
      <span className="sh-step-val" aria-live="polite">{value}{unit && <small>{unit}</small>}</span>
      <button type="button" className="sh-step-btn" aria-label={`More ${label.toLowerCase()}`} disabled={value >= max} onClick={() => set(value + step)}>+</button>
    </div>
  );
}

/** Preset swatches plus a custom hex field and the system colour picker. */
export function ColorField({ label, value, presets, error, onChange }: {
  label: string; value: string; presets: readonly string[]; error?: string; onChange: (hex: string) => void;
}) {
  const valid = normalizeHex(value);
  return (
    <Field label={label} error={error}>
      <div className="sh-swatches" role="radiogroup" aria-label={label}>
        {presets.map((p) => (
          <button
            key={p}
            type="button"
            role="radio"
            aria-checked={valid === p}
            aria-label={`#${p}`}
            className="sh-swatch"
            style={{ background: `#${p}` }}
            onClick={() => onChange(p)}
          />
        ))}
        <label className="sh-swatch sh-swatch-custom" aria-label={`Pick a custom ${label.toLowerCase()}`}>
          <input type="color" value={cssColor(value)} onChange={(e) => onChange(e.target.value.slice(1).toUpperCase())} />
        </label>
      </div>
      <div className="sh-hex">
        <span className="sh-hex-dot" style={{ background: cssColor(value) }} aria-hidden="true" />
        <span className="sh-hex-hash" aria-hidden="true">#</span>
        <input
          className="sh-hex-input"
          aria-label={`${label} as a hex code`}
          aria-invalid={!valid}
          value={value}
          maxLength={7}
          inputMode="text"
          autoCapitalize="characters"
          autoComplete="off"
          spellCheck={false}
          onChange={(e) => onChange(cleanHexInput(e.target.value))}
        />
      </div>
    </Field>
  );
}

/** Removable chips with an add box. `locked` chips cannot be removed. */
export function ChipEditor({ label, items, locked = [], prefix = '', placeholder, error, add, onChange }: {
  label: string; items: string[]; locked?: string[]; prefix?: string; placeholder: string; error?: string;
  add: (list: string[], raw: string) => ChipResult; onChange: (list: string[]) => void;
}) {
  const [text, setText] = useState('');
  const [msg, setMsg] = useState<string | null>(null);
  const commit = () => {
    const r = add(items, text);
    setMsg(r.error);
    if (!r.error) {
      setText('');
      if (r.list !== items) onChange(r.list);
    }
  };
  return (
    <Field label={label} error={msg ?? error}>
      <ul className="sh-chips" aria-label={label}>
        {items.map((c) => (
          <li key={c} className={`sh-chip${locked.includes(c) ? ' is-locked' : ''}`}>
            <span>{prefix}{c}</span>
            {!locked.includes(c) && (
              <button type="button" aria-label={`Remove ${c}`} onClick={() => onChange(items.filter((x) => x !== c))}>×</button>
            )}
          </li>
        ))}
        {items.length === 0 && <li className="sh-hint">None yet</li>}
      </ul>
      <div className="sh-add">
        <input
          className="sh-input"
          aria-label={`Add to ${label.toLowerCase()}`}
          placeholder={placeholder}
          value={text}
          autoComplete="off"
          autoCapitalize="none"
          enterKeyHint="done"
          onChange={(e) => { setText(e.target.value); setMsg(null); }}
          onKeyDown={(e) => { if (e.key === 'Enter' || e.key === ',') { e.preventDefault(); commit(); } }}
        />
        <button type="button" className="btn sh-add-btn" onClick={commit} disabled={!text.trim()}>Add</button>
      </div>
    </Field>
  );
}
