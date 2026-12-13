import { useEffect, useState } from 'react';
import Home from './components/Home';
import ClipEditor from './components/ClipEditor';
import SetupPage from './components/SetupPage';
import EpisodePage from './components/EpisodePage';
import FullEpisodePage from './components/FullEpisodePage';

function parseHash(): { id: string | null; clip: string | null; setup: boolean; full: boolean } {
  const m = window.location.hash.match(/^#\/e\/([^/?]+)(?:\/c\/([^/?]+)|\/(setup|full))?/);
  return { id: m ? decodeURIComponent(m[1]) : null, clip: m?.[2] ? decodeURIComponent(m[2]) : null, setup: m?.[3] === 'setup', full: m?.[3] === 'full' };
}

export default function App() {
  const [route, setRoute] = useState(parseHash);
  useEffect(() => {
    const on = () => {
      setRoute(parseHash());
      window.scrollTo(0, 0);
    };
    window.addEventListener('hashchange', on);
    return () => window.removeEventListener('hashchange', on);
  }, []);
  return (
    <main className="app">
      {route.id && route.clip ? (
        <ClipEditor key={`${route.id}/${route.clip}`} episodeId={route.id} clipId={route.clip} />
      ) : route.id && route.setup ? (
        <SetupPage key={route.id} id={route.id} />
      ) : route.id && route.full ? (
        <FullEpisodePage key={route.id} id={route.id} />
      ) : route.id ? (
        <EpisodePage key={route.id} id={route.id} />
      ) : (
        <Home />
      )}
    </main>
  );
}
