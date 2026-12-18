/* KWMT — painel do proprietário lido e gravado no Supabase (migration 011).
 * Substitui o armazenamento local do app.js: painel inicial, alertas, aulas
 * particulares, financeiro, despesas, modalidades e dados da SAY.
 * Tudo vem do banco, então o app mostra o mesmo conteúdo em qualquer aparelho.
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
  const dateTime = v => v ? new Date(v).toLocaleString("pt-BR", { dateStyle: "short", timeStyle: "short" }) : "";
  const dateOnly = v => v ? new Date(String(v).length === 10 ? v + "T12:00:00" : v).toLocaleDateString("pt-BR") : "";
  const todayKey = () => new Date().toLocaleDateString("en-CA");
  const option = (value, label) => { const o = document.createElement("option"); o.value = value; o.textContent = label; return o; };
  const fill = (select, placeholder, rows, label) => {
    if (!select) return;
    const keep = select.value;
    select.replaceChildren(option("", placeholder));
    (rows || []).forEach(r => select.append(option(r.id, label(r))));
    if (keep && [...select.options].some(o => o.value === keep)) select.value = keep;
  };
  const toast = message => {
    const el = $("toast");
    if (!el) return;
    el.textContent = message;
    el.style.display = "block";
    clearTimeout(toast.timer);
    toast.timer = setTimeout(() => { el.style.display = "none"; }, 3500);
  };
  const PAYMENT_LABEL = { pix: "Pix", cash: "Dinheiro", credit_card: "Cartão de crédito", debit_card: "Cartão de débito", bank_transfer: "Transferência", other: "Outro" };
  const STATUS_LABEL = { scheduled: "Agendada", completed: "Realizada", cancelled: "Cancelada" };
  const messageOf = error => {
    const m = String(error?.message || "");
    if (/row-level security|permission denied/i.test(m)) return "Sua conta não tem permissão para esta operação.";
    if (/failed to fetch|network/i.test(m)) return "Sem conexão com o servidor. Verifique a internet e tente de novo.";
    return m || "Não foi possível concluir. Tente novamente.";
  };
  async function rpc(name, args) {
    const { data, error } = await client.rpc(name, args || {});
    if (error) throw error;
    return data;
  }

  let schoolIdCache = null;
  async function ownerSchoolId() {
    if (schoolIdCache) return schoolIdCache;
    const { data: { session } } = await client.auth.getSession();
    if (!session?.user) throw new Error("Sua sessão expirou. Entre novamente.");
    const { data, error } = await client.from("school_members").select("school_id")
      .eq("user_id", session.user.id).eq("role", "owner").eq("active", true).limit(2);
    if (error) throw error;
    if (!data?.length) throw new Error("Sua conta não está vinculada como proprietária de uma escola.");
    if (data.length > 1) throw new Error("Sua conta administra mais de uma escola. A seleção de escola ainda não está disponível.");
    schoolIdCache = data[0].school_id;
    return schoolIdCache;
  }

  // ---------------------------------------------------------------- painel e financeiro
  let lastDashboard = null;
  function setText(id, value) { const el = $(id); if (el) el.textContent = value; }

  function renderDashboard(d) {
    setText("revenue", money(d.received_month));
    setText("schoolBalance", money(d.balance));
    setText("teacherDue", money(d.teacher_due));
    setText("doneCount", String(d.lessons_done ?? 0));
    setText("fRevenue", money(d.received_total));
    setText("fDue", money(d.teacher_due));
    setText("fPaid", money(d.teacher_paid));
    setText("fBalance", money(d.balance));

    const alerts = $("alerts");
    if (alerts) {
      const rows = d.package_alerts || [];
      alerts.className = rows.length ? "" : "empty";
      alerts.innerHTML = rows.length ? rows.map(a =>
        '<div class="item"><strong>' + esc(a.student) + ' — ' + a.available + ' crédito(s) disponível(is)</strong>' +
        '<div class="sub">' + a.used + ' usada(s) · ' + a.scheduled + ' agendada(s) · ' + a.purchased + ' no pacote</div>' +
        '<span class="pill ' + (a.available <= 0 ? "bad" : "warn") + '">' + (a.available <= 0 ? "Sem créditos livres" : "Renovação próxima") + '</span></div>'
      ).join("") : "Nenhum alerta no momento.";
    }

    const tf = $("teacherFinance");
    if (tf) {
      const rows = d.teachers || [];
      tf.className = rows.length ? "" : "empty";
      tf.innerHTML = rows.length ? rows.map(t =>
        '<div class="item"><strong>' + esc(t.name) + '</strong><div class="sub">' + t.lessons + ' aula(s) concluída(s) · total ' +
        money(t.total) + ' · pago ' + money(t.paid) + ' · falta ' + money(t.due) + '</div></div>'
      ).join("") : "Nenhum professor ativo.";
    }

    const pay = $("unpaidLessons");
    if (pay) {
      const rows = d.payouts || [];
      pay.className = rows.length ? "" : "empty";
      pay.innerHTML = rows.length ? rows.map(p =>
        '<div class="item"><strong>' + esc(p.teacher) + ' — ' + money(p.amount) + '</strong>' +
        '<div class="sub">' + esc(p.student) + ' · ' + dateTime(p.starts_at) + ' · ' + (p.paid ? "Pago" : "Pendente") + '</div>' +
        '<button class="secondary" type="button" data-payout="' + esc(p.lesson_id) + '" data-paid="' + (p.paid ? "0" : "1") + '">' +
        (p.paid ? "Reabrir (marcar como pendente)" : "Marcar como pago") + '</button></div>'
      ).join("") : "Nenhum repasse de aula concluída.";
    }

    const ex = $("expenseList");
    if (ex) {
      const rows = d.expenses || [];
      ex.className = rows.length ? "" : "empty";
      ex.innerHTML = rows.length ? rows.map(e =>
        '<div class="item"><strong>' + esc(e.description) + ' — ' + money(e.amount) + '</strong><div class="sub">' + dateOnly(e.expense_date) + '</div>' +
        '<button class="secondary" type="button" data-delete-expense="' + esc(e.id) + '">Excluir lançamento</button></div>'
      ).join("") : "Nenhuma despesa lançada.";
      setText("expenseMonth", "Despesas no mês: " + money(d.expenses_month) + " · total: " + money(d.expenses_total));
    }
  }

  async function refreshDashboard() {
    try {
      lastDashboard = await rpc("get_owner_dashboard", { p_reference: null });
      renderDashboard(lastDashboard);
    } catch (error) {
      console.error("[KWMT painel]", error);
      const alerts = $("alerts");
      if (alerts) { alerts.className = "empty"; alerts.textContent = "Não foi possível carregar o painel: " + messageOf(error); }
    }
    return lastDashboard;
  }

  document.addEventListener("click", async event => {
    const payout = event.target.closest("[data-payout]");
    if (payout) {
      payout.disabled = true;
      try {
        await rpc("set_lesson_payout_paid", { p_lesson_id: payout.dataset.payout, p_paid: payout.dataset.paid === "1" });
        toast(payout.dataset.paid === "1" ? "Repasse marcado como pago." : "Repasse reaberto.");
        await refreshDashboard();
      } catch (error) { toast(messageOf(error)); payout.disabled = false; }
      return;
    }
    const delExpense = event.target.closest("[data-delete-expense]");
    if (delExpense) {
      if (!confirm("Excluir este lançamento de despesa?")) return;
      delExpense.disabled = true;
      try {
        const { error } = await client.from("school_expenses").delete().eq("id", delExpense.dataset.deleteExpense);
        if (error) throw error;
        toast("Despesa excluída.");
        await refreshDashboard();
      } catch (error) { toast(messageOf(error)); delExpense.disabled = false; }
    }
  });

  const expenseForm = $("expenseForm");
  if (expenseForm) {
    if ($("expenseDate")) $("expenseDate").value = todayKey();
    expenseForm.addEventListener("submit", async event => {
      event.preventDefault();
      event.stopImmediatePropagation();
      const button = expenseForm.querySelector("button");
      button.disabled = true;
      try {
        const schoolId = await ownerSchoolId();
        const { error } = await client.from("school_expenses").insert({
          school_id: schoolId,
          description: $("expenseName").value.trim(),
          amount: Number($("expenseValue").value),
          expense_date: $("expenseDate")?.value || todayKey()
        });
        if (error) throw error;
        expenseForm.reset();
        if ($("expenseDate")) $("expenseDate").value = todayKey();
        toast("Despesa lançada.");
        await refreshDashboard();
      } catch (error) { toast(messageOf(error)); }
      finally { button.disabled = false; }
    }, true);
  }

  // ---------------------------------------------------------------- aulas particulares
  let lessonTypesCache = [];
  async function loadPrivateSelectors() {
    const schoolId = await ownerSchoolId();
    const [studentRows, teachers, types, locations] = await Promise.all([
      window.KWMTStudents ? window.KWMTStudents.list(true) : client.from("students").select("id,name").eq("school_id", schoolId).order("name").then(r => { if (r.error) throw r.error; return r.data; }),
      client.from("teachers").select("id,name").eq("school_id", schoolId).eq("active", true).order("name"),
      client.from("lesson_types").select("id,name,duration_minutes,price,active").eq("school_id", schoolId).order("name"),
      client.from("school_locations").select("id,location_name,city,state").eq("school_id", schoolId).eq("active", true).order("location_name")
    ]);
    for (const r of [teachers, types, locations]) if (r.error) throw r.error;
    lessonTypesCache = types.data || [];
    const activeTypes = lessonTypesCache.filter(t => t.active);
    if (window.KWMTStudents) window.KWMTStudents.fillGrouped($("privateStudent"), studentRows || [], ["", "＋ Novo aluno (digite o nome abaixo)"]);
    else fill($("privateStudent"), "＋ Novo aluno (digite o nome abaixo)", studentRows, x => x.name);
    fill($("privateTeacher"), teachers.data?.length ? "Selecione o professor" : "Cadastre um professor em Ajustes", teachers.data, x => x.name);
    fill($("privateLessonType"), activeTypes.length ? "Selecione a modalidade" : "Cadastre uma modalidade em Ajustes", activeTypes,
      x => x.name + " · " + x.duration_minutes + " min · " + money(x.price));
    fill($("privateLocation"), locations.data?.length ? "Selecione o local" : "Cadastre um local em Ajustes", locations.data,
      x => x.location_name + " · " + x.city + "/" + x.state);
    // Mantém o formulário da Escolinha com as mesmas modalidades ativas.
    fill($("schoolLessonType"), activeTypes.length ? "Selecione a modalidade" : "Cadastre uma modalidade em Ajustes", activeTypes,
      x => x.name + " · " + x.duration_minutes + " min");
    fill($("teacherRuleLessonType"), "Selecione a modalidade", activeTypes, x => x.name + " · " + x.duration_minutes + " min");
    renderLessonTypes();
    syncPrivateStudentField();
  }

  function syncPrivateStudentField() {
    const select = $("privateStudent"), wrap = $("privateNewStudentWrap"), input = $("privateNewStudent");
    if (!select || !wrap || !input) return;
    const isNew = !select.value;
    wrap.hidden = !isNew;
    input.required = isNew;
    privateLookup?.sync();
  }
  $("privateStudent")?.addEventListener("change", syncPrivateStudentField);
  const privateLookup = window.KWMTStudents?.attachPhoneLookup({ selectId: "privateStudent", phoneId: "privateStudentPhone", hintId: "privatePhoneHint" });

  function syncPrivatePayment() {
    const paid = $("privatePaid"), method = $("privatePaymentMethod");
    if (paid && method) method.disabled = paid.value !== "paid";
  }
  $("privatePaid")?.addEventListener("change", syncPrivatePayment);
  const privatePrice = () => (lessonTypesCache.find(t => t.id === $("privateLessonType")?.value) || {}).price || 0;
  const privatePay = window.KWMTPayments?.attach({
    methodSelect: $("privatePaymentMethod"), instWrap: $("privateInstWrap"), instSelect: $("privateInstallments"),
    quoteEl: $("privateQuote"), amount: privatePrice, paidSelect: $("privatePaid")
  });
  $("privateLessonType")?.addEventListener("change", () => privatePay?.update());

  function privateItem(l) {
    const started = new Date(l.starts_at).getTime() <= Date.now();
    const ended = new Date(l.ends_at).getTime() <= Date.now();
    const paid = l.paid_amount != null;
    const statusTone = l.status === "completed" ? "good" : l.status === "cancelled" ? "bad" : "warn";
    const actions = [];
    if (l.status === "scheduled" && ended) actions.push('<button class="secondary" type="button" data-private-confirm="' + esc(l.lesson_id) + '">Confirmar presença</button>');
    if (l.status === "scheduled" && !started) actions.push('<button class="secondary" type="button" data-private-cancel="' + esc(l.lesson_id) + '">Cancelar aula</button>');
    if (l.status !== "cancelled" && !paid) actions.push(
      '<select data-private-method="' + esc(l.lesson_id) + '" aria-label="Forma de pagamento">' +
      (window.KWMTPayments ? window.KWMTPayments.optionsHTML() : Object.entries(PAYMENT_LABEL).map(([v, t]) => '<option value="' + v + '">' + t + '</option>').join("")) + '</select>' +
      '<select data-private-inst="' + esc(l.lesson_id) + '" aria-label="Parcelas" hidden>' + (window.KWMTPayments ? window.KWMTPayments.installmentsHTML() : '<option value="1">À vista</option>') + '</select>' +
      '<button class="secondary" type="button" data-private-pay="' + esc(l.lesson_id) + '" data-price="' + esc(l.price) + '">Registrar pagamento</button>');
    if (paid) actions.push('<button class="secondary" type="button" data-private-void="' + esc(l.lesson_id) + '">Estornar pagamento</button>');
    return '<div class="item"><strong>' + esc(l.student) + ' · ' + money(l.price) +
      ' <span class="pill ' + statusTone + '">' + esc(STATUS_LABEL[l.status] || l.status) + '</span></strong>' +
      '<div class="sub">' + dateTime(l.starts_at) + ' · ' + esc(l.lesson_type || "Modalidade") + ' · ' + esc(l.teacher) +
      (l.location ? ' · ' + esc(l.location) : '') + '<br>' +
      (paid ? 'Pago: ' + money(l.paid_amount) + ' (' + esc(PAYMENT_LABEL[l.payment_method] || l.payment_method) + ')' : 'Pagamento pendente') +
      '</div><div class="request-actions">' + actions.join("") + '</div></div>';
  }

  async function refreshPrivateHistory() {
    const target = $("privateHistory");
    if (!target) return;
    try {
      const [rows] = await Promise.all([rpc("list_private_lessons", { p_limit: 100 }), window.KWMTPayments?.loadSettings().catch(() => null)]);
      target.className = rows?.length ? "" : "empty";
      target.innerHTML = rows?.length ? rows.map(privateItem).join("") : "Nenhuma aula particular registrada.";
    } catch (error) {
      target.className = "empty";
      target.textContent = "Não foi possível carregar as aulas: " + messageOf(error);
    }
  }

  const privateForm = $("privateForm");
  if (privateForm) {
    if ($("privateDate")) $("privateDate").value = todayKey();
    syncPrivatePayment();
    privateForm.addEventListener("submit", async event => {
      event.preventDefault();
      event.stopImmediatePropagation();
      const button = privateForm.querySelector('button[type="submit"]');
      button.disabled = true;
      try {
        const date = $("privateDate").value, time = $("privateTime").value;
        if (!date || !time) throw new Error("Informe a data e o horário da aula.");
        const startsAt = new Date(date + "T" + time + ":00");
        if (Number.isNaN(startsAt.getTime())) throw new Error("Data ou horário inválido.");
        const paid = $("privatePaid").value === "paid";
        const pay = privatePay ? privatePay.values() : { method: $("privatePaymentMethod").value, channel: "direct", installments: 1 };
        const created = await rpc("create_private_lesson", {
          p_student_id: $("privateStudent").value || null,
          p_student_name: $("privateStudent").value ? null : $("privateNewStudent").value.trim(),
          p_teacher_id: $("privateTeacher").value,
          p_lesson_type_id: $("privateLessonType").value,
          p_location_id: $("privateLocation").value,
          p_starts_at: startsAt.toISOString(),
          p_paid: paid,
          p_payment_method: paid ? pay.method : null,
          p_payment_channel: paid ? pay.channel : "direct",
          p_installments: paid ? pay.installments : 1,
          p_student_phone: $("privateStudentPhone") && !$("privateStudentPhone").disabled ? ($("privateStudentPhone").value.trim() || null) : null
        });
        privateForm.reset();
        if ($("privateStudentPhone")) $("privateStudentPhone").disabled = false;
        if ($("privatePhoneHint")) $("privatePhoneHint").hidden = true;
        document.dispatchEvent(new CustomEvent("kwmt:students-changed"));
        $("privateDate").value = todayKey();
        syncPrivatePayment();
        toast(created?.quote && Number(created.quote.fee) > 0
          ? "Aula registrada. Aluno pagou " + money(created.quote.charged) + " (taxa " + money(created.quote.fee) + ")."
          : "Aula particular registrada.");
        if ($("privateQuote")) $("privateQuote").hidden = true;
        await Promise.all([loadPrivateSelectors(), refreshPrivateHistory(), refreshDashboard()]);
      } catch (error) { toast(messageOf(error)); }
      finally { button.disabled = false; }
    }, true);
  }

  document.addEventListener("kwmt:payment-settings", () => { if ($("privateHistory")?.querySelector("[data-private-method]")) refreshPrivateHistory(); });
  $("privateHistory")?.addEventListener("change", event => {
    const sel = event.target.closest("[data-private-method]");
    if (!sel) return;
    const inst = document.querySelector('[data-private-inst="' + sel.dataset.privateMethod + '"]');
    if (inst) inst.hidden = sel.value !== "credit_card|mp_tap";
  });
  $("privateHistory")?.addEventListener("click", async event => {
    const button = event.target.closest("[data-private-confirm],[data-private-cancel],[data-private-pay],[data-private-void]");
    if (!button) return;
    button.disabled = true;
    try {
      if (button.dataset.privateConfirm) {
        await rpc("confirm_lesson_attendance", { target_lesson: button.dataset.privateConfirm });
        toast("Presença confirmada.");
      } else if (button.dataset.privateCancel) {
        if (!confirm("Cancelar esta aula?")) { button.disabled = false; return; }
        await rpc("cancel_lesson", { p_lesson_id: button.dataset.privateCancel });
        toast("Aula cancelada.");
      } else if (button.dataset.privatePay) {
        const raw = document.querySelector('[data-private-method="' + button.dataset.privatePay + '"]')?.value || "pix|direct";
        const P = window.KWMTPayments;
        const { method, channel } = P ? P.parse(raw) : { method: raw, channel: "direct" };
        const inst = channel === "mp_tap" && method === "credit_card"
          ? Number(document.querySelector('[data-private-inst="' + button.dataset.privatePay + '"]')?.value || 1) : 1;
        if (P && channel !== "direct") {
          await P.loadRates();
          const q = P.quote(Number(button.dataset.price), raw, inst);
          if (q && !confirm("Cobre do aluno " + money(q.charged) + (inst > 1 ? " em " + inst + "x" : "") +
              " (taxa do Mercado Pago " + money(q.fee) + "). A escola recebe " + money(q.net) + ".\n\nRegistrar este pagamento?")) {
            button.disabled = false; return;
          }
        }
        const result = await rpc("record_lesson_payment", { p_lesson_id: button.dataset.privatePay, p_payment_method: method, p_payment_channel: channel, p_installments: inst });
        toast(result?.quote && Number(result.quote.fee) > 0 ? "Pagamento registrado: aluno pagou " + money(result.quote.charged) + "." : "Pagamento registrado.");
      } else if (button.dataset.privateVoid) {
        const reason = prompt("Motivo do estorno (opcional):", "");
        if (reason === null) { button.disabled = false; return; }
        await rpc("void_lesson_payment", { p_lesson_id: button.dataset.privateVoid, p_reason: reason });
        toast("Pagamento estornado.");
      }
      await Promise.all([refreshPrivateHistory(), refreshDashboard()]);
    } catch (error) { toast(messageOf(error)); button.disabled = false; }
  });

  // ---------------------------------------------------------------- modalidades
  function renderLessonTypes() {
    const target = $("lessonTypeList");
    if (!target) return;
    target.className = lessonTypesCache.length ? "" : "empty";
    target.innerHTML = lessonTypesCache.length ? lessonTypesCache.map(t =>
      '<div class="item"><strong>' + esc(t.name) + ' <span class="pill ' + (t.active ? "good" : "bad") + '">' + (t.active ? "Ativa" : "Inativa") + '</span></strong>' +
      '<div class="sub">' + t.duration_minutes + ' min · ' + money(t.price) + '</div>' +
      '<button class="secondary" type="button" data-toggle-type="' + esc(t.id) + '" data-active="' + (t.active ? "0" : "1") + '">' +
      (t.active ? "Desativar" : "Reativar") + '</button></div>'
    ).join("") : "Nenhuma modalidade cadastrada. Cadastre ao menos uma para poder agendar aulas.";
  }

  const lessonTypeForm = $("lessonTypeForm");
  if (lessonTypeForm) lessonTypeForm.addEventListener("submit", async event => {
    event.preventDefault();
    const button = lessonTypeForm.querySelector("button");
    button.disabled = true;
    try {
      const schoolId = await ownerSchoolId();
      const { error } = await client.from("lesson_types").insert({
        school_id: schoolId,
        name: $("newLessonTypeName").value.trim(),
        category: $("newLessonTypeCategory").value,
        duration_minutes: Number($("newLessonTypeDuration").value),
        price: Number($("newLessonTypePrice").value)
      });
      if (error) throw error;
      lessonTypeForm.reset();
      toast("Modalidade cadastrada.");
      await loadPrivateSelectors();
    } catch (error) { toast(messageOf(error)); }
    finally { button.disabled = false; }
  });

  $("lessonTypeList")?.addEventListener("click", async event => {
    const button = event.target.closest("[data-toggle-type]");
    if (!button) return;
    button.disabled = true;
    try {
      const { error } = await client.from("lesson_types").update({ active: button.dataset.active === "1" }).eq("id", button.dataset.toggleType);
      if (error) throw error;
      toast(button.dataset.active === "1" ? "Modalidade reativada." : "Modalidade desativada.");
      await loadPrivateSelectors();
    } catch (error) { toast(messageOf(error)); button.disabled = false; }
  });

  // ---------------------------------------------------------------- integração com app.js / SAY
  window.KWMTOwner = Object.freeze({
    refreshDashboard,
    getDashboard: async () => lastDashboard || refreshDashboard()
  });

  // Recarrega os dados ao trocar de aba, para refletir mudanças feitas em outro aparelho.
  document.addEventListener("kwmt:tab", event => {
    const tab = event.detail;
    if (tab === "home" || tab === "finance" || tab === "say") refreshDashboard();
    if (tab === "private") { loadPrivateSelectors().catch(e => toast(messageOf(e))); refreshPrivateHistory(); }
    if (tab === "settings") loadPrivateSelectors().catch(e => toast(messageOf(e)));
  });
  document.addEventListener("visibilitychange", () => { if (!document.hidden) refreshDashboard(); });

  (async () => {
    try {
      await Promise.all([refreshDashboard(), loadPrivateSelectors(), refreshPrivateHistory()]);
    } catch (error) {
      console.error("[KWMT painel]", error);
      toast(messageOf(error));
    }
  })();
})();
