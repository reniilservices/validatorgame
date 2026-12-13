// Validator Tycoon service worker: makes the game installable, quick to start and playable offline.
// Pages: network first (updates show at once), saved copy when offline.
// Game files, pictures, 3D models and pinned CDN libraries: saved copy first, refreshed in the background.
// Never touches the game server, PulseChain, wallets, or anything that isn't a plain GET.
const VERSION = '__BUILD__';
const SHELL = `vt-shell-${VERSION}`, ASSETS = 'vt-assets-v1', CDN = 'vt-cdn-v1';
const PRECACHE = ['/', '/play', '/anims.js', '/site.webmanifest', '/favicon.svg', '/icons/icon-192.png', '/icons/icon-512.png', '/404.html'];

self.addEventListener('install', e => {
  e.waitUntil(caches.open(SHELL).then(c => c.addAll(PRECACHE)).then(() => self.skipWaiting()));
});
self.addEventListener('activate', e => {
  e.waitUntil(caches.keys().then(keys => Promise.all(keys.filter(k => k.startsWith('vt-shell-') && k !== SHELL).map(k => caches.delete(k))))
    .then(() => self.clients.claim()));
});

const sameOrigin = url => url.origin === self.location.origin;
const isAsset = url => sameOrigin(url) && /^\/(chars|img|icons)\/|\.(js|glb|webp|png|svg|ico|woff2?|webmanifest)$/.test(url.pathname) && url.pathname !== '/sw.js';
const isCdn = url => url.hostname === 'cdn.jsdelivr.net' && /@\d+\.\d+\.\d+/.test(url.pathname);   // pinned versions only

async function networkFirst(req){
  const cache = await caches.open(SHELL);
  try {
    const res = await fetch(req);
    if (res.ok) cache.put(req, res.clone());
    return res;
  } catch (e) {
    return (await cache.match(req, { ignoreSearch: true })) || (await cache.match('/play')) || Response.error();
  }
}
async function cacheFirst(req, name){
  const cache = await caches.open(name), hit = await cache.match(req);
  const fresh = fetch(req).then(res => { if (res.ok || res.type === 'opaque') cache.put(req, res.clone()); return res; }).catch(() => null);
  return hit || (await fresh) || Response.error();
}

self.addEventListener('fetch', e => {
  const req = e.request;
  if (req.method !== 'GET' || req.headers.has('range')) return;
  const url = new URL(req.url);
  if (req.mode === 'navigate' && sameOrigin(url)) return e.respondWith(networkFirst(req));
  if (isAsset(url)) return e.respondWith(cacheFirst(req, ASSETS));
  if (isCdn(url)) return e.respondWith(cacheFirst(req, CDN));
});
