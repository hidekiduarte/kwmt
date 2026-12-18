/* KWMT — Pix da escola na área do aluno (migration 014).
 * Mostra a chave e/ou o link de Pix que o proprietário cadastrou em Ajustes.
 */
(() => {
  "use strict";
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  if (!cfg.url || !cfg.publishableKey || !window.supabase?.createClient) return;
  const client = window.supabase.createClient(cfg.url, cfg.publishableKey, {
    auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
  });
  const $ = id => document.getElementById(id);
  const TYPE = { cpf: "CPF", cnpj: "CNPJ", email: "E-mail", phone: "Celular", random: "Chave aleatória" };
  const flash = (button, text) => { const old = button.textContent; button.textContent = text; setTimeout(() => { button.textContent = old; }, 1800); };

  async function show() {
    const panel = $("studentPixPanel");
    if (!panel) return;
    const { data: session } = await client.auth.getSession();
    if (!session.session) return;
    const { data, error } = await client.rpc("get_school_pix");
    if (error || !data) { panel.hidden = true; return; }
    $("studentPixKeyWrap").hidden = !data.pix_key;
    if (data.pix_key) {
      $("studentPixType").textContent = TYPE[data.pix_key_type] || "Chave";
      $("studentPixKey").textContent = data.pix_key;
      $("studentPixCopy").dataset.value = data.pix_key;
    }
    $("studentPixHolder").hidden = !data.pix_holder;
    $("studentPixHolder").textContent = data.pix_holder ? "Recebedor: " + data.pix_holder : "";
    $("studentPixLink").hidden = !data.pix_link;
    if (data.pix_link) $("studentPixLink").href = data.pix_link;
    panel.hidden = false;
  }
  $("studentPixCopy")?.addEventListener("click", async event => {
    const b = event.currentTarget;
    try { await navigator.clipboard.writeText(b.dataset.value || ""); flash(b, "Chave copiada!"); }
    catch (_) { flash(b, b.dataset.value || ""); }
  });
  show().catch(() => {});
})();
