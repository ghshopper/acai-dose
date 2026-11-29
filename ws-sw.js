// Wholesale app (PWA): makes the page installable and keeps a copy of it for when there's no signal.
// Data (api/) always comes from the network, never from this cache.
const CACHE = 'ws-v4';
const SHELL = ['/wholesale'];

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
});
