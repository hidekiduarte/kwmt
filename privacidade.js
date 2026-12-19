/* KWMT — política de privacidade da escola (migration 020). privacidade.html?escola=<endereço> */
(() => {
  "use strict";
  const $ = id => document.getElementById(id);
  const slug = (new URLSearchParams(location.search).get("escola") || "").trim().toLowerCase();
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  if (slug) { $("pvBack").href = "agendar.html?escola=" + encodeURIComponent(slug); $("pvBack").hidden = false; }
  if (!slug || !cfg.url || !window.supabase?.createClient) return;
  const client = window.supabase.createClient(cfg.url, cfg.publishableKey, { auth: { persistSession: false, autoRefreshToken: false } });
  client.rpc("public_privacy_info", { p_slug: slug }).then(({ data, error }) => {
    if (error || !data) return;
    $("pvSchool").textContent = data.school;
    document.title = "Política de privacidade · " + data.school;
    document.querySelectorAll(".pv-name").forEach(el => { el.textContent = data.school; });
    if (data.whatsapp) {
      $("pvWhats").href = "https://wa.me/" + data.whatsapp + "?text=" + encodeURIComponent("Oi! Quero falar sobre os meus dados no agendamento.");
      $("pvWhats").hidden = false;
    }
  });
})();
