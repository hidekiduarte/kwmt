/* KWMT — "Professor especial" (migration 044).
 * Na tela de cada professor (Ajustes → Professores), o proprietário:
 *  • liga/desliga "Professor especial — preços próprios";
 *  • coloca o preço dele para cada aula individual (em branco = preço normal da escola);
 *  • escreve "Por que a aula é diferente" (um motivo por linha), que aparece no agendamento.
 * Se a migration 044 ainda não estiver no banco, o bloco simplesmente não aparece.
 */
(() => {
  "use strict";
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  if (!cfg.url || !cfg.publishableKey || !window.supabase?.createClient) return;
  const client = window.supabase.createClient(cfg.url, cfg.publishableKey, {
    auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
  });
  const $ = id => document.getElementById(id);
  const esc = v => String(v ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
  const money = v => new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(Number(v) || 0);
  const toast = m => { const el = $("toast"); if (!el) return; el.textContent = m; el.style.display = "block"; clearTimeout(toast.t); toast.t = setTimeout(() => { el.style.display = "none"; }, 4000); };
  async function rpc(name, args) { const { data, error } = await client.rpc(name, args || {}); if (error) throw error; return data; }
  const AUD = { adulto: "Adulto", crianca: "Criança" };
  const EXAMPLE = "Treina atletas de competição: o mesmo método usado com surfistas profissionais.\nLeitura do mar e posicionamento, ensinados por quem compete.\nPrancha certa para você, escolhida pela sua evolução.";

  function render(box, d) {
    const on = !!d.is_special;
    box.innerHTML =
      '<div class="pkg-block-head"><h3>⭐ Professor especial</h3>' + (on ? '<span class="pill good">ligado</span>' : "") + "</div>" +
      '<p class="note">Para professores com aula diferenciada (ex.: o head coach). Quem escolher este professor no agendamento vê o preço dele e os motivos. ' +
        "Quem escolher outro professor, ou “qualquer professor”, continua no preço normal.</p>" +
      '<label class="check"><input type="checkbox" data-tsp-on' + (on ? " checked" : "") + "> Professor especial — preços próprios</label>" +
      '<div class="tsp-body"' + (on ? "" : " hidden") + ">" +
        '<div class="tsp-prices">' + ((d.prices || []).length ? d.prices.map(p =>
          '<label class="tsp-price"><span><b>' + esc(AUD[p.audience] || p.label) + " · " + esc(p.duration_minutes) + " min</b><small>Preço normal da escola: " + money(p.school_price) + "</small></span>" +
          '<span class="tsp-input">R$<input type="number" min="0" step="1" inputmode="decimal" data-tsp-type="' + esc(p.lesson_type_id) + '" value="' + (p.price != null ? Number(p.price) : "") + '" placeholder="' + Number(p.school_price) + '"></span></label>'
        ).join("") : '<p class="empty">Cadastre primeiro os preços das aulas individuais em Ajustes → Preços.</p>') + "</div>" +
        '<p class="note">Deixe em branco para usar o preço normal da escola. Vale só para aula individual; pacotes e aulas em grupo continuam no preço da escola.</p>' +
        '<label>Por que a aula é diferente (um motivo por linha, até 8)<textarea rows="5" maxlength="1300" data-tsp-reasons placeholder="' + esc(EXAMPLE) + '">' + esc((d.reasons || []).join("\n")) + "</textarea></label>" +
        '<p class="note">Aparece no agendamento, ao lado do preço, no botão “Por que é diferente?”. Escreva só o que é verdade sobre o professor. Você pode mudar quando quiser.</p>' +
      "</div>" +
      '<button class="primary" type="button" data-tsp-save>Salvar professor especial</button>';
    box.hidden = false;
  }

  async function fill(box) {
    try { render(box, await rpc("get_teacher_special", { p_teacher_id: box.dataset.teacher })); }
    catch (_) { box.hidden = true; } // banco ainda sem a 044: não mostra nada
  }

  document.addEventListener("kwmt:teacher-sheet", () => { const box = $("tchSpecialBlock"); if (box) fill(box); });

  document.addEventListener("change", e => {
    const on = e.target.closest?.("[data-tsp-on]");
    if (on) on.closest(".tsp-block").querySelector(".tsp-body").hidden = !on.checked;
  });

  document.addEventListener("click", async e => {
    const btn = e.target.closest?.("[data-tsp-save]");
    if (!btn) return;
    const box = btn.closest(".tsp-block");
    const prices = [...box.querySelectorAll("[data-tsp-type]")].map(i => ({ lesson_type_id: i.dataset.tspType, price: i.value.trim() }));
    const bad = prices.find(p => p.price !== "" && !(Number(p.price.replace(",", ".")) > 0));
    if (bad) { toast("Preço inválido. Use só números (ex.: 350) ou deixe em branco."); return; }
    const reasons = (box.querySelector("[data-tsp-reasons]")?.value || "").split("\n").map(s => s.trim()).filter(Boolean);
    if (reasons.length > 8) { toast("Use no máximo 8 motivos."); return; }
    if (reasons.some(r => r.length > 160)) { toast("Cada motivo pode ter até 160 letras."); return; }
    btn.disabled = true;
    try {
      const d = await rpc("save_teacher_special", { p_teacher_id: box.dataset.teacher, p: { is_special: !!box.querySelector("[data-tsp-on]")?.checked, reasons, prices } });
      render(box, d);
      toast(d.is_special ? "Professor especial salvo. Os novos preços valem para as próximas aulas." : "Professor especial desligado: volta ao preço normal da escola.");
    } catch (err) { toast(String(err?.message || err)); }
    finally { btn.disabled = false; }
  });
})();
