// Wholesale app (PWA): keeps the page and its files so it opens fast and offline.
// Data (api/) always comes from the network, never from this cache.
const CACHE = 'ws-v1';
const SHELL = ['/wholesale', '/assets/app.css?v=1795980000', '/assets/ws-icon-192.png', '/assets/ws-icon-512.png', '/assets/logo-purple.png'];

self.addEventListener('install', e => {
  e.waitUntil(caches.open(CACHE).then(c => c.addAll(SHELL)).then(() => self.skipWaiting()));
});
self.addEventListener('activate', e => {
  e.waitUntil(caches.keys().then(keys => Promise.all(keys.filter(k => k !== CACHE).map(k => caches.delete(k)))).then(() => self.clients.claim()));
});
self.addEventListener('fetch', e => {
  const req = e.request, url = new URL(req.url);
  if (req.method !== 'GET' || url.pathname.startsWith('/api/')) return;   // live data only
  if (req.mode === 'navigate') {   // the page: newest from the network, the saved copy when offline
    e.respondWith(fetch(req).then(r => { const c = r.clone(); caches.open(CACHE).then(x => x.put('/wholesale', c)); return r; })
      .catch(() => caches.match('/wholesale')));
    return;
  }
  if (url.origin === location.origin || url.hostname.endsWith('gstatic.com') || url.hostname.endsWith('googleapis.com')) {   // files and fonts: saved copy, refreshed in the background
    e.respondWith(caches.match(req).then(hit => {
      const net = fetch(req).then(r => { if (r.ok || r.type === 'opaque') { const c = r.clone(); caches.open(CACHE).then(x => x.put(req, c)); } return r; }).catch(() => hit);
      return hit || net;
    }));
  }
});
