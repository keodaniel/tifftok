import { useEffect, useState } from 'react';
import '../styles/settings.css';
import { getSettings, putSettings } from '../api';
import { setHostsCache, useHosts } from '../hosts';

const errMsg = (e: unknown) => (e instanceof Error ? e.message : String(e));

export default function SettingsPage() {
  const hosts = useHosts();
  const [left, setLeft] = useState(hosts.left);
  const [right, setRight] = useState(hosts.right);
  const [touched, setTouched] = useState(false);
  const [state, setState] = useState<'idle' | 'saving' | 'saved'>('idle');
  const [err, setErr] = useState<string | null>(null);

  // Prefill from the server (the cache may still hold the defaults), unless Tiff already started typing.
  useEffect(() => {
    let alive = true;
    getSettings()
      .then((s) => {
        if (!alive || touched) return;
        setLeft(s.hosts.left);
        setRight(s.hosts.right);
        setHostsCache(s.hosts);
      })
      .catch(() => {});
    return () => { alive = false; };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const l = left.trim();
  const r = right.trim();
  const valid = l.length > 0 && r.length > 0;

  const save = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!valid) return;
    setState('saving');
    setErr(null);
    try {
      const s = await putSettings({ hosts: { left: l, right: r } });
      setHostsCache(s.hosts);
      setLeft(s.hosts.left);
      setRight(s.hosts.right);
      setState('saved');
    } catch (x) {
      setErr(errMsg(x));
      setState('idle');
    }
  };

  const edit = (set: (v: string) => void) => (e: React.ChangeEvent<HTMLInputElement>) => {
    setTouched(true);
    set(e.target.value);
    setState('idle');
  };

  return (
    <div className="settings">
      <a className="back" href="#/">‹ Library</a>
      <h1>Settings</h1>
      <form className="card" onSubmit={save}>
        <h2>Hosts</h2>
        <p className="muted small set-hint">These names show on the clips, the transcript and the framing check.</p>
        <label className="set-field">
          <span className="ed-label">On the left</span>
          <input className="field" type="text" maxLength={30} autoComplete="off" value={left} onChange={edit(setLeft)} />
        </label>
        <label className="set-field">
          <span className="ed-label">On the right</span>
          <input className="field" type="text" maxLength={30} autoComplete="off" value={right} onChange={edit(setRight)} />
        </label>
        <p className="muted small set-hint">As seen on camera</p>
        <button type="submit" className="btn btn-primary set-save" disabled={!valid || state === 'saving'}>
          {state === 'saving' ? 'Saving…' : 'Save'}
        </button>
        <p className={`small set-status${state === 'saved' ? ' is-ok' : ''}${err ? ' set-err' : ''}`} role="status">
          {err ?? (state === 'saved' ? 'Saved ✓' : ' ')}
        </p>
      </form>
    </div>
  );
}
