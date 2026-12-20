/* KWMT — pagamento dos professores (migrations 021/022).
 * Financeiro → "Pagamento dos professores": uma tabela com cada professor,
 * quantas aulas deu, o total, o que você JÁ PAGOU e o que AINDA DEVE.
 * "Tudo" soma todos os meses; "Por mês" mostra um mês por vez.
 * Tocar no nome abre as aulas daquele professor (pagas com a data, ou a pagar),
 * com "Paguei" para uma aula ou para tudo do professor.
 * No Início, "Professores a pagar" mostra a divisão por professor.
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
  const KIND = { avulsa: "Avulsa", pacote: "Pacote", grupo: "Turma" };
  const spToday = () => new Intl.DateTimeFormat("en-CA", { timeZone: "America/Sao_Paulo" }).format(new Date());
  let month = spToday().slice(0, 7); // AAAA-MM
  let all = true;                    // "Tudo" (todos os meses) é o padrão
  let last = null;
  const open = new Set();            // professores abertos na tabela
  const monthLabel = m => { const [y, mm] = m.split("-").map(Number); return MONTHS[mm - 1] + " de " + y; };
  const cap = t => t.charAt(0).toUpperCase() + t.slice(1);
  const shiftMonth = (m, d) => { const [y, mm] = m.split("-").map(Number); const t = new Date(Date.UTC(y, mm - 1 + d, 1)); return t.toISOString().slice(0, 7); };
  const dayTime = v => { try { return new Date(v).toLocaleString("pt-BR", { timeZone: "America/Sao_Paulo", day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit" }); } catch (_) { return ""; } };
  const dayOnly = v => { try { return new Date(v).toLocaleDateString("pt-BR", { timeZone: "America/Sao_Paulo", day: "2-digit", month: "2-digit" }); } catch (_) { return ""; } };
  const plural = (n, one, many) => n + " " + (Number(n) === 1 ? one : many);
  const first = n => String(n || "").split(" ")[0];
  const periodText = () => all ? "todos os meses" : monthLabel(month);

  function summaryText(r) {
    const rows = (r.teachers || []).filter(t => Number(t.lessons) > 0);
    return "Pagamento dos professores (" + periodText() + "):\n" + rows.map(t =>
      "• " + t.name + ": " + plural(t.lessons, "aula", "aulas") + " = " + money(t.total) +
      " · pago " + money(t.paid) + " · falta " + money(t.due)).join("\n") +
      "\nTotal: " + money(r.total) + " · pago " + money(r.paid) + " · falta " + money(r.due);
  }

  function lessonLine(i) {
    return '<div class="payout-line"><span>' + esc(dayTime(i.starts_at)) + " · " + esc(KIND[i.kind] || "Aula") +
      (i.kind === "grupo" && Number(i.students) > 1 ? " de " + Number(i.students) : "") + (i.student ? " · " + esc(i.student) : "") + "</span>" +
      "<b>" + money(i.amount) + "</b>" +
      (i.paid
        ? '<small class="ok">pago ' + esc(dayOnly(i.paid_at)) + '</small><button class="link-button" type="button" data-payout="' + esc(i.lesson_id) + '" data-paid="0">desfazer</button>'
        : '<small>a pagar</small><button class="link-button" type="button" data-payout="' + esc(i.lesson_id) + '" data-paid="1">paguei</button>') +
      "</div>";
  }

  function renderReport(r) {
    const box = $("payoutReport");
    if (!box) return;
    if ($("payMonthNav")) $("payMonthNav").hidden = all;
    if ($("payMonthLabel")) $("payMonthLabel").textContent = cap(monthLabel(month));
    document.querySelectorAll("[data-pay-mode]").forEach(b => {
      const on = (b.dataset.payMode === "all") === all;
      b.classList.toggle("selected", on); b.setAttribute("aria-pressed", String(on));
    });
    const rows = (r.teachers || []).filter(t => Number(t.lessons) > 0 || Number(t.due_all) > 0);
    if (!rows.length) {
      box.className = "empty";
      box.textContent = "Nenhuma aula concluída em " + periodText() + ".";
      return;
    }
    box.className = "";
    box.innerHTML =
      '<table class="kw-table pay-table"><thead><tr><th>Professor</th><th>Total</th><th>Já paguei</th><th>Devo</th></tr></thead><tbody>' +
      rows.map(t => {
        const id = String(t.teacher_id);
        const isOpen = open.has(id);
        const settled = Number(t.due) <= 0 && Number(t.paid) > 0;
        const before = Number(t.due_all) - Number(t.due);
        return '<tr class="pay-row' + (isOpen ? " open" : "") + '" data-pay-toggle="' + esc(id) + '" tabindex="0" role="button" aria-expanded="' + isOpen + '">' +
          "<td><b>" + esc(t.name) + "</b><small>" + plural(t.lessons, "aula", "aulas") +
          (Number(t.lessons_paid) > 0 ? " · " + t.lessons_paid + " paga" + (Number(t.lessons_paid) === 1 ? "" : "s") : "") + " ▾</small></td>" +
          "<td>" + money(t.total) + "</td>" +
          '<td class="paid">' + money(t.paid) + (t.last_paid_at ? "<small>em " + esc(dayOnly(t.last_paid_at)) + "</small>" : "") + "</td>" +
          '<td class="due">' + (settled ? '<span class="pill good">pago ✓</span>' : "<b>" + money(t.due) + "</b>") + "</td></tr>" +
          (isOpen ? '<tr class="pay-detail"><td colspan="4">' +
            (before > 0.004 ? '<p class="sub warn-text">+ ' + money(before) + " de outros meses ainda em aberto (veja em “Tudo”)</p>" : "") +
            (Number(t.due) > 0 ? '<button class="primary" type="button" data-pay-teacher="' + esc(id) + '" data-name="' + esc(t.name) + '" data-amount="' + Number(t.due) + '">Paguei ' + money(t.due) + " a " + esc(first(t.name)) + "</button>" : "") +
            (t.items?.length ? '<div class="payout-items">' + t.items.map(lessonLine).join("") + "</div>" : '<p class="sub">Nenhuma aula concluída neste período.</p>') +
            "</td></tr>" : "");
      }).join("") +
      "</tbody><tfoot><tr><td>Todos <small>" + plural(r.lessons ?? rows.reduce((n, t) => n + Number(t.lessons), 0), "aula", "aulas") + "</small></td>" +
      "<td>" + money(r.total) + "</td><td>" + money(r.paid) + "</td><td><b>" + money(r.due) + "</b></td></tr></tfoot></table>" +
      '<div class="invite-actions"><a class="secondary" target="_blank" rel="noopener" data-payout-whats href="https://wa.me/?text=' + encodeURIComponent(summaryText(r)) + '">Mandar resumo no WhatsApp</a></div>';
  }

  function renderHomeSplit(r) {
    const el = $("teacherDueSplit");
    if (!el) return;
    const rows = (r?.teachers || []).filter(t => Number(t.due_all) > 0);
    el.innerHTML = rows.map(t => "<span>" + esc(first(t.name)) + " " + money(t.due_all) + "</span>").join(" · ");
    el.hidden = !rows.length;
  }

  async function render() {
    try {
      last = await rpc("get_teacher_payout_report", { p_month: month + "-01", p_all: all });
      renderReport(last);
      renderHomeSplit(last);
    } catch (error) {
      const box = $("payoutReport");
      if (box) { box.className = "empty"; box.textContent = "Não foi possível carregar o pagamento dos professores: " + (error?.message || ""); }
    }
  }

  function toggleRow(row) {
    const id = row.dataset.payToggle;
    if (open.has(id)) open.delete(id); else open.add(id);
    if (last) renderReport(last);
  }

  document.addEventListener("click", async event => {
    const mode = event.target.closest("[data-pay-mode]");
    if (mode) { all = mode.dataset.payMode === "all"; render(); return; }
    const nav = event.target.closest("[data-pay-month]");
    if (nav) { month = shiftMonth(month, Number(nav.dataset.payMonth)); if ($("payMonthLabel")) $("payMonthLabel").textContent = cap(monthLabel(month)); render(); return; }
    const row = event.target.closest("[data-pay-toggle]");
    if (row) { toggleRow(row); return; }
    const pay = event.target.closest("[data-pay-teacher]");
    if (!pay) return;
    if (!confirm("Marcar como pago " + money(pay.dataset.amount) + " para " + pay.dataset.name + " (" + periodText() + ")?")) return;
    pay.disabled = true;
    try {
      const res = await rpc("pay_teacher_month", { p_teacher_id: pay.dataset.payTeacher, p_month: month + "-01", p_all: all });
      toast(pay.dataset.name + ": " + plural(res?.lessons || 0, "aula marcada", "aulas marcadas") + " como paga(s), " + money(res?.amount) + ".");
      document.dispatchEvent(new CustomEvent("kwmt:payouts-changed"));
      await render();
    } catch (error) { toast(error?.message || "Não foi possível marcar como pago."); pay.disabled = false; }
  });
  document.addEventListener("keydown", e => {
    const card = e.target.closest?.(".stat-link");
    if (card && (e.key === "Enter" || e.key === " ")) { e.preventDefault(); card.click(); return; }
    const row = e.target.closest?.("[data-pay-toggle]");
    if (row && (e.key === "Enter" || e.key === " ")) { e.preventDefault(); toggleRow(row); }
  });

  document.addEventListener("kwmt:dashboard", () => render());
  document.addEventListener("kwmt:tab", e => { if (e.detail === "finance" || e.detail === "home") render(); });
  window.KWMTPayouts = Object.freeze({ render, summaryText: () => last && summaryText(last) });
})();
