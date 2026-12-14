import type { GlossaryRow } from '../../api';
import { addGlossaryRow, addTitleExample, GLOSSARY_LEN, GLOSSARY_MAX, TITLE_EXAMPLES_MAX, type ShowErrors } from '../../showModel';
import { Field } from './controls';

/** Up to five example titles, one input per row. */
export function TitleExamples({ items, errors, onChange }: { items: string[]; errors: ShowErrors; onChange: (l: string[]) => void }) {
  return (
    <Field label="Titles you liked" hint="Paste titles from clips you were proud of. The AI writes in the same spirit." error={errors['ai.title_examples']}>
      <ul className="sh-rows">
        {items.map((t, i) => (
          <li key={i} className="sh-row">
            <div className="sh-row-main">
              <input
                className="sh-input"
                aria-label={`Liked title ${i + 1}`}
                aria-invalid={!!errors[`ai.title_examples.${i}`]}
                value={t}
                placeholder="A title you'd happily post again"
                autoComplete="off"
                onChange={(e) => onChange(items.map((x, j) => (j === i ? e.target.value : x)))}
              />
              {errors[`ai.title_examples.${i}`] && <p className="sh-err" role="alert">{errors[`ai.title_examples.${i}`]}</p>}
            </div>
            <button type="button" className="sh-icon-btn" aria-label={`Remove liked title ${i + 1}`} onClick={() => onChange(items.filter((_, j) => j !== i))}>×</button>
          </li>
        ))}
      </ul>
      <button type="button" className="sh-add-row" disabled={items.length >= TITLE_EXAMPLES_MAX} onClick={() => onChange(addTitleExample(items))}>
        + Add a title <span className="sh-count">{items.length}/{TITLE_EXAMPLES_MAX}</span>
      </button>
    </Field>
  );
}

/** "Heard" to "Write it as" rows. */
export function GlossaryEditor({ rows, errors, onChange }: { rows: GlossaryRow[]; errors: ShowErrors; onChange: (r: GlossaryRow[]) => void }) {
  const set = (i: number, k: keyof GlossaryRow, v: string) => onChange(rows.map((r, j) => (j === i ? { ...r, [k]: v } : r)));
  return (
    <>
      {errors.glossary && <p className="sh-err" role="alert">{errors.glossary}</p>}
      {rows.length === 0 && <p className="sh-empty">No names yet. Fix a word in a clip's subtitles and choose Always, or add one here.</p>}
      <ul className="sh-rows sh-gloss">
        {rows.map((r, i) => (
          <li key={i} className="sh-gloss-row">
            <div className="sh-gloss-pair">
              <div className="sh-gloss-cell">
                <label className="sh-mini" htmlFor={`gl-h-${i}`}>Heard</label>
                <input id={`gl-h-${i}`} className="sh-input" value={r.heard} maxLength={GLOSSARY_LEN + 10} aria-invalid={!!errors[`glossary.${i}.heard`]} placeholder="jo smith" autoComplete="off" autoCapitalize="none" spellCheck={false} onChange={(e) => set(i, 'heard', e.target.value)} />
              </div>
              <span className="sh-arrow" aria-hidden="true">→</span>
              <div className="sh-gloss-cell">
                <label className="sh-mini" htmlFor={`gl-w-${i}`}>Write it as</label>
                <input id={`gl-w-${i}`} className="sh-input" value={r.written} maxLength={GLOSSARY_LEN + 10} aria-invalid={!!errors[`glossary.${i}.written`]} placeholder="Jo Smith" autoComplete="off" onChange={(e) => set(i, 'written', e.target.value)} />
              </div>
              <button type="button" className="sh-icon-btn" aria-label={`Remove ${r.heard.trim() || `name ${i + 1}`}`} onClick={() => onChange(rows.filter((_, j) => j !== i))}>×</button>
            </div>
            {(errors[`glossary.${i}.heard`] || errors[`glossary.${i}.written`]) && (
              <p className="sh-err" role="alert">{errors[`glossary.${i}.heard`] ?? errors[`glossary.${i}.written`]}</p>
            )}
          </li>
        ))}
      </ul>
      <button type="button" className="btn sh-add-host" disabled={rows.length >= GLOSSARY_MAX} onClick={() => onChange(addGlossaryRow(rows))}>+ Add a name</button>
    </>
  );
}
