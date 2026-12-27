/* KWMT — service worker.
   Páginas, scripts e estilos: sempre da rede primeiro (o cache só serve sem internet).
   Supabase (dados e login): nunca passa pelo cache. */
const CACHE = "kwmt-cache-v11";
const OFFLINE = ["./login.html", "./kwmt-ui.css", "./kwmt-core.js", "./supabase-config.js", "./vendor/supabase-2.119.2.js", "./manifest.json"];
self.addEventListener("install", (e) => e.waitUntil(caches.open(CACHE).then((c) => c.addAll(OFFLINE)).then(() => self.skipWaiting())));
self.addEventListener("activate", (e) => e.waitUntil(
  caches.keys().then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k)))).then(() => self.clients.claim())
));
self.addEventListener("fetch", (e) => {
  const url = new URL(e.request.url);
  if (e.request.method !== "GET" || url.origin !== self.location.origin) return; // Supabase e terceiros: direto à rede
  e.respondWith(
    fetch(e.request).then((res) => {
      if (res.ok) { const copy = res.clone(); caches.open(CACHE).then((c) => c.put(e.request, copy)); }
      return res;
    }).catch(() => caches.match(e.request, { ignoreSearch: true }))
  );
});
