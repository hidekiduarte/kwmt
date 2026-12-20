/* KWMT — quanto cada professor recebe (migration 021).
 * Financeiro → "A pagar por professor": aulas do mês por professor, total,
 * já pago e quanto falta, com botão para pagar o mês de um professor de uma
 * vez e um resumo para mandar no WhatsApp. No Início, o total "Professores a
 * pagar" ganha a divisão por professor (ex.: Hideki R$140 · Allan R$220).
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
  const toast = message => {
    const el = $("toast"); if (!el) return;
    el.textContent = message; el.style.display = "block";
    clearTimeout(toast.timer); toast.timer = setTimeout(() => { el.style.display = "none"; }, 3500);
  };
  async function rpc(name, args) {
    const { data, error } = await client.rpc(name, args || {});
    if (error) throw error;
    return data;
  }
  const MONTHS = ["janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro"];
  const KIND = { avulsa: "Avulsa", pacote: "Pacote", grupo: "Grupo" };
  const spToday = () => new Intl.DateTimeFormat("en-CA", { timeZone: "America/Sao_Paulo" }).format(new Date());
  let month = spToday().slice(0, 7); // AAAA-MM
  let last = null;
  const monthLabel = m => { const [y, mm] = m.split("-").map(Number); return MONTHS[mm - 1] + " de " + y; };
  const cap = t => t.charAt(0).toUpperCase() + t.slice(1);
  const shiftMonth = (m, d) => { const [y, mm] = m.split("-").map(Number); const t = new Date(Date.UTC(y, mm - 1 + d, 1)); return t.toISOString().slice(0, 7); };
  const dayTime = v => { try { return new Date(v).toLocaleString("pt-BR", { timeZone: "America/Sao_Paulo", day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit" }); } catch (_) { return ""; } };
  const plural = (n, one, many) => n + " " + (Number(n) === 1 ? one : many);

  function summaryText(r) {
    const rows = (r.teachers || []).filter(t => Number(t.lessons) > 0);
    return "Repasse de " + monthLabel(month) + ":\n" + rows.map(t =>
      "• " + t.name + ": " + plural(t.lessons, "aula", "aulas") + " = " + money(t.total) +
      (Number(t.paid) > 0 ? " (pago " + money(t.paid) + ", falta " + money(t.due) + ")" : "")).join("\n") +
      "\nTotal: " + money(r.total);
  }

  function renderReport(r) {
    const box = $("payoutReport");
    if (!box) return;
    if ($("payMonthLabel")) $("payMonthLabel").textContent = cap(monthLabel(month));
    const rows = r.teachers || [];
    const withLessons = rows.filter(t => Number(t.lessons) > 0 || Number(t.due_all) > 0);
    if (!withLessons.length) {
      box.className = "empty";
      box.textContent = "Nenhuma aula concluída em " + monthLabel(month) + ".";
      return;
    }
    box.className = "";
    box.innerHTML =
      '<div class="payout-total"><span>Total do mês <b>' + money(r.total) + "</b></span><span>Pago <b>" + money(r.paid) + "</b></span><span>Falta <b>" + money(r.due) + "</b></span></div>" +
      withLessons.map(t => {
        const before = Number(t.due_all) - Number(t.due);
        return '<div class="item payout-card"><div class="payout-head"><strong>' + esc(t.name) + "</strong><b>" + money(t.due) + "</b></div>" +
          '<div class="sub">' + plural(t.lessons, "aula", "aulas") + " no mês · recebe " + money(t.total) + " · já pago " + money(t.paid) +
          (Number(t.scheduled) > 0 ? " · " + plural(t.scheduled, "aula agendada", "aulas agendadas") : "") + "</div>" +
          (before > 0.004 ? '<div class="sub warn-text">+ ' + money(before) + " de outros meses ainda em aberto</div>" : "") +
          (t.items?.length ? '<details><summary>Ver aulas</summary><div class="payout-items">' + t.items.map(i =>
            '<div class="payout-line"><span>' + esc(dayTime(i.starts_at)) + " · " + esc(KIND[i.kind] || "Aula") + (i.student ? " · " + esc(i.student) : "") + "</span>" +
            "<b>" + money(i.amount) + '</b><small class="' + (i.paid ? "ok" : "") + '">' + (i.paid ? "pago" : "a pagar") + "</small></div>").join("") + "</div></details>" : "") +
          (Number(t.due) > 0 ? '<button class="primary" type="button" data-pay-teacher="' + esc(t.teacher_id) + '" data-name="' + esc(t.name) + '" data-amount="' + Number(t.due) + '">Paguei ' + money(t.due) + " a " + esc(String(t.name).split(" ")[0]) + "</button>" : "") +
          "</div>";
      }).join("") +
      '<div class="invite-actions"><a class="secondary" target="_blank" rel="noopener" data-payout-whats href="https://wa.me/?text=' + encodeURIComponent(summaryText(r)) + '">Mandar resumo no WhatsApp</a></div>';
  }

  function renderHomeSplit(r) {
    const el = $("teacherDueSplit");
    if (!el) return;
    const rows = (r?.teachers || []).filter(t => Number(t.due_all) > 0);
    el.innerHTML = rows.map(t => "<span>" + esc(String(t.name).split(" ")[0]) + " " + money(t.due_all) + "</span>").join(" · ");
    el.hidden = !rows.length;
  }

  async function render() {
    try {
      last = await rpc("get_teacher_payout_report", { p_month: month + "-01" });
      renderReport(last);
      renderHomeSplit(last);
    } catch (error) {
      const box = $("payoutReport");
      if (box) { box.className = "empty"; box.textContent = "Não foi possível carregar o repasse: " + (error?.message || ""); }
    }
  }

  document.addEventListener("click", async event => {
    const nav = event.target.closest("[data-pay-month]");
    if (nav) { month = shiftMonth(month, Number(nav.dataset.payMonth)); if ($("payMonthLabel")) $("payMonthLabel").textContent = cap(monthLabel(month)); render(); return; }
    const pay = event.target.closest("[data-pay-teacher]");
    if (!pay) return;
    if (!confirm("Marcar como pago " + money(pay.dataset.amount) + " para " + pay.dataset.name + " (aulas de " + monthLabel(month) + ")?")) return;
    pay.disabled = true;
    try {
      const res = await rpc("pay_teacher_month", { p_teacher_id: pay.dataset.payTeacher, p_month: month + "-01" });
      toast(pay.dataset.name + ": " + plural(res?.lessons || 0, "aula marcada", "aulas marcadas") + " como paga(s), " + money(res?.amount) + ".");
      document.dispatchEvent(new CustomEvent("kwmt:payouts-changed"));
      await render();
    } catch (error) { toast(error?.message || "Não foi possível marcar como pago."); pay.disabled = false; }
  });
  // Abrir pelo atalho "Professores a pagar" do Início (teclado)
  document.addEventListener("keydown", e => {
    const card = e.target.closest?.(".stat-link");
    if (card && (e.key === "Enter" || e.key === " ")) { e.preventDefault(); card.click(); }
  });

  document.addEventListener("kwmt:dashboard", () => render());
  document.addEventListener("kwmt:tab", e => { if (e.detail === "finance" || e.detail === "home") render(); });
  window.KWMTPayouts = Object.freeze({ render, summaryText: () => last && summaryText(last) });
})();
