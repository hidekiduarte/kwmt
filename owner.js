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
      document.dispatchEvent(new CustomEvent("kwmt:dashboard"));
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
  let privateTeacherList = [];
  let groupStudentRows = [];
  // Turma de 2 a 10: uma linha (aluno da lista ou novo) para cada pessoa além da 1ª.
  const groupSize = () => Math.min(10, Math.max(2, Number($("privateGroupSize")?.value) || 2));
  function fillGroupSelect(sel) {
    const keep = sel.value;
    if (window.KWMTStudents) window.KWMTStudents.fillGrouped(sel, groupStudentRows, ["", "✎ Pessoa nova (digite o nome)"]);
    else fill(sel, "✎ Pessoa nova (digite o nome)", groupStudentRows, x => x.name);
    if ([...sel.options].some(o => o.value === keep)) sel.value = keep;
  }
  function buildGroupRows(refill) {
    const box = $("privateGroupRows");
    if (!box) return;
    const want = groupSize();
    [...box.querySelectorAll("[data-group-row]")].forEach(row => { if (Number(row.dataset.groupRow) > want) row.remove(); });
    for (let n = 2; n <= want; n++) {
      let row = box.querySelector('[data-group-row="' + n + '"]');
      if (!row) {
        box.insertAdjacentHTML("beforeend",
          '<div class="group-row" data-group-row="' + n + '"><b class="group-row-title">' + n + 'º aluno</b>' +
          '<label>Pessoa nova ou aluno da escola?<select id="privateStudent' + n + '"></select></label>' +
          '<label id="privateNew' + n + 'Wrap">Nome<input id="privateNew' + n + '" autocomplete="off" autocapitalize="words" placeholder="Digite o nome da pessoa"></label>' +
          '<label id="privatePhone' + n + 'Wrap">Celular (opcional)<input id="privatePhone' + n + '" type="tel" inputmode="tel" autocomplete="off" placeholder="(48) 99999-1234"></label></div>');
        row = box.lastElementChild;
        fillGroupSelect(row.querySelector("select"));
      } else if (refill) fillGroupSelect(row.querySelector("select"));
    }
  }
  async function loadPrivateSelectors() {
    const schoolId = await ownerSchoolId();
    const [studentRows, teachers, types, locations] = await Promise.all([
      window.KWMTStudents ? window.KWMTStudents.list(true) : client.from("students").select("id,name").eq("school_id", schoolId).order("name").then(r => { if (r.error) throw r.error; return r.data; }),
      client.from("teachers").select("id,name").eq("school_id", schoolId).eq("active", true).order("name"),
      client.from("lesson_types").select("id,name,duration_minutes,price,active,kind,audience").eq("school_id", schoolId).order("name"),
      client.from("school_locations").select("id,location_name,city,state").eq("school_id", schoolId).eq("active", true).order("location_name")
    ]);
    for (const r of [teachers, types, locations]) if (r.error) throw r.error;
    lessonTypesCache = types.data || [];
    const activeTypes = lessonTypesCache.filter(t => t.active);
    if (window.KWMTStudents) {
      window.KWMTStudents.fillGrouped($("privateStudent"), studentRows || [], ["", "＋ Novo aluno (digite o nome abaixo)"]);
    } else fill($("privateStudent"), "＋ Novo aluno (digite o nome abaixo)", studentRows, x => x.name);
    groupStudentRows = studentRows || [];
    buildGroupRows(true);
    // professor pode ficar "a definir" e ser escolhido até a hora da aula (042)
    fill($("privateTeacher"), "A definir (escolher até a hora da aula)", teachers.data, x => x.name);
    privateTeacherList = teachers.data || [];
    const AUD = { adulto: "Adulto", crianca: "Criança" };
    const avulsas = activeTypes.filter(t => t.kind === "avulsa" || !t.kind)
      .concat(activeTypes.filter(t => t.kind === "grupo"));
    fill($("privateLessonType"), avulsas.length ? "Adulto ou criança? Individual ou em grupo?" : "Defina os preços em Ajustes", avulsas,
      x => x.kind === "grupo"
        ? "Em grupo · " + (AUD[x.audience] || x.name) + " · " + x.duration_minutes + " min · " + money(x.price) + " por aluno"
        : (x.kind ? "Individual · " : "") + (AUD[x.audience] || x.name) + " · " + x.duration_minutes + " min · " + money(x.price));
    renderTypePick(avulsas);
    fill($("privateLocation"), locations.data?.length ? "Selecione o local" : "Cadastre um local em Ajustes", locations.data,
      x => x.location_name + " · " + x.city + "/" + x.state);
    // Mantém o formulário da Escolinha com as mesmas modalidades ativas.
    const pacotes = activeTypes.filter(t => t.kind === "pacote" || !t.kind);
    fill($("schoolLessonType"), pacotes.length ? "Adulto ou criança?" : "Defina os preços de aula de pacote em Ajustes", pacotes,
      x => (AUD[x.audience] || x.name) + " · " + x.duration_minutes + " min");
    syncPrivateStudentField();
    syncPrivateGroup();
  }

  // ---- Escolha do tipo de aula em botões: Individual/Em grupo → Adulto/Criança → duração (se houver mais de uma)
  // O <select id="privateLessonType"> continua guardando o valor escolhido (é ele que vai para o banco).
  const pick = { kind: "avulsa", audience: "adulto", duration: 60 };
  let pickTypes = [];
  const kindOf = t => (t.kind === "grupo" ? "grupo" : "avulsa");
  function pickChoose(avoidChange) {
    const sel = $("privateLessonType");
    if (!sel) return;
    const kinds = ["avulsa", "grupo"].filter(k => pickTypes.some(t => kindOf(t) === k));
    if (!kinds.includes(pick.kind)) pick.kind = kinds[0] || "avulsa";
    const ofKind = pickTypes.filter(t => kindOf(t) === pick.kind);
    const auds = ["adulto", "crianca"].filter(a => ofKind.some(t => t.audience === a));
    if (!auds.includes(pick.audience)) pick.audience = auds[0] || "adulto";
    const durs = ofKind.filter(t => t.audience === pick.audience).sort((a, b) => b.duration_minutes - a.duration_minutes);
    let type = durs.find(t => t.duration_minutes === pick.duration) || durs.find(t => t.duration_minutes === 60) || durs[0] || null;
    if (!type && ofKind.length) type = ofKind[0];
    if (type) pick.duration = type.duration_minutes;
    const root = $("privateTypePick");
    root.querySelectorAll('[data-pick="kind"] button').forEach(b => {
      const has = kinds.includes(b.dataset.v); b.disabled = !has; b.hidden = !has && kinds.length > 0;
      b.setAttribute("aria-pressed", String(b.dataset.v === pick.kind));
    });
    root.querySelectorAll('[data-pick="audience"] button').forEach(b => {
      b.disabled = !auds.includes(b.dataset.v); b.title = b.disabled ? "Sem preço para " + b.textContent.toLowerCase() + " (Ajustes → Preços)" : "";
      b.setAttribute("aria-pressed", String(b.dataset.v === pick.audience));
    });
    const durWrap = $("privateDurWrap"), durRow = root.querySelector('[data-pick="duration"]');
    durWrap.hidden = durs.length < 2;
    durRow.innerHTML = durs.map(t => '<button type="button" data-v="' + t.duration_minutes + '" aria-pressed="' + (type && t.id === type.id) + '"><b>' + t.duration_minutes + " min</b><small>" +
      money(t.price) + (t.kind === "grupo" ? " /pessoa" : "") + "</small></button>").join("");
    const summary = $("privateTypeSummary");
    summary.innerHTML = type
      ? "<b>" + (pick.kind === "grupo" ? "Em grupo" : "Individual") + " · " + (pick.audience === "crianca" ? "Criança" : "Adulto") + " · " + type.duration_minutes + " min</b> — " +
        money(type.price) + (pick.kind === "grupo" ? " por pessoa" : "")
      : 'Defina os preços das aulas em <b>Ajustes → Preços das aulas</b>.';
    const value = type ? type.id : "";
    if (sel.value !== value) {
      sel.value = value;
      if (!avoidChange) sel.dispatchEvent(new Event("change", { bubbles: true }));
    }
  }
  function renderTypePick(types) {
    pickTypes = types || [];
    pickChoose(false);
    syncPrivateGroup();
    try { privatePay?.update?.(); } catch { /* ainda carregando */ }
  }
  $("privateTypePick")?.addEventListener("click", event => {
    const b = event.target.closest("[data-pick] button");
    if (!b || b.disabled) return;
    const kind = b.parentElement.dataset.pick;
    if (kind === "duration") pick.duration = Number(b.dataset.v); else pick[kind] = b.dataset.v;
    pickChoose(false);
  });
  // se alguém trocar o select direto (ou o formulário for limpo), os botões acompanham
  $("privateLessonType")?.addEventListener("change", () => {
    const t = lessonTypesCache.find(x => x.id === $("privateLessonType").value);
    if (t) { pick.kind = kindOf(t); pick.audience = t.audience || pick.audience; pick.duration = t.duration_minutes; }
    if ($("privateTypePick")) pickChoose(true);
  });
  $("privateForm")?.addEventListener("reset", () => setTimeout(() => { if ($("privateTypePick")) { pickChoose(false); } }, 0));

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

  const selectedPrivateType = () => lessonTypesCache.find(t => t.id === $("privateLessonType")?.value) || null;
  function groupExtras() {
    const out = [];
    for (let n = 2; n <= groupSize(); n++) {
      const sel = $("privateStudent" + n);
      if (!sel) continue;
      if (sel.value) out.push({ student_id: sel.value });
      else out.push({ name: $("privateNew" + n).value.trim(), phone: $("privatePhone" + n).value.trim() || null });
    }
    return out;
  }
  function syncPrivateGroup() {
    const type = selectedPrivateType();
    const isGroup = !!type && type.kind === "grupo";
    const wrap = $("privateGroupWrap"), payWrap = $("privatePayWrap");
    if (wrap) wrap.hidden = !isGroup;
    if (payWrap) payWrap.hidden = isGroup;
    if (isGroup && $("privatePaid")) { $("privatePaid").value = "pending"; syncPrivatePayment(); }
    for (let n = 2; n <= groupSize(); n++) {
      const sel = $("privateStudent" + n);
      if (!sel) continue;
      const isNew = isGroup && sel.value === "";
      $("privateNew" + n + "Wrap").hidden = !isNew;
      $("privatePhone" + n + "Wrap").hidden = !isNew;
      $("privateNew" + n).required = isNew;
    }
    const note = $("privateGroupNote");
    if (note) {
      const count = 1 + groupExtras().length;
      note.hidden = !isGroup;
      if (isGroup) note.innerHTML = "<b>Total da turma: " + money(type.price * count) + "</b> (" + count + " × " + money(type.price) + " por pessoa), uma aula com um professor. " +
        "Registre o pagamento de cada um no histórico abaixo.";
    }
  }
  $("privateLessonType")?.addEventListener("change", syncPrivateGroup);
  $("privateGroupSize")?.addEventListener("change", () => { buildGroupRows(false); syncPrivateGroup(); });
  $("privateGroupRows")?.addEventListener("change", syncPrivateGroup);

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

  const PRIVATE_AUD = { adulto: "Adulto", crianca: "Criança" };
  function payControls(key, price) {
    return '<details class="pay-open"><summary>💳 Registrar pagamento</summary><div class="pay-open-body">' + payControlsInner(key, price) + '</div></details>';
  }
  function payControlsInner(key, price) {
    return '<select data-private-method="' + esc(key) + '" aria-label="Forma de pagamento">' +
      (window.KWMTPayments ? window.KWMTPayments.optionsHTML() : Object.entries(PAYMENT_LABEL).map(([v, t]) => '<option value="' + v + '">' + t + '</option>').join("")) + '</select>' +
      '<select data-private-inst="' + esc(key) + '" aria-label="Parcelas" hidden>' + (window.KWMTPayments ? window.KWMTPayments.installmentsHTML() : '<option value="1">À vista</option>') + '</select>' +
      '<button class="secondary" type="button" data-private-pay="' + esc(key) + '" data-price="' + esc(price) + '">Confirmar pagamento</button>';
  }
  function privateItem(l) {
    const started = new Date(l.starts_at).getTime() <= Date.now();
    const ended = new Date(l.ends_at).getTime() <= Date.now();
    const group = !!l.group;
    const paid = l.paid_amount != null;
    const statusTone = l.status === "completed" ? "good" : l.status === "cancelled" ? "bad" : "warn";
    const kindLabel = l.kind ? (group ? "Em grupo" : "Individual") + " · " + (PRIVATE_AUD[l.audience] || "") : (l.lesson_type || "Aula");
    const actions = [];
    if (l.status === "scheduled" && ended) actions.push('<button class="secondary" type="button" data-private-confirm="' + esc(l.lesson_id) + '">Confirmar presença</button>');
    if (l.status === "scheduled" && !started) actions.push('<button class="secondary" type="button" data-private-cancel="' + esc(l.lesson_id) + '">Cancelar aula</button>');
    let payBlock = "";
    if (group) {
      payBlock = '<div class="group-pay">' + (l.students || []).map(s => {
        const key = l.lesson_id + "|" + s.student_id;
        const isPaid = s.paid_amount != null;
        return '<div class="group-pay-row"><span><b>' + esc(s.name) + '</b> · ' +
          (isPaid ? 'pagou ' + money(s.paid_amount) + ' (' + esc(PAYMENT_LABEL[s.payment_method] || s.payment_method) + ')' : 'pendente') + '</span>' +
          '<div class="request-actions">' +
          (l.status !== "cancelled" && !isPaid ? payControls(key, l.price) : "") +
          (isPaid ? '<button class="secondary" type="button" data-private-void="' + esc(key) + '">Estornar</button>' : "") +
          '</div></div>';
      }).join("") + '</div>';
    } else {
      if (l.status !== "cancelled" && !paid) actions.push(payControls(l.lesson_id, l.price));
      if (paid) actions.push('<button class="secondary" type="button" data-private-void="' + esc(l.lesson_id) + '">Estornar pagamento</button>');
    }
    const priceText = group ? 'turma de ' + (l.student_count || (l.students || []).length) + ' · ' + money(l.total) + ' no total (' + money(l.price) + ' cada)' : money(l.price);
    if (l.status === "completed") actions.push('<details class="undo-open"><summary>↩ Desfazer realizada</summary><div class="undo-body"><p>Marcou como realizada sem querer?</p>' +
      '<button class="secondary" type="button" data-private-undo="' + esc(l.lesson_id) + '" data-target="cancelled">A aula foi cancelada</button>' +
      '<button class="secondary" type="button" data-private-undo="' + esc(l.lesson_id) + '" data-target="scheduled">Voltar para agendada</button></div></details>');
    if (l.status === "completed" && !l.student_package_id) actions.push('<button class="secondary" type="button" data-private-fix="' + esc(l.lesson_id) + '" data-total="' + Number(group ? l.total : l.price) + '" data-count="' + Number(group ? (l.student_count || 1) : 1) + '">Corrigir valor</button>');
    // editar dia/horário/professor/tipo/local/aluno ou apagar (lesson-edit.js)
    actions.push('<button class="secondary le-btn" type="button" data-lesson-edit="' + esc(l.lesson_id) + '">' + (l.status === "cancelled" ? "Apagar" : "Editar ou apagar") + "</button>");
    const payText = group
      ? (l.paid_count || 0) + ' de ' + (l.student_count || 0) + ' pagaram'
      : (paid ? 'Pago: ' + money(l.paid_amount) + ' (' + esc(PAYMENT_LABEL[l.payment_method] || l.payment_method) + ')' : 'Pagamento pendente');
    const hm = new Date(l.starts_at).toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit" });
    const payTone = l.status === "cancelled" ? "" : l.student_package_id ? "good" : group ? ((l.paid_count || 0) >= (l.student_count || 0) ? "good" : "warn") : (paid ? "good" : "warn");
    return '<div class="item lesson-row status-' + esc(l.status) + '"><div class="lr-time">' + hm + '</div><div class="lr-body"><strong>' + esc(l.student) + ' · ' + priceText +
      ' <span class="pill ' + statusTone + '">' + esc(STATUS_LABEL[l.status] || l.status) + '</span></strong>' +
      '<div class="sub">' + esc(kindLabel) + ' · ' + (l.teacher ? esc(l.teacher) : '<span class="pill warn">Professor a definir</span>') + (l.location ? ' · ' + esc(l.location) : '') +
      (!l.teacher && l.status === "scheduled" ? teacherPick(l.lesson_id) : '') +
      (l.status === "cancelled" ? '' : '<br><span class="pay-tag ' + payTone + '">' + payText + '</span>') +
      '</div>' + payBlock + (actions.length ? '<div class="request-actions">' + actions.join("") + '</div>' : '') + '</div></div>';
  }

  // Histórico organizado em partes: Próximas · Confirmar presença · Aulas dadas (por mês e dia) · Canceladas.
  // Abas por professor, filtros rápidos (com contagem) e busca por aluno.
  let privateRows = [], privateTeacher = "", privateFilter = "all", privateQuery = "";
  // aula com professor a definir: escolher direto na lista
  function teacherPick(lessonId) {
    if (!privateTeacherList.length) return "";
    return '<label class="tbd-pick">Escolher professor<select data-set-teacher="' + esc(lessonId) + '"><option value="">A definir</option>' +
      privateTeacherList.map(t => '<option value="' + esc(t.id) + '">' + esc(t.name) + "</option>").join("") + "</select></label>";
  }
  document.addEventListener("change", async event => {
    const sel = event.target.closest && event.target.closest("[data-set-teacher]");
    if (!sel || !sel.value) return;
    sel.disabled = true;
    try {
      const r = await rpc("set_lesson_teacher", { p_lesson_id: sel.dataset.setTeacher, p_teacher_id: sel.value });
      toast("Professor escolhido: " + (r?.teacher || "ok") + ". Ele foi avisado.");
      document.dispatchEvent(new CustomEvent("kwmt:lessons-changed", { detail: { id: sel.dataset.setTeacher, action: "updated" } }));
    } catch (error) {
      sel.disabled = false; sel.value = "";
      toast(/já tem uma aula nesse horário|teacher_no_overlap/i.test(error?.message || "") ? "Esse professor já tem aula nesse horário. Escolha outro." : (error?.message || "Não foi possível escolher o professor."));
    }
  });
  const openMonths = new Set();
  const monthKey = iso => { const d = new Date(iso); return d.getFullYear() + "-" + String(d.getMonth() + 1).padStart(2, "0"); };
  const dayKey = iso => { const d = new Date(iso); return d.getFullYear() + "-" + String(d.getMonth() + 1).padStart(2, "0") + "-" + String(d.getDate()).padStart(2, "0"); };
  const cap = t => t.charAt(0).toUpperCase() + t.slice(1);
  const monthLabel = key => { const [y, m] = key.split("-").map(Number); return cap(new Date(y, m - 1, 1).toLocaleDateString("pt-BR", { month: "long", year: "numeric" })); };
  const dayLabel = key => { const [y, m, d] = key.split("-").map(Number); return cap(new Date(y, m - 1, d).toLocaleDateString("pt-BR", { weekday: "short", day: "2-digit", month: "2-digit" }).replace(".", "")); };
  const lessonValue = l => Number(l.group ? l.total : l.price) || 0;
  const lessonPaidValue = l => l.group ? (l.students || []).reduce((t, s) => t + (Number(s.paid_amount) || 0), 0) : (Number(l.paid_amount) || 0);
  const isUnpaid = l => l.status !== "cancelled" && !l.student_package_id && (l.group ? (l.paid_count || 0) < (l.student_count || (l.students || []).length) : l.paid_amount == null);
  function bucketOf(l) {
    if (l.status === "cancelled") return "cancelled";
    if (l.status === "completed") return "done";
    return new Date(l.ends_at).getTime() <= Date.now() ? "confirm" : "next";
  }
  function byDay(list, asc) {
    const days = new Map();
    list.slice().sort((a, b) => asc ? new Date(a.starts_at) - new Date(b.starts_at) : new Date(b.starts_at) - new Date(a.starts_at))
      .forEach(l => { const k = dayKey(l.starts_at); if (!days.has(k)) days.set(k, []); days.get(k).push(l); });
    return [...days].map(([k, items]) => '<div class="hist-day"><div class="hist-day-label">' + esc(dayLabel(k)) + "<span>" + items.length + (items.length === 1 ? " aula" : " aulas") + "</span></div>" + items.map(privateItem).join("") + "</div>").join("");
  }
  function section(key, title, hint, list, opts = {}) {
    if (!list.length) return "";
    const open = opts.open !== false;
    return '<details class="hist-section hist-' + key + '"' + (open ? " open" : "") + ' data-hist-section="' + key + '"><summary><span class="hist-title">' + esc(title) + '</span><span class="hist-count">' + list.length + "</span>" +
      (hint ? '<small>' + hint + "</small>" : "") + "</summary>" + (opts.body || byDay(list, opts.asc)) + "</details>";
  }
  function doneByMonth(list) {
    const months = new Map();
    list.slice().sort((a, b) => new Date(b.starts_at) - new Date(a.starts_at)).forEach(l => { const k = monthKey(l.starts_at); if (!months.has(k)) months.set(k, []); months.get(k).push(l); });
    const keys = [...months.keys()];
    if (!openMonths.size && keys.length) openMonths.add(keys[0]);
    return keys.map(k => {
      const items = months.get(k);
      const total = items.reduce((t, l) => t + lessonValue(l), 0), recebido = items.reduce((t, l) => t + lessonPaidValue(l), 0);
      const pend = items.filter(isUnpaid).length;
      return '<details class="hist-month" data-hist-month="' + k + '"' + (openMonths.has(k) || privateQuery || privateFilter === "unpaid" ? " open" : "") + "><summary><b>" + esc(monthLabel(k)) + "</b>" +
        '<span class="hist-month-stats"><span>' + items.length + (items.length === 1 ? " aula" : " aulas") + "</span><span>" + money(total) + "</span>" +
        (recebido ? '<span class="ok">recebido ' + money(recebido) + "</span>" : "") + (pend ? '<span class="warn">' + pend + " sem pagamento</span>" : "") + "</span></summary>" +
        byDay(items, false) + "</details>";
    }).join("");
  }
  // Tela da aba Aulas: só o que está acontecendo agora (confirmar presença, próximos 7 dias, dadas nos últimos 7 dias).
  // O resto fica no "Histórico completo", que abre numa tela própria.
  const DAY_MS = 864e5;
  function renderPrivateRecent() {
    const box = $("privateRecent");
    if (!box) return;
    const now = Date.now();
    const groups = { confirm: [], next: [], done: [] };
    privateRows.forEach(l => {
      const b = bucketOf(l), t = new Date(l.starts_at).getTime();
      if (b === "confirm") groups.confirm.push(l);
      else if (b === "next" && t - now <= 7 * DAY_MS) groups.next.push(l);
      else if (b === "done" && now - t <= 7 * DAY_MS) groups.done.push(l);
    });
    const html = section("confirm", "Confirmar presença", "já passaram e ainda não foram confirmadas", groups.confirm) +
      section("next", "Próximos 7 dias", "", groups.next, { asc: true }) +
      section("done", "Dadas nos últimos 7 dias", "", groups.done);
    box.className = html ? "" : "empty";
    box.innerHTML = html || (privateRows.length ? "Nada nos últimos 7 dias nem nos próximos. Veja tudo em Histórico completo." : "Nenhuma aula particular registrada.");
    const btn = $("openHistory");
    if (btn) btn.innerHTML = "📚 Histórico completo <b>" + privateRows.length + "</b>";
  }
  function renderPrivateHistory() {
    renderPrivateRecent();
    const target = $("privateHistory"), tabs = $("privateTeacherTabs"), filters = $("privateFilters");
    if (!target) return;
    const counts = new Map();
    privateRows.forEach(r => { const k = r.teacher || "A definir"; counts.set(k, (counts.get(k) || 0) + 1); });
    if (privateTeacher && !counts.has(privateTeacher)) privateTeacher = "";
    if (tabs) {
      const names = [...counts.keys()].sort((a, b) => counts.get(b) - counts.get(a) || a.localeCompare(b, "pt-BR"));
      tabs.innerHTML = privateRows.length ? '<button type="button" role="tab" data-private-teacher="" class="' + (privateTeacher ? "" : "selected") + '">Todos <b>' + privateRows.length + "</b></button>" +
        names.map(n => '<button type="button" role="tab" data-private-teacher="' + esc(n) + '" class="' + (privateTeacher === n ? "selected" : "") + '">' + esc(n.split(" ")[0]) + " <b>" + counts.get(n) + "</b></button>").join("") : "";
    }
    const q = privateQuery.trim().toLocaleLowerCase("pt-BR").normalize("NFD").replace(/[\u0300-\u036f]/g, "");
    const base = privateRows.filter(r => (!privateTeacher || (r.teacher || "A definir") === privateTeacher) &&
      (!q || String(r.student || "").toLocaleLowerCase("pt-BR").normalize("NFD").replace(/[\u0300-\u036f]/g, "").includes(q)));
    const groups = { next: [], confirm: [], done: [], cancelled: [] };
    base.forEach(l => groups[bucketOf(l)].push(l));
    const unpaid = base.filter(l => l.status === "completed" && isUnpaid(l));
    const FILTERS = [["all", "Tudo", base.length], ["done", "Dadas", groups.done.length], ["next", "Próximas", groups.next.length],
      ["unpaid", "A resolver", unpaid.length + groups.confirm.length], ["cancelled", "Canceladas", groups.cancelled.length]];
    if (filters) filters.innerHTML = privateRows.length ? FILTERS.map(([k, t, n]) =>
      '<button type="button" role="tab" data-private-filter="' + k + '" class="' + (privateFilter === k ? "selected" : "") + (k === "unpaid" && n ? " attention" : "") + '"' + (n || k === "all" ? "" : " disabled") + ">" + t + " <b>" + n + "</b></button>").join("") : "";
    let html = "";
    const f = privateFilter;
    if (f === "all" || f === "unpaid") html += section("confirm", "Confirmar presença", "aulas que já passaram e ainda não foram confirmadas", groups.confirm);
    if (f === "all" || f === "next") html += section("next", "Próximas aulas", "", groups.next, { asc: true });
    if (f === "all" || f === "done") html += section("done", "Aulas dadas", "por mês e dia — toque no mês para abrir", groups.done, { body: doneByMonth(groups.done) });
    if (f === "unpaid") html += section("done", "Aulas dadas sem pagamento", "registre o pagamento em cada aula", unpaid, { body: doneByMonth(unpaid) });
    if (f === "all" || f === "cancelled") html += section("cancelled", "Canceladas", "", groups.cancelled, { open: f === "cancelled" });
    target.className = html ? "" : "empty";
    target.innerHTML = html || (privateRows.length ? (q ? "Nenhuma aula de “" + esc(privateQuery.trim()) + "”." : "Nenhuma aula aqui.") : "Nenhuma aula particular registrada.");
  }
  $("privateFilters")?.addEventListener("click", event => {
    const b = event.target.closest("[data-private-filter]");
    if (!b || b.disabled) return;
    privateFilter = b.dataset.privateFilter;
    renderPrivateHistory();
  });
  let searchTimer = null;
  $("privateSearch")?.addEventListener("input", event => {
    clearTimeout(searchTimer);
    searchTimer = setTimeout(() => { privateQuery = event.target.value; renderPrivateHistory(); }, 150);
  });
  // lembra quais meses ficaram abertos
  $("privateHistory")?.addEventListener("toggle", event => {
    const m = event.target.closest?.("[data-hist-month]");
    if (!m || privateQuery) return;
    if (m.open) openMonths.add(m.dataset.histMonth); else openMonths.delete(m.dataset.histMonth);
  }, true);
  $("privateTeacherTabs")?.addEventListener("click", event => {
    const tab = event.target.closest("[data-private-teacher]");
    if (!tab) return;
    privateTeacher = tab.dataset.privateTeacher;
    renderPrivateHistory();
  });
  function onHist(type, fn) {
    for (const id of ["privateHistory", "privateRecent"]) $(id)?.addEventListener(type, fn);
  }
  function openHistory(open) {
    const sheet = $("historySheet");
    if (!sheet) return;
    sheet.hidden = !open;
    document.body.classList.toggle("sheet-open", open);
    if (open) { renderPrivateHistory(); setTimeout(() => $("privateSearch")?.focus({ preventScroll: true }), 50); }
  }
  $("openHistory")?.addEventListener("click", () => openHistory(true));
  document.querySelectorAll("[data-history-close]").forEach(b => b.addEventListener("click", () => openHistory(false)));
  document.addEventListener("keydown", e => { if (e.key === "Escape" && $("historySheet") && !$("historySheet").hidden) openHistory(false); });

  // Desfazer "realizada": cancelada ou de volta para agendada
  onHist("click", async event => {
    const b = event.target.closest("[data-private-undo]");
    if (!b) return;
    const toCancel = b.dataset.target === "cancelled";
    const lesson = privateRows.find(r => r.lesson_id === b.dataset.privateUndo);
    const who = lesson ? lesson.student + " (" + dateTime(lesson.starts_at) + ")" : "esta aula";
    const msg = toCancel
      ? "Marcar " + who + " como CANCELADA?\n\nO valor do professor por esta aula sai do relatório" + (lesson?.student_package_id ? " e o crédito volta para o pacote" : "") + "."
      : "Voltar " + who + " para AGENDADA?\n\nO valor do professor sai do relatório até você confirmar a presença de novo" + (lesson?.student_package_id ? "; o crédito volta para o pacote" : "") + ". Pagamentos do aluno ficam como estão.";
    if (!confirm(msg)) return;
    b.disabled = true;
    try {
      const r = await rpc("undo_lesson_completion", { p_lesson_id: b.dataset.privateUndo, p_target: b.dataset.target });
      toast((toCancel ? "Aula cancelada." : "Aula voltou para agendada.") +
        (Number(r?.teacher_payout_removed) > 0 ? " Saiu " + money(r.teacher_payout_removed) + " do professor." : "") +
        (r?.package_credit_returned ? " Crédito devolvido ao pacote." : ""));
      document.dispatchEvent(new CustomEvent("kwmt:payouts-changed"));
      await Promise.all([refreshPrivateHistory(), refreshDashboard()]);
    } catch (error) { toast(messageOf(error)); b.disabled = false; }
  });

  async function refreshPrivateHistory() {
    const target = $("privateHistory");
    if (!target) return;
    try {
      const [rows] = await Promise.all([rpc("list_private_lessons", { p_limit: 300 }), window.KWMTPayments?.loadSettings().catch(() => null)]);
      privateRows = rows || [];
      renderPrivateHistory();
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
        if (!$("privateLessonType").value) throw new Error("Escolha o tipo de aula (individual ou em grupo, adulto ou criança).");
        const isGroup = selectedPrivateType()?.kind === "grupo";
        if (isGroup && groupExtras().some(e => !e.student_id && !e.name)) throw new Error("Digite o nome de cada pessoa nova da turma.");
        const paid = !isGroup && $("privatePaid").value === "paid";
        const pay = privatePay ? privatePay.values() : { method: $("privatePaymentMethod").value, channel: "direct", installments: 1 };
        const created = await rpc("create_private_lesson", {
          p_student_id: $("privateStudent").value || null,
          p_student_name: $("privateStudent").value ? null : $("privateNewStudent").value.trim(),
          p_teacher_id: $("privateTeacher").value || null,
          p_lesson_type_id: $("privateLessonType").value,
          p_location_id: $("privateLocation").value,
          p_starts_at: startsAt.toISOString(),
          p_paid: paid,
          p_payment_method: paid ? pay.method : null,
          p_payment_channel: paid ? pay.channel : "direct",
          p_installments: paid ? pay.installments : 1,
          p_student_phone: $("privateStudentPhone") && !$("privateStudentPhone").disabled ? ($("privateStudentPhone").value.trim() || null) : null,
          p_group_students: selectedPrivateType()?.kind === "grupo" ? groupExtras() : []
        });
        privateForm.reset();
        if ($("privateStudentPhone")) $("privateStudentPhone").disabled = false;
        if ($("privatePhoneHint")) $("privatePhoneHint").hidden = true;
        document.dispatchEvent(new CustomEvent("kwmt:students-changed"));
        $("privateDate").value = todayKey();
        syncPrivatePayment();
        if ($("privateGroupSize")) $("privateGroupSize").value = "2";
        buildGroupRows(false);
        syncPrivateGroup();
        toast(created?.group
          ? "Aula em grupo registrada: " + (created.students || []).length + " alunos, " + money(created.total) + " no total."
          : created?.quote && Number(created.quote.fee) > 0
            ? "Aula registrada. Aluno pagou " + money(created.quote.charged) + " (taxa " + money(created.quote.fee) + ")."
            : "Aula particular registrada" + (created?.price ? ": " + money(created.price) : "") + ".");  // 044: já vem com o preço do professor especial
        if ($("privateQuote")) $("privateQuote").hidden = true;
        await Promise.all([loadPrivateSelectors(), refreshPrivateHistory(), refreshDashboard()]);
      } catch (error) { toast(messageOf(error)); }
      finally { button.disabled = false; }
    }, true);
  }

  // Corrigir o valor de uma aula concluída (ex.: turma de 2 lançada como R$300 por aluno).
  onHist("click", async event => {
    const fix = event.target.closest("[data-private-fix]");
    if (!fix) return;
    const count = Number(fix.dataset.count) || 1;
    const answer = window.prompt((count > 1 ? "Valor TOTAL da turma de " + count + " (todos juntos), em R$:" : "Valor da aula, em R$:"), String(fix.dataset.total || ""));
    if (answer == null) return;
    const total = Number(String(answer).replace(/[^\d,.-]/g, "").replace(/\.(?=\d{3}(\D|$))/g, "").replace(",", "."));
    if (!(total > 0)) { toast("Informe um valor maior que zero."); return; }
    if (count > 1 && !confirm("Turma de " + count + ": " + money(total) + " no total = " + money(total / count) + " por pessoa. Pagamentos já lançados são estornados e lançados de novo com o valor certo. Confirmar?")) return;
    fix.disabled = true;
    try {
      const res = await rpc("correct_lesson_price", { p_lesson_id: fix.dataset.privateFix, p_total: total });
      toast("Valor corrigido: " + money(res.total) + (res.students > 1 ? " (" + money(res.per_student) + " cada)" : "") +
        (res.payments_fixed ? ". " + res.payments_fixed + " pagamento(s) refeito(s)." : "."));
      await Promise.all([refreshPrivateHistory(), refreshDashboard()]);
    } catch (error) { toast(messageOf(error)); fix.disabled = false; }
  });

  document.addEventListener("kwmt:payment-settings", () => { if ($("privateHistory")?.querySelector("[data-private-method]")) refreshPrivateHistory(); });
  onHist("change", event => {
    const sel = event.target.closest("[data-private-method]");
    if (!sel) return;
    const inst = (sel.closest(".item") || document).querySelector('[data-private-inst="' + sel.dataset.privateMethod + '"]');
    if (inst) inst.hidden = sel.value !== "credit_card|mp_tap";
  });
  onHist("click", async event => {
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
        const scope = button.closest(".item") || document;
        const raw = scope.querySelector('[data-private-method="' + button.dataset.privatePay + '"]')?.value || "pix|direct";
        const P = window.KWMTPayments;
        const { method, channel } = P ? P.parse(raw) : { method: raw, channel: "direct" };
        const inst = channel === "mp_tap" && method === "credit_card"
          ? Number(scope.querySelector('[data-private-inst="' + button.dataset.privatePay + '"]')?.value || 1) : 1;
        if (P && channel !== "direct") {
          await P.loadRates();
          const q = P.quote(Number(button.dataset.price), raw, inst);
          if (q && !confirm("Cobre do aluno " + money(q.charged) + (inst > 1 ? " em " + inst + "x" : "") +
              " (taxa do Mercado Pago " + money(q.fee) + "). A escola recebe " + money(q.net) + ".\n\nRegistrar este pagamento?")) {
            button.disabled = false; return;
          }
        }
        const [lessonId, studentId] = button.dataset.privatePay.split("|");
        const result = await rpc("record_lesson_payment", { p_lesson_id: lessonId, p_payment_method: method, p_payment_channel: channel, p_installments: inst, p_student_id: studentId || null });
        toast(result?.quote && Number(result.quote.fee) > 0 ? "Pagamento registrado: aluno pagou " + money(result.quote.charged) + "." : "Pagamento registrado.");
      } else if (button.dataset.privateVoid) {
        const reason = prompt("Motivo do estorno (opcional):", "");
        if (reason === null) { button.disabled = false; return; }
        const [lessonId, studentId] = button.dataset.privateVoid.split("|");
        await rpc("void_lesson_payment", { p_lesson_id: lessonId, p_reason: reason, p_student_id: studentId || null });
        toast("Pagamento estornado.");
      }
      await Promise.all([refreshPrivateHistory(), refreshDashboard()]);
    } catch (error) { toast(messageOf(error)); button.disabled = false; }
  });

  // Aula editada ou apagada (lesson-edit.js): recarrega a lista e os números
  document.addEventListener("kwmt:lessons-changed", () => { refreshPrivateHistory(); refreshDashboard(); });
  // Preços mudaram em Ajustes: recarrega as listas "Aula para".
  document.addEventListener("kwmt:payouts-changed", () => refreshDashboard());
  document.addEventListener("kwmt:lesson-types-changed", () => loadPrivateSelectors().catch(() => {}));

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
