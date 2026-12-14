import { loadEnv } from 'vite';
import { defineConfig } from 'vitest/config';
import react from '@vitejs/plugin-react';

/** index.html uses %VITE_APP_NAME%; fall back to "Podclip" when the env var is not set. */
const appName = (mode: string) => loadEnv(mode, '.', 'VITE_').VITE_APP_NAME?.trim() || 'Podclip';

export default defineConfig(({ mode }) => ({
  plugins: [
    react(),
    {
      name: 'app-name-html',
      transformIndexHtml: { order: 'pre', handler: (html: string) => html.replaceAll('%VITE_APP_NAME%', appName(mode)) },
    },
  ],
  server: { proxy: { '/api': 'http://localhost:8787' } },
  test: { environment: 'node' },
}));
