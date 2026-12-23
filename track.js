/* KWMT — contagem anônima do caminho até o agendamento (migration 038).
 * Guarda só "esta visita passou por esta etapa": a visita é um número sorteado que vive enquanto a aba
 * estiver aberta (sessionStorage). Sem cookies, sem nome, telefone, e-mail ou IP.
 * Uso: KWMTTrack("gustavo-lucas", "landing_view").
 */
(() => {
  "use strict";
  const STEPS = ["landing_view", "landing_book_click", "booking_view", "booking_start", "booking_time", "booking_details"];
  const sent = new Set();
  function visit() {
    try {
      let v = sessionStorage.getItem("kwmt_visit");
      if (!/^[a-z0-9]{8,40}$/.test(v || "")) {
        const b = new Uint8Array(8); (window.crypto || window.msCrypto).getRandomValues(b);
        v = Array.from(b, x => x.toString(16).padStart(2, "0")).join("");
        sessionStorage.setItem("kwmt_visit", v);
      }
      return v;
    } catch (_) { return null; }
  }
  window.KWMTTrack = function (slug, step) {
    try {
      const cfg = window.KWMT_SUPABASE_CONFIG || {};
      if (!slug || !STEPS.includes(step) || !cfg.url || !cfg.publishableKey) return;
      const v = visit(); if (!v) return;
      const key = slug + "|" + step; if (sent.has(key)) return; sent.add(key);
      fetch(cfg.url.replace(/\/$/, "") + "/rest/v1/rpc/track_booking_event", {
        method: "POST", keepalive: true,
        headers: { "Content-Type": "application/json", apikey: cfg.publishableKey, Authorization: "Bearer " + cfg.publishableKey },
        body: JSON.stringify({ p_slug: slug, p_step: step, p_visit: v })
      }).catch(() => {});
    } catch (_) { /* contagem nunca atrapalha a página */ }
  };
})();
