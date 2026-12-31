// KWMT service worker: busca sempre a versão nova na rede e só usa o cache sem internet.
// Assim as atualizações do app aparecem em qualquer aparelho sem precisar limpar dados.
const CACHE = 'kwmt-cache-v60';
const ASSETS = ['./', './index.html', './styles.css', './manifest.json', './site/gl/marca-128.png', './scenes/v2/home-p.webp', './scene.js'];
self.addEventListener('install', e => e.waitUntil(caches.open(CACHE).then(c => c.addAll(ASSETS)).then(() => self.skipWaiting())));
self.addEventListener('activate', e => e.waitUntil(caches.keys()
  .then(keys => Promise.all(keys.filter(k => k !== CACHE).map(k => caches.delete(k))))
  .then(() => self.clients.claim())));
// De fora do site, só guardamos a biblioteca do Supabase e as fontes: assim o app abre sem internet.
// Dados do banco (supabase.co) nunca ficam no cache do navegador.
const CDN = ['cdn.jsdelivr.net', 'fonts.googleapis.com', 'fonts.gstatic.com'];
self.addEventListener('fetch', e => {
  const req = e.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  const same = url.origin === self.location.origin;
  if (!same && !CDN.includes(url.hostname)) return;
  e.respondWith(fetch(req).then(res => {
    if (res.ok || (!same && res.type === 'opaque')) { const copy = res.clone(); caches.open(CACHE).then(c => c.put(req, copy)); }
    return res;
  }).catch(() => caches.match(req).then(hit => hit || (req.mode === 'navigate' ? caches.match(req, { ignoreSearch: true }) : undefined))));
});

// Avisos no celular (área do professor). A mensagem chega cifrada pelo servidor e só o aparelho lê.
self.addEventListener('push', e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch (_) { d = { body: e.data ? e.data.text() : '' }; }
  e.waitUntil(self.registration.showNotification(d.title || 'KWMT', {
    body: d.body || '', icon: './site/gl/marca-128.png', badge: './site/gl/marca-128.png', tag: d.tag || undefined,
    renotify: !!d.tag, data: { url: d.url || 'teacher.html#avisos' }
  }).then(() => self.clients.matchAll({ type: 'window', includeUncontrolled: true }))
    .then(list => list.forEach(c => c.postMessage({ type: 'kwmt-push' }))));
});
self.addEventListener('notificationclick', e => {
  e.notification.close();
  let url = new URL('teacher.html#avisos', self.registration.scope);
  try { const u = new URL((e.notification.data && e.notification.data.url) || '', self.registration.scope); if (u.origin === self.location.origin) url = u; } catch (_) { /* usa o padrão */ }
  e.waitUntil(self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(list => {
    const same = list.find(c => c.url.split('#')[0] === url.href.split('#')[0]);
    if (same) { same.postMessage({ type: 'kwmt-open', hash: url.hash }); return same.focus(); }
    return self.clients.openWindow(url.href);
  }));
});
