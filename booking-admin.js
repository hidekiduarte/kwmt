/* KWMT — agendamento online no painel do dono (migration 018).
 * Ajustes: configurar a página pública. Início: reservas aguardando Pix (confirmar ou cancelar).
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
  const when = v => new Date(v).toLocaleString("pt-BR", { weekday: "short", day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit" });
  const toast = message => {
    const el = $("toast"); if (!el) return;
    el.textContent = message; el.style.display = "block";
    clearTimeout(toast.timer); toast.timer = setTimeout(() => { el.style.display = "none"; }, 3800);
  };
  async function rpc(name, args) {
    const { data, error } = await client.rpc(name, args || {});
    if (error) throw error;
    return data;
  }
  const phoneText = p => {
    const d = String(p || "").replace(/\D/g, "").replace(/^55(?=\d{10,11}$)/, "");
    return d.length === 11 ? "(" + d.slice(0, 2) + ") " + d.slice(2, 7) + "-" + d.slice(7) : d.length === 10 ? "(" + d.slice(0, 2) + ") " + d.slice(2, 6) + "-" + d.slice(6) : (p || "");
  };
  const LEVEL = { nunca: "nunca surfou", poucas: "surfou poucas vezes", em_pe: "já fica em pé", sozinho: "surfa sozinho" };
  const AUD = { adulto: "Adulto", crianca: "Criança" };
  const STATUS = { awaiting_payment: ["Aguardando Pix", "warn"], expired: ["Prazo vencido", "bad"], confirmed: ["Confirmada", "good"], cancelled: ["Cancelada", "bad"] };
  const METHODS = [["pix", "Pix"], ["cash", "Dinheiro"], ["debit_card", "Cartão de débito"], ["credit_card", "Cartão de crédito"], ["bank_transfer", "Transferência"]];
  const publicLink = slug => new URL("/a/" + encodeURIComponent(slug), window.location.href).href;

  // ---------------------------------------------------------------- Ajustes
  let settingsLoaded = false;
  async function loadSettings() {
    const form = $("bookingSettingsForm");
    if (!form) return;
    try {
      const [s, locs] = await Promise.all([
        rpc("get_booking_settings"),
        client.from("school_locations").select("id,location_name,is_primary").eq("active", true).order("location_name")
      ]);
      if (locs.error) throw locs.error;
      $("bkEnabled").checked = !!s.enabled;
      $("bkSlug").value = s.slug || "";
      $("bkWhatsapp").value = s.whatsapp ? phoneText(s.whatsapp) : "";
      $("bkRegionLabel").value = s.region_label || "";
      $("bkOpen").value = s.open_time; $("bkClose").value = s.close_time;
      const days = (s.weekdays || []).map(Number);
      form.querySelectorAll("[data-bk-day]").forEach(cb => { cb.checked = days.includes(Number(cb.dataset.bkDay)); });
      $("bkSlotMinutes").value = String(s.slot_minutes); $("bkNotice").value = String(s.min_notice_hours);
      $("bkAhead").value = String(s.max_days_ahead); $("bkHold").value = String(s.hold_hours);
      $("bkLocation").innerHTML = '<option value="">Local principal da escola</option>' +
        (locs.data || []).map(l => '<option value="' + esc(l.id) + '">' + esc(l.location_name) + "</option>").join("");
      $("bkLocation").value = s.location_id || "";
      $("bkPolicyText").value = s.policy_text || "";
      renderLink(s);
      settingsLoaded = true;
    } catch (error) { toast("Agendamento online: " + (error?.message || "não foi possível carregar.")); }
  }
  function renderLink(s) {
    const box = $("bkLinkBox");
    if (!box) return;
    box.hidden = !(s.exists && s.enabled);
    if (box.hidden) return;
    const link = publicLink(s.slug);
    $("bkPublicLink").value = link;
    $("bkOpenLink").href = link;
    $("bkShareWhats").href = "https://wa.me/?text=" + encodeURIComponent("Agende sua aula de surf online, sem cadastro: " + link + " 🤙");
  }
  $("bkSlug")?.addEventListener("input", e => {
    const clean = e.target.value.toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "").replace(/[^a-z0-9-]+/g, "-").replace(/-{2,}/g, "-");
    if (clean !== e.target.value) e.target.value = clean;
  });
  $("bkCopyLink")?.addEventListener("click", async () => {
    try { await navigator.clipboard.writeText($("bkPublicLink").value); toast("Link copiado."); }
    catch (_) { window.prompt("Copie o link:", $("bkPublicLink").value); }
  });
  $("bookingSettingsForm")?.addEventListener("submit", async event => {
    event.preventDefault();
    const form = event.currentTarget;
    const button = form.querySelector('button[type="submit"]');
    button.disabled = true;
    try {
      const s = await rpc("save_booking_settings", { p: {
        enabled: $("bkEnabled").checked, slug: $("bkSlug").value.replace(/^-+|-+$/g, ""),
        whatsapp: $("bkWhatsapp").value.trim() || null, region_label: $("bkRegionLabel").value.trim(),
        open_time: $("bkOpen").value, close_time: $("bkClose").value,
        weekdays: [...form.querySelectorAll("[data-bk-day]")].filter(cb => cb.checked).map(cb => Number(cb.dataset.bkDay)),
        slot_minutes: Number($("bkSlotMinutes").value), min_notice_hours: Number($("bkNotice").value),
        max_days_ahead: Number($("bkAhead").value), hold_hours: Number($("bkHold").value),
        location_id: $("bkLocation").value || null, policy_text: $("bkPolicyText").value.trim()
      } });
      renderLink(s);
      toast(s.enabled ? "Agendamento online ligado. Mande o link para os alunos." : "Configuração salva (página desligada).");
    } catch (error) { toast(error?.message || "Não foi possível salvar."); }
    finally { button.disabled = false; }
  });

  // ---------------------------------------------------------------- Início: reservas
  function bookingItem(b) {
    const [label, tone] = STATUS[b.status] || [b.status, "warn"];
    const p = b.profile || {};
    const digits = String(b.phone || "").replace(/\D/g, "");
    const open = b.status === "awaiting_payment" || b.status === "expired";
    const msg = "Oi" + (b.contact_name || b.student_name ? ", " + String(b.contact_name || b.student_name).split(" ")[0] : "") +
      "! Aqui é da escola de surf, sobre o agendamento de " + when(b.starts_at) + ".";
    let html = '<div class="item bk-admin-item"><strong>' + esc(when(b.starts_at)) + " · " + esc(b.student_name) +
      ' <span class="pill ' + tone + '">' + esc(label) + "</span></strong>" +
      '<div class="sub">' + esc(AUD[b.audience] || "") + " · " + esc(LEVEL[p.level] || "") + " · " + esc(p.weight_kg) + " kg · " + esc(p.height_cm) + " cm · " +
      (p.has_board ? "tem prancha" : "sem prancha") + " · " + money(b.price) +
      (b.contact_name ? "<br>Agendado por " + esc(b.contact_name) : "") +
      "<br>" + esc(phoneText(b.phone)) + (b.email ? " · " + esc(b.email) : "") +
      (b.status === "awaiting_payment" ? "<br>Horário guardado até " + esc(when(b.expires_at)) : "") +
      (b.status === "confirmed" && b.teacher ? "<br>Professor: " + esc(b.teacher) : "") +
      (open && b.teacher ? "<br><b>Pediu para fazer com " + esc(b.teacher) + "</b>" +
        ((b.free_teachers || []).some(t => t.name === b.teacher) ? "" : " (ele não está mais livre neste horário: escolha outro ou combine com o aluno)") : "") +
      (b.status === "cancelled" && b.cancel_reason ? "<br>" + esc(b.cancel_reason) : "") + "</div>";
    if (open) {
      const free = b.free_teachers || [];
      html += '<div class="bk-admin-actions">' +
        (digits ? '<a class="secondary" href="https://wa.me/' + esc(digits) + "?text=" + encodeURIComponent(msg) + '" target="_blank" rel="noopener">WhatsApp do aluno</a>' : "") +
        (free.length
          ? '<select data-bk-teacher="' + esc(b.id) + '" aria-label="Professor">' + (b.teacher ? "" : '<option value="">Professor a definir</option>') + free.map(t => '<option value="' + esc(t.id) + '"' + (t.name === b.teacher ? " selected" : "") + ">" + esc(t.name) + (t.name === b.teacher ? " (pedido pelo aluno)" : "") + "</option>").join("") + "</select>" +
            '<select data-bk-method="' + esc(b.id) + '" aria-label="Forma de pagamento">' + METHODS.map(([v, t]) => '<option value="' + v + '">' + t + "</option>").join("") + "</select>" +
            '<button class="primary" type="button" data-bk-confirm="' + esc(b.id) + '">Pagamento conferido · confirmar aula</button>'
          : '<p class="note">Nenhum professor livre neste horário. Combine outro horário com o aluno.</p>') +
        '<button class="secondary" type="button" data-bk-cancel="' + esc(b.id) + '">Cancelar reserva</button></div>';
    }
    return html + "</div>";
  }
  // Aviso de reserva nova: contador no Início e no ícone do app; notificação do aparelho se permitida.
  let knownWaiting = null;
  function alertNew(rows) {
    const waitingRows = rows.filter(b => b.status === "awaiting_payment");
    const ids = new Set(waitingRows.map(b => b.id));
    try { if (navigator.setAppBadge) { if (ids.size) navigator.setAppBadge(ids.size); else navigator.clearAppBadge?.(); } } catch (_) { /* sem suporte */ }
    if (knownWaiting) {
      const fresh = waitingRows.filter(b => !knownWaiting.has(b.id));
      if (fresh.length) {
        const first = fresh[0];
        const text = fresh.length > 1 ? fresh.length + " reservas novas pelo site" : "Reserva nova: " + first.student_name + " · " + when(first.starts_at);
        toast(text + ". Confira o Pix no Início.");
        try {
          if (window.Notification && Notification.permission === "granted") new Notification("KWMT · Reserva pelo site", { body: text, icon: "/site/gl/icone-192.png", tag: "kwmt-booking" });
        } catch (_) { /* sem suporte */ }
      }
    }
    knownWaiting = ids;
  }
  function renderNotifyButton() {
    const btn = $("onlineBookingsNotify");
    if (!btn) return;
    const supported = !!window.Notification;
    btn.hidden = !supported || Notification.permission === "granted" || Notification.permission === "denied";
  }
  $("onlineBookingsNotify")?.addEventListener("click", async () => {
    try { await Notification.requestPermission(); } catch (_) { /* recusado */ }
    renderNotifyButton();
    toast(window.Notification?.permission === "granted" ? "Pronto: este aparelho avisa quando chegar reserva com o app aberto." : "Avisos não liberados neste aparelho.");
  });

  async function loadBookings() {
    const target = $("onlineBookings");
    if (!target) return;
    try {
      const rows = await rpc("list_public_bookings", { p_limit: 60 });
      alertNew(rows);
      const waiting = rows.filter(b => b.status === "awaiting_payment").length;
      const badge = $("onlineBookingsCount");
      badge.hidden = !waiting; badge.textContent = waiting + " aguardando";
      target.className = rows.length ? "" : "empty";
      target.innerHTML = rows.length ? rows.map(bookingItem).join("")
        : "Nenhuma reserva ainda. Ligue a página em Ajustes → Agendamento online e mande o link.";
    } catch (error) {
      target.className = "empty";
      target.textContent = "Não foi possível carregar as reservas: " + (error?.message || "");
    }
  }
  $("onlineBookings")?.addEventListener("click", async event => {
    const confirmBtn = event.target.closest("[data-bk-confirm]");
    const cancelBtn = event.target.closest("[data-bk-cancel]");
    if (!confirmBtn && !cancelBtn) return;
    const id = (confirmBtn || cancelBtn).dataset.bkConfirm || (confirmBtn || cancelBtn).dataset.bkCancel;
    const button = confirmBtn || cancelBtn;
    try {
      if (confirmBtn) {
        const teacher = document.querySelector('[data-bk-teacher="' + id + '"]')?.value;
        const method = document.querySelector('[data-bk-method="' + id + '"]')?.value || "pix";
        if (!window.confirm("Confirmar que o pagamento caiu? A aula entra na agenda e o pagamento fica registrado.")) return;
        button.disabled = true;
        await rpc("confirm_public_booking", { p_booking_id: id, p_teacher_id: teacher || null, p_payment_method: method });
        toast("Aula confirmada e na agenda. O aluno já vê “confirmada” no link dele.");
        document.dispatchEvent(new CustomEvent("kwmt:students-changed"));
      } else {
        const reason = window.prompt("Motivo do cancelamento (o aluno vê):", "Pagamento não recebido");
        if (reason === null) return;
        button.disabled = true;
        await rpc("cancel_public_booking", { p_booking_id: id, p_reason: reason });
        toast("Reserva cancelada. O horário foi liberado.");
      }
      await loadBookings();
    } catch (error) { toast(error?.message || "Não foi possível concluir."); button.disabled = false; }
  });
  $("refreshOnlineBookings")?.addEventListener("click", loadBookings);

  document.addEventListener("kwmt:tab", e => {
    if (e.detail === "settings" && !settingsLoaded) loadSettings();
    if (e.detail === "home") loadBookings();
  });
  client.auth.getSession().then(({ data }) => {
    if (!data.session) return;
    loadBookings(); loadSettings(); renderNotifyButton();
    // Confere reservas novas a cada minuto enquanto o app está aberto na tela.
    setInterval(() => { if (document.visibilityState !== "hidden") loadBookings(); }, 60000);
    document.addEventListener("visibilitychange", () => { if (document.visibilityState === "visible") loadBookings(); });
  });
  window.KWMTBooking = Object.freeze({ loadBookings, loadSettings });

  // ---------------------------------------------------------------- funil: do site até o pagamento (migration 038)
  const FUNNEL = [
    ["landing_view", "Viram a página da escola"],
    ["landing_book_click", "Clicaram no botão Agendar aula"],
    ["booking_view", "Abriram o agendamento", "conta também quem chegou direto pelo link"],
    ["booking_start", "Começaram a agendar"],
    ["booking_time", "Chegaram na escolha do horário"],
    ["booking_details", "Escolheram o horário e foram para os dados"],
    ["created", "Fizeram a reserva"],
    ["paid", "Pagaram e a escola confirmou"]
  ];
  const FUNNEL_TIP = {
    landing_book_click: "A página não está levando ao agendamento: deixe o preço e os horários mais visíveis.",
    booking_start: "Abrem o agendamento e saem: confira se o preço está claro logo na primeira tela.",
    booking_time: "Param nas perguntas do começo (experiência, peso, prancha).",
    booking_details: "Não acham um horário bom: abra mais horários ou mais dias.",
    created: "Desistem nos dados: veja se a política de cancelamento e o Pix estão claros.",
    paid: "Reservam e não pagam: mande um lembrete pelo WhatsApp antes do prazo do Pix acabar."
  };
  let funnelDays = 30;
  async function loadFunnel(days) {
    const box = $("funnelBox"); if (!box) return;
    if (days) funnelDays = days;
    document.querySelectorAll("[data-funnel-days]").forEach(b => { const on = Number(b.dataset.funnelDays) === funnelDays; b.classList.toggle("selected", on); b.setAttribute("aria-pressed", String(on)); });
    box.className = "empty"; box.textContent = "Carregando...";
    try { renderFunnel(await rpc("get_booking_funnel", { p_days: funnelDays })); }
    catch (e) { box.className = "empty"; box.textContent = "Não foi possível carregar: " + (e.message || "erro"); }
  }
  function renderFunnel(f) {
    const box = $("funnelBox");
    const val = k => Number(f?.steps?.[k] || 0);
    const total = FUNNEL.reduce((n, [k]) => n + val(k), 0);
    if (!f?.booking_enabled && !total) { box.className = "empty"; box.textContent = "O agendamento online está desligado. Ligue em “Página de agendamento”, logo abaixo."; return; }
    if (!total) { box.className = "empty"; box.textContent = "Ainda não há visitas contadas nestes " + funnelDays + " dias. A contagem aparece aqui conforme as pessoas abrem a página."; return; }
    const max = Math.max(1, ...FUNNEL.map(([k]) => val(k)));
    let worst = null;
    const rows = FUNNEL.map(([k, label, hint], i) => {
      const n = val(k), prev = i ? val(FUNNEL[i - 1][0]) : null;
      const pct = prev ? Math.round(n / prev * 100) : null;
      if (prev >= 3 && n < prev) { const lost = (prev - n) / prev; if (!worst || lost > worst.lost) worst = { lost, from: FUNNEL[i - 1][1], to: label, key: k, n, prev }; }
      return '<li class="fn-row"><div class="fn-head"><span class="fn-label">' + esc(label) + (hint ? "<small>" + esc(hint) + "</small>" : "") + '</span><b class="fn-n">' + n + "</b></div>" +
        '<div class="fn-track" aria-hidden="true"><span class="fn-bar" style="width:' + Math.max(n ? 2 : 0, Math.round(n / max * 100)) + '%"></span></div>' +
        (pct != null && pct <= 100 && prev ? '<small class="fn-pct">' + pct + "% da etapa anterior</small>" : "") + "</li>";
    }).join("");
    box.className = "";
    box.innerHTML = '<ol class="fn-list">' + rows + "</ol>" +
      (worst ? '<div class="fn-worst"><b>Onde mais gente para:</b> entre “' + esc(worst.from) + "” e “" + esc(worst.to) + "” (" + (worst.prev - worst.n) + " de " + worst.prev + " não seguiram)." +
        (FUNNEL_TIP[worst.key] ? "<br><span>" + esc(FUNNEL_TIP[worst.key]) + "</span>" : "") + "</div>" : "") +
      (Number(f.revenue) > 0 ? '<p class="fn-revenue">Aulas pagas pelo site nestes ' + funnelDays + " dias: <b>" + money(f.revenue) + "</b></p>" : "");
  }
  document.addEventListener("click", e => { const b = e.target.closest("[data-funnel-days]"); if (b) loadFunnel(Number(b.dataset.funnelDays)); });
  const setOnline = $("setOnline");
  if (setOnline) {
    setOnline.addEventListener("toggle", () => { if (setOnline.open) loadFunnel(); });
    if (setOnline.open) loadFunnel();
  }
  window.KWMTFunnel = Object.freeze({ load: loadFunnel, render: renderFunnel });
})();
