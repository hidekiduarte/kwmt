// KWMT service worker: busca sempre a versão nova na rede e só usa o cache sem internet.
// Assim as atualizações do app aparecem em qualquer aparelho sem precisar limpar dados.
const CACHE = 'kwmt-cache-v27';
const ASSETS = ['./', './index.html', './styles.css', './manifest.json', './kwmt-wave.png', './scenes/v2/home-p.webp', './scene.js'];
self.addEventListener('install', e => e.waitUntil(caches.open(CACHE).then(c => c.addAll(ASSETS)).then(() => self.skipWaiting())));
self.addEventListener('activate', e => e.waitUntil(caches.keys()
  .then(keys => Promise.all(keys.filter(k => k !== CACHE).map(k => caches.delete(k))))
  .then(() => self.clients.claim())));
self.addEventListener('fetch', e => {
  const req = e.request;
  if (req.method !== 'GET' || new URL(req.url).origin !== self.location.origin) return;
  e.respondWith(fetch(req).then(res => {
    if (res.ok) { const copy = res.clone(); caches.open(CACHE).then(c => c.put(req, copy)); }
    return res;
  }).catch(() => caches.match(req)));
});
