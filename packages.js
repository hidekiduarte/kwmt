/* KWMT — página "Pacotes" (migration 029).
 * Lista de alunos com pacote e, para cada aluno, uma tela com:
 * pacote atual (ajustar aulas/valor/validade, receber, renovar, cancelar), configuração das aulas
 * (professor, aula, local e horários fixos), agendamento de várias aulas de uma vez,
 * aulas do pacote (confirmar, remarcar, cancelar, desfazer), pagamentos e pacotes anteriores.
 * Todas as regras e conferências ficam no banco; esta tela só mostra e chama as funções.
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
    clearTimeout(toast.timer); toast.timer = setTimeout(() => { el.style.display = "none"; }, 4200);
  };
  const messageOf = e => String(e?.message || e || "Algo deu errado.").replace(/^(Error|PostgrestError):\s*/, "");
  async function rpc(name, args) {
    const { data, error } = await client.rpc(name, args || {});
    if (error) throw error;
    return data;
  }
  const digits = v => String(v || "").replace(/\D/g, "");
  const fold = s => String(s || "").toLocaleLowerCase("pt-BR").normalize("NFD").replace(/[\u0300-\u036f]/g, "");
  const plural = (n, one, many) => n + " " + (Number(n) === 1 ? one : many);

  // ------------------------------------------------------------------ datas (São Paulo, UTC-3 o ano todo)
  const DOW = ["Dom", "Seg", "Ter", "Qua", "Qui", "Sex", "Sáb"];
  const DOW_LONG = ["domingo", "segunda", "terça", "quarta", "quinta", "sexta", "sábado"];
  const spParts = v => {
    const f = new Intl.DateTimeFormat("pt-BR", { timeZone: "America/Sao_Paulo", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", weekday: "short", hourCycle: "h23" })
      .formatToParts(new Date(v)).reduce((o, p) => (o[p.type] = p.value, o), {});
    return { date: f.year + "-" + f.month + "-" + f.day, time: f.hour + ":" + f.minute, dm: f.day + "/" + f.month, dmy: f.day + "/" + f.month + "/" + f.year };
  };
  const today = () => new Intl.DateTimeFormat("en-CA", { timeZone: "America/Sao_Paulo" }).format(new Date());
  const dowOf = iso => { const [y, m, d] = iso.split("-").map(Number); return new Date(Date.UTC(y, m - 1, d)).getUTCDay(); };
  const addDays = (iso, n) => { const [y, m, d] = iso.split("-").map(Number); return new Date(Date.UTC(y, m - 1, d + n)).toISOString().slice(0, 10); };
  const toIso = (date, time) => date + "T" + time + ":00-03:00";
  const when = v => { const p = spParts(v); return DOW[dowOf(p.date)].toLowerCase() + ", " + p.dm + " às " + p.time; };
  const slotsText = slots => {
    const list = (slots || []).slice().sort((a, b) => a.dow - b.dow || String(a.time).localeCompare(String(b.time)));
    if (!list.length) return "";
    const byTime = new Map();
    list.forEach(s => { if (!byTime.has(s.time)) byTime.set(s.time, []); byTime.get(s.time).push(DOW[s.dow]); });
    return [...byTime].map(([t, days]) => days.join(days.length === 2 ? " e " : ", ") + " " + t).join(" · ");
  };

  const METHOD = { cash: "Dinheiro", pix: "Pix", credit_card: "Cartão de crédito", debit_card: "Cartão de débito", bank_transfer: "Transferência", other: "Outro" };
  const Pay = () => window.KWMTPayments;

  // ------------------------------------------------------------------ estado
  let list = [];
  let filter = null;
  let query = "";
  let detail = null;      // resposta de get_student_package_detail
  let openForm = null;    // "pay" | "adjust" | "renew" | null
  let reschedId = null;   // aula com o formulário de remarcar aberto
  let loadingList = false;

  const now = () => Date.now();
  function statusOf(p) {
    if (!p || !p.id) return { key: "none", label: "Sem pacote", tone: "" };
    if (p.status === "cancelled") return { key: "cancelled", label: "Cancelado", tone: "muted" };
    if (p.status === "completed") return { key: "completed", label: "Encerrado", tone: "muted" };
    if (p.status === "expired" || (p.expires_at && Date.parse(p.expires_at) < now())) return { key: "expired", label: "Vencido", tone: "bad" };
    if (Number(p.purchased) - Number(p.used) <= 2) return { key: "ending", label: "Acabando", tone: "warn" };
    return { key: "active", label: "Ativo", tone: "good" };
  }
  const isActive = p => p && p.status === "active";

  // ------------------------------------------------------------------ lista
  async function loadList() {
    if (loadingList) return;
    loadingList = true;
    try {
      list = (await rpc("list_package_students")) || [];
      if (filter === null) filter = list.some(s => isActive(s.package)) ? "active" : "all";
      renderList();
    } catch (e) {
      const box = $("pkgList");
      if (box) { box.className = "empty"; box.textContent = /list_package_students|function/i.test(messageOf(e)) ? "A página de pacotes ainda não está disponível neste servidor." : messageOf(e); }
    } finally { loadingList = false; }
  }

  const FILTERS = [
    ["active", "Ativos", s => isActive(s.package)],
    ["ending", "Acabando", s => isActive(s.package) && Number(s.package.purchased) - Number(s.package.used) <= 2],
    ["owing", "A receber", s => s.package?.status !== "cancelled" && Number(s.package?.outstanding) > 0],
    ["unscheduled", "Sem aula marcada", s => isActive(s.package) && Number(s.package.scheduled) === 0 && Number(s.package.free) > 0],
    ["closed", "Encerrados", s => ["completed", "expired", "cancelled"].includes(s.package?.status)],
    ["all", "Todos", () => true],
  ];

  function bar(p) {
    const total = Math.max(1, Number(p.purchased) || 1);
    const done = Math.min(100, Number(p.used) / total * 100), sched = Math.min(100 - done, Number(p.scheduled) / total * 100);
    return '<div class="pkg-bar" aria-hidden="true"><i class="done" style="width:' + done.toFixed(1) + '%"></i><i class="sched" style="width:' + sched.toFixed(1) + '%"></i></div>';
  }

  function renderList() {
    const stats = $("pkgStats");
    const active = list.filter(s => isActive(s.package));
    if (stats) stats.innerHTML =
      '<article class="stat dark"><small>Alunos com pacote ativo</small><strong>' + active.length + "</strong></article>" +
      '<article class="stat"><small>Aulas livres para marcar</small><strong>' + active.reduce((t, s) => t + Math.max(0, Number(s.package.free) || 0), 0) + "</strong></article>" +
      '<article class="stat"><small>A receber de pacotes</small><strong class="' + (list.some(s => s.package?.status !== "cancelled" && Number(s.package?.outstanding) > 0) ? "neg" : "") + '">' +
        money(list.filter(s => s.package?.status !== "cancelled").reduce((t, s) => t + (Number(s.package?.outstanding) || 0), 0)) + "</strong></article>" +
      '<article class="stat"><small>Presença para confirmar</small><strong>' + list.reduce((t, s) => t + (Number(s.to_confirm) || 0), 0) + "</strong></article>";

    const q = fold(query);
    const base = list.filter(s => !q || fold(s.name).includes(q));
    const fl = $("pkgFilters");
    if (fl) fl.innerHTML = FILTERS.map(([k, t, fn]) => {
      const n = base.filter(fn).length;
      return '<button type="button" role="tab" data-pkg-filter="' + k + '" class="' + (filter === k ? "selected" : "") + ((k === "owing" || k === "unscheduled") && n ? " attention" : "") + '"' + (n || k === "all" || filter === k ? "" : " disabled") + ">" + t + " <b>" + n + "</b></button>";
    }).join("");
    const fn = (FILTERS.find(f => f[0] === filter) || FILTERS[5])[2];
    const rows = base.filter(fn);
    const box = $("pkgList");
    if (!box) return;
    if (!rows.length) {
      box.className = "empty";
      box.textContent = list.length ? (q ? "Nenhum aluno com “" + query.trim() + "”." : "Nenhum aluno neste filtro.") : "Nenhum pacote ainda. Toque em “＋ Novo pacote” para cadastrar o primeiro.";
      return;
    }
    box.className = "pkg-list";
    box.innerHTML = rows.map(card).join("");
  }

  function card(s) {
    const p = s.package || {}, st = statusOf(p), set = s.settings || {};
    const tags = [];
    if (p.status !== "cancelled" && Number(p.outstanding) > 0) tags.push('<span class="pay-tag warn">falta ' + money(p.outstanding) + "</span>");
    if (Number(s.to_confirm) > 0) tags.push('<span class="pay-tag warn">' + plural(s.to_confirm, "presença", "presenças") + " para confirmar</span>");
    if (isActive(p) && p.expires_at) {
      const days = Math.ceil((Date.parse(p.expires_at) - now()) / 864e5);
      if (days >= 0 && days <= 14) tags.push('<span class="pay-tag warn">vence ' + spParts(p.expires_at).dm + "</span>");
    }
    const fixed = slotsText(set.weekly_slots);
    const line2 = isActive(p)
      ? (s.next_lesson ? "Próxima: " + when(s.next_lesson) : (Number(p.free) > 0 ? "Sem aula marcada" : "Todas as aulas já marcadas"))
      : (s.last_lesson ? "Última aula: " + spParts(s.last_lesson).dmy : "");
    return '<article class="item pkg-card" role="button" tabindex="0" data-pkg-open="' + esc(s.student_id) + '" aria-label="Abrir pacote de ' + esc(s.name) + '">' +
      '<div class="pkg-card-top"><strong>' + esc(s.name) + '</strong><span class="pill ' + st.tone + '">' + st.label + "</span></div>" +
      (p.id ? bar(p) + '<small class="pkg-count">' + Number(p.used) + " de " + Number(p.purchased) + " feitas · " + Number(p.scheduled) + " agendada" + (Number(p.scheduled) === 1 ? "" : "s") + " · <b>" + Math.max(0, Number(p.free)) + " livre" + (Number(p.free) === 1 ? "" : "s") + "</b></small>" : "") +
      (line2 ? "<small>" + esc(line2) + "</small>" : "") +
      (fixed ? '<small class="pkg-fixed">🔁 ' + esc(fixed) + (set.teacher ? " · " + esc(set.teacher) : "") + "</small>" : "") +
      (tags.length ? '<div class="hist-tags">' + tags.join("") + "</div>" : "") +
      "</article>";
  }

  // ------------------------------------------------------------------ tela do aluno
  async function openStudent(studentId, keepForm) {
    const sheet = $("pkgSheet");
    if (!sheet) return;
    if (!keepForm) { openForm = null; reschedId = null; }
    if (sheet.hidden) {
      sheet.hidden = false; document.body.classList.add("sheet-open");
      const s = list.find(x => x.student_id === studentId);
      $("pkgSheetTitle").textContent = s?.name || "Aluno";
      $("pkgSheetSub").textContent = "";
      $("pkgDetail").className = "empty"; $("pkgDetail").textContent = "Carregando...";
    }
    try {
      detail = await rpc("get_student_package_detail", { p_student_id: studentId });
      renderDetail();
    } catch (e) { $("pkgDetail").className = "empty"; $("pkgDetail").textContent = messageOf(e); }
  }
  function closeStudent() {
    const sheet = $("pkgSheet");
    if (!sheet || sheet.hidden) return;
    sheet.hidden = true; document.body.classList.remove("sheet-open");
    detail = null; openForm = null; reschedId = null;
  }
  const current = () => detail?.packages?.[0] || null;

  function renderDetail() {
    if (!detail) return;
    const st = detail.student, set = detail.settings || {}, p = current();
    $("pkgSheetTitle").textContent = st.name;
    const phone = digits(st.phone);
    $("pkgSheetSub").innerHTML = '<button type="button" class="pkg-rename" data-pkg-rename>✏️ Mudar nome</button>' +
      (phone ? '<a href="https://wa.me/' + esc(phone) + '" target="_blank" rel="noopener">WhatsApp</a>' : "") +
      (st.removed ? ' <span class="pill muted">removido</span>' : "");
    const box = $("pkgDetail");
    box.className = "pkg-detail";
    box.innerHTML = [
      p ? packageBlock(p) : '<div class="panel pkg-block"><p class="note">Este aluno ainda não tem pacote.</p></div>',
      st.removed ? "" : configBlock(set),
      p && isActive(p) && !st.removed ? scheduleBlock(p, set) : "",
      p ? lessonsBlock(p) : "",
      p ? receiptsBlock(p) : "",
      olderBlock(detail.packages.slice(1)),
    ].join("");
    afterRender();
  }

  function packageBlock(p) {
    const s = statusOf(p);
    const actions = [];
    if (p.status !== "cancelled" && Number(p.outstanding) > 0) actions.push('<button type="button" class="primary" data-pkg-form="pay">Receber pagamento</button>');
    if (p.status !== "cancelled") actions.push('<button type="button" class="secondary" data-pkg-form="adjust">Ajustar pacote</button>');
    actions.push('<button type="button" class="secondary" data-pkg-form="renew">Renovar (novo pacote)</button>');
    if (p.status === "active") actions.push('<button type="button" class="danger-link" data-pkg-cancel-package>Cancelar pacote</button>');
    return '<div class="panel pkg-block pkg-current">' +
      '<div class="pkg-block-head"><h3>Pacote atual</h3><span class="pill ' + s.tone + '">' + s.label + "</span></div>" +
      bar(p) +
      '<div class="pkg-nums">' +
        num("Compradas", p.purchased) + num("Feitas", p.used) + num("Agendadas", p.scheduled) + num("Livres", Math.max(0, p.free), "hl") +
      "</div>" +
      '<div class="pkg-money">' +
        "<span>Valor <b>" + money(p.contracted) + "</b>" + (Number(p.purchased) ? " <small>(" + money(Number(p.contracted) / Number(p.purchased)) + " por aula)</small>" : "") + "</span>" +
        "<span>Pago <b>" + money(p.paid) + "</b></span>" +
        (Number(p.outstanding) > 0 && p.status !== "cancelled" ? '<span class="neg">Falta <b>' + money(p.outstanding) + "</b></span>" : '<span class="pos">Quitado</span>') +
      "</div>" +
      '<p class="note pkg-dates">Comprado em ' + spParts(p.purchased_at).dmy + " · " + (p.expires_at ? "vale até " + spParts(p.expires_at).dmy : "sem validade") + "</p>" +
      (Number(p.outstanding) > 0 && p.status === "active" ? '<p class="note warn-note">Com valor em aberto, o app não deixa confirmar presença das aulas deste pacote. Registre o pagamento primeiro.</p>' : "") +
      '<div class="pkg-actions">' + actions.join("") + "</div>" +
      (openForm === "pay" ? payForm(p) : openForm === "adjust" ? adjustForm(p) : openForm === "renew" ? renewForm(p) : "") +
      "</div>";
  }
  const num = (label, v, cls) => '<div class="pkg-num ' + (cls || "") + '"><strong>' + Number(v || 0) + "</strong><small>" + label + "</small></div>";

  function payForm(p) {
    return '<form class="form pkg-inline" id="pkgPayForm"><h4>Receber pagamento</h4>' +
      '<label>Valor recebido (R$)<input id="pkgPayAmount" type="number" min="0.01" step="0.01" max="' + Number(p.outstanding) + '" value="' + Number(p.outstanding).toFixed(2) + '" required></label>' +
      '<label>Forma de pagamento<select id="pkgPayMethod"></select></label>' +
      '<label id="pkgPayInstWrap" hidden>Parcelas no cartão<select id="pkgPayInst"></select></label>' +
      '<p id="pkgPayQuote" class="pay-quote" hidden></p>' +
      '<label>Data<input id="pkgPayDate" type="date" value="' + today() + '" max="' + today() + '" required></label>' +
      '<div class="pkg-actions"><button class="primary" type="submit">Salvar pagamento</button><button class="secondary" type="button" data-pkg-form="">Fechar</button></div></form>';
  }
  function adjustForm(p) {
    const minLessons = Number(p.used) + Number(p.scheduled);
    const exp = p.expires_at ? spParts(p.expires_at).date : "";
    return '<form class="form pkg-inline" id="pkgAdjustForm"><h4>Ajustar pacote</h4>' +
      '<label>Quantidade de aulas<div class="pkg-stepper"><button type="button" class="secondary" data-step="-1" aria-label="Uma aula a menos">−</button>' +
        '<input id="pkgAdjLessons" type="number" min="' + Math.max(1, minLessons) + '" max="500" step="1" value="' + Number(p.purchased) + '" required>' +
        '<button type="button" class="secondary" data-step="1" aria-label="Uma aula a mais">＋</button></div></label>' +
      '<p class="note">Mínimo ' + Math.max(1, minLessons) + " (já tem " + plural(p.used, "feita", "feitas") + " e " + plural(p.scheduled, "agendada", "agendadas") + ").</p>" +
      '<label>Valor total do pacote (R$)<input id="pkgAdjAmount" type="number" min="' + Number(p.paid).toFixed(2) + '" step="0.01" value="' + Number(p.contracted).toFixed(2) + '" required></label>' +
      '<p class="note" id="pkgAdjHint"></p>' +
      '<label>Vale até<input id="pkgAdjExpires" type="date" min="' + today() + '" value="' + esc(exp) + '"></label>' +
      '<label class="check"><input id="pkgAdjNoExpiry" type="checkbox"' + (p.expires_at ? "" : " checked") + "> Sem validade</label>" +
      '<div class="pkg-actions"><button class="primary" type="submit">Salvar ajuste</button><button class="secondary" type="button" data-pkg-form="">Fechar</button></div></form>';
  }
  function renewForm(p) {
    const set = detail.settings || {};
    const unit = Number(set.unit_price) || (Number(p.purchased) ? Math.round(Number(p.contracted) / Number(p.purchased) * 100) / 100 : "");
    return '<form class="form pkg-inline" id="pkgRenewForm"><h4>Novo pacote para ' + esc(detail.student.name) + "</h4>" +
      '<label>Quantidade de aulas<input id="pkgRenLessons" type="number" min="1" max="500" step="1" value="' + Number(p.purchased) + '" required></label>' +
      '<label>Preço por aula (R$)<input id="pkgRenUnit" type="number" min="0.01" step="0.01" value="' + esc(unit) + '" required></label>' +
      '<p class="note" id="pkgRenTotal"></p>' +
      '<label>Pagamento<select id="pkgRenPaid"><option value="paid">Pago</option><option value="pending">Pendente</option></select></label>' +
      '<label>Forma de pagamento<select id="pkgRenMethod"></select></label>' +
      '<label id="pkgRenInstWrap" hidden>Parcelas no cartão<select id="pkgRenInst"></select></label>' +
      '<p id="pkgRenQuote" class="pay-quote" hidden></p>' +
      '<label>Data da venda<input id="pkgRenDate" type="date" value="' + today() + '" required></label>' +
      '<p class="note" id="pkgRenValidity">' + esc(validityText(today())) + "</p>" +
      (isActive(p) && Number(p.free) > 0 ? '<p class="note">O pacote atual ainda tem ' + plural(p.free, "aula livre", "aulas livres") + ". Os dois ficam ativos; as aulas novas usam o pacote que você escolher ao agendar.</p>" : "") +
      '<div class="pkg-actions"><button class="primary" type="submit">Criar novo pacote</button><button class="secondary" type="button" data-pkg-form="">Fechar</button></div></form>';
  }

  function configBlock(set) {
    const o = detail.options || {};
    const opt = (rows, sel, label, empty) => '<option value="">' + empty + "</option>" + rows.map(r => '<option value="' + esc(r.id) + '"' + (r.id === sel ? " selected" : "") + ">" + esc(label(r)) + "</option>").join("");
    const slots = set.weekly_slots || [];
    const timeFor = d => (slots.find(s => Number(s.dow) === d) || {}).time || "";
    return '<form class="panel pkg-block form" id="pkgCfgForm"><div class="pkg-block-head"><h3>Configuração das aulas</h3>' +
      (set.updated_at ? '<small class="note">salva em ' + spParts(set.updated_at).dm + "</small>" : "") + "</div>" +
      '<p class="note">O jeito de sempre deste aluno. Usado para agendar as aulas do pacote.</p>' +
      '<label>Professor<select id="pkgCfgTeacher">' + opt(o.teachers || [], set.teacher_id, r => r.name, "A definir (escolher até a hora da aula)") + "</select></label>" +
      '<label>Aula<select id="pkgCfgType">' + opt(o.lesson_types || [], set.lesson_type_id, r => r.label + (Number(r.price) ? " · " + money(r.price) : ""), (o.lesson_types || []).length ? "Adulto ou criança?" : "Defina o preço da aula de pacote em Ajustes") + "</select></label>" +
      '<label>Local<select id="pkgCfgLocation">' + opt(o.locations || [], set.location_id, r => r.name, "Escolha o local") + "</select></label>" +
      '<fieldset class="pkg-days"><legend>Dias e horários fixos</legend><div class="pkg-day-row">' +
        DOW.map((d, i) => '<button type="button" class="pkg-day" data-dow="' + i + '" aria-pressed="' + (timeFor(i) ? "true" : "false") + '" aria-label="' + DOW_LONG[i] + '">' + d + "</button>").join("") +
      '</div><div class="pkg-times" id="pkgTimes">' +
        DOW.map((d, i) => '<label class="pkg-time"' + (timeFor(i) ? "" : " hidden") + ">" + DOW_LONG[i] + ' <input type="time" data-slot-time="' + i + '" value="' + esc(timeFor(i) || "09:00") + '"></label>').join("") +
      "</div></fieldset>" +
      '<label>Observações<textarea id="pkgCfgNotes" maxlength="500" rows="2" placeholder="Ex.: prefere a praia do meio, traz a própria prancha">' + esc(set.notes || "") + "</textarea></label>" +
      '<button class="primary" type="submit">Salvar configuração</button></form>';
  }

  function scheduleBlock(p, set) {
    const free = Math.max(0, Number(p.free));
    if (!free) return '<div class="panel pkg-block"><h3>Agendar aulas</h3><p class="note">Sem aulas livres neste pacote. Use “Ajustar pacote” para pôr mais aulas ou “Renovar”.</p></div>';
    return '<div class="panel pkg-block form" id="pkgSchedBlock"><div class="pkg-block-head"><h3>Agendar aulas</h3><span class="pill">' + plural(free, "livre", "livres") + "</span></div>" +
      '<div class="pkg-sched-row"><label>A partir de<input id="pkgSchedFrom" type="date" value="' + today() + '"></label>' +
      '<label>Quantas aulas<input id="pkgSchedCount" type="number" min="1" max="' + free + '" value="' + free + '"></label></div>' +
      '<div id="pkgPreview" class="pkg-preview"></div>' +
      '<button class="primary" type="button" id="pkgSchedGo" disabled>Agendar</button>' +
      '<details class="pkg-one"><summary>Marcar uma aula fora do horário fixo</summary><div class="pkg-sched-row">' +
        '<label>Dia<input id="pkgOneDate" type="date" value="' + today() + '"></label><label>Horário<input id="pkgOneTime" type="time" value="09:00"></label></div>' +
        '<button class="secondary" type="button" id="pkgOneGo">Agendar esta aula</button></details>' +
      '<div id="pkgSchedResult"></div></div>';
  }

  function lessonRow(l, kind) {
    const p = spParts(l.starts_at);
    const sub = [l.teacher || (l.status === "scheduled" ? "Professor a definir" : ""), l.location, l.minutes ? l.minutes + " min" : ""].filter(Boolean).join(" · ");
    let actions = "";
    if (kind === "confirm") actions = '<button type="button" class="primary" data-pkg-confirm="' + esc(l.id) + '">Confirmar presença</button><button type="button" class="secondary" data-pkg-cancel-lesson="' + esc(l.id) + '">Cancelar</button>';
    else if (kind === "next") actions = '<button type="button" class="secondary" data-pkg-resched="' + esc(l.id) + '">Remarcar</button><button type="button" class="secondary" data-pkg-cancel-lesson="' + esc(l.id) + '">Cancelar</button>';
    else if (kind === "done") actions = '<details class="undo-open"><summary>↩ Desfazer</summary><div class="undo-choices">' +
      '<button type="button" class="secondary" data-pkg-undo="' + esc(l.id) + '" data-target="cancelled">A aula foi cancelada</button>' +
      '<button type="button" class="secondary" data-pkg-undo="' + esc(l.id) + '" data-target="scheduled">Voltar para agendada</button></div></details>';
    actions += '<button type="button" class="secondary le-btn" data-lesson-edit="' + esc(l.id) + '">Editar ou apagar</button>';
    const resched = reschedId === l.id ? reschedForm(l) : "";
    return '<div class="item lesson-row"><span class="lr-time">' + esc(p.time) + '</span><div class="lr-body"><strong>' + esc(DOW[dowOf(p.date)] + ", " + p.dmy) + "</strong>" +
      (sub ? "<small>" + esc(sub) + "</small>" : "") + (actions ? '<div class="pkg-lesson-actions">' + actions + "</div>" : "") + resched + "</div></div>";
  }
  function reschedForm(l) {
    const p = spParts(l.starts_at);
    const teachers = detail.options?.teachers || [];
    return '<form class="form pkg-inline" data-resched-form="' + esc(l.id) + '"><div class="pkg-sched-row">' +
      '<label>Novo dia<input type="date" name="d" value="' + esc(p.date) + '" required></label><label>Horário<input type="time" name="t" value="' + esc(p.time) + '" required></label></div>' +
      '<label>Professor<select name="teacher">' + (l.teacher_id ? "" : '<option value="" selected>A definir</option>') + teachers.map(t => '<option value="' + esc(t.id) + '"' + (t.id === l.teacher_id ? " selected" : "") + ">" + esc(t.name) + "</option>").join("") + "</select></label>" +
      '<div class="pkg-actions"><button class="primary" type="submit">Salvar novo horário</button><button class="secondary" type="button" data-pkg-resched="">Fechar</button></div></form>';
  }
  function lessonsBlock(p) {
    const ls = p.lessons || [];
    const t = now();
    const confirm = ls.filter(l => l.status === "scheduled" && Date.parse(l.ends_at) < t);
    const next = ls.filter(l => l.status === "scheduled" && Date.parse(l.ends_at) >= t);
    const done = ls.filter(l => l.status === "completed").reverse();
    const cancelled = ls.filter(l => l.status === "cancelled").reverse();
    const sec = (title, rows, kind, extra) => rows.length ? '<div class="hist-sec"><div class="hist-sec-head"><h4>' + title + " <b>" + rows.length + "</b></h4>" + (extra || "") + "</div>" + rows.map(l => lessonRow(l, kind)).join("") + "</div>" : "";
    const body = sec("Confirmar presença", confirm, "confirm") + sec("Próximas aulas", next, "next") + sec("Aulas feitas", done, "done") +
      (cancelled.length ? '<details class="hist-sec"><summary><h4>Canceladas <b>' + cancelled.length + "</b></h4></summary>" + cancelled.map(l => lessonRow(l, "cancelled")).join("") + "</details>" : "");
    return '<div class="panel pkg-block"><h3>Aulas do pacote</h3>' + (body || '<p class="note">Nenhuma aula marcada neste pacote ainda.</p>') + "</div>";
  }
  function receiptsBlock(p) {
    const rs = p.receipts || [];
    return '<div class="panel pkg-block"><h3>Pagamentos do pacote</h3>' + (rs.length ? rs.map(r => {
      const d = spParts(r.received_at);
      const sub = [METHOD[r.method] || r.method, Number(r.installments) > 1 ? r.installments + "x" : "", Number(r.fee) > 0 ? "taxa " + money(r.fee) : "", Number(r.refunded) > 0 ? "reembolsado " + money(r.refunded) : ""].filter(Boolean).join(" · ");
      return '<div class="item lesson-row hist-pay' + (r.voided ? " is-void" : "") + '"><span class="lr-time">' + esc(d.dm) + '</span><div class="lr-body"><strong>' + esc(sub || "Pagamento") + "</strong>" +
        (r.voided ? '<span class="pay-tag warn">estornado' + (r.void_reason ? " · " + esc(r.void_reason) : "") + "</span>" :
          (Number(r.refunded) > 0 ? "" : '<div class="pkg-lesson-actions"><button type="button" class="secondary" data-pkg-void="' + esc(r.id) + '">Estornar</button></div>')) +
        '</div><b class="hist-amount ' + (r.voided ? "void" : "in") + '">' + money(r.amount) + "</b></div>";
    }).join("") : '<p class="note">Nenhum pagamento lançado neste pacote.</p>') + "</div>";
  }
  function olderBlock(older) {
    if (!older.length) return "";
    return '<details class="panel pkg-block"><summary><h3>Pacotes anteriores <b>' + older.length + "</b></h3></summary>" + older.map(p => {
      const s = statusOf(p);
      return '<div class="item"><strong>' + Number(p.purchased) + " aulas · " + money(p.contracted) + ' <span class="pill ' + s.tone + '">' + s.label + "</span></strong>" +
        '<div class="sub">' + spParts(p.purchased_at).dmy + " · " + Number(p.used) + " feitas" + (Number(p.outstanding) > 0 && p.status !== "cancelled" ? " · falta " + money(p.outstanding) : "") + "</div></div>";
    }).join("") + "</details>";
  }

  // ------------------------------------------------------------------ depois de desenhar: formulários vivos
  function afterRender() {
    const p = current();
    if (openForm === "pay" && $("pkgPayMethod") && Pay()) {
      const h = Pay().attach({ methodSelect: $("pkgPayMethod"), instWrap: $("pkgPayInstWrap"), instSelect: $("pkgPayInst"), quoteEl: $("pkgPayQuote"), amount: () => Number($("pkgPayAmount").value) || 0 });
      $("pkgPayAmount").addEventListener("input", () => h?.update());
      $("pkgPayForm")._pay = h;
    }
    if (openForm === "renew" && $("pkgRenMethod")) {
      const total = () => (Number($("pkgRenUnit").value) || 0) * (Number($("pkgRenLessons").value) || 0);
      const syncTotal = () => { $("pkgRenTotal").textContent = "Total: " + money(total()); $("pkgRenMethod").disabled = $("pkgRenPaid").value !== "paid"; };
      const h = Pay() ? Pay().attach({ methodSelect: $("pkgRenMethod"), instWrap: $("pkgRenInstWrap"), instSelect: $("pkgRenInst"), quoteEl: $("pkgRenQuote"), amount: total, paidSelect: $("pkgRenPaid") }) : null;
      ["pkgRenUnit", "pkgRenLessons"].forEach(id => $(id).addEventListener("input", () => { syncTotal(); h?.update(); }));
      $("pkgRenPaid").addEventListener("change", syncTotal);
      syncTotal();
      $("pkgRenewForm")._pay = h;
    }
    if (openForm === "adjust" && $("pkgAdjustForm")) {
      const hint = () => {
        const n = Number($("pkgAdjLessons").value) || 0, v = Number($("pkgAdjAmount").value) || 0;
        $("pkgAdjHint").textContent = (n ? money(v / n) + " por aula. " : "") + (Number(p.paid) > 0 ? "Já pago: " + money(p.paid) + "." : "");
      };
      ["pkgAdjLessons", "pkgAdjAmount"].forEach(id => $(id).addEventListener("input", hint));
      const noExp = $("pkgAdjNoExpiry"), exp = $("pkgAdjExpires");
      const syncExp = () => { exp.disabled = noExp.checked; };
      noExp.addEventListener("change", syncExp); syncExp(); hint();
    }
    if ($("pkgSchedBlock")) {
      ["pkgSchedFrom", "pkgSchedCount"].forEach(id => $(id).addEventListener("input", renderPreview));
      renderPreview();
    }
  }

  // configuração na tela (mesmo sem salvar) → usada para agendar
  function readConfig() {
    const slots = [];
    document.querySelectorAll("#pkgCfgForm .pkg-day[aria-pressed='true']").forEach(b => {
      const d = Number(b.dataset.dow);
      const t = document.querySelector('#pkgCfgForm [data-slot-time="' + d + '"]')?.value;
      if (t) slots.push({ dow: d, time: t });
    });
    return {
      teacher: $("pkgCfgTeacher")?.value || "", type: $("pkgCfgType")?.value || "", location: $("pkgCfgLocation")?.value || "",
      slots, notes: $("pkgCfgNotes")?.value || "",
    };
  }
  function planDates(from, count, slots, expiresAt) {
    const out = [];
    if (!slots.length || !count) return out;
    const limit = expiresAt ? Date.parse(expiresAt) : Infinity;
    const minutes = Number((detail.options?.lesson_types || []).find(t => t.id === readConfig().type)?.duration_minutes) || 60;
    for (let i = 0; i < 400 && out.length < count; i++) {
      const day = addDays(from, i), dow = dowOf(day);
      slots.filter(s => s.dow === dow).sort((a, b) => a.time.localeCompare(b.time)).forEach(s => {
        if (out.length >= count) return;
        const iso = toIso(day, s.time), start = Date.parse(iso);
        if (start <= now()) return;
        if (start + minutes * 60000 > limit) return;
        out.push(iso);
      });
    }
    return out;
  }
  function renderPreview() {
    const box = $("pkgPreview"), go = $("pkgSchedGo");
    if (!box || !go) return;
    const p = current(), c = readConfig();
    const missing = [!c.type && "aula", !c.location && "local"].filter(Boolean);   // professor pode ficar a definir (042)
    if (missing.length) { box.innerHTML = '<p class="note">Escolha ' + missing.join(", ") + " na configuração acima.</p>"; go.disabled = true; go.textContent = "Agendar"; return; }
    if (!c.slots.length) { box.innerHTML = '<p class="note">Marque os dias fixos na configuração acima para agendar várias aulas de uma vez.</p>'; go.disabled = true; go.textContent = "Agendar"; return; }
    const count = Math.min(Math.max(0, Number(p.free)), Math.max(0, Number($("pkgSchedCount").value) || 0));
    const dates = planDates($("pkgSchedFrom").value || today(), count, c.slots, p.expires_at);
    if (!dates.length) { box.innerHTML = '<p class="note">Nenhum horário possível nesse período' + (p.expires_at ? " (o pacote vale até " + spParts(p.expires_at).dmy + ")" : "") + ".</p>"; go.disabled = true; go.textContent = "Agendar"; return; }
    box.innerHTML = '<p class="note">Confira os horários (desmarque o que não quiser):</p><div class="pkg-preview-list">' +
      dates.map(iso => { const w = when(iso); return '<label class="pkg-prev"><input type="checkbox" data-prev="' + esc(iso) + '" checked> ' + esc(w.charAt(0).toUpperCase() + w.slice(1)) + "</label>"; }).join("") + "</div>";
    const sync = () => { const n = box.querySelectorAll("[data-prev]:checked").length; go.disabled = !n; go.textContent = n ? "Agendar " + plural(n, "aula", "aulas") : "Agendar"; };
    box.querySelectorAll("[data-prev]").forEach(x => x.addEventListener("change", sync));
    sync();
  }

  async function schedule(starts, button) {
    const p = current(), c = readConfig();
    if (!c.type || !c.location) { toast("Escolha a aula e o local na configuração."); return; }
    button.disabled = true;
    const label = button.textContent; button.textContent = "Agendando...";
    try {
      const r = await rpc("schedule_package_lessons", { p_package_id: p.id, p_starts: starts, p_teacher_id: c.teacher || null, p_lesson_type_id: c.type, p_location_id: c.location });
      const ok = (r.created || []).length, skipped = r.skipped || [];
      await refreshAfterChange();
      toast(ok ? plural(ok, "aula agendada", "aulas agendadas") + (skipped.length ? " · " + skipped.length + " não deu" : "") + "." : "Nenhuma aula agendada.");
      const res = $("pkgSchedResult");
      if (res && skipped.length) res.innerHTML = '<div class="pkg-skipped"><strong>Não deu para agendar:</strong>' +
        skipped.map(s => "<div>" + esc(s.starts_at && !isNaN(Date.parse(s.starts_at)) ? when(s.starts_at) : String(s.starts_at)) + " — " + esc(s.reason) + "</div>").join("") + "</div>";
    } catch (e) { toast(messageOf(e)); button.disabled = false; button.textContent = label; }
  }

  async function refreshAfterChange(keepForm) {
    const id = detail?.student?.id;
    await Promise.all([id ? openStudent(id, keepForm) : null, loadList()]);
    document.dispatchEvent(new CustomEvent("kwmt:payouts-changed"));
  }

  // ------------------------------------------------------------------ eventos
  document.addEventListener("click", async event => {
    const t = event.target;
    const open = t.closest("[data-pkg-open]");
    if (open) { openStudent(open.dataset.pkgOpen); return; }
    if (t.closest("[data-pkg-close]")) { closeStudent(); return; }
    const f = t.closest("[data-pkg-filter]");
    if (f && !f.disabled) { filter = f.dataset.pkgFilter; renderList(); return; }
    if (t.closest("#pkgNewBtn")) { toggleNew(true); return; }
    if (t.closest("[data-pkg-new-close]")) { toggleNew(false); return; }
    // atalho "＋ Novo pacote" do Início abre o formulário
    const quick = t.closest('[data-tab="school"]');
    if (quick && /novo pacote/i.test(quick.textContent || "")) { setTimeout(() => toggleNew(true), 0); return; }

    if (!detail || !t.closest("#pkgSheet")) return;
    const form = t.closest("[data-pkg-form]");
    if (form) { openForm = form.dataset.pkgForm || null; renderDetail(); return; }
    const step = t.closest("#pkgAdjustForm [data-step]");
    if (step) { const i = $("pkgAdjLessons"); i.value = Math.max(Number(i.min) || 1, (Number(i.value) || 0) + Number(step.dataset.step)); i.dispatchEvent(new Event("input")); return; }
    const day = t.closest("#pkgCfgForm .pkg-day");
    if (day) {
      const on = day.getAttribute("aria-pressed") !== "true";
      day.setAttribute("aria-pressed", String(on));
      const lab = document.querySelector('#pkgCfgForm [data-slot-time="' + day.dataset.dow + '"]')?.closest("label");
      if (lab) lab.hidden = !on;
      renderPreview(); return;
    }
    if (t.closest("#pkgSchedGo")) {
      const starts = [...document.querySelectorAll("#pkgPreview [data-prev]:checked")].map(x => x.dataset.prev);
      if (starts.length) await schedule(starts, t.closest("#pkgSchedGo"));
      return;
    }
    if (t.closest("#pkgOneGo")) {
      const d = $("pkgOneDate").value, tm = $("pkgOneTime").value;
      if (!d || !tm) { toast("Escolha o dia e o horário."); return; }
      await schedule([toIso(d, tm)], t.closest("#pkgOneGo")); return;
    }
    const rs = t.closest("[data-pkg-resched]");
    if (rs) { reschedId = rs.dataset.pkgResched || null; renderDetail(); return; }
    const conf = t.closest("[data-pkg-confirm]");
    if (conf) return act(conf, () => rpc("confirm_lesson_attendance", { target_lesson: conf.dataset.pkgConfirm }), "Presença confirmada.");
    const cl = t.closest("[data-pkg-cancel-lesson]");
    if (cl) {
      if (!window.confirm("Cancelar esta aula? O crédito volta para o pacote.")) return;
      return act(cl, () => rpc("cancel_lesson", { p_lesson_id: cl.dataset.pkgCancelLesson }), "Aula cancelada. O crédito voltou para o pacote.");
    }
    const undo = t.closest("[data-pkg-undo]");
    if (undo) {
      const target = undo.dataset.target === "scheduled" ? "scheduled" : "cancelled";
      if (!window.confirm(target === "cancelled" ? "Marcar esta aula como CANCELADA?\n\nO crédito volta para o pacote e o valor do professor sai do relatório." : "Voltar esta aula para AGENDADA?\n\nO crédito volta para o pacote até você confirmar a presença de novo.")) return;
      return act(undo, () => rpc("undo_lesson_completion", { p_lesson_id: undo.dataset.pkgUndo, p_target: target }), target === "cancelled" ? "Aula marcada como cancelada." : "Aula voltou para agendada.");
    }
    const vd = t.closest("[data-pkg-void]");
    if (vd) {
      const reason = window.prompt("Motivo do estorno (ex.: lancei errado):", "");
      if (reason === null) return;
      return act(vd, () => rpc("void_package_payment", { p_receipt_id: vd.dataset.pkgVoid, p_reason: reason }), "Pagamento estornado.");
    }
    if (t.closest("[data-pkg-cancel-package]")) {
      const p = current();
      const sched = Number(p.scheduled) || 0;
      if (!window.confirm("Cancelar o pacote de " + detail.student.name + "?" + (sched ? "\n\nAs " + plural(sched, "aula agendada", "aulas agendadas") + " também serão canceladas." : "") +
        (Number(p.paid) > 0 ? "\n\nO que já foi pago (" + money(p.paid) + ") continua lançado. Se for devolver dinheiro, estorne o pagamento depois." : ""))) return;
      return act(t.closest("[data-pkg-cancel-package]"), () => rpc("cancel_student_package", { p_package_id: p.id, p_cancel_scheduled: true }), "Pacote cancelado.");
    }
  });
  document.addEventListener("keydown", e => {
    if (e.key === "Escape" && !$("pkgSheet")?.hidden) closeStudent();
    if ((e.key === "Enter" || e.key === " ") && e.target.matches?.("[data-pkg-open]")) { e.preventDefault(); e.target.click(); }
  });
  // "Criar pacote" no cadastro de alunos avulsos: abre o formulário antes de rolar até ele
  document.addEventListener("click", e => { if (e.target.closest("[data-walkin-package]")) toggleNew(true, true); }, true);

  async function act(button, fn, okMsg) {
    button.disabled = true;
    try { await fn(); toast(okMsg); await refreshAfterChange(); }
    catch (e) { toast(messageOf(e)); button.disabled = false; }
  }

  document.addEventListener("submit", async event => {
    const form = event.target;
    if (!form.closest?.("#pkgSheet")) return;
    event.preventDefault();
    const p = current();
    const btn = form.querySelector('button[type="submit"]');
    const label = btn ? btn.textContent : "";
    const busy = text => { if (btn) { btn.disabled = true; btn.textContent = text; } };
    const done = () => { if (btn) { btn.disabled = false; btn.textContent = label; } };
    try {
      if (form.id === "pkgCfgForm") {
        busy("Salvando...");
        const c = readConfig();
        await rpc("save_student_package_settings", { p_student_id: detail.student.id, p_teacher_id: c.teacher || null, p_lesson_type_id: c.type || null, p_location_id: c.location || null, p_weekly_slots: c.slots, p_notes: c.notes });
        toast("Configuração salva.");
        await refreshAfterChange(true);
      } else if (form.id === "pkgPayForm") {
        busy("Salvando...");
        const v = form._pay ? form._pay.values() : { method: "pix", channel: "direct", installments: 1 };
        const r = await rpc("record_package_payment", { p_package_id: p.id, p_amount: Number($("pkgPayAmount").value), p_method: v.method, p_channel: v.channel, p_installments: v.installments, p_received_on: $("pkgPayDate").value || null });
        openForm = null;
        toast("Pagamento registrado." + (Number(r?.outstanding) > 0 ? " Falta " + money(r.outstanding) + "." : " Pacote quitado.") + (r?.quote && Number(r.quote.fee) > 0 ? " Aluno pagou " + money(r.quote.charged) + "." : ""));
        await refreshAfterChange(true);
      } else if (form.id === "pkgAdjustForm") {
        busy("Salvando...");
        const noExp = $("pkgAdjNoExpiry").checked, exp = $("pkgAdjExpires").value;
        await rpc("adjust_student_package", { p_package_id: p.id, p_lessons_purchased: Number($("pkgAdjLessons").value), p_contracted_amount: Number($("pkgAdjAmount").value),
          p_expires_on: noExp ? null : (exp || null), p_no_expiry: noExp });
        openForm = null;
        toast("Pacote ajustado.");
        await refreshAfterChange(true);
      } else if (form.id === "pkgRenewForm") {
        busy("Criando...");
        const paid = $("pkgRenPaid").value === "paid";
        const v = paid && form._pay ? form._pay.values() : { method: null, channel: "direct", installments: 1 };
        await rpc("create_student_package", { target_student: detail.student.id, student_name: null, student_phone: null,
          unit_price: Number($("pkgRenUnit").value), lesson_count: Number($("pkgRenLessons").value), is_paid: paid,
          payment_method: paid ? v.method : null, pay_channel: paid ? v.channel : "direct", pay_installments: paid ? v.installments : 1, purchase_date: $("pkgRenDate").value });
        openForm = null;
        toast("Novo pacote criado para " + detail.student.name + ".");
        document.dispatchEvent(new CustomEvent("kwmt:students-changed"));
        await refreshAfterChange(true);
      } else if (form.dataset.reschedForm) {
        busy("Salvando...");
        const d = form.elements.d.value, tm = form.elements.t.value;
        await rpc("reschedule_lesson", { p_lesson_id: form.dataset.reschedForm, p_starts_at: toIso(d, tm), p_teacher_id: form.elements.teacher.value || null });
        reschedId = null;
        toast("Aula remarcada para " + when(toIso(d, tm)) + ".");
        await refreshAfterChange(true);
      }
    } catch (e) { toast(messageOf(e)); done(); }
  }, true);

  // validade padrão do pacote: 6 meses depois da data da venda (igual ao banco: package_default_expires_at)
  function sixMonthsAfter(iso) {
    const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(iso || "");
    if (!m) return null;
    let y = +m[1], mo = +m[2] - 1 + 6, d = +m[3];
    y += Math.floor(mo / 12); mo %= 12;
    const last = new Date(Date.UTC(y, mo + 1, 0)).getUTCDate();
    return y + "-" + String(mo + 1).padStart(2, "0") + "-" + String(Math.min(d, last)).padStart(2, "0");
  }
  function validityText(iso) {
    let end = sixMonthsAfter(iso);
    if (!end) return "";
    if (end < today()) end = sixMonthsAfter(today());
    const [y, mo, d] = end.split("-");
    return "Vale 6 meses: até " + d + "/" + mo + "/" + y + ". Dá para mudar depois em “Ajustar pacote”.";
  }
  function syncValidity(input, out) { if (input && out) out.textContent = validityText(input.value); }
  document.addEventListener("input", e => {
    if (e.target.id === "packageDate") syncValidity(e.target, $("packageValidity"));
    else if (e.target.id === "pkgRenDate") syncValidity(e.target, $("pkgRenValidity"));
  });
  document.addEventListener("change", e => {
    if (e.target.id === "packageDate") syncValidity(e.target, $("packageValidity"));
    else if (e.target.id === "pkgRenDate") syncValidity(e.target, $("pkgRenValidity"));
  });
  window.KWMTPackageValidity = Object.freeze({ text: validityText, sixMonthsAfter });

  function toggleNew(show, noScroll) {
    const wrap = $("pkgNewWrap");
    if (!wrap) return;
    wrap.hidden = !show;
    const btn = $("pkgNewBtn");
    if (btn) btn.hidden = !!show;
    if (show) syncValidity($("packageDate"), $("packageValidity"));
    if (show && !noScroll && typeof wrap.scrollIntoView === "function") wrap.scrollIntoView({ behavior: "smooth", block: "start" });
  }

  let timer = null;
  $("pkgSearch")?.addEventListener("input", e => { clearTimeout(timer); timer = setTimeout(() => { query = e.target.value; renderList(); }, 150); });

  const visible = () => $("school")?.classList.contains("active");
  document.addEventListener("kwmt:tab", e => { if (e.detail === "school") loadList(); });
  // mudar o nome do aluno direto da janela do pacote
  document.addEventListener("click", e => {
    if (!e.target.closest("[data-pkg-rename]") || !detail?.student) return;
    window.KWMTStudents?.rename(detail.student.id, detail.student.name);
  });
  document.addEventListener("kwmt:student-renamed", e => {
    const { id, name } = e.detail || {};
    list.forEach(x => { if (x.student_id === id) x.name = name; });
    if (detail?.student?.id === id) { detail.student.name = name; $("pkgSheetTitle").textContent = name; }
  });
  document.addEventListener("kwmt:students-changed", () => { if (visible() || list.length) loadList(); toggleNew(false); });
  document.addEventListener("kwmt:dashboard", () => { if (visible()) loadList(); });
  // aula editada ou apagada (lesson-edit.js): atualiza a ficha aberta e a lista
  document.addEventListener("kwmt:lessons-changed", () => { if (detail || visible() || list.length) refreshAfterChange(true).catch(() => {}); });
  if (visible()) loadList();

  window.KWMTPackages = { load: loadList, open: openStudent, planDates };
})();
