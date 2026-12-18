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
  const esc = v => String(v ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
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
    ["pix|direct", "Pix da escola (sem taxa)"],
    ["cash|direct", "Dinheiro"],
    ["credit_card|mp_tap", "Mercado Pago · celular · crédito"],
    ["debit_card|mp_tap", "Mercado Pago · celular · débito"],
    ["credit_card|mp_link", "Mercado Pago · link · cartão"],
    ["pix|mp_link", "Mercado Pago · link · Pix"],
    ["bank_transfer|direct", "Transferência"],
    ["other|direct", "Outro"]
  ];
  const LABEL = Object.fromEntries(OPTIONS);
  // Escolha do dono (migration 014): formas ligadas, parcelas máximas e Pix da escola.
  let settings = null, settingsAt = 0, settingsLoading = null;
  async function loadSettings(force) {
    if (!force && settings && Date.now() - settingsAt < 60000) return settings;
    if (!settingsLoading) settingsLoading = rpc("get_payment_settings").then(s => { settings = s; settingsAt = Date.now(); return s; }).finally(() => { settingsLoading = null; });
    return settingsLoading;
  }
  const enabledOptions = () => {
    const on = settings?.enabled_methods;
    return Array.isArray(on) ? OPTIONS.filter(([v]) => on.includes(v)) : OPTIONS;
  };
  const maxInstallments = () => Math.max(1, Math.min(12, Number(settings?.max_installments || 2)));
  const optionsHTML = (selected) => {
    const list = enabledOptions();
    const pick = list.some(([v]) => v === selected) ? selected : (list[0] || [])[0];
    return list.map(([v, t]) => '<option value="' + v + '"' + (v === pick ? " selected" : "") + ">" + t + "</option>").join("");
  };
  const installmentsHTML = () =>
    Array.from({ length: maxInstallments() }, (_, i) => '<option value="' + (i + 1) + '">' + (i === 0 ? "À vista" : (i + 1) + "x") + "</option>").join("");
  const PIX_TYPE = { cpf: "CPF", cnpj: "CNPJ", email: "e-mail", phone: "celular", random: "chave aleatória" };
  const pixHTML = () => {
    if (!settings || (!settings.pix_key && !settings.pix_link)) return " Cadastre a chave ou o link de Pix da escola em Ajustes para copiar daqui.";
    let out = "";
    if (settings.pix_key) out += '<br>Pix da escola (' + PIX_TYPE[settings.pix_key_type] + '): <b>' + esc(settings.pix_key) + "</b>" +
      (settings.pix_holder ? " · " + esc(settings.pix_holder) : "") +
      ' <button type="button" class="chip" data-copy-pix="' + esc(settings.pix_key) + '">Copiar chave</button>';
    if (settings.pix_link) out += ' <a class="chip" href="' + esc(settings.pix_link) + '" target="_blank" rel="noopener">Abrir link do Pix</a>' +
      ' <button type="button" class="chip" data-copy-pix="' + esc(settings.pix_link) + '">Copiar link</button>';
    return out;
  };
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
    if (rate <= 0) return { amount, rate: 0, charged: amount, fee: 0, net: amount, installments: inst, channel, method, value };
    const charged = Math.ceil((amount / (1 - rate / 100)) * 100 - 1e-6) / 100;
    const fee = Math.round(charged * rate) / 100;
    return { amount, rate, charged, fee, net: Math.round((charged - fee) * 100) / 100, installments: inst, channel, method, value };
  }
  const quoteText = q => {
    if (!q) return "";
    if (q.rate <= 0) return "Sem taxa: o aluno paga " + money(q.amount) + "." + (q.value === "pix|direct" ? pixHTML() : "");
    return "Cobre do aluno <strong>" + money(q.charged) + "</strong>" +
      (q.installments > 1 ? " (" + q.installments + "x de " + money(q.charged / q.installments) + ", sem juros extras)" : "") +
      ". Taxa do Mercado Pago: " + money(q.fee) + " (" + pct(q.rate) + "). A escola recebe " + money(q.net) + ".";
  };

  // ---------------------------------------------------------------- liga um formulário
  // methodSelect: <select> de forma; instWrap/instSelect: parcelas; quoteEl: onde mostrar a conta;
  // amount(): valor cheio; paidSelect (opcional): só mostra quando "pago".
  function attach({ methodSelect, instWrap, instSelect, quoteEl, amount, paidSelect }) {
    if (!methodSelect) return null;
    const fillOptions = () => {
      methodSelect.innerHTML = optionsHTML(methodSelect.value);
      if (instSelect) { const keep = instSelect.value; instSelect.innerHTML = installmentsHTML(); if ([...instSelect.options].some(o => o.value === keep)) instSelect.value = keep; }
    };
    fillOptions();
    loadSettings().then(() => { fillOptions(); update(); }).catch(() => {});
    document.addEventListener("kwmt:payment-settings", () => { fillOptions(); update(); });
    const update = async () => {
      const { method, channel } = parse(methodSelect.value);
      const needsInst = channel === "mp_tap" && method === "credit_card";
      if (instWrap) instWrap.hidden = !needsInst || (paidSelect && paidSelect.value !== "paid");
      if (!quoteEl) return;
      if (paidSelect && paidSelect.value !== "paid") { quoteEl.hidden = true; return; }
      try { await Promise.all([loadRates(), loadSettings()]); } catch (_) { quoteEl.hidden = true; return; }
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

  document.addEventListener("click", async event => {
    const b = event.target.closest("[data-copy-pix]");
    if (!b) return;
    try { await navigator.clipboard.writeText(b.dataset.copyPix); toast("Copiado. Cole na conversa com o aluno."); }
    catch (_) { toast(b.dataset.copyPix); }
  });

  // ---------------------------------------------------------------- Ajustes: formas de pagamento + Pix da escola
  async function renderPaySettings() {
    const form = $("paySettingsForm");
    if (!form) return;
    try {
      const s = await loadSettings(true);
      $("payMethods").innerHTML = OPTIONS.map(([v, t]) =>
        '<label class="check-row"><input type="checkbox" value="' + v + '"' + (s.enabled_methods.includes(v) ? " checked" : "") + "><span>" + t + "</span></label>").join("");
      $("payMaxInstallments").innerHTML = Array.from({ length: 12 }, (_, i) =>
        '<option value="' + (i + 1) + '"' + (i + 1 === Number(s.max_installments) ? " selected" : "") + ">" + (i === 0 ? "Só à vista" : "Até " + (i + 1) + "x") + "</option>").join("");
      $("pixKeyType").value = s.pix_key_type || "";
      $("pixKey").value = s.pix_key || "";
      $("pixHolder").value = s.pix_holder || "";
      $("pixLink").value = s.pix_link || "";
    } catch (error) { toast(error?.message || "Não foi possível carregar as formas de pagamento."); }
  }
  $("paySettingsForm")?.addEventListener("submit", async event => {
    event.preventDefault();
    const button = $("paySettingsForm").querySelector('button[type="submit"]');
    button.disabled = true;
    try {
      settings = await rpc("save_payment_settings", { p: {
        enabled_methods: [...$("payMethods").querySelectorAll("input:checked")].map(i => i.value),
        max_installments: Number($("payMaxInstallments").value),
        pix_key_type: $("pixKeyType").value || null,
        pix_key: $("pixKey").value.trim() || null,
        pix_holder: $("pixHolder").value.trim() || null,
        pix_link: $("pixLink").value.trim() || null
      } });
      settingsAt = Date.now();
      toast("Formas de pagamento salvas.");
      document.dispatchEvent(new CustomEvent("kwmt:payment-settings"));
      await Promise.all([renderPaySettings(), renderFeeSettings()]);
    } catch (error) { toast(error?.message || "Não foi possível salvar."); }
    finally { button.disabled = false; }
  });

  // ---------------------------------------------------------------- Ajustes: taxas editáveis
  const CHANNEL_LABEL = { mp_tap: "Celular como maquininha (Tap)", mp_link: "Link de pagamento" };
  const ROW_LABEL = r => r.method === "debit_card" ? "Débito" : r.method === "pix" ? "Pix" :
    (r.channel === "mp_link" ? "Cartão de crédito" : r.installments === 1 ? "Crédito à vista" : "Crédito " + r.installments + "x");
  async function renderFeeSettings() {
    const target = $("feeSettings");
    if (!target) return;
    try {
      const [allRows] = await Promise.all([loadRates(true), loadSettings()]);
      const rows = allRows.filter(r => Number(r.installments) <= maxInstallments());
      const groups = ["mp_tap", "mp_link"].map(ch => {
        const list = rows.filter(r => r.channel === ch);
        if (!list.length) return "";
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
    if (e.detail === "settings") { renderPaySettings(); renderFeeSettings(); }
    if (e.detail === "finance") renderFeeSummary();
  });
  client.auth.getSession().then(({ data }) => { if (data.session) { loadRates().catch(() => {}); loadSettings().then(() => document.dispatchEvent(new CustomEvent("kwmt:payment-settings"))).catch(() => {}); } });

  window.KWMTPayments = Object.freeze({ OPTIONS, LABEL, optionsHTML, installmentsHTML, parse, loadRates, loadSettings, maxInstallments, quote, quoteText, attach, renderFeeSettings, renderFeeSummary, renderPaySettings });
})();
