import type { ShowBrand } from '../../api';
import { cssColor } from '../../showModel';

/** A 9:16 mock of a rendered clip: a fake frame, the hook title box and one caption line with a highlighted word. */
export default function PhonePreview({ brand }: { brand: ShowBrand }) {
  const upper = brand.caption_uppercase;
  const text = (t: string) => (upper ? t.toUpperCase() : t);
  return (
    <figure className="sh-phone" aria-label="Preview of a clip">
      <div className="sh-screen">
        <div className="sh-scene" aria-hidden="true">
          <span className="sh-person is-a" />
          <span className="sh-person is-b" />
        </div>
        {brand.hook_title && (
          <div className="sh-hook" style={{ background: cssColor(brand.hook_box), color: cssColor(brand.hook_color) }}>
            {text('Why most advice fails')}
          </div>
        )}
        <p className="sh-cap" style={{ color: cssColor(brand.caption_color) }}>
          {text('most people')}{' '}
          <span style={{ color: cssColor(brand.caption_highlight) }}>{text('miss')}</span>{' '}
          {text('this')}
        </p>
        {brand.end_text.trim() && <span className="sh-end"><small>End card</small>{brand.end_text.trim()}</span>}
      </div>
      <figcaption className="sh-hint">Live preview</figcaption>
    </figure>
  );
}
