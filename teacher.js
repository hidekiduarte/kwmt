/* KWMT — área do professor.
 * Abas: Agenda (calendário do mês + aulas do dia), Financeiro (ganhos, meta, calculadora, extrato, resumo),
 * Avisos (lista + avisos no celular) e Pedidos de alunos.
 * Dados: get_teacher_portal, get_teacher_finance, list_my_notifications (migrations 017 e 032).
 * Só as aulas e os valores do próprio professor logado.
 * Sem internet: agenda do mês salva no aparelho e presença guardada até o sinal voltar.
 */
(() => {
  "use strict";
  const $ = id => document.getElementById(id);
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  if (!cfg.url || !cfg.publishableKey || !window.supabase?.createClient) return showFatal("A conexão com o sistema não está disponível.");
  const client = window.supabase.createClient(cfg.url, cfg.publishableKey, { auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true } });
  let teacher = null, portal = null, finance = null, finYear = new Date().getFullYear(), finMonthSel = null;
  let month = new Date(); month = new Date(month.getFullYear(), month.getMonth(), 1);
  let selectedDay = null, notices = { unread: 0, items: [] }, lastNoticeId = null;

  const esc = v => String(v ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
  const money = v => new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(Number(v) || 0);
  const fmtDate = v => new Date(v).toLocaleString("pt-BR", { weekday: "short", day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit" });
  const fmtTime = v => new Date(v).toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit" });
  const fmtDay = v => new Date(v).toLocaleDateString("pt-BR", { day: "2-digit", month: "2-digit" });
  const cap = s => s.charAt(0).toUpperCase() + s.slice(1);
  const MONTHS = ["jan", "fev", "mar", "abr", "mai", "jun", "jul", "ago", "set", "out", "nov", "dez"];
  const MONTHS_FULL = ["janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro"];
  const statusName = { scheduled: "Agendada", completed: "Realizada", cancelled: "Cancelada" };
  const KIND = { avulsa: "Aula avulsa", pacote: "Aula de pacote", grupo: "Aula em grupo" };
  const AUD = { adulto: "Adulto", crianca: "Criança" };
  const TABS = { agenda: "teacherLessonsSection", financeiro: "teacherFinanceSection", avisos: "teacherNoticesSection", pedidos: "teacherRequestsSection", perfil: "teacherProfileSection" };
  const SCENE = { teacherLessonsSection: "tdawn", teacherFinanceSection: "tgold", teacherNoticesSection: "tblue", teacherRequestsSection: "tdawn", teacherProfileSection: "tgold" };
  const HERO = {
    teacherLessonsSection: "Suas aulas, seus alunos e quanto você vai receber.",
    teacherFinanceSection: "Quanto você ganhou, quanto já recebeu e quanto falta para a sua meta.",
    teacherNoticesSection: "Tudo o que mudou na sua agenda e nos seus pagamentos.",
    teacherRequestsSection: "Pedidos de horário dos alunos esperando a sua resposta.",
    teacherProfileSection: "Seu horário de lembrete, o teste dos avisos e a sua apresentação."
  };
  const monthKey = d => d.getFullYear() + "-" + String(d.getMonth() + 1).padStart(2, "0") + "-01";
  const dayKey = d => { d = new Date(d); return d.getFullYear() + "-" + String(d.getMonth() + 1).padStart(2, "0") + "-" + String(d.getDate()).padStart(2, "0"); };
  const parseMoney = raw => {
    let s = String(raw ?? "").trim().replace(/[R$\s]/g, "");
    if (!s) return null;
    if (s.includes(",")) s = s.replace(/\./g, "").replace(",", ".");
    else if (/^\d{1,3}(\.\d{3})+$/.test(s)) s = s.replace(/\./g, "");
    const n = Number(s);
    return Number.isFinite(n) && n >= 0 ? n : NaN;
  };
  const phoneText = p => {
    const d = String(p || "").replace(/\D/g, "").replace(/^55(?=\d{10,11}$)/, "");
    return d.length === 11 ? "(" + d.slice(0, 2) + ") " + d.slice(2, 7) + "-" + d.slice(7) : d.length === 10 ? "(" + d.slice(0, 2) + ") " + d.slice(2, 6) + "-" + d.slice(6) : p;
  };
  // ------------------------------------------------------------------ sem internet (praia com sinal fraco)
  // A agenda do mês fica salva neste aparelho; "Confirmar presença" sem sinal entra numa fila e é enviado
  // quando a internet voltar. Sair da conta apaga tudo o que ficou salvo.
  const OFF_KEY = "kwmt_teacher_offline_v1", QUEUE_KEY = "kwmt_teacher_queue_v1";
  const isNetErr = e => !navigator.onLine || /failed to fetch|networkerror|load failed|network request failed|fetch|timeout|AuthRetryableFetchError/i.test(String((e && (e.name + " " + e.message)) || e || ""));
  const readJSON = (k, d) => { try { return JSON.parse(localStorage.getItem(k) || "") || d; } catch (_) { return d; } };
  const writeJSON = (k, v) => { try { localStorage.setItem(k, JSON.stringify(v)); } catch (_) { /* aparelho sem espaço: segue sem salvar */ } };
  const offline = () => readJSON(OFF_KEY, { teacher: null, portals: {} });
  function saveOffline(patch) {
    const o = offline(); Object.assign(o, patch);
    const keys = Object.keys(o.portals || {}).sort((a, b) => (o.portals[b].saved_at || 0) - (o.portals[a].saved_at || 0));
    keys.slice(4).forEach(k => delete o.portals[k]);          // guarda só os últimos 4 meses abertos
    writeJSON(OFF_KEY, o);
  }
  const queue = () => readJSON(QUEUE_KEY, []);
  function setOfflineBanner(savedAt) {
    const el = $("tpOffline"); if (!el) return;
    const n = queue().length;
    if (!savedAt && !n) { el.hidden = true; return; }
    el.hidden = false;
    el.innerHTML = (savedAt ? "📶 <b>Sem internet.</b> Mostrando a agenda salva " + (new Date(savedAt).toDateString() === new Date().toDateString() ? "às " + fmtTime(savedAt) : "em " + fmtDate(savedAt)) + "." : "") +
      (n ? " <span>" + n + (n === 1 ? " presença guardada" : " presenças guardadas") + " no aparelho: vai" + (n === 1 ? "" : "ão") + " ser enviada" + (n === 1 ? "" : "s") + " quando a internet voltar.</span>" : "");
  }
  // aulas com presença na fila aparecem como "presença guardada"
  function applyQueue(p) {
    const q = new Set(queue().map(x => x.lesson_id));
    (p?.lessons || []).forEach(l => { if (q.has(l.lesson_id) && l.status === "scheduled") { l.status = "completed"; l.pending_sync = true; } });
    return p;
  }
  async function flushQueue() {
    let q = queue(); if (!q.length || !navigator.onLine) { setOfflineBanner(null); return 0; }
    let sent = 0;
    const keep = [];
    for (const item of q) {
      try {
        const { error } = await client.rpc("confirm_lesson_attendance", { target_lesson: item.lesson_id });
        if (error) throw error;
        sent++;
      } catch (e) {
        if (isNetErr(e)) { keep.push(item); continue; }
        // já confirmada (pela escola ou em outro aparelho) conta como feita; outros erros saem da fila com aviso
        if (!/Somente aulas agendadas/i.test(String(e.message || ""))) message("Uma presença guardada não pôde ser enviada: " + (e.message || "erro"));
        else sent++;
      }
    }
    writeJSON(QUEUE_KEY, keep);
    setOfflineBanner(null);
    if (sent) message(sent === 1 ? "Presença guardada enviada." : sent + " presenças guardadas enviadas.");
    return sent;
  }

  function showFatal(msg) { const s = $("teacherStatus"); if (s) s.textContent = msg; document.body.style.visibility = "visible"; }
  function message(msg) { $("teacherStatus").textContent = msg; }

  async function getTeacher() {
    try { return await getTeacherOnline(); }
    catch (e) {
      const saved = offline().teacher;
      if (isNetErr(e) && saved) return saved;              // sem sinal: usa o professor salvo neste aparelho
      if (isNetErr(e)) throw new Error("Sem internet. Abra o app uma vez com internet para guardar sua agenda neste aparelho.");
      throw e;
    }
  }
  async function getTeacherOnline() {
    const { data: { session }, error } = await client.auth.getSession(); if (error) throw error;
    if (!session?.user) { location.replace("./login.html"); return null; }
    const { data, error: queryError } = await client.from("teachers").select("id,school_id,name").eq("user_id", session.user.id).eq("active", true).limit(1);
    if (queryError) throw queryError;
    if (!data?.length) { await client.auth.signOut(); location.replace("./login.html"); return null; }
    saveOffline({ teacher: data[0], user_id: session.user.id });
    return data[0];
  }

  // ------------------------------------------------------------------ abas
  function showTab(id, opts = {}) {
    if (!Object.values(TABS).includes(id)) id = TABS.agenda;
    document.querySelectorAll(".portal-section[data-tab]").forEach(s => s.classList.toggle("active", s.id === id));
    document.querySelectorAll("[data-portal-tab]").forEach(b => { const on = b.dataset.portalTab === id; b.classList.toggle("on", on); b.setAttribute("aria-current", on ? "page" : "false"); });
    $("tpHeroText").textContent = HERO[id];
    window.KWMTScene?.set(SCENE[id]);
    const name = Object.keys(TABS).find(k => TABS[k] === id);
    if (!opts.keepHash && history.replaceState) history.replaceState(null, "", "#" + name);
    if (id === TABS.financeiro && !finance) loadFinance().catch(e => message("Não foi possível abrir o financeiro: " + (e.message || "erro")));
    if (id === TABS.avisos) { renderPushCard(); if (notices.unread) markRead(null); }
    if (id === TABS.perfil) loadProfile().catch(e => message("Não foi possível abrir o perfil: " + (e.message || "erro")));
    if (!opts.noScroll) window.scrollTo({ top: 0, behavior: "smooth" });
  }
  const tabFromHash = () => TABS[String(location.hash || "").replace("#", "")] || TABS.agenda;

  // ------------------------------------------------------------------ agenda
  function payoutLine(l) {
    if (l.status === "cancelled") return "";
    if (l.payout == null) return '<div class="payout-line soft">Valor a definir pela escola</div>';
    if (l.paid) return '<div class="payout-line paid">Pago: ' + money(l.paid_amount) + (l.paid_at ? " em " + fmtDay(l.paid_at) : "") + "</div>";
    if (l.payout_final) return '<div class="payout-line due">A receber: ' + money(l.payout) + "</div>";
    return '<div class="payout-line soft">Você vai receber: ' + money(l.payout) + "</div>";
  }
  function studentsList(l) {
    return '<ul class="lesson-students">' + (l.students || []).map(s => {
      const digits = String(s.phone || "").replace(/\D/g, "");
      return '<li><span class="ls-name">' + esc(s.name) + (digits ? "<small>" + esc(phoneText(s.phone)) + "</small>" : "") + "</span>" +
        (digits ? '<span class="ls-actions"><a href="https://wa.me/' + esc(digits) + '" target="_blank" rel="noopener">WhatsApp</a><a href="tel:+' + esc(digits) + '">Ligar</a></span>' : "") + "</li>";
    }).join("") + "</ul>";
  }
  function lessonItem(l, timeOnly) {
    const status = l.status || "scheduled";
    const canConfirm = status === "scheduled" && new Date(l.ends_at).getTime() <= Date.now();
    const kind = (KIND[l.kind] || "Aula") + (AUD[l.audience] ? " · " + AUD[l.audience] : "");
    const when = timeOnly ? fmtTime(l.starts_at) + "–" + fmtTime(l.ends_at) : fmtDate(l.starts_at);
    const pill = l.pending_sync ? '<span class="pill warn">Presença guardada · envia com internet</span>'
      : '<span class="pill ' + (status === "completed" ? "good" : status === "cancelled" ? "bad" : "warn") + '">' + esc(statusName[status] || status) + "</span>";
    return '<article class="item portal-item"><strong>' + esc(when) + " " + pill + "</strong>" +
      '<div class="portal-meta">' + esc(kind) + " · " + esc(l.location || "Local a confirmar") + "</div>" +
      studentsList(l) + payoutLine(l) +
      (canConfirm ? '<div class="request-actions"><button class="secondary" data-confirm="' + esc(l.lesson_id) + '" type="button">Confirmar presença</button></div>' : "") + "</article>";
  }

  // Calendário igual ao da Agenda do proprietário (mesmas classes): semana começa na segunda.
  const lessonsByDay = () => {
    const m = new Map();
    (portal?.lessons || []).forEach(l => { const k = dayKey(l.starts_at); if (!m.has(k)) m.set(k, []); m.get(k).push(l); });
    m.forEach(list => list.sort((a, b) => new Date(a.starts_at) - new Date(b.starts_at)));
    return m;
  };
  function renderCalendar() {
    const byDay = lessonsByDay(), today = dayKey(new Date());
    const ym = monthKey(month).slice(0, 7);
    $("monthLabel").textContent = month.toLocaleDateString("pt-BR", { month: "long", year: "numeric" });
    $("yearLabel").textContent = String(month.getFullYear());
    $("tpDatePicker").value = selectedDay || "";
    const offset = (month.getDay() + 6) % 7, days = new Date(month.getFullYear(), month.getMonth() + 1, 0).getDate();
    const cells = [];
    for (let i = 0; i < offset; i++) cells.push('<div class="calendar-cell calendar-empty" aria-hidden="true"></div>');
    for (let d = 1; d <= days; d++) {
      const k = dayKey(new Date(month.getFullYear(), month.getMonth(), d));
      const n = (byDay.get(k) || []).length;
      const cls = ["calendar-cell", k === selectedDay ? "selected" : "", k === today ? "today" : ""].filter(Boolean).join(" ");
      cells.push('<button type="button" class="' + cls + '" data-day="' + k + '"><span>' + d + "</span>" +
        (n ? '<i class="calendar-dot" aria-label="' + n + ' aula(s)"></i>' : "") + (n > 1 ? "<small>" + n + "</small>" : "") + "</button>");
    }
    $("tpCal").innerHTML = cells.join("");
    const monthRows = [...byDay.entries()].filter(([k]) => k.startsWith(ym)).flatMap(([, v]) => v).sort((a, b) => new Date(a.starts_at) - new Date(b.starts_at));
    const total = monthRows.filter(l => l.status !== "cancelled").length;
    $("tpMonthCount").textContent = total + (total === 1 ? " aula neste mês" : " aulas neste mês");
    renderDay(byDay);
    renderMonthList(monthRows);
  }
  function renderDay(byDay) {
    if (!selectedDay) return;
    const [y, m, d] = selectedDay.split("-").map(Number);
    const list = byDay.get(selectedDay) || [];
    $("tpDayTitle").textContent = new Date(y, m - 1, d).toLocaleDateString("pt-BR", { weekday: "long", day: "numeric", month: "long", year: "numeric" });
    $("tpDayCount").textContent = list.length + (list.length === 1 ? " aula" : " aulas");
    const total = list.filter(l => l.status !== "cancelled" && l.payout != null).reduce((s, l) => s + Number(l.payout || 0), 0);
    $("tpDay").className = "";
    $("tpDay").innerHTML = list.length
      ? (total ? '<p class="tp-day-sum">' + money(total) + " para você neste dia</p>" : "") + list.map(l => lessonItem(l, true)).join("")
      : '<div class="empty">Nenhuma aula agendada para este dia.</div>';
  }
  function renderMonthList(rows) {
    const box = $("tpMonthList"), today = dayKey(new Date());
    box.className = rows.length ? "month-list" : "empty month-list";
    if (!rows.length) { box.textContent = "Nenhuma aula neste mês."; return; }
    let html = "", last = "";
    for (const x of rows) {
      const start = new Date(x.starts_at), k = dayKey(start), status = x.status || "scheduled";
      if (k !== last) {
        last = k;
        html += '<div class="month-day' + (k === today ? " is-today" : "") + (k === selectedDay ? " is-selected" : "") + '" data-day="' + k + '">' +
          esc(start.toLocaleDateString("pt-BR", { weekday: "short", day: "2-digit", month: "2-digit" })) + (k === today ? " <em>hoje</em>" : "") + "</div>";
      }
      const names = (x.students || []).map(s => s.name);
      const who = names.length ? names[0] + (names.length > 1 ? " e mais " + (names.length - 1) : "") : "Aluno";
      html += '<button type="button" class="calendar-lesson month-row status-' + status + '" data-day="' + k + '">' +
        '<span class="month-time">' + fmtTime(start) + "</span>" +
        '<span class="month-who"><b>' + esc(who) + (x.kind === "grupo" ? " · turma" : "") + "</b><small>" + esc((KIND[x.kind] || "Aula") + " · " + (x.location || "Local a confirmar")) + "</small></span>" +
        '<span class="pill ' + (status === "completed" ? "good" : status === "cancelled" ? "bad" : "warn") + '">' + esc(statusName[status] || status) + "</span></button>";
    }
    box.innerHTML = html;
    const target = box.querySelector('.month-day[data-day="' + selectedDay + '"]') || [...box.querySelectorAll(".month-day")].find(d => d.dataset.day >= today) || null;
    box.scrollTop = target ? Math.max(0, target.offsetTop - box.offsetTop) : 0;
  }
  // só rola até a programação do dia se ela estiver fora da tela
  function showDayPanel() {
    const panel = $("tpDayPanel"); if (!panel?.getBoundingClientRect) return;
    const r = panel.getBoundingClientRect(), vh = window.innerHeight || 0;
    if (vh && (r.top > vh - 120 || r.top < 0)) panel.scrollIntoView({ behavior: "smooth", block: "start" });
  }
  function defaultDay() {
    const today = new Date();
    if (today.getFullYear() === month.getFullYear() && today.getMonth() === month.getMonth()) return dayKey(today);
    const first = (portal?.lessons || []).filter(l => l.status !== "cancelled").map(l => dayKey(l.starts_at)).filter(k => k.startsWith(monthKey(month).slice(0, 7))).sort()[0];
    return first || dayKey(month);
  }

  async function loadPortal() {
    const mk = monthKey(month);
    let savedAt = null;
    try {
      const { data, error } = await client.rpc("get_teacher_portal", { p_month: mk });
      if (error) throw error;
      portal = data || {};
      const o = offline(); o.portals = o.portals || {}; o.portals[mk] = { data: portal, saved_at: Date.now() };
      saveOffline({ portals: o.portals });
      portal = JSON.parse(JSON.stringify(portal));
    } catch (e) {
      const cached = offline().portals?.[mk];
      if (!isNetErr(e) || !cached) {
        if (isNetErr(e)) { setOfflineBanner(Date.now()); throw new Error("Sem internet e este mês ainda não foi salvo no aparelho."); }
        throw e;
      }
      portal = JSON.parse(JSON.stringify(cached.data)); savedAt = cached.saved_at;
    }
    applyQueue(portal);
    setOfflineBanner(savedAt);
    const s = portal.summary || {};
    if (portal.teacher?.school) $("teacherSchool").textContent = String(portal.teacher.school).toUpperCase();
    $("statLessons").textContent = String(s.lessons_month || 0);
    $("statPaid").textContent = money(s.paid_month);
    $("statDue").textContent = money(s.to_receive);
    $("statExpected").textContent = money(s.expected_month);
    $("missingRate").hidden = !s.missing_rate;
    const start = month.getTime(), end = new Date(month.getFullYear(), month.getMonth() + 1, 1).getTime(), now = Date.now();
    const rows = portal.lessons || [];
    const upcoming = rows.filter(x => x.status === "scheduled" && new Date(x.ends_at).getTime() >= now);
    const history = rows.filter(x => !upcoming.includes(x) && x.status !== "cancelled" &&
      ((new Date(x.starts_at).getTime() >= start && new Date(x.starts_at).getTime() < end) || (x.payout_final && !x.paid))).reverse();
    $("teacherUpcoming").className = ""; $("teacherUpcoming").innerHTML = upcoming.length ? upcoming.slice(0, 12).map(l => lessonItem(l)).join("") : '<div class="empty">Você não tem próximas aulas marcadas.</div>';
    $("teacherHistory").className = ""; $("teacherHistory").innerHTML = history.length ? history.map(l => lessonItem(l)).join("") : '<div class="empty">Nenhuma aula dada neste mês.</div>';
    if (!selectedDay || !selectedDay.startsWith(monthKey(month).slice(0, 7))) selectedDay = defaultDay();
    renderCalendar();
  }
  // redesenha a agenda com o que está na memória (usado quando a presença fica guardada sem internet)
  function renderAfterLocalChange() {
    const rows = portal?.lessons || [], now = Date.now();
    const start = month.getTime(), end = new Date(month.getFullYear(), month.getMonth() + 1, 1).getTime();
    const upcoming = rows.filter(x => x.status === "scheduled" && new Date(x.ends_at).getTime() >= now);
    const history = rows.filter(x => !upcoming.includes(x) && x.status !== "cancelled" &&
      ((new Date(x.starts_at).getTime() >= start && new Date(x.starts_at).getTime() < end) || (x.payout_final && !x.paid))).reverse();
    $("teacherUpcoming").innerHTML = upcoming.length ? upcoming.slice(0, 12).map(l => lessonItem(l)).join("") : '<div class="empty">Você não tem próximas aulas marcadas.</div>';
    $("teacherHistory").innerHTML = history.length ? history.map(l => lessonItem(l)).join("") : '<div class="empty">Nenhuma aula dada neste mês.</div>';
    renderCalendar(); setOfflineBanner(null);
  }
  function goToDay(iso) {
    const d = new Date(iso); if (isNaN(d)) return;
    const target = new Date(d.getFullYear(), d.getMonth(), 1);
    selectedDay = dayKey(d);
    showTab(TABS.agenda, { noScroll: true });
    if (target.getTime() !== month.getTime()) { month = target; loadPortal().then(scrollToDay).catch(e => message(e.message)); }
    else { renderCalendar(); scrollToDay(); }
  }
  const scrollToDay = () => showDayPanel();

  // ------------------------------------------------------------------ financeiro
  async function loadFinance() {
    const { data, error } = await client.rpc("get_teacher_finance", { p_year: finYear });
    if (error) throw error;
    finance = data || {};
    finMonthSel = finance.current_month || 12;
    renderFinance();
  }
  const monthsOf = () => Array.isArray(finance?.months) ? finance.months : [];
  function renderFinance() {
    const ms = monthsOf(), cur = finance.current_month, mi = (cur || finMonthSel || 12) - 1, m = ms[mi] || {};
    const years = (finance.years || [finYear]).map(Number);
    if (!years.includes(finYear)) years.push(finYear);
    $("finYear").innerHTML = years.sort((a, b) => b - a).map(y => '<option value="' + y + '"' + (y === finYear ? " selected" : "") + ">" + y + "</option>").join("");
    const sum = k => ms.reduce((s, x) => s + Number(x[k] || 0), 0);
    $("finMonthLabel").textContent = "Ganho em " + MONTHS_FULL[mi] + (cur ? "" : " de " + finYear);
    $("finMonth").textContent = money(m.earned);
    const prev = mi > 0 ? Number(ms[mi - 1]?.earned || 0) : null, now = Number(m.earned || 0);
    const delta = $("finDelta");
    if (prev == null || (!prev && !now)) { delta.textContent = (m.lessons || 0) + " aula(s) dada(s)"; delta.className = ""; }
    else if (!prev) { delta.textContent = (m.lessons || 0) + " aula(s) · " + MONTHS[mi - 1] + " sem ganhos"; delta.className = "up"; }
    else {
      const pct = Math.round((now - prev) / prev * 100);
      delta.textContent = (m.lessons || 0) + " aula(s) · " + (pct >= 0 ? "▲ " : "▼ ") + Math.abs(pct) + "% em relação a " + MONTHS[mi - 1];
      delta.className = pct >= 0 ? "up" : "down";
    }
    $("finYearTotal").textContent = money(sum("earned"));
    $("finYearLessons").textContent = sum("lessons") + " aula(s) dada(s)";
    $("finYearPaid").textContent = money(sum("paid"));
    $("finToReceive").textContent = money(finance.to_receive);
    $("finExpected").textContent = money(cur ? m.expected : 0);
    renderChart(); renderTable(); renderGoal(); renderCalc(); renderPayments(); renderSummary();
  }
  function renderChart() {
    const ms = monthsOf();
    const max = Math.max(1, ...ms.map(x => Math.max(Number(x.earned || 0), Number(x.paid || 0))));
    const step = max <= 500 ? 100 : max <= 2000 ? 500 : max <= 5000 ? 1000 : max <= 20000 ? 5000 : 10000;
    const top = Math.ceil(max / step) * step;
    const grid = [1, .5].map(f => '<span class="tp-grid" style="bottom:' + (f * 100) + '%"><em>' + money(top * f).replace(",00", "") + "</em></span>").join("");
    $("finChart").innerHTML = '<div class="tp-plot">' + grid + ms.map((x, i) => {
      const e = Number(x.earned || 0), p = Number(x.paid || 0);
      return '<button type="button" class="tp-col' + (i + 1 === finMonthSel ? " sel" : "") + (i + 1 === finance.current_month ? " now" : "") + '" data-fin-month="' + (i + 1) + '" aria-label="' +
        esc(cap(MONTHS_FULL[i]) + ": ganho " + money(e) + ", recebido " + money(p)) + '"><span class="bars"><i class="e" style="height:' + (e / top * 100) + '%"></i><i class="p" style="height:' + (p / top * 100) + '%"></i></span><small>' + MONTHS[i] + "</small></button>";
    }).join("") + "</div>";
    renderChartInfo();
  }
  function renderChartInfo() {
    const x = monthsOf()[finMonthSel - 1] || {};
    $("finChartInfo").innerHTML = "<b>" + esc(cap(MONTHS_FULL[finMonthSel - 1])) + ":</b> ganho " + money(x.earned) + " em " + (x.lessons || 0) + " aula(s) · recebido " + money(x.paid) +
      (Number(x.expected) ? " · previsto " + money(x.expected) : "");
  }
  function renderTable() {
    const ms = monthsOf();
    $("finTable").innerHTML = '<table><thead><tr><th scope="col">Mês</th><th scope="col">Aulas</th><th scope="col">Ganho</th><th scope="col">Recebido</th><th scope="col">Previsto</th></tr></thead><tbody>' +
      ms.map((x, i) => "<tr><th scope=\"row\">" + cap(MONTHS[i]) + "</th><td>" + (x.lessons || 0) + "</td><td>" + money(x.earned) + "</td><td>" + money(x.paid) + "</td><td>" + money(x.expected) + "</td></tr>").join("") + "</tbody></table>";
  }
  function avg() { return Number(finance?.avg_per_lesson) || null; }
  function renderGoal() {
    const goal = Number(finance.goal) || 0, ms = monthsOf(), cur = finance.current_month;
    $("finGoalInput").value = goal ? String(goal).replace(".", ",") : "";
    const box = $("finGoal");
    if (!goal) { box.innerHTML = '<p class="portal-note">Defina quanto quer ganhar por mês e acompanhe aqui quanto falta.</p>'; return; }
    if (!cur) { box.innerHTML = '<p class="portal-note">Meta de ' + money(goal) + " por mês. O acompanhamento aparece no ano atual.</p>"; return; }
    const m = ms[cur - 1] || {}, earned = Number(m.earned || 0), expected = Number(m.expected || 0);
    const pct = Math.min(100, Math.round(earned / goal * 100)), pct2 = Math.min(100 - pct, Math.round(expected / goal * 100));
    const left = Math.max(0, goal - earned), afterBooked = Math.max(0, goal - earned - expected), a = avg();
    box.innerHTML = '<div class="tp-progress" role="progressbar" aria-valuemin="0" aria-valuemax="100" aria-valuenow="' + pct + '" aria-label="Meta do mês"><i class="done" style="width:' + pct + '%"></i><i class="booked" style="width:' + pct2 + '%"></i></div>' +
      '<p class="tp-goal-line"><b>' + money(earned) + "</b> de " + money(goal) + " (" + pct + "%)</p>" +
      (left <= 0 ? '<p class="tp-good">Meta batida! Parabéns 🎉</p>'
        : "<p>Faltam <b>" + money(left) + "</b>" + (a ? " ≈ <b>" + Math.ceil(left / a) + " aula(s)</b> (média de " + money(a) + " por aula)" : "") + ".</p>" +
          (expected ? "<p>Com as aulas já marcadas (" + money(expected) + ")" + (afterBooked <= 0 ? " você <b>bate a meta</b>." : " ainda faltariam " + money(afterBooked) + (a ? " ≈ " + Math.ceil(afterBooked / a) + " aula(s)." : ".")) + "</p>" : ""));
  }
  function renderCalc() {
    const a = avg();
    if (!$("calcValue").value && a) $("calcValue").value = String(a).replace(".", ",");
    const n = parseInt($("calcLessons").value, 10), v = parseMoney($("calcValue").value);
    $("calcTotal").textContent = Number.isFinite(n) && n >= 0 && Number.isFinite(v) && v != null ? money(n * v) : "—";
    const t = parseMoney($("calcTarget").value);
    $("calcNeed").textContent = t && Number.isFinite(t) && v ? "= " + Math.ceil(t / v) + " aula(s) a " + money(v) : "";
    $("calcHint").textContent = a ? "Sua média nos últimos 4 meses: " + money(a) + " por aula." : "Quando você tiver aulas dadas, a média por aula aparece aqui.";
  }
  function renderPayments() {
    const list = finance.payments || [], box = $("finPayments");
    box.className = list.length ? "" : "empty";
    box.innerHTML = list.length ? list.map(p => '<details class="tp-pay"><summary><span><b>' + money(p.amount) + "</b><small>" + esc(new Date(p.paid_at).toLocaleDateString("pt-BR", { day: "2-digit", month: "short", year: "numeric" })) +
      " · " + p.lessons + " aula(s)</small></span></summary><ul>" + (p.items || []).map(i => "<li><span>" + esc(fmtDate(i.starts_at)) + (i.student ? " · " + esc(i.student) : "") + "</span><b>" + money(i.amount) + "</b></li>").join("") + "</ul></details>").join("")
      : "Nenhum pagamento registrado em " + finYear + ".";
  }
  function summaryText() {
    const ms = monthsOf(), mi = (finance.current_month || finMonthSel) - 1, m = ms[mi] || {};
    const sum = k => ms.reduce((s, x) => s + Number(x[k] || 0), 0);
    return "KWMT · " + (teacher?.name || "Professor") + "\nResumo de " + MONTHS_FULL[mi] + "/" + finYear + "\n\n" +
      "Aulas dadas: " + (m.lessons || 0) + "\nGanho no mês: " + money(m.earned) + "\nRecebido no mês: " + money(m.paid) +
      "\nA receber: " + money(finance.to_receive) + (Number(m.expected) ? "\nPrevisto (aulas marcadas): " + money(m.expected) : "") +
      "\n\nNo ano: " + money(sum("earned")) + " em " + sum("lessons") + " aula(s)";
  }
  function renderSummary() {
    const t = summaryText();
    $("finSummary").textContent = t;
    $("finWhats").href = "https://wa.me/?text=" + encodeURIComponent(t);
    $("finShare").hidden = !navigator.share;
  }

  // ------------------------------------------------------------------ avisos
  const KIND_ICON = { lesson_new: "📅", lesson_moved: "🔁", lesson_cancelled: "✖️", lesson_removed: "↩️", payment: "💰", request: "🙋", reminder: "⏰" };
  function ago(iso) {
    const d = new Date(iso), s = (Date.now() - d.getTime()) / 1000;
    if (s < 60) return "agora";
    if (s < 3600) return "há " + Math.floor(s / 60) + " min";
    if (dayKey(d) === dayKey(new Date())) return "hoje " + fmtTime(d);
    if (dayKey(d) === dayKey(Date.now() - 864e5)) return "ontem " + fmtTime(d);
    return d.toLocaleDateString("pt-BR", { day: "2-digit", month: "2-digit" }) + " " + fmtTime(d);
  }
  function setBadges() {
    const n = notices.unread || 0;
    [["tpBellCount", n], ["navNoticeCount", n]].forEach(([id, v]) => { const b = $(id); b.hidden = !v; b.textContent = v > 9 ? "9+" : String(v); });
    $("tpBell").setAttribute("aria-label", n ? "Avisos: " + n + " novo(s)" : "Avisos");
  }
  function renderNotices() {
    const box = $("tpNotices"), items = notices.items || [];
    box.className = items.length ? "tp-notices" : "empty";
    box.innerHTML = items.length ? items.map(n => '<button type="button" class="tp-notice' + (n.read ? "" : " unread") + '" data-notice="' + esc(n.id) + '"><span class="ic" aria-hidden="true">' + (KIND_ICON[n.kind] || "🔔") +
      '</span><span class="tx"><b>' + esc(n.title) + "</b>" + (n.body ? "<span>" + esc(n.body) + "</span>" : "") + "<small>" + esc(ago(n.created_at)) + "</small></span></button>").join("")
      : "Nenhum aviso por enquanto. Quando a escola marcar, mudar ou pagar uma aula, aparece aqui.";
  }
  async function loadNotices() {
    const { data, error } = await client.rpc("list_my_notifications", { p_limit: 60 });
    if (error) throw error;
    const before = lastNoticeId;
    notices = data || { unread: 0, items: [] };
    lastNoticeId = notices.items?.[0]?.id || null;
    setBadges(); renderNotices();
    return before !== null && lastNoticeId !== before;
  }
  async function markRead(ids) {
    const { error } = await client.rpc("mark_my_notifications_read", { p_ids: ids });
    if (error) return message("Não foi possível marcar os avisos: " + error.message);
    if (!ids) { notices.unread = 0; }
    else { notices.items.forEach(n => { if (ids.includes(n.id) && !n.read) { n.read = true; notices.unread = Math.max(0, notices.unread - 1); } }); renderNotices(); }
    setBadges();
  }
  function openNotice(n) {
    if (!n.read) markRead([n.id]);
    const d = n.data || {};
    if (n.kind === "payment") return showTab(TABS.financeiro);
    if (n.kind === "request") return showTab(TABS.pedidos);
    if (n.kind === "reminder" && d.date) return goToDay(d.date + "T12:00:00");
    if (d.starts_at) return goToDay(d.starts_at);
  }

  // ------------------------------------------------------------------ avisos no celular (Web Push)
  const isIOS = () => /iphone|ipad|ipod/i.test(navigator.userAgent) || (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);
  const standalone = () => window.matchMedia?.("(display-mode: standalone)").matches || navigator.standalone === true;
  const pushSupported = () => "serviceWorker" in navigator && "PushManager" in window && "Notification" in window;
  const b64ToBytes = s => { const p = s.replace(/-/g, "+").replace(/_/g, "/"); const bin = atob(p + "===".slice((p.length + 3) % 4)); return Uint8Array.from(bin, c => c.charCodeAt(0)); };
  async function currentSub() { if (!pushSupported()) return null; const reg = await navigator.serviceWorker.getRegistration(); return reg ? reg.pushManager.getSubscription() : null; }
  async function renderPushCard() {
    const title = $("tpPushTitle"), text = $("tpPushText"), btn = $("tpPushBtn");
    btn.hidden = false; btn.disabled = false; btn.dataset.action = "enable"; btn.className = "primary";
    $("tpPushTest").hidden = true;
    if (!pushSupported()) {
      if (isIOS() && !standalone()) {
        title.textContent = "No iPhone, instale o app primeiro";
        text.innerHTML = "1. Abra esta página no <b>Safari</b>.<br>2. Toque em <b>Compartilhar</b> (quadrado com a seta).<br>3. Escolha <b>Adicionar à Tela de Início</b>.<br>4. Abra o KWMT pelo ícone novo e volte aqui para ativar os avisos.";
      } else { title.textContent = "Este navegador não recebe avisos"; text.textContent = "Use o Chrome no Android ou o app instalado no iPhone (iOS 16.4 ou mais novo). Os avisos continuam aparecendo aqui dentro do app."; }
      btn.hidden = true; return;
    }
    if (Notification.permission === "denied") {
      title.textContent = "Avisos bloqueados neste celular";
      text.textContent = "Você bloqueou as notificações. Para liberar: abra as configurações do navegador (ou do app) → Notificações → permita o KWMT.";
      btn.hidden = true; return;
    }
    const sub = await currentSub().catch(() => null);
    if (sub && Notification.permission === "granted") {
      title.textContent = "Avisos ativados neste celular ✓";
      text.textContent = "Você vai receber: aula nova, remarcada ou cancelada, pagamento recebido, pedido de aluno e o lembrete das aulas de amanhã (às 20h).";
      btn.textContent = "Desativar neste celular"; btn.dataset.action = "disable"; btn.className = "secondary";
      $("tpPushTest").hidden = false;
    } else {
      title.textContent = "Receba avisos mesmo com o app fechado";
      text.textContent = "Aula nova, remarcada ou cancelada, pagamento recebido, pedido de aluno e o lembrete das aulas de amanhã (às 20h).";
      btn.textContent = "Ativar avisos neste celular";
    }
  }
  async function saveSub(sub) {
    const j = sub.toJSON();
    const { error } = await client.rpc("save_push_subscription", { p_endpoint: j.endpoint, p_p256dh: j.keys.p256dh, p_auth: j.keys.auth, p_user_agent: navigator.userAgent.slice(0, 200) });
    if (error) throw error;
  }
  async function enablePush() {
    const perm = await Notification.requestPermission();
    if (perm !== "granted") { await renderPushCard(); return message("Sem permissão, os avisos ficam só aqui dentro do app."); }
    const reg = await navigator.serviceWorker.ready;
    const r = await fetch(cfg.url.replace(/\/$/, "") + "/functions/v1/teacher-push", { headers: { apikey: cfg.publishableKey } });
    if (!r.ok) throw new Error("serviço de avisos indisponível");
    const { publicKey } = await r.json();
    let sub = await reg.pushManager.getSubscription();
    if (sub) await sub.unsubscribe().catch(() => {});
    sub = await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: b64ToBytes(publicKey) });
    await saveSub(sub);
    message("Avisos ativados neste celular.");
  }
  async function disablePush() {
    const sub = await currentSub();
    if (sub) { await client.rpc("delete_push_subscription", { p_endpoint: sub.endpoint }); await sub.unsubscribe().catch(() => {}); }
    message("Avisos desativados neste celular.");
  }

  // ------------------------------------------------------------------ aviso de teste
  async function sendTest(btn) {
    btn.disabled = true;
    try {
      const { data, error } = await client.rpc("send_my_test_notification");
      if (error) throw error;
      const dev = Number(data?.devices || 0);
      message(dev ? "Aviso de teste enviado. Deve chegar no celular em alguns segundos." : "Aviso de teste criado aqui no app. Para chegar no celular, ligue os avisos na aba Avisos.");
      if ($("tpTestNote")) $("tpTestNote").textContent = dev ? "Enviado! Se não aparecer em até 1 minuto, confira se as notificações do KWMT estão permitidas no celular." : "Os avisos no celular ainda não estão ligados neste aparelho. Toque em “Ligar avisos”.";
      loadNotices().catch(() => {});
    } catch (e) { message(e.message || "Não foi possível mandar o teste."); }
    finally { setTimeout(() => { btn.disabled = false; }, 3000); }
  }

  // ------------------------------------------------------------------ perfil do professor
  let profile = null;
  const BUCKET = "school-media";
  const photoUrl = path => cfg.url.replace(/\/$/, "") + "/storage/v1/object/public/" + BUCKET + "/" + String(path).split("/").map(encodeURIComponent).join("/");
  async function loadProfile() {
    const { data, error } = await client.rpc("get_my_teacher_profile");
    if (error) throw error;
    profile = data || {};
    renderProfile();
  }
  function renderProfile() {
    const p = profile || {};
    $("tpReminder").value = p.reminder_hour == null ? "" : String(p.reminder_hour);
    $("tpBio").value = p.bio || "";
    $("tpInsta").value = p.instagram || "";
    const av = $("tpAvatar");
    av.style.backgroundImage = p.photo ? "url(\"" + photoUrl(p.photo) + "\")" : "";
    av.textContent = p.photo ? "" : String(p.name || teacher?.name || "?").trim().charAt(0).toUpperCase();
    $("tpPhotoClear").hidden = !p.photo;
    $("tpSiteNote").textContent = p.show_on_site ? "Sua foto e apresentação aparecem na página da escola." : "A escola decide se você aparece na página dela. A foto e a apresentação ficam salvas para quando aparecer.";
    if ($("tpTestNote")) $("tpTestNote").textContent = Number(p.push_devices) ? "Os avisos estão ligados em " + p.push_devices + (Number(p.push_devices) === 1 ? " aparelho." : " aparelhos.") + " Toque para testar." : "Os avisos no celular ainda não estão ligados. Toque em “Ligar avisos” e depois teste.";
  }
  function resizeImage(file, max = 900) {
    return new Promise((resolve, reject) => {
      if (typeof document.createElement("canvas").toBlob !== "function" || !window.URL?.createObjectURL) return reject(new Error("sem canvas"));
      const img = new Image();
      img.onload = () => {
        const scale = Math.min(1, max / Math.max(img.width, img.height));
        const canvas = document.createElement("canvas");
        canvas.width = Math.round(img.width * scale); canvas.height = Math.round(img.height * scale);
        const ctx = canvas.getContext("2d"); if (!ctx) return reject(new Error("sem canvas"));
        ctx.drawImage(img, 0, 0, canvas.width, canvas.height);
        canvas.toBlob(b => b ? resolve(b) : reject(new Error("falhou")), "image/jpeg", 0.84);
        URL.revokeObjectURL(img.src);
      };
      img.onerror = () => reject(new Error("imagem inválida"));
      img.src = URL.createObjectURL(file);
    });
  }
  async function uploadMyPhoto(file) {
    if (!/^image\//.test(file.type)) throw new Error("Escolha um arquivo de imagem.");
    let blob = file, type = file.type;
    try { blob = await resizeImage(file); type = "image/jpeg"; } catch (_) { /* envia o original */ }
    if (!["image/jpeg", "image/png", "image/webp"].includes(type)) throw new Error("Use foto em JPG, PNG ou WEBP.");
    if (blob.size > 5 * 1024 * 1024) throw new Error("Foto muito grande (máximo 5 MB).");
    const ext = type === "image/png" ? "png" : type === "image/webp" ? "webp" : "jpg";
    const rand = (Date.now().toString(36) + Math.random().toString(36).slice(2, 8)).replace(/[^a-z0-9]/g, "").slice(0, 14);
    const path = profile.school_id + "/tself-" + profile.teacher_id + "-" + rand + "." + ext;
    const { error } = await client.storage.from(BUCKET).upload(path, blob, { contentType: type, upsert: false, cacheControl: "31536000" });
    if (error) throw error;
    return path;
  }
  async function saveProfile(extra) {
    const body = Object.assign({ photo: profile?.photo || null, bio: $("tpBio").value, instagram: $("tpInsta").value }, extra || {});
    const { data, error } = await client.rpc("save_my_teacher_profile", { p: body });
    if (error) throw error;
    profile = data || profile; renderProfile();
  }

  // ------------------------------------------------------------------ pedidos
  function requestItem(row) {
    return '<article class="item portal-item"><strong>' + esc(row.students?.name || "Aluno") + " · Solicitação pendente</strong>" +
      '<div class="portal-meta">' + esc(fmtDate(row.starts_at)) + "<br>" + esc(row.lesson_types?.name || "Aula") + " · " + esc(row.school_locations?.location_name || "Local a confirmar") + "</div>" +
      (row.note ? "<p>" + esc(row.note) + "</p>" : "") +
      '<div class="request-actions"><button class="primary" data-review="approve" data-id="' + esc(row.id) + '" type="button">Aceitar horário</button><button class="secondary" data-review="reject" data-id="' + esc(row.id) + '" type="button">Recusar</button></div></article>';
  }
  async function loadRequests() {
    const target = $("teacherRequests");
    const { data, error } = await client.from("booking_requests").select("id,starts_at,ends_at,note,status,students(name),lesson_types(name),school_locations(location_name)")
      .eq("school_id", teacher.school_id).eq("teacher_id", teacher.id).eq("status", "pending").order("starts_at");
    if (error) throw error;
    const n = data?.length || 0, b = $("navRequestCount"); b.hidden = !n; b.textContent = String(n);
    target.className = ""; target.innerHTML = n ? data.map(requestItem).join("") : '<div class="empty">Nenhuma solicitação pendente.</div>';
  }

  async function refresh() {
    try {
      await flushQueue().catch(() => 0);
      await Promise.all([loadRequests().catch(e => { if (!isNetErr(e)) throw e; }), loadPortal(), loadNotices().catch(e => console.warn("[KWMT avisos]", e))]);
      if (finance) await loadFinance().catch(e => { if (!isNetErr(e)) throw e; });
      message(navigator.onLine ? "Agenda atualizada." : "Sem internet: mostrando a agenda salva neste aparelho.");
    } catch (e) { console.error("[KWMT professor]", e); message("Não foi possível atualizar: " + (e.message || "erro desconhecido")); }
  }
  async function poll() {
    if (document.hidden || !teacher) return;
    try { if (await flushQueue()) { await loadPortal(); } } catch (_) { /* tenta de novo depois */ }
    try { if (await loadNotices()) { await Promise.all([loadPortal(), loadRequests()]); if (finance) await loadFinance(); } } catch (_) { /* tenta de novo depois */ }
  }

  // ------------------------------------------------------------------ eventos
  document.querySelectorAll("[data-portal-tab]").forEach(btn => btn.addEventListener("click", () => showTab(btn.dataset.portalTab)));
  $("tpBell").addEventListener("click", () => showTab(TABS.avisos));
  $("monthPrev").addEventListener("click", () => { month = new Date(month.getFullYear(), month.getMonth() - 1, 1); selectedDay = null; loadPortal().catch(e => message(e.message)); });
  $("monthNext").addEventListener("click", () => { month = new Date(month.getFullYear(), month.getMonth() + 1, 1); selectedDay = null; loadPortal().catch(e => message(e.message)); });
  $("tpToday").addEventListener("click", () => { const now = new Date(); goToDay(now.toISOString()); });
  $("tpDatePicker").addEventListener("change", e => { if (e.target.value) goToDay(e.target.value + "T12:00:00"); });
  $("finYear").addEventListener("change", e => { finYear = Number(e.target.value); loadFinance().catch(err => message(err.message)); });
  $("finTableToggle").addEventListener("click", e => { const t = $("finTable"); t.hidden = !t.hidden; e.target.setAttribute("aria-expanded", String(!t.hidden)); e.target.textContent = t.hidden ? "Ver em tabela" : "Esconder tabela"; });
  ["calcLessons", "calcValue", "calcTarget"].forEach(id => $(id).addEventListener("input", renderCalc));
  $("finGoalForm").addEventListener("submit", async e => {
    e.preventDefault();
    const v = parseMoney($("finGoalInput").value);
    if (Number.isNaN(v) || (v != null && v > 1000000)) return message("Digite a meta em reais, por exemplo 3.000 ou 2500,50.");
    const { error } = await client.rpc("set_my_goal", { p_amount: v || null });
    if (error) return message("Não foi possível salvar a meta: " + error.message);
    finance.goal = v || null; renderGoal(); message(v ? "Meta salva: " + money(v) + " por mês." : "Meta removida.");
  });
  $("finShare").addEventListener("click", () => navigator.share?.({ title: "Resumo KWMT", text: summaryText() }).catch(() => {}));
  $("finCopy").addEventListener("click", async () => {
    try { await navigator.clipboard.writeText(summaryText()); message("Resumo copiado."); } catch (_) { message("Não foi possível copiar. Selecione o texto do resumo."); }
  });
  $("tpReminder").addEventListener("change", async e => {
    const v = e.target.value === "" ? null : Number(e.target.value);
    const { error } = await client.rpc("set_my_reminder_hour", { p_hour: v });
    if (error) { message("Não foi possível salvar o horário: " + error.message); return; }
    if (profile) profile.reminder_hour = v;
    message(v == null ? "Lembrete desligado." : "Pronto: o lembrete das aulas de amanhã chega às " + v + "h.");
  });
  $("tpTestBtn").addEventListener("click", e => sendTest(e.currentTarget));
  $("tpPushTest").addEventListener("click", e => sendTest(e.currentTarget));
  $("tpProfileForm").addEventListener("submit", async e => {
    e.preventDefault();
    const btn = e.target.querySelector('button[type="submit"]'); btn.disabled = true;
    try { await saveProfile(); message("Perfil salvo."); }
    catch (err) { message(err.message || "Não foi possível salvar o perfil."); }
    finally { btn.disabled = false; }
  });
  $("tpPhotoInput").addEventListener("change", async e => {
    const f = e.target.files?.[0]; if (!f) return;
    message("Enviando foto...");
    try { const path = await uploadMyPhoto(f); await saveProfile({ photo: path }); message("Foto salva."); }
    catch (err) { message("Não foi possível enviar a foto: " + (err.message || "erro")); }
    finally { e.target.value = ""; }
  });
  $("tpPhotoClear").addEventListener("click", async () => {
    try { await saveProfile({ photo: null }); message("Foto retirada."); } catch (err) { message(err.message || "erro"); }
  });
  document.querySelectorAll("[data-goto-tab]").forEach(b => b.addEventListener("click", () => showTab(TABS[b.dataset.gotoTab])));
  $("tpReadAll").addEventListener("click", async () => { await markRead(null); notices.items.forEach(n => { n.read = true; }); renderNotices(); });
  $("tpPushBtn").addEventListener("click", async e => {
    const btn = e.currentTarget; btn.disabled = true;
    try { if (btn.dataset.action === "disable") await disablePush(); else await enablePush(); }
    catch (err) { console.error(err); message("Não foi possível ativar os avisos: " + (err.message || "erro")); }
    await renderPushCard();
  });
  document.addEventListener("click", async e => {
    const day = e.target.closest("[data-day]");
    if (day) { selectedDay = day.dataset.day; renderCalendar(); showDayPanel(); return; }
    const col = e.target.closest("[data-fin-month]");
    if (col) { finMonthSel = Number(col.dataset.finMonth); document.querySelectorAll(".tp-col").forEach(c => c.classList.toggle("sel", c === col)); renderChartInfo(); return; }
    const nt = e.target.closest("[data-notice]");
    if (nt) { const n = notices.items.find(x => x.id === nt.dataset.notice); if (n) openNotice(n); return; }
    const review = e.target.closest("[data-review]");
    if (review) {
      review.disabled = true;
      try {
        const { error } = await client.rpc("review_student_booking_request", { p_request_id: review.dataset.id, p_approve: review.dataset.review === "approve", p_note: null });
        if (error) throw error;
        message(review.dataset.review === "approve" ? "Horário confirmado e adicionado à sua agenda." : "Solicitação recusada.");
        await refresh();
      } catch (err) { message("Não foi possível responder: " + (err.message || "erro")); review.disabled = false; }
    }
    const confirmBtn = e.target.closest("[data-confirm]");
    if (confirmBtn) {
      confirmBtn.disabled = true;
      const id = confirmBtn.dataset.confirm;
      const keepOffline = () => {
        const q = queue(); if (!q.some(x => x.lesson_id === id)) q.push({ lesson_id: id, at: new Date().toISOString() });
        writeJSON(QUEUE_KEY, q);
        applyQueue(portal); renderAfterLocalChange();
        message("Sem internet: a presença ficou guardada no aparelho e vai ser enviada quando o sinal voltar.");
      };
      if (!navigator.onLine) { keepOffline(); return; }
      try {
        const { error } = await client.rpc("confirm_lesson_attendance", { target_lesson: id });
        if (error) throw error;
        message("Presença confirmada.");
        await refresh();
      } catch (err) {
        if (isNetErr(err)) { keepOffline(); return; }
        message("Não foi possível confirmar: " + (err.message || "erro")); confirmBtn.disabled = false;
      }
    }
  });
  $("refreshTeacherRequests").addEventListener("click", refresh);
  $("refreshTeacherLessons").addEventListener("click", refresh);
  $("teacherSignOut").addEventListener("click", async () => {
    try { localStorage.removeItem(OFF_KEY); localStorage.removeItem(QUEUE_KEY); } catch (_) { /* ignora */ }
    await client.auth.signOut({ scope: "local" }); location.replace("./login.html");
  });
  window.addEventListener("online", () => { message("Internet de volta. Atualizando…"); refresh(); });
  window.addEventListener("offline", () => { message("Sem internet: a agenda salva continua aqui e a presença fica guardada."); setOfflineBanner(offline().portals?.[monthKey(month)]?.saved_at || Date.now()); });
  window.addEventListener("hashchange", () => showTab(tabFromHash(), { keepHash: true }));
  document.addEventListener("visibilitychange", poll);

  if ("serviceWorker" in navigator) {
    navigator.serviceWorker.register("./sw.js").catch(() => {});
    navigator.serviceWorker.addEventListener?.("message", e => {
      if (e.data?.type === "kwmt-push") poll();
      if (e.data?.type === "kwmt-open") { const id = TABS[String(e.data.hash || "").replace("#", "")]; if (id) showTab(id); poll(); }
    });
  }

  (async () => {
    try {
      teacher = await getTeacher(); if (!teacher) return;
      $("teacherGreeting").textContent = "Olá, " + teacher.name + "!";
      // deixa claro que o calendário mostra só as aulas deste professor (o banco já só devolve as dele)
      $("tpOnly").textContent = "Só as aulas de " + teacher.name;
      $("tpMonthTitle").textContent = "Aulas de " + teacher.name + " no mês";
      await refresh();
      showTab(tabFromHash(), { keepHash: true, noScroll: true });
      document.body.style.visibility = "visible";
      if (!navigator.onLine) setOfflineBanner(offline().portals?.[monthKey(month)]?.saved_at || null);
      setInterval(poll, 60000);
      // mantém a inscrição do celular atualizada no servidor
      if (pushSupported() && Notification.permission === "granted") currentSub().then(s => s && saveSub(s)).catch(() => {});
    } catch (e) { console.error(e); showFatal("Não foi possível validar seu acesso de professor: " + (e.message || "erro")); }
  })();
})();
