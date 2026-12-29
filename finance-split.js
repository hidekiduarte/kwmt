/* KWMT — Financeiro: separação entre AULAS e ALUGUEL DE PRANCHAS, e a junção de tudo.
 * Só leitura: usa get_owner_dashboard (já existente) e list_rentals (aluguel, migration 023).
 * Não grava nada no banco.
 *  • Aulas: recebido com aulas e pacotes − remuneração dos professores = lucro das aulas.
 *  • Aluguel: recebido com aluguel (não tem professor, então é lucro inteiro).
 *  • Junção: soma dos dois e, no modo "Tudo", menos as despesas lançadas.
 */
(() => {
  "use strict";
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  if (!cfg.url || !cfg.publishableKey || !window.supabase?.createClient) return;
  const client = window.supabase.createClient(cfg.url, cfg.publishableKey, {
    auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
  });
  const $ = id => document.getElementById(id);
  const money = v => new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(Number(v) || 0);
  const spDate = d => new Intl.DateTimeFormat("en-CA", { timeZone: "America/Sao_Paulo" }).format(d);
  const MONTHS = ["janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro"];
  async function rpc(name, args) {
    const { data, error } = await client.rpc(name, args || {});
    if (error) throw error;
    return data;
  }

  let mode = "month";             // "month" | "all"
  let monthOffset = 0;            // 0 = mês atual, -1 = mês passado...
  let rentalsAll = null;          // total de aluguel recebido desde o início
  let loading = 0;

  function refDate() {
    const now = new Date(spDate(new Date()) + "T12:00:00");
    now.setDate(1); now.setMonth(now.getMonth() + monthOffset);
    return now;
  }

  // custo de professores das aulas de um mês (as aulas concluídas vêm em "payouts", com a data)
  function teacherCostInMonth(d, ym) {
    return (d.payouts || []).reduce((s, p) => s + (String(spDate(new Date(p.starts_at))).slice(0, 7) === ym ? Number(p.amount) || 0 : 0), 0);
  }

  async function rentalsReceivedAllTime() {
    if (rentalsAll !== null) return rentalsAll;
    // o aluguel passou a ser registrado em dezembro de 2026; a consulta aceita até 400 dias por vez,
    // então somamos janelas de 400 dias, de hoje para trás, até antes desse início.
    const START = new Date("2026-11-01T12:00:00");
    let to = new Date(spDate(new Date()) + "T12:00:00"), total = 0;
    while (to >= START) {
      const from = new Date(to); from.setDate(from.getDate() - 399);
      const r = await rpc("list_rentals", { p_from: spDate(from), p_to: spDate(to) });
      total += Number(r?.received) || 0;
      to = new Date(from); to.setDate(to.getDate() - 1);
    }
    rentalsAll = total;
    return total;
  }

  function bar(lessons, rentals) {
    const sum = Math.max(lessons, 0) + Math.max(rentals, 0);
    const pl = sum > 0 ? Math.round((Math.max(lessons, 0) / sum) * 100) : 50;
    return '<div class="fs-bar" role="img" aria-label="Aulas ' + pl + '% e aluguel ' + (100 - pl) + '% do que entrou">' +
      '<span class="fs-bar-l" style="width:' + pl + '%"><b>' + (sum > 0 ? pl + "%" : "") + '</b></span>' +
      '<span class="fs-bar-r" style="width:' + (100 - pl) + '%"><b>' + (sum > 0 ? (100 - pl) + "%" : "") + '</b></span></div>';
  }

  function row(label, value, cls) {
    return '<div class="fs-row ' + (cls || "") + '"><span>' + label + '</span><b>' + value + '</b></div>';
  }

  async function render() {
    const box = $("financeSplitBody");
    if (!box) return;
    const my = ++loading;
    box.classList.add("fs-loading");
    try {
      const ref = refDate();
      const ym = ref.getFullYear() + "-" + String(ref.getMonth() + 1).padStart(2, "0");
      let lessonsIn, rentalsIn, teacherCost, expenses, title;
      if (mode === "month") {
        const d = await rpc("get_owner_dashboard", { p_reference: ym + "-15" });
        rentalsIn = Number(d.rentals_month) || 0;
        lessonsIn = (Number(d.received_month) || 0) - rentalsIn;
        teacherCost = teacherCostInMonth(d, ym);
        expenses = Number(d.expenses_month) || 0;
        title = MONTHS[ref.getMonth()].replace(/^./, c => c.toUpperCase()) + " de " + ref.getFullYear();
      } else {
        const [d, rAll] = await Promise.all([rpc("get_owner_dashboard", { p_reference: null }), rentalsReceivedAllTime()]);
        rentalsIn = rAll;
        lessonsIn = (Number(d.received_total) || 0) - rentalsIn;
        teacherCost = (Number(d.teacher_due) || 0) + (Number(d.teacher_paid) || 0);
        expenses = Number(d.expenses_total) || 0;
        title = "Desde o início";
      }
      if (my !== loading) return;
      const lessonsProfit = lessonsIn - teacherCost;
      const total = lessonsIn + rentalsIn;
      const profit = lessonsProfit + rentalsIn;
      $("fsTitle").textContent = title;
      $("fsPrev").hidden = $("fsNext").hidden = mode !== "month";
      $("fsNext").disabled = monthOffset >= 0;
      box.innerHTML =
        bar(lessonsIn, rentalsIn) +
        '<div class="fs-grid">' +
          '<article class="fs-card fs-lessons"><p class="eyebrow">AULAS</p>' +
            row("Recebido com aulas e pacotes", money(lessonsIn)) +
            row("Remuneração dos professores", "− " + money(teacherCost), "neg") +
            row("Lucro das aulas", money(lessonsProfit), "big") +
          '</article>' +
          '<article class="fs-card fs-rentals"><p class="eyebrow">ALUGUEL DE PRANCHAS</p>' +
            row("Recebido com aluguel", money(rentalsIn)) +
            row("Custo de professor", "não tem", "muted") +
            row("Lucro do aluguel", money(rentalsIn), "big") +
          '</article>' +
          '<article class="fs-card fs-total"><p class="eyebrow">JUNÇÃO DE TUDO</p>' +
            row("Total recebido (aulas + aluguel)", money(total)) +
            row("Lucro somado (aulas + aluguel)", money(profit)) +
            row("Despesas lançadas", "− " + money(expenses), "neg") +
            row("Resultado final", money(profit - expenses), "big") +
          '</article>' +
        '</div>' +
        '<p class="note">Lucro das aulas = recebido com aulas − remuneração dos professores das aulas ' +
        (mode === "month" ? "feitas no mês" : "concluídas (paga ou ainda devida)") +
        '. O aluguel não tem professor, então entra inteiro. Só conta aluguel pago (cancelado não entra).</p>';
    } catch (e) {
      if (my !== loading) return;
      console.error("[KWMT aulas × aluguel]", e);
      box.innerHTML = '<p class="empty">Não foi possível carregar a separação agora. Tente de novo em instantes.</p>';
    } finally {
      if (my === loading) box.classList.remove("fs-loading");
    }
  }

  function mount() {
    const anchor = document.querySelector("#finance .stats");
    if (!anchor || $("financeSplit")) return;
    anchor.insertAdjacentHTML("afterend",
      '<div class="panel fs-panel" id="financeSplit"><p class="eyebrow">AULAS × ALUGUEL</p>' +
      '<h2>De onde vem o dinheiro</h2>' +
      '<div class="fs-head"><div class="seg" role="tablist" aria-label="Período da separação">' +
        '<button type="button" class="selected" aria-pressed="true" data-fs-mode="month">Mês</button>' +
        '<button type="button" aria-pressed="false" data-fs-mode="all">Tudo</button></div>' +
        '<div class="fs-month"><button type="button" class="secondary" id="fsPrev" aria-label="Mês anterior">‹</button>' +
        '<strong id="fsTitle">…</strong>' +
        '<button type="button" class="secondary" id="fsNext" aria-label="Próximo mês">›</button></div></div>' +
      '<div id="financeSplitBody"><p class="empty">Carregando...</p></div></div>');
    $("financeSplit").addEventListener("click", e => {
      const m = e.target.closest("[data-fs-mode]");
      if (m) {
        mode = m.dataset.fsMode;
        $("financeSplit").querySelectorAll("[data-fs-mode]").forEach(b => { const on = b === m; b.classList.toggle("selected", on); b.setAttribute("aria-pressed", on); });
        render(); return;
      }
      if (e.target.closest("#fsPrev")) { monthOffset--; render(); }
      if (e.target.closest("#fsNext") && monthOffset < 0) { monthOffset++; render(); }
    });
  }

  function visible() { return $("finance")?.classList.contains("active"); }
  let pending = true;
  function maybeRender() { if (visible()) { pending = false; render(); } else pending = true; }

  document.addEventListener("DOMContentLoaded", () => {
    mount();
    // carrega quando a aba Financeiro abre e sempre que o painel do dono atualiza (pagamento, aluguel etc.)
    const fin = $("finance");
    if (fin) new MutationObserver(() => { if (visible() && pending) { pending = false; render(); } }).observe(fin, { attributes: true, attributeFilter: ["class"] });
    document.addEventListener("kwmt:dashboard", () => { rentalsAll = null; maybeRender(); });
  });
})();
