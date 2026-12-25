/* KWMT — aulas agendadas que já passaram viram "realizadas" (migration 039).
 * Início: aviso com quantas estão esperando. Aulas: lista para conferir, botão "Marcar como realizadas"
 * e o automático (a aula vira realizada sozinha N horas depois do fim).
 */
(() => {
  "use strict";
  const $ = id => document.getElementById(id);
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  if (!$("pastPanel") || !cfg.url || !cfg.publishableKey || !window.supabase?.createClient) return;
  const client = window.supabase.createClient(cfg.url, cfg.publishableKey, { auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true } });
  const esc = v => String(v ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
  const when = v => new Date(v).toLocaleString("pt-BR", { weekday: "short", day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit" });
  const KIND = { avulsa: "Aula avulsa", grupo: "Aula em grupo", pacote: "Aula de pacote" };
  const HOURS = [1, 2, 3, 6, 12, 24];
  const toast = msg => {
    if (typeof window.toast === "function") return window.toast(msg);
    const el = $("toast"); if (!el) return;
    el.textContent = msg; el.style.display = "block";
    clearTimeout(toast.timer); toast.timer = setTimeout(() => { el.style.display = "none"; }, 4500);
  };
  async function rpc(name, args) {
    const { data, error } = await client.rpc(name, args || {});
    if (error) throw error;
    return data;
  }

  let items = [], auto = { auto_complete: true, hours: 2 }, failed = {}, busy = false;

  function renderHome() {
    const box = $("pastHome"); if (!box) return;
    box.hidden = !items.length;
    if (!items.length) { box.innerHTML = ""; return; }
    box.innerHTML = '<div class="past-home"><span>🌊 <b>' + items.length + (items.length === 1 ? " aula já passou" : " aulas já passaram") +
      "</b> e " + (items.length === 1 ? "está" : "estão") + " como agendada" + (items.length === 1 ? "" : "s") + '.</span><button type="button" class="secondary" data-tab="private" data-past-go>Marcar como realizadas</button></div>';
  }

  function renderPanel() {
    const box = $("pastPanel");
    box.hidden = false;
    const autoLine = '<label class="past-auto"><input type="checkbox" id="pastAuto"' + (auto.auto_complete ? " checked" : "") + '> Marcar sozinha como realizada <select id="pastHours" aria-label="Quanto tempo depois do fim">' +
      HOURS.map(h => '<option value="' + h + '"' + (Number(auto.hours) === h ? " selected" : "") + ">" + h + (h === 1 ? " hora" : " horas") + "</option>").join("") +
      "</select> depois do fim da aula</label>";
    if (!items.length) {
      box.innerHTML = '<div class="past-head"><div><p class="eyebrow">AULAS QUE JÁ PASSARAM</p><h2>Tudo em dia ✓</h2></div></div>' +
        '<p class="note">Nenhuma aula agendada esperando para virar realizada.</p>' + autoLine +
        '<p class="note past-undo">Se o aluno faltou, abra a aula e use “Desfazer realizada” ou “Cancelar”.</p>';
      return;
    }
    const rows = items.map(l => {
      const f = failed[l.lesson_id];
      return '<li class="past-row' + (f ? " past-fail" : "") + '"><label><input type="checkbox" data-past-id="' + esc(l.lesson_id) + '" checked>' +
        '<span><b>' + esc(when(l.starts_at)) + "</b> · " + esc((l.students || []).filter(Boolean).join(", ") || "Aluno") +
        "<small>" + esc(KIND[l.kind] || "Aula") + (l.teacher ? " · " + esc(l.teacher) : " · professor a definir") + (l.location ? " · " + esc(l.location) : "") + "</small>" +
        (f ? '<small class="past-reason">Não deu: ' + esc(f) + "</small>" : "") + "</span></label></li>";
    }).join("");
    box.innerHTML = '<div class="past-head"><div><p class="eyebrow">AULAS QUE JÁ PASSARAM</p><h2>' + items.length + (items.length === 1 ? " aula esperando" : " aulas esperando") + "</h2></div>" +
      '<label class="past-all"><input type="checkbox" id="pastAll" checked> Todas</label></div>' +
      '<p class="note">Já passaram do horário e continuam como agendadas. Desmarque quem faltou e toque em marcar.</p>' +
      '<ul class="past-list">' + rows + "</ul>" +
      '<button type="button" class="primary" id="pastDo">Marcar ' + items.length + (items.length === 1 ? " como realizada" : " como realizadas") + "</button>" +
      autoLine + '<p class="note past-undo">Ao virar realizada, o valor do professor entra no financeiro e a aula de pacote desconta 1 aula. Dá para desfazer depois.</p>';
    updateButton();
  }

  function selected() { return [...document.querySelectorAll("[data-past-id]:checked")].map(c => c.dataset.pastId); }
  function updateButton() {
    const b = $("pastDo"); if (!b) return;
    const n = selected().length;
    b.disabled = !n || busy;
    b.textContent = busy ? "Marcando…" : n ? "Marcar " + n + (n === 1 ? " como realizada" : " como realizadas") : "Escolha as aulas";
    const all = $("pastAll"); if (all) all.checked = n === items.length;
  }

  async function load() {
    try {
      const [list, a] = await Promise.all([rpc("list_past_scheduled_lessons"), rpc("get_lesson_auto_complete").catch(() => auto)]);
      items = Array.isArray(list) ? list : [];
      auto = a || auto;
      Object.keys(failed).forEach(id => { if (!items.some(l => l.lesson_id === id)) delete failed[id]; });
      renderHome(); renderPanel();
    } catch (e) {
      $("pastPanel").hidden = true;
      console.warn("[KWMT aulas que passaram]", e);
    }
  }

  async function complete() {
    const ids = selected(); if (!ids.length || busy) return;
    busy = true; updateButton();
    try {
      const r = await rpc("complete_past_lessons", { p_lesson_ids: ids });
      failed = {};
      (r?.failed || []).forEach(f => { failed[f.lesson_id] = f.reason; });
      const done = Number(r?.done || 0), bad = (r?.failed || []).length;
      toast(done ? (done === 1 ? "1 aula marcada como realizada." : done + " aulas marcadas como realizadas.") + (bad ? " " + bad + " não deu (veja o motivo na lista)." : "")
        : "Nenhuma aula foi marcada. Veja o motivo na lista.");
      busy = false;
      document.dispatchEvent(new CustomEvent("kwmt:lessons-changed", { detail: { action: "completed", count: done } }));
      document.dispatchEvent(new CustomEvent("kwmt:payouts-changed"));
      await load();
    } catch (e) {
      busy = false; updateButton();
      toast("Não foi possível marcar: " + (e.message || "erro"));
    }
  }

  async function saveAuto() {
    const on = $("pastAuto")?.checked, h = Number($("pastHours")?.value || 2);
    try {
      auto = await rpc("set_lesson_auto_complete", { p_enabled: !!on, p_hours: h });
      toast(on ? "Pronto: a aula vira realizada sozinha " + h + (h === 1 ? " hora" : " horas") + " depois do fim." : "Automático desligado: as aulas só viram realizadas quando você marcar.");
    } catch (e) { toast("Não foi possível salvar: " + (e.message || "erro")); load(); }
  }

  document.addEventListener("change", e => {
    if (e.target.id === "pastAll") { document.querySelectorAll("[data-past-id]").forEach(c => { c.checked = e.target.checked; }); updateButton(); }
    else if (e.target.matches?.("[data-past-id]")) updateButton();
    else if (e.target.id === "pastAuto" || e.target.id === "pastHours") saveAuto();
  });
  document.addEventListener("click", e => {
    if (e.target.closest("#pastDo")) complete();
    if (e.target.closest("[data-past-go]")) setTimeout(() => $("pastPanel")?.scrollIntoView?.({ behavior: "smooth", block: "start" }), 80);
  });
  // aula editada, apagada, confirmada em outra tela → recarrega
  let t = null;
  const soon = () => { clearTimeout(t); t = setTimeout(load, 300); };
  document.addEventListener("kwmt:lessons-changed", e => { if (e.detail?.action !== "completed") soon(); });
  document.addEventListener("kwmt:dashboard", soon);
  document.addEventListener("visibilitychange", () => { if (!document.hidden) soon(); });

  window.KWMTPastLessons = Object.freeze({ load });
  load();
})();
