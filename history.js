/* KWMT — aba "Histórico" (migration 028): pagamentos e aulas feitas, mês a mês.
 * Pagamentos: tudo que entrou (aulas, pacotes, aluguéis) e saiu (professores, despesas, reembolsos),
 * com estornos marcados. Aulas feitas: aulas realizadas do mês, com alunos, professor e pagamento.
 * Só leitura: para mudar algo, os botões levam à aba certa (Aulas, Financeiro, Aluguel).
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
  const messageOf = e => String(e?.message || e || "Não consegui carregar o histórico.").replace(/^.*?: /, "");

  const MONTHS = ["janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro"];
  const WEEK = ["dom", "seg", "ter", "qua", "qui", "sex", "sáb"];
  const METHOD = { cash: "Dinheiro", pix: "Pix", credit_card: "Cartão de crédito", debit_card: "Cartão de débito", bank_transfer: "Transferência", other: "Outro" };
  const TYPE = { aula: "Aula", pacote: "Pacote", aluguel: "Aluguel", reembolso: "Reembolso", professor: "Professor", despesa: "Despesa" };
  const KIND = { avulsa: "Avulsa", pacote: "Pacote", grupo: "Turma" };
  const spNow = () => new Intl.DateTimeFormat("en-CA", { timeZone: "America/Sao_Paulo" }).format(new Date());
  const shiftMonth = (m, d) => { const [y, mm] = m.split("-").map(Number); return new Date(Date.UTC(y, mm - 1 + d, 1)).toISOString().slice(0, 7); };
  const monthLabel = m => { const [y, mm] = m.split("-").map(Number); return MONTHS[mm - 1] + " de " + y; };
  const cap = t => t.charAt(0).toUpperCase() + t.slice(1);
  const parts = v => {
    const d = new Date(v);
    const f = new Intl.DateTimeFormat("pt-BR", { timeZone: "America/Sao_Paulo", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", hourCycle: "h23" })
      .formatToParts(d).reduce((o, p) => (o[p.type] = p.value, o), {});
    return { day: f.year + "-" + f.month + "-" + f.day, time: f.hour + ":" + f.minute };
  };
  const dayLabel = k => {
    const [y, m, d] = k.split("-").map(Number);
    const w = WEEK[new Date(Date.UTC(y, m - 1, d)).getUTCDay()];
    const today = spNow(), yest = new Date(Date.parse(today + "T12:00:00Z") - 864e5).toISOString().slice(0, 10);
    return (k === today ? "Hoje · " : k === yest ? "Ontem · " : "") + cap(w) + ", " + String(d).padStart(2, "0") + "/" + String(m).padStart(2, "0");
  };
  const fold = s => String(s || "").toLocaleLowerCase("pt-BR").normalize("NFD").replace(/[\u0300-\u036f]/g, "");
  const plural = (n, one, many) => n + " " + (Number(n) === 1 ? one : many);

  let month = spNow().slice(0, 7);
  let view = "pay";          // "pay" | "lessons"
  let payFilter = "all";     // all | in | out | void
  let lessonFilter = "all";  // all | avulsa | pacote | grupo | unpaid
  let teacher = "";
  let query = "";
  let data = null;
  let loading = false;
  const cache = new Map();

  async function load(force) {
    if (!force && cache.has(month)) { data = cache.get(month); render(); return; }
    if (loading) return;
    loading = true;
    const box = $("histList");
    if (box && !data) { box.className = "empty"; box.textContent = "Carregando..."; }
    const want = month;
    try {
      const { data: r, error } = await client.rpc("get_school_history", { p_month: want + "-01" });
      if (error) throw error;
      cache.set(want, r);
      if (want === month) { data = r; render(); }
    } catch (e) {
      if (box) { box.className = "empty"; box.textContent = /get_school_history|function/i.test(messageOf(e)) ? "O histórico ainda não está disponível neste servidor." : messageOf(e); }
    } finally { loading = false; }
  }

  // ------------------------------------------------------------------ cabeçalho do mês e números
  function renderHead() {
    const cur = spNow().slice(0, 7);
    if ($("histMonthLabel")) $("histMonthLabel").textContent = cap(monthLabel(month));
    const next = document.querySelector('[data-hist-shift="1"]');
    if (next) next.disabled = month >= cur;
    document.querySelectorAll("[data-hist-view]").forEach(b => {
      const on = b.dataset.histView === view;
      b.classList.toggle("selected", on); b.setAttribute("aria-selected", String(on));
    });
    const t = data?.totals || {};
    const out = Number(t.teachers_paid || 0) + Number(t.expenses || 0) + Number(t.refunded || 0);
    const net = Number(t.received || 0) - out;
    if ($("histPayCount")) $("histPayCount").textContent = data ? String((data.payments || []).length) : "";
    if ($("histLessonCount")) $("histLessonCount").textContent = data ? String(t.lessons_done || 0) : "";
    const stats = $("histStats");
    if (stats) stats.innerHTML =
      '<article class="stat dark"><small>Entrou no mês</small><strong>' + money(t.received) + "</strong></article>" +
      '<article class="stat"><small>Saiu no mês</small><strong>' + money(out) + '</strong><small class="stat-split">professores ' + money(t.teachers_paid) + " · despesas " + money(t.expenses) +
        (Number(t.refunded) ? " · reembolsos " + money(t.refunded) : "") + "</small></article>" +
      '<article class="stat"><small>Saldo do mês</small><strong class="' + (net < 0 ? "neg" : "") + '">' + money(net) + "</strong></article>" +
      '<article class="stat stat-link" role="button" tabindex="0" data-hist-view="lessons"><small>Aulas feitas</small><strong>' + Number(t.lessons_done || 0) + "</strong>" +
        '<small class="stat-split">' + ["avulsa", "pacote", "grupo"].filter(k => t.lessons_by_kind?.[k]).map(k => KIND[k] + " " + t.lessons_by_kind[k]).join(" · ") + "</small></article>";
  }

  // ------------------------------------------------------------------ pagamentos
  const isIn = p => Number(p.amount) > 0 && !p.voided;
  const isOut = p => Number(p.amount) < 0;
  function payRow(p) {
    const at = parts(p.at);
    const neg = Number(p.amount) < 0;
    const who = p.person || p.detail;
    const sub = [p.person ? p.detail : "", p.method ? METHOD[p.method] || p.method : "", Number(p.fee) > 0 ? "taxa " + money(p.fee) : ""].filter(Boolean).join(" · ");
    return '<div class="item lesson-row hist-pay' + (p.voided ? " is-void" : "") + '">' +
      '<span class="lr-time">' + (p.type === "despesa" ? "" : esc(at.time)) + "</span>" +
      '<div class="lr-body"><strong>' + esc(who) + ' <span class="pill type-' + esc(p.type) + '">' + esc(TYPE[p.type] || p.type) + "</span></strong>" +
      (sub ? "<small>" + esc(sub) + "</small>" : "") +
      (p.voided ? '<span class="pay-tag warn">estornado' + (p.void_reason ? " · " + esc(p.void_reason) : "") + "</span>" : "") + "</div>" +
      '<b class="hist-amount ' + (p.voided ? "void" : neg ? "out" : "in") + '">' + (neg ? "− " : p.voided ? "" : "+ ") + money(Math.abs(Number(p.amount))) + "</b></div>";
  }
  function renderPayments() {
    const all = data?.payments || [];
    const q = fold(query);
    const base = all.filter(p => !q || fold(p.person + " " + p.detail).includes(q));
    const F = [["all", "Tudo", base.length], ["in", "Entradas", base.filter(isIn).length], ["out", "Saídas", base.filter(isOut).length], ["void", "Estornos", base.filter(p => p.voided).length]];
    $("histFilters").innerHTML = F.map(([k, t, n]) => '<button type="button" role="tab" data-hist-filter="' + k + '" class="' + (payFilter === k ? "selected" : "") + '"' + (n || k === "all" ? "" : " disabled") + ">" + t + " <b>" + n + "</b></button>").join("");
    const list = base.filter(p => payFilter === "all" || (payFilter === "in" ? isIn(p) : payFilter === "out" ? isOut(p) : p.voided));
    return byDay(list, p => p.at, payRow, items => {
      const sum = items.reduce((s, p) => s + (p.voided ? 0 : Number(p.amount)), 0);
      return '<span class="' + (sum < 0 ? "neg" : "pos") + '">' + (sum < 0 ? "− " : "+ ") + money(Math.abs(sum)) + "</span>";
    }, all.length ? (q ? "Nada encontrado para “" + esc(query.trim()) + "”." : "Nenhum pagamento neste filtro.") : "Nenhum pagamento em " + monthLabel(month) + ".");
  }

  // ------------------------------------------------------------------ aulas feitas
  const unpaid = l => !l.package && Number(l.paid_count) < Number(l.payers || 1);
  function lessonRow(l) {
    const at = parts(l.starts_at);
    const names = (l.students || []).filter(Boolean);
    const title = names.length > 1 ? names.join(", ") : names[0] || "Aluno";
    const sub = [KIND[l.kind] || "Aula", l.minutes ? l.minutes + " min" : "", l.teacher, l.location].filter(Boolean).join(" · ");
    let payTag;
    if (l.package) payTag = '<span class="pay-tag good">pacote</span>';
    else if (Number(l.payers) > 1) payTag = '<span class="pay-tag ' + (unpaid(l) ? "warn" : "good") + '">' + Number(l.paid_count) + " de " + Number(l.payers) + " pagaram</span>";
    else payTag = '<span class="pay-tag ' + (unpaid(l) ? "warn" : "good") + '">' + (unpaid(l) ? "pagamento pendente" : "pago") + "</span>";
    const teacherTag = l.teacher_amount != null
      ? '<span class="pay-tag ' + (l.teacher_paid ? "good" : "muted") + '">professor ' + money(l.teacher_amount) + (l.teacher_paid ? " · pago" : " · a pagar") + "</span>" : "";
    return '<div class="item lesson-row">' +
      '<span class="lr-time">' + esc(at.time) + "</span>" +
      '<div class="lr-body"><strong>' + esc(title) + (l.amount != null ? " · " + money(l.amount) : "") + "</strong>" +
      "<small>" + esc(sub) + "</small>" +
      '<div class="hist-tags">' + payTag + teacherTag + "</div>" +
      (l.id ? '<button type="button" class="link-button le-link" data-lesson-edit="' + esc(l.id) + '">editar ou apagar</button>' : "") + "</div></div>";
  }
  function renderLessons() {
    const all = data?.lessons || [];
    const counts = new Map();
    all.forEach(l => counts.set(l.teacher || "Sem professor", (counts.get(l.teacher || "Sem professor") || 0) + 1));
    if (teacher && !counts.has(teacher)) teacher = "";
    const tabs = $("histTeachers");
    if (tabs) {
      tabs.hidden = counts.size < 2;
      tabs.innerHTML = '<button type="button" role="tab" data-hist-teacher="" class="' + (teacher ? "" : "selected") + '">Todos <b>' + all.length + "</b></button>" +
        [...counts.keys()].sort((a, b) => counts.get(b) - counts.get(a) || a.localeCompare(b, "pt-BR"))
          .map(n => '<button type="button" role="tab" data-hist-teacher="' + esc(n) + '" class="' + (teacher === n ? "selected" : "") + '">' + esc(n.split(" ")[0]) + " <b>" + counts.get(n) + "</b></button>").join("");
    }
    const q = fold(query);
    const base = all.filter(l => (!teacher || (l.teacher || "Sem professor") === teacher) && (!q || fold((l.students || []).join(" ") + " " + l.teacher).includes(q)));
    const F = [["all", "Todas", base.length], ["avulsa", "Avulsas", base.filter(l => l.kind === "avulsa").length], ["pacote", "Pacote", base.filter(l => l.kind === "pacote").length],
      ["grupo", "Turma", base.filter(l => l.kind === "grupo").length], ["unpaid", "Sem pagamento", base.filter(unpaid).length]];
    $("histFilters").innerHTML = F.map(([k, t, n]) => '<button type="button" role="tab" data-hist-filter="' + k + '" class="' + (lessonFilter === k ? "selected" : "") + (k === "unpaid" && n ? " attention" : "") + '"' + (n || k === "all" ? "" : " disabled") + ">" + t + " <b>" + n + "</b></button>").join("");
    const list = base.filter(l => lessonFilter === "all" || (lessonFilter === "unpaid" ? unpaid(l) : l.kind === lessonFilter));
    return byDay(list, l => l.starts_at, lessonRow, items => "<span>" + plural(items.length, "aula", "aulas") + "</span>",
      all.length ? (q ? "Nenhuma aula de “" + esc(query.trim()) + "”." : "Nenhuma aula neste filtro.") : "Nenhuma aula feita em " + monthLabel(month) + ".");
  }

  function byDay(list, when, row, right, emptyText) {
    if (!list.length) return { empty: true, html: emptyText };
    const days = new Map();
    list.forEach(x => { const k = parts(when(x)).day; if (!days.has(k)) days.set(k, []); days.get(k).push(x); });
    return {
      empty: false,
      html: [...days].map(([k, items]) => '<div class="hist-day"><div class="hist-day-label">' + esc(dayLabel(k)) + right(items) + "</div>" + items.map(row).join("") + "</div>").join(""),
    };
  }

  function render() {
    renderHead();
    const box = $("histList");
    if (!box || !$("histFilters")) return;
    if (view === "pay" && $("histTeachers")) $("histTeachers").hidden = true;
    if (!data) return;
    const r = view === "pay" ? renderPayments() : renderLessons();
    box.className = r.empty ? "empty" : "hist-list";
    box.innerHTML = r.html;
    if ($("histSearch")) $("histSearch").placeholder = view === "pay" ? "Buscar aluno, professor ou despesa…" : "Buscar aluno ou professor…";
  }

  function summaryText() {
    const t = data?.totals || {};
    const out = Number(t.teachers_paid || 0) + Number(t.expenses || 0) + Number(t.refunded || 0);
    const byTeacher = new Map();
    (data?.lessons || []).forEach(l => byTeacher.set(l.teacher || "Sem professor", (byTeacher.get(l.teacher || "Sem professor") || 0) + 1));
    return "Histórico de " + monthLabel(month) + "\n" +
      "Entrou: " + money(t.received) + "\n" +
      "Saiu: " + money(out) + " (professores " + money(t.teachers_paid) + ", despesas " + money(t.expenses) + (Number(t.refunded) ? ", reembolsos " + money(t.refunded) : "") + ")\n" +
      "Saldo do mês: " + money(Number(t.received || 0) - out) + "\n" +
      "Aulas feitas: " + Number(t.lessons_done || 0) +
      (byTeacher.size ? "\n" + [...byTeacher].map(([n, c]) => "• " + n + ": " + plural(c, "aula", "aulas")).join("\n") : "");
  }

  // ------------------------------------------------------------------ eventos
  document.addEventListener("click", async event => {
    const shift = event.target.closest("[data-hist-shift]");
    if (shift && !shift.disabled) {
      const next = shiftMonth(month, Number(shift.dataset.histShift));
      if (next > spNow().slice(0, 7)) return;
      month = next; data = cache.get(month) || null; render(); load(false); return;
    }
    const v = event.target.closest("[data-hist-view]");
    if (v && v.closest("#history")) { view = v.dataset.histView; render(); return; }
    const open = event.target.closest("[data-hist-open]");
    if (open) { view = open.dataset.histOpen === "lessons" ? "lessons" : "pay"; render(); return; }
    const f = event.target.closest("[data-hist-filter]");
    if (f && !f.disabled) { if (view === "pay") payFilter = f.dataset.histFilter; else lessonFilter = f.dataset.histFilter; render(); return; }
    const tt = event.target.closest("[data-hist-teacher]");
    if (tt) { teacher = tt.dataset.histTeacher; render(); return; }
    if (event.target.closest("#histCopy")) {
      if (!data) return;
      try { await navigator.clipboard.writeText(summaryText()); toast("Resumo do mês copiado."); }
      catch (_) { toast("Não consegui copiar neste aparelho."); }
    }
  });
  document.addEventListener("keydown", e => {
    if ((e.key === "Enter" || e.key === " ") && e.target.matches?.("#history .stat-link[data-hist-view]")) { e.preventDefault(); e.target.click(); }
  });
  let timer = null;
  $("histSearch")?.addEventListener("input", e => { clearTimeout(timer); timer = setTimeout(() => { query = e.target.value; render(); }, 150); });

  const visible = () => $("history")?.classList.contains("active");
  document.addEventListener("kwmt:tab", e => { if (e.detail === "history") load(true); });
  // algo mudou em outra aba (pagamento, professor, aula desfeita): o cache fica velho
  for (const ev of ["kwmt:payouts-changed", "kwmt:dashboard"]) document.addEventListener(ev, () => { cache.clear(); if (visible()) load(true); });

  window.KWMTHistory = { load: () => load(true), summaryText };
})();
