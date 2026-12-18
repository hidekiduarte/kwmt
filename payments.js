/* KWMT — cobrança com taxas do Mercado Pago (migration 013).
 * A taxa é repassada ao aluno: cobrado = valor / (1 - taxa), arredondado para cima.
 * A escola recebe o valor cheio da aula/pacote. O banco recalcula e guarda tudo;
 * esta tela só mostra a conta antes de salvar.
 *
 * Valor das opções de forma de pagamento: "método|canal"
 *   direct  = Pix na chave da escola, dinheiro, transferência (sem taxa)
 *   mp_tap  = celular como maquininha (Point Tap / Tap to Pay)
 *   mp_link = link de pagamento do Mercado Pago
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
  const pct = v => Number(v).toLocaleString("pt-BR", { minimumFractionDigits: 2, maximumFractionDigits: 2 }) + "%";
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

  const OPTIONS = [
    ["pix|direct", "Pix na chave da escola (sem taxa)"],
    ["cash|direct", "Dinheiro"],
    ["credit_card|mp_tap", "Mercado Pago · celular · crédito"],
    ["debit_card|mp_tap", "Mercado Pago · celular · débito"],
    ["credit_card|mp_link", "Mercado Pago · link · cartão"],
    ["pix|mp_link", "Mercado Pago · link · Pix"],
    ["bank_transfer|direct", "Transferência"],
    ["other|direct", "Outro"]
  ];
  const LABEL = Object.fromEntries(OPTIONS);
  const optionsHTML = (selected = "pix|direct") =>
    OPTIONS.map(([v, t]) => '<option value="' + v + '"' + (v === selected ? " selected" : "") + ">" + t + "</option>").join("");
  const installmentsHTML = () =>
    Array.from({ length: 12 }, (_, i) => '<option value="' + (i + 1) + '">' + (i === 0 ? "À vista" : (i + 1) + "x") + "</option>").join("");
  const parse = value => {
    const [method, channel] = String(value || "pix|direct").split("|");
    return { method, channel: channel || "direct" };
  };

  // ---------------------------------------------------------------- taxas (cache)
  let rates = null, ratesAt = 0, loading = null;
  async function loadRates(force) {
    if (!force && rates && Date.now() - ratesAt < 60000) return rates;
    if (!loading) loading = rpc("get_payment_fees").then(rows => { rates = rows || []; ratesAt = Date.now(); return rates; }).finally(() => { loading = null; });
    return loading;
  }
  const rateFor = (channel, method, installments) => {
    if (channel === "direct") return 0;
    const row = (rates || []).find(r => r.channel === channel && r.method === method && Number(r.installments) === Number(installments || 1));
    return row ? Number(row.rate) : null;
  };
  // Mesma conta do banco (compute_payment_quote).
  function quote(amount, value, installments) {
    const { method, channel } = parse(value);
    amount = Math.round(Number(amount) * 100) / 100;
    if (!(amount > 0)) return null;
    const inst = channel === "mp_tap" && method === "credit_card" ? Number(installments || 1) : 1;
    const rate = rateFor(channel, method, inst);
    if (rate == null) return null;
    if (rate <= 0) return { amount, rate: 0, charged: amount, fee: 0, net: amount, installments: inst, channel, method };
    const charged = Math.ceil((amount / (1 - rate / 100)) * 100 - 1e-6) / 100;
    const fee = Math.round(charged * rate) / 100;
    return { amount, rate, charged, fee, net: Math.round((charged - fee) * 100) / 100, installments: inst, channel, method };
  }
  const quoteText = q => {
    if (!q) return "";
    if (q.rate <= 0) return "Sem taxa: o aluno paga " + money(q.amount) + ".";
    return "Cobre do aluno <strong>" + money(q.charged) + "</strong>" +
      (q.installments > 1 ? " (" + q.installments + "x de " + money(q.charged / q.installments) + ", sem juros extras)" : "") +
      ". Taxa do Mercado Pago: " + money(q.fee) + " (" + pct(q.rate) + "). A escola recebe " + money(q.net) + ".";
  };

  // ---------------------------------------------------------------- liga um formulário
  // methodSelect: <select> de forma; instWrap/instSelect: parcelas; quoteEl: onde mostrar a conta;
  // amount(): valor cheio; paidSelect (opcional): só mostra quando "pago".
  function attach({ methodSelect, instWrap, instSelect, quoteEl, amount, paidSelect }) {
    if (!methodSelect) return null;
    if (!methodSelect.querySelector('option[value*="|"]')) methodSelect.innerHTML = optionsHTML();
    if (instSelect && !instSelect.options.length) instSelect.innerHTML = installmentsHTML();
    const update = async () => {
      const { method, channel } = parse(methodSelect.value);
      const needsInst = channel === "mp_tap" && method === "credit_card";
      if (instWrap) instWrap.hidden = !needsInst || (paidSelect && paidSelect.value !== "paid");
      if (!quoteEl) return;
      if (paidSelect && paidSelect.value !== "paid") { quoteEl.hidden = true; return; }
      try { await loadRates(); } catch (_) { quoteEl.hidden = true; return; }
      const q = quote(amount(), methodSelect.value, instSelect?.value);
      quoteEl.hidden = !q;
      quoteEl.innerHTML = q ? quoteText(q) : "";
    };
    [methodSelect, instSelect, paidSelect].forEach(el => el && el.addEventListener("change", update));
    return { update, values: () => {
      const { method, channel } = parse(methodSelect.value);
      const inst = channel === "mp_tap" && method === "credit_card" ? Number(instSelect?.value || 1) : 1;
      return { method, channel, installments: inst };
    } };
  }

  // ---------------------------------------------------------------- Ajustes: taxas editáveis
  const CHANNEL_LABEL = { mp_tap: "Celular como maquininha (Tap)", mp_link: "Link de pagamento" };
  const ROW_LABEL = r => r.method === "debit_card" ? "Débito" : r.method === "pix" ? "Pix" :
    (r.channel === "mp_link" ? "Cartão de crédito" : r.installments === 1 ? "Crédito à vista" : "Crédito " + r.installments + "x");
  async function renderFeeSettings() {
    const target = $("feeSettings");
    if (!target) return;
    try {
      const rows = await loadRates(true);
      const groups = ["mp_tap", "mp_link"].map(ch => {
        const list = rows.filter(r => r.channel === ch);
        return '<div class="fee-group"><h3>' + CHANNEL_LABEL[ch] + "</h3>" + list.map(r =>
          '<label class="fee-row"><span>' + ROW_LABEL(r) + (r.custom ? ' <span class="pill warn">ajustada</span>' : "") + "</span>" +
          '<input type="number" min="0" max="49.99" step="0.01" inputmode="decimal" value="' + Number(r.rate) + '"' +
          ' data-fee="' + r.channel + "|" + r.method + "|" + r.installments + '" data-default="' + Number(r.default_rate) + '"><b>%</b></label>'
        ).join("") + (ch === "mp_link"
          ? '<p class="note">Prazo do dinheiro no link (cartão): <button type="button" class="chip" data-link-rate="4.98">Na hora 4,98%</button> <button type="button" class="chip" data-link-rate="4.48">14 dias 4,48%</button> <button type="button" class="chip" data-link-rate="3.99">30 dias 3,99%</button></p>'
          : "") + "</div>";
      }).join("");
      target.className = "";
      target.innerHTML = groups;
    } catch (error) {
      target.className = "empty";
      target.textContent = "Não foi possível carregar as taxas: " + (error?.message || "");
    }
  }
  $("feeSettings")?.addEventListener("click", event => {
    const b = event.target.closest("[data-link-rate]");
    if (!b) return;
    const input = $("feeSettings").querySelector('[data-fee="mp_link|credit_card|1"]');
    if (input) input.value = b.dataset.linkRate;
  });
  $("feeForm")?.addEventListener("submit", async event => {
    event.preventDefault();
    const button = $("feeForm").querySelector('button[type="submit"]');
    button.disabled = true;
    try {
      const payload = [...$("feeSettings").querySelectorAll("[data-fee]")].map(input => {
        const [channel, method, installments] = input.dataset.fee.split("|");
        return { channel, method, installments: Number(installments), rate: Number(String(input.value).replace(",", ".")) };
      });
      await rpc("save_payment_fees", { p_rates: payload });
      toast("Taxas salvas. As próximas cobranças já usam esses valores.");
      await renderFeeSettings();
    } catch (error) { toast(error?.message || "Não foi possível salvar as taxas."); }
    finally { button.disabled = false; }
  });
  $("feeReset")?.addEventListener("click", () => {
    $("feeSettings")?.querySelectorAll("[data-fee]").forEach(i => { i.value = i.dataset.default; });
    toast("Taxas padrão preenchidas. Toque em Salvar taxas para confirmar.");
  });

  // ---------------------------------------------------------------- Financeiro: resumo do mês
  async function renderFeeSummary() {
    const target = $("feeSummary");
    if (!target) return;
    try {
      const s = await rpc("get_payment_fee_summary", { p_reference: new Date().toLocaleDateString("en-CA") });
      target.className = "";
      target.innerHTML = Number(s.card_payments) > 0
        ? "<strong>" + s.card_payments + " pagamento(s) pelo Mercado Pago neste mês.</strong><div class=\"sub\">Alunos pagaram " + money(s.charged_total) +
          " · taxas " + money(s.fees_total) + " (repassadas aos alunos) · a escola recebeu " + money(s.school_total) + " no total do mês.</div>"
        : "Nenhum pagamento pelo Mercado Pago neste mês.";
    } catch (error) {
      target.className = "empty";
      target.textContent = "Não foi possível carregar o resumo: " + (error?.message || "");
    }
  }

  document.addEventListener("kwmt:tab", e => {
    if (e.detail === "settings") renderFeeSettings();
    if (e.detail === "finance") renderFeeSummary();
  });
  client.auth.getSession().then(({ data }) => { if (data.session) loadRates().catch(() => {}); });

  window.KWMTPayments = Object.freeze({ OPTIONS, LABEL, optionsHTML, installmentsHTML, parse, loadRates, quote, quoteText, attach, renderFeeSettings, renderFeeSummary });
})();
