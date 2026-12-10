import { useEffect, useState } from 'react';
import Home from './components/Home';
import EpisodePage from './components/EpisodePage';

function parseHash(): { id: string | null } {
  const m = window.location.hash.match(/^#\/e\/([^/?]+)/);
  return { id: m ? decodeURIComponent(m[1]) : null };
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
      {route.id ? <EpisodePage key={route.id} id={route.id} /> : <Home />}
    </main>
  );
}
