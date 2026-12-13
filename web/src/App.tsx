import { useEffect, useState } from 'react';
import Home from './components/Home';
import ClipEditor from './components/ClipEditor';
import ClipViewer from './components/ClipViewer';
import SetupPage from './components/SetupPage';
import EpisodePage from './components/EpisodePage';
import ScriptReview from './components/ScriptReview';
import UploadBanner from './components/UploadBanner';
import SettingsPage from './components/SettingsPage';

export interface Route {
  id: string | null;
  clip: string | null;
  view: 'project' | 'full' | 'setup' | 'script' | 'viewer' | 'editor' | 'settings';
}

export function parseHash(hash: string): Route {
  const m = hash.match(/^#\/e\/([^/?]+)(?:\/(c|v)\/([^/?]+)|\/(setup|full|script))?/);
  if (/^#\/settings/.test(hash)) return { id: null, clip: null, view: 'settings' };
  if (!m) return { id: null, clip: null, view: 'project' };
  const id = decodeURIComponent(m[1]);
  if (m[2]) return { id, clip: decodeURIComponent(m[3]), view: m[2] === 'c' ? 'editor' : 'viewer' };
  if (m[4] === 'setup') return { id, clip: null, view: 'setup' };
  if (m[4] === 'script') return { id, clip: null, view: 'script' };
  if (m[4] === 'full') return { id, clip: null, view: 'full' };
  return { id, clip: null, view: 'project' };
}

export default function App() {
  const [route, setRoute] = useState(() => parseHash(window.location.hash));
  useEffect(() => {
    let last = parseHash(window.location.hash);
    const on = () => {
      const next = parseHash(window.location.hash);
      // Switching clips inside the viewer or tabs inside a project keeps the scroll position.
      const samePage = next.id === last.id && (next.view === 'viewer' && last.view === 'viewer');
      last = next;
      setRoute(next);
      if (!samePage) window.scrollTo(0, 0);
    };
    window.addEventListener('hashchange', on);
    return () => window.removeEventListener('hashchange', on);
  }, []);
  const { id, clip, view } = route;
  return (
    <>
      <UploadBanner />
      {id && clip && view === 'viewer' ? (
        <ClipViewer key={id} episodeId={id} clipId={clip} />
      ) : (
        <main className="app">
          {id && clip ? (
            <ClipEditor key={`${id}/${clip}`} episodeId={id} clipId={clip} />
          ) : id && view === 'setup' ? (
            <SetupPage key={id} id={id} />
          ) : id && view === 'script' ? (
            <ScriptReview key={id} id={id} />
          ) : view === 'settings' ? (
            <SettingsPage />
          ) : id ? (
            <EpisodePage key={id} id={id} tab={view === 'full' ? 'full' : 'clips'} />
          ) : (
            <Home />
          )}
        </main>
      )}
    </>
  );
}
