// Push notifications only: no fetch handler, no caches (see docs/tasks/04, 05).
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (e) => e.waitUntil(self.clients.claim()));

self.addEventListener('push', (event) => {
  let data = {};
  try {
    data = event.data ? event.data.json() : {};
  } catch {
    data = { body: event.data ? event.data.text() : '' };
  }
  event.waitUntil(
    self.registration.showNotification(data.title || 'Tank Clips', {
      body: data.body || '',
      icon: '/icon-192.png',
      badge: '/icon-192.png',
      data: { url: data.url || '/' },
    }),
  );
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const url = new URL((event.notification.data && event.notification.data.url) || '/', self.location.origin).href;
  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(async (list) => {
      const win = list.find((c) => c.url.startsWith(self.location.origin));
      if (win) {
        try {
          await win.focus();
          if ('navigate' in win && win.url !== url) {
            await win.navigate(url).catch(() => {});
          }
          return;
        } catch {
          /* fall through to openWindow */
        }
      }
      await self.clients.openWindow(url);
    }),
  );
});
