/* KWMT — aluguel de prancha, SUP e outros equipamentos (migration 023).
 * Aba "Aluguel":
 *  • Na rua agora: quem está com equipamento, até quando, devolução e receber.
 *  • Novo aluguel: equipamento, por hora ou diária, quantidade, cliente, valor
 *    (calculado e ajustável) e pagamento (mesmas formas/taxas das aulas).
 *  • Aluguéis do dia/semana/mês com o total recebido e a receber.
 *  • Preços do aluguel: o dono muda quando quiser (prancha, SUP, outros).
 * O aluguel pago entra na receita e no saldo do Financeiro.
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
  const P = () => window.KWMTPayments;
  const pad = n => String(n).padStart(2, "0");
  const localInput = d => d.getFullYear() + "-" + pad(d.getMonth() + 1) + "-" + pad(d.getDate()) + "T" + pad(d.getHours()) + ":" + pad(d.getMinutes());
  const spDate = d => new Intl.DateTimeFormat("en-CA", { timeZone: "America/Sao_Paulo" }).format(d);
  const hm = v => { try { return new Date(v).toLocaleTimeString("pt-BR", { timeZone: "America/Sao_Paulo", hour: "2-digit", minute: "2-digit" }); } catch (_) { return ""; } };
  const dayHm = v => { try { return new Date(v).toLocaleString("pt-BR", { timeZone: "America/Sao_Paulo", day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit" }); } catch (_) { return ""; } };
  const sameDay = (a, b) => spDate(new Date(a)) === spDate(new Date(b));
  const PAY_LABEL = { cash: "dinheiro", pix: "Pix", credit_card: "crédito", debit_card: "débito", bank_transfer: "transferência", other: "outro" };
  const unitsText = r => r.pricing_mode === "day"
    ? (Number(r.units) === 1 ? "1 diária" : Number(r.units) + " diárias")
    : (Number(r.units) === 0.5 ? "30 min" : String(Number(r.units)).replace(".", ",") + (Number(r.units) === 1 ? " hora" : " horas"));

  let items = [], mode = "hour", period = "today", lastList = null, manualTotal = false;

  // ---------------------------------------------------------------- equipamentos e preços
  function renderItems() {
    const pick = $("rtItems");
    const active = items.filter(i => i.active);
    if (pick) {
      if (!items.length) {
        pick.innerHTML = '<div class="empty">Nenhum equipamento cadastrado. <button class="primary" type="button" data-rt-setup>Começar com prancha e SUP</button></div>';
      } else {
        const sel = pick.querySelector("[data-rt-item].selected")?.dataset.rtItem || active[0]?.id;
        pick.innerHTML = active.map(i =>
          '<button type="button" class="rt-item' + (i.id === sel ? " selected" : "") + '" data-rt-item="' + esc(i.id) + '">' +
          "<b>" + esc(i.name) + "</b><small>" +
          [Number(i.hourly_price) > 0 ? money(i.hourly_price) + "/h" : "", Number(i.daily_price) > 0 ? money(i.daily_price) + "/dia" : ""].filter(Boolean).join(" · ") +
          (i.stock != null ? "<br>" + Math.max(Number(i.stock) - Number(i.in_use), 0) + " de " + i.stock + " livre(s)" : (Number(i.in_use) ? "<br>" + i.in_use + " na rua" : "")) +
          "</small></button>").join("");
      }
    }
    const ed = $("rtPriceEditor");
    if (ed) {
      ed.className = "";
      ed.innerHTML = items.length
        ? items.map(i => priceRow(i)).join("")
        : '<p class="note">Ainda não há equipamentos. Toque em “Começar com prancha e SUP” ou adicione abaixo.</p>';
    }
    updateTotal();
  }
  function priceRow(i) {
    return '<div class="rt-price-row" data-rt-row="' + esc(i?.id || "") + '">' +
      '<label class="rt-name">Equipamento<input data-f="name" maxlength="40" value="' + esc(i?.name || "") + '" placeholder="Ex.: Bodyboard"></label>' +
      '<label>R$ por hora<input data-f="hourly_price" type="number" min="0" step="0.01" inputmode="decimal" value="' + (i ? Number(i.hourly_price) : "") + '"></label>' +
      '<label>R$ diária<input data-f="daily_price" type="number" min="0" step="0.01" inputmode="decimal" value="' + (i ? Number(i.daily_price) : "") + '"></label>' +
      '<label>Quantos tem<input data-f="stock" type="number" min="0" max="999" step="1" inputmode="numeric" value="' + (i?.stock ?? "") + '" placeholder="—"></label>' +
      '<label class="check-row"><input data-f="active" type="checkbox"' + (!i || i.active ? " checked" : "") + "> Alugando</label></div>";
  }
  async function loadItems() {
    try { items = await rpc("list_rental_items") || []; renderItems(); }
    catch (error) { const pick = $("rtItems"); if (pick) { pick.className = "empty"; pick.textContent = "Não foi possível carregar os equipamentos: " + (error?.message || ""); } }
  }

  // ---------------------------------------------------------------- novo aluguel
  const selectedItem = () => items.find(i => i.id === $("rtItems")?.querySelector("[data-rt-item].selected")?.dataset.rtItem);
  function fillUnits(reset) {
    const sel = $("rtUnits");
    if (!sel) return;
    const keep = sel.value;
    const opts = mode === "hour"
      ? [0.5, 1, 1.5, 2, 2.5, 3, 4, 5, 6, 8].map(h => [h, h === 0.5 ? "30 min" : String(h).replace(".", ",") + (h === 1 ? " hora" : " horas")])
      : [1, 2, 3, 4, 5, 6, 7].map(d => [d, d === 1 ? "1 diária (até 17h20)" : d + " diárias"]);
    sel.innerHTML = opts.map(([v, t]) => '<option value="' + v + '">' + t + "</option>").join("");
    sel.value = !reset && opts.some(([v]) => String(v) === keep) ? keep : "1";
    document.querySelectorAll("[data-rt-mode]").forEach(b => { const on = b.dataset.rtMode === mode; b.classList.toggle("selected", on); b.setAttribute("aria-pressed", String(on)); });
  }
  function calc() {
    const it = selectedItem();
    if (!it) return { total: 0, text: "" };
    const unit = Number(mode === "hour" ? it.hourly_price : it.daily_price) || 0;
    const units = Number($("rtUnits")?.value || 1), qty = Number($("rtQty")?.value || 1);
    const total = Math.round(unit * units * qty * 100) / 100;
    const text = unit > 0
      ? (qty > 1 ? qty + " × " : "") + (mode === "hour" ? unitsText({ pricing_mode: "hour", units }) + " × " + money(unit) + "/h" : unitsText({ pricing_mode: "day", units }) + " × " + money(unit)) + " = " + money(total)
      : "Este equipamento não tem preço " + (mode === "hour" ? "por hora" : "de diária") + ". Digite o valor.";
    return { total, text };
  }
  function updateTotal() {
    const c = calc();
    if ($("rtCalc")) $("rtCalc").textContent = c.text;
    if (!manualTotal && $("rtTotal")) $("rtTotal").value = c.total > 0 ? c.total.toFixed(2) : "";
    pay?.update();
  }
  const currentTotal = () => Number(String($("rtTotal")?.value || "0").replace(",", ".")) || 0;
  const pay = P()?.attach({ methodSelect: $("rtMethod"), instWrap: $("rtInstWrap"), instSelect: $("rtInstallments"), quoteEl: $("rtQuote"), amount: currentTotal, paidSelect: $("rtPaid") });

  // ---------------------------------------------------------------- lista
  function rentalCard(r, openList) {
    const st = r.status === "cancelled" ? ["bad", "Cancelado"] : r.status === "returned" ? ["good", "Devolvido " + (r.returned_at ? hm(r.returned_at) : "")] : r.overdue ? ["bad", "Atrasado"] : ["warn", "Na rua"];
    const payInfo = r.paid ? "Pago · " + (PAY_LABEL[r.payment_method] || r.payment_method || "") + (r.paid_at ? " " + dayHm(r.paid_at) : "") : "A receber";
    const actions = [];
    if (r.status === "checked_out") actions.push('<button class="primary" type="button" data-rt-return="' + esc(r.id) + '">Devolvido</button>');
    if (!r.paid && r.status !== "cancelled") {
      actions.push('<span class="rt-pay"><select data-rt-method="' + esc(r.id) + '" aria-label="Forma de pagamento">' + (P() ? P().optionsHTML() : '<option value="pix|direct">Pix</option>') + "</select>" +
        '<select data-rt-inst="' + esc(r.id) + '" aria-label="Parcelas" hidden>' + (P() ? P().installmentsHTML() : '<option value="1">À vista</option>') + "</select>" +
        '<button class="secondary" type="button" data-rt-pay="' + esc(r.id) + '">Receber ' + money(r.total) + "</button></span>");
    }
    if (!openList) {
      if (r.paid && r.status !== "cancelled") actions.push('<button class="link-button" type="button" data-rt-unpay="' + esc(r.id) + '">desfazer pagamento</button>');
      if (!r.paid && r.status !== "cancelled") actions.push('<button class="link-button" type="button" data-rt-cancel="' + esc(r.id) + '">cancelar</button>');
    }
    return '<article class="item rt-card' + (r.overdue ? " overdue" : "") + '"><div class="calendar-lesson-top"><strong>' + esc(r.customer_name) + '</strong><span class="pill ' + st[0] + '">' + esc(st[1]) + "</span></div>" +
      '<div class="sub"><b>' + (Number(r.quantity) > 1 ? r.quantity + "× " : "") + esc(r.item) + "</b> · " + esc(unitsText(r)) + " · " + money(r.total) +
      "<br>Saiu " + (sameDay(r.starts_at, Date.now()) ? hm(r.starts_at) : dayHm(r.starts_at)) + " · volta até " + (sameDay(r.due_at, r.starts_at) ? hm(r.due_at) : dayHm(r.due_at)) +
      (r.customer_phone ? ' · <a href="https://wa.me/55' + esc(String(r.customer_phone).replace(/^55/, "")) + '" target="_blank" rel="noopener">WhatsApp</a>' : "") +
      "<br>" + esc(payInfo) + (r.notes ? "<br>" + esc(r.notes) : "") + "</div>" +
      (actions.length ? '<div class="rt-actions">' + actions.join("") + "</div>" : "") + "</article>";
  }
  function periodRange() {
    const today = spDate(new Date());
    if (period === "today") return [today, today];
    const d = new Date(today + "T12:00:00");
    if (period === "week") { const s = new Date(d); s.setDate(d.getDate() - 6); return [spDate(s), today]; }
    return [today.slice(0, 8) + "01", today];
  }
  async function loadList() {
    const [from, to] = periodRange();
    try {
      lastList = await rpc("list_rentals", { p_from: from, p_to: to });
      const open = lastList.open || [];
      if ($("rtOpen")) {
        $("rtOpen").className = open.length ? "" : "empty";
        $("rtOpen").innerHTML = open.length ? open.map(r => rentalCard(r, true)).join("") : "Nenhum equipamento na rua agora.";
      }
      if ($("rtOpenCount")) { $("rtOpenCount").textContent = open.length; $("rtOpenCount").hidden = !open.length; }
      const rows = lastList.rentals || [];
      if ($("rtSummary")) {
        $("rtSummary").innerHTML = '<div class="payout-total"><span>Aluguéis <b>' + (lastList.count || 0) + "</b></span><span>Recebido <b>" + money(lastList.received) +
          "</b></span><span>A receber <b>" + money(lastList.unpaid) + "</b></span></div>" +
          ((lastList.by_item || []).length ? '<p class="note">' + lastList.by_item.map(x => esc(x.item) + ": " + x.quantity + " · " + money(x.total)).join(" · ") + "</p>" : "");
      }
      if ($("rtList")) {
        $("rtList").className = rows.length ? "" : "empty";
        $("rtList").innerHTML = rows.length ? rows.map(r => rentalCard(r, false)).join("") : "Nenhum aluguel neste período.";
      }
      document.querySelectorAll("[data-rt-period]").forEach(b => { const on = b.dataset.rtPeriod === period; b.classList.toggle("selected", on); b.setAttribute("aria-pressed", String(on)); });
    } catch (error) {
      if ($("rtOpen")) { $("rtOpen").className = "empty"; $("rtOpen").textContent = "Não foi possível carregar os aluguéis: " + (error?.message || ""); }
    }
  }
  const refreshAll = () => Promise.all([loadItems(), loadList()]).then(() => document.dispatchEvent(new CustomEvent("kwmt:payouts-changed")));

  // ---------------------------------------------------------------- eventos
  document.addEventListener("click", async event => {
    const t = event.target;
    const it = t.closest("[data-rt-item]");
    if (it) { $("rtItems").querySelectorAll("[data-rt-item]").forEach(b => b.classList.toggle("selected", b === it)); manualTotal = false; updateTotal(); return; }
    const m = t.closest("[data-rt-mode]");
    if (m) { if (mode !== m.dataset.rtMode) { mode = m.dataset.rtMode; fillUnits(true); } manualTotal = false; updateTotal(); return; }
    const per = t.closest("[data-rt-period]");
    if (per) { period = per.dataset.rtPeriod; loadList(); return; }
    if (t.closest("[data-rt-setup]")) {
      try { items = await rpc("setup_default_rental_items") || []; renderItems(); toast("Prancha e SUP cadastrados. Ajuste os preços quando quiser."); }
      catch (error) { toast(error?.message || "Não foi possível cadastrar."); }
      return;
    }
    if (t.closest("[data-rt-add-item]")) {
      $("rtPriceEditor").insertAdjacentHTML("beforeend", priceRow(null));
      $("rtPriceEditor").lastElementChild.querySelector('[data-f="name"]').focus();
      return;
    }
    const ret = t.closest("[data-rt-return]");
    if (ret) {
      ret.disabled = true;
      try { await rpc("return_rental", { p_rental_id: ret.dataset.rtReturn }); toast("Devolução registrada."); await refreshAll(); }
      catch (error) { toast(error?.message || "Não foi possível registrar."); ret.disabled = false; }
      return;
    }
    const pb = t.closest("[data-rt-pay]");
    if (pb) {
      const id = pb.dataset.rtPay;
      const raw = document.querySelector('[data-rt-method="' + id + '"]')?.value || "pix|direct";
      const { method, channel } = P() ? P().parse(raw) : { method: "pix", channel: "direct" };
      const inst = channel === "mp_tap" && method === "credit_card" ? Number(document.querySelector('[data-rt-inst="' + id + '"]')?.value || 1) : 1;
      pb.disabled = true;
      try { await rpc("pay_rental", { p_rental_id: id, p_payment_method: method, p_payment_channel: channel, p_installments: inst }); toast("Pagamento do aluguel registrado."); await refreshAll(); }
      catch (error) { toast(error?.message || "Não foi possível registrar o pagamento."); pb.disabled = false; }
      return;
    }
    const un = t.closest("[data-rt-unpay]");
    if (un) {
      if (!confirm("Desfazer o pagamento deste aluguel? O valor sai do caixa.")) return;
      try { await rpc("undo_rental_payment", { p_rental_id: un.dataset.rtUnpay }); toast("Pagamento desfeito."); await refreshAll(); }
      catch (error) { toast(error?.message || "Não foi possível desfazer."); }
      return;
    }
    const ca = t.closest("[data-rt-cancel]");
    if (ca) {
      if (!confirm("Cancelar este aluguel?")) return;
      try { await rpc("cancel_rental", { p_rental_id: ca.dataset.rtCancel }); toast("Aluguel cancelado."); await refreshAll(); }
      catch (error) { toast(error?.message || "Não foi possível cancelar."); }
    }
  });
  document.addEventListener("change", event => {
    const ms = event.target.closest?.("[data-rt-method]");
    if (ms) {
      const { method, channel } = P() ? P().parse(ms.value) : { method: "", channel: "" };
      const inst = document.querySelector('[data-rt-inst="' + ms.dataset.rtMethod + '"]');
      if (inst) inst.hidden = !(channel === "mp_tap" && method === "credit_card");
    }
  });
  ["rtUnits", "rtQty"].forEach(id => $(id)?.addEventListener("change", () => { manualTotal = false; updateTotal(); }));
  $("rtTotal")?.addEventListener("input", () => { manualTotal = true; pay?.update(); });

  $("rentalForm")?.addEventListener("submit", async event => {
    event.preventDefault();
    const btn = $("rentalForm").querySelector('button[type="submit"]');
    const it = selectedItem();
    try {
      if (!it) throw new Error("Escolha o equipamento.");
      const name = $("rtCustomer").value.trim();
      if (!name) throw new Error("Informe o nome de quem está alugando.");
      const total = currentTotal();
      if (!(total > 0)) throw new Error("Informe o valor do aluguel.");
      const paid = $("rtPaid").value === "paid";
      const v = paid && pay ? pay.values() : { method: null, channel: "direct", installments: 1 };
      const startVal = $("rtStart").value;
      btn.disabled = true;
      const r = await rpc("create_rental", { p: {
        equipment_id: it.id, quantity: Number($("rtQty").value || 1), pricing_mode: mode, units: Number($("rtUnits").value || 1),
        customer_name: name, customer_phone: $("rtPhone").value.trim() || null,
        starts_at: startVal ? new Date(startVal).toISOString() : null,
        total: manualTotal ? total : null, paid, payment_method: v.method, payment_channel: v.channel, installments: v.installments,
        notes: $("rtNotes").value.trim() || null } });
      toast("Aluguel registrado: " + (Number(r.quantity) > 1 ? r.quantity + "× " : "") + r.item + " para " + r.customer_name + " · " + money(r.total) + (r.paid ? " (pago)" : " (a receber)") + ".");
      $("rtCustomer").value = ""; $("rtPhone").value = ""; $("rtNotes").value = ""; $("rtQty").value = "1";
      $("rtStart").value = localInput(new Date()); manualTotal = false; updateTotal();
      await refreshAll();
    } catch (error) { toast(error?.message || "Não foi possível registrar o aluguel."); }
    finally { btn.disabled = false; }
  });

  $("rtPriceForm")?.addEventListener("submit", async event => {
    event.preventDefault();
    const btn = $("rtPriceForm").querySelector('button[type="submit"]');
    btn.disabled = true;
    try {
      const rows = [...$("rtPriceEditor").querySelectorAll("[data-rt-row]")].map(row => {
        const f = k => row.querySelector('[data-f="' + k + '"]');
        return { id: row.dataset.rtRow || null, name: f("name").value.trim(),
          hourly_price: f("hourly_price").value === "" ? 0 : Number(String(f("hourly_price").value).replace(",", ".")),
          daily_price: f("daily_price").value === "" ? 0 : Number(String(f("daily_price").value).replace(",", ".")),
          stock: f("stock").value === "" ? null : Number(f("stock").value), active: f("active").checked };
      });
      items = await rpc("save_rental_items", { p: rows }) || [];
      renderItems();
      toast("Preços do aluguel salvos.");
    } catch (error) { toast(error?.message || "Não foi possível salvar os preços."); }
    finally { btn.disabled = false; }
  });

  if ($("rtStart")) $("rtStart").value = localInput(new Date());
  fillUnits();
  document.addEventListener("kwmt:tab", e => { if (e.detail === "rental") { if ($("rtStart") && !$("rentalForm").contains(document.activeElement)) $("rtStart").value = localInput(new Date()); refreshAll(); } });
  client.auth.getSession().then(({ data }) => { if (data.session) { loadItems(); loadList(); } });
  // Atualiza "atrasado" a cada minuto enquanto a aba está aberta
  setInterval(() => { if (document.getElementById("rental")?.classList.contains("active")) loadList(); }, 60000);
  window.KWMTRental = Object.freeze({ reload: refreshAll });
})();
