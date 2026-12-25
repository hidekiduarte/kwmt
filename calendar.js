/* KWMT — calendário mensal de aulas do Supabase staging */
(() => {
  "use strict";
  const $ = id => document.getElementById(id);
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  if (!cfg.url || !cfg.publishableKey || !window.supabase?.createClient) return;
  const client = window.supabase.createClient(cfg.url, cfg.publishableKey, {
    auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
  });
  const pad = n => String(n).padStart(2, "0");
  const state = { year: new Date().getFullYear(), month: new Date().getMonth(), selected: localDateKey(new Date()), lessons: [], teacher: "" };
  function localDateKey(date) { return date.getFullYear() + "-" + pad(date.getMonth() + 1) + "-" + pad(date.getDate()); }
  function escapeHtml(value) { return String(value ?? "").replace(/[&<>"']/g, c => ({ "&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;" })[c]); }
  function monthLabel() { return new Date(state.year, state.month, 1).toLocaleDateString("pt-BR", { month: "long", year: "numeric" }); }
  function toast(message) { const el = $("toast"); if (el) { el.textContent = message; el.style.display = "block"; } }
  async function loadMonth() {
    const status = $("calendarStatus");
    if (status) status.textContent = "Carregando agendamentos...";
    const { data: sessionData, error: sessionError } = await client.auth.getSession();
    if (sessionError) throw sessionError;
    const user = sessionData.session?.user;
    if (!user) throw new Error("Sua sessão expirou. Entre novamente.");
    const { data: memberships, error: memberError } = await client.from("school_members")
      .select("school_id").eq("user_id", user.id).eq("role", "owner").eq("active", true).limit(2);
    if (memberError) throw memberError;
    if (!memberships?.length) throw new Error("Sua conta não está vinculada como proprietária de uma escola.");
    if (memberships.length > 1) throw new Error("Sua conta administra mais de uma escola. A seleção precisa ser definida.");
    const start = new Date(state.year, state.month, 1);
    const end = new Date(state.year, state.month + 1, 1);
    const { data, error } = await client.from("lessons")
      .select("id,starts_at,ends_at,status,teacher_id,students(name),teachers(id,name),lesson_types(name,kind),school_locations(location_name)")
      .eq("school_id", memberships[0].school_id)
      .gte("starts_at", start.toISOString()).lt("starts_at", end.toISOString())
      .order("starts_at", { ascending: true });
    if (error) throw error;
    state.lessons = data || [];
    render();
  }
  // Filtro por professor ("" = todos)
  const visible = () => state.teacher ? state.lessons.filter(x => (x.teacher_id || "none") === state.teacher) : state.lessons;
  function lessonsOn(day) { return visible().filter(item => localDateKey(new Date(item.starts_at)) === day); }
  const firstName = n => String(n || "Sem professor").trim().split(/\s+/)[0];
  const statusLabels = { scheduled: "Agendada", completed: "Realizada", cancelled: "Cancelada" };
  function teacherStats() {
    const map = new Map();
    for (const x of state.lessons) {
      const id = x.teacher_id || "none";
      if (!map.has(id)) map.set(id, { id, name: x.teachers?.name || "A definir", done: 0, scheduled: 0, cancelled: 0 });
      const t = map.get(id);
      if (x.status === "completed") t.done++; else if (x.status === "cancelled") t.cancelled++; else t.scheduled++;
    }
    return [...map.values()].map(t => ({ ...t, total: t.done + t.scheduled }))
      .sort((a, b) => b.total - a.total || a.name.localeCompare(b.name, "pt-BR"));
  }
  function renderTeachers() {
    const tabs = $("teacherTabs"), board = $("teacherBoard");
    if (!tabs || !board) return;
    const stats = teacherStats();
    if (state.teacher && !stats.some(t => t.id === state.teacher)) state.teacher = "";
    const all = stats.reduce((n, t) => n + t.total, 0);
    tabs.innerHTML = '<button type="button" role="tab" data-teacher-tab="" class="' + (state.teacher ? "" : "selected") + '" aria-selected="' + !state.teacher + '">Todos <b>' + all + "</b></button>" +
      stats.map(t => '<button type="button" role="tab" data-teacher-tab="' + escapeHtml(t.id) + '" class="' + (state.teacher === t.id ? "selected" : "") + '" aria-selected="' + (state.teacher === t.id) + '">' +
        escapeHtml(firstName(t.name)) + " <b>" + t.total + "</b></button>").join("");
    if (!stats.length) { board.className = "empty"; board.textContent = "Nenhuma aula neste mês."; return; }
    board.className = "";
    const rows = state.teacher ? stats.filter(t => t.id === state.teacher) : stats;
    const sum = k => rows.reduce((n, t) => n + t[k], 0);
    board.innerHTML = '<table class="kw-table"><thead><tr><th>Professor</th><th>Realizadas</th><th>Agendadas</th><th>Total</th></tr></thead><tbody>' +
      rows.map(t => '<tr><td>' + escapeHtml(t.name) + "</td><td>" + t.done + "</td><td>" + t.scheduled + "</td><td><b>" + t.total + "</b></td></tr>").join("") +
      "</tbody>" + (state.teacher ? "" : "<tfoot><tr><td>Todos</td><td>" + sum("done") + "</td><td>" + sum("scheduled") + "</td><td><b>" + sum("total") + "</b></td></tr></tfoot>") +
      "</table><p class=\"note\">" + monthLabel() + (stats.some(t => t.cancelled) ? " · canceladas não entram na conta" : "") + "</p>";
  }
  function lessonCard(item, withDate) {
    const start = new Date(item.starts_at), end = new Date(item.ends_at);
    const time = start.toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit" }) + "–" + end.toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit" });
    const when = withDate ? start.toLocaleDateString("pt-BR", { weekday: "short", day: "2-digit", month: "2-digit" }) + " · " + time : time;
    const status = item.status || "scheduled";
    const pill = status === "completed" ? "good" : status === "cancelled" ? "bad" : "warn";
    return '<article class="item calendar-lesson"><div class="calendar-lesson-top"><strong>' + escapeHtml(item.students?.name || "Aluno não identificado") + (item.lesson_types?.kind === "grupo" ? " · turma" : "") + '</strong><span class="pill ' + pill + '">' + escapeHtml(statusLabels[status] || status) + '</span></div>' +
      '<div class="sub"><b>' + when + '</b><br>Professor: ' + escapeHtml(item.teachers?.name || "a definir") +
      '<br>Modalidade: ' + escapeHtml(item.lesson_types?.name || "Não informada") +
      '<br>Local: ' + escapeHtml(item.school_locations?.location_name || "Não informado") + '</div>' +
      (item.id ? '<div class="request-actions"><button class="secondary le-btn" type="button" data-lesson-edit="' + escapeHtml(item.id) + '">' + (status === "cancelled" ? "Apagar" : "Editar ou apagar") + "</button></div>" : "") + "</article>";
  }
  function renderMonthList() {
    const box = $("teacherMonthList");
    if (!box) return;
    const t = state.teacher === "none" ? "professor a definir" : state.lessons.find(x => x.teacher_id === state.teacher)?.teachers?.name;
    if ($("teacherMonthTitle")) $("teacherMonthTitle").textContent = state.teacher ? "Aulas de " + (t || "professor") + " no mês" : "Todas as aulas do mês";
    const rows = visible();
    box.className = rows.length ? "month-list" : "empty month-list";
    if (!rows.length) { box.textContent = "Nenhuma aula neste mês."; return; }
    // Lista compacta, agrupada por dia, que rola dentro do quadro (a página não precisa descer)
    const today = localDateKey(new Date());
    const hm = d => d.toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit" });
    let html = "", lastDay = "";
    for (const x of rows) {
      const start = new Date(x.starts_at), key = localDateKey(start), status = x.status || "scheduled";
      if (key !== lastDay) {
        lastDay = key;
        html += '<div class="month-day' + (key === today ? " is-today" : "") + (key === state.selected ? " is-selected" : "") + '" data-month-day="' + key + '">' +
          escapeHtml(start.toLocaleDateString("pt-BR", { weekday: "short", day: "2-digit", month: "2-digit" })) + (key === today ? " <em>hoje</em>" : "") + "</div>";
      }
      const pill = status === "completed" ? "good" : status === "cancelled" ? "bad" : "warn";
      html += '<button type="button" class="calendar-lesson month-row status-' + status + '" data-month-day="' + key + '">' +
        '<span class="month-time">' + hm(start) + "</span>" +
        '<span class="month-who"><b>' + escapeHtml(x.students?.name || "Aluno não identificado") + (x.lesson_types?.kind === "grupo" ? " · turma" : "") + "</b>" +
        "<small>" + escapeHtml(x.teachers?.name || "Professor a definir") + " · " + escapeHtml(x.lesson_types?.name || "Modalidade não informada") + "</small></span>" +
        '<span class="pill ' + pill + '">' + escapeHtml(statusLabels[status] || status) + "</span></button>";
    }
    box.innerHTML = html;
    // abre o quadro já no dia escolhido (ou na próxima aula, se o dia não tiver aula)
    const target = box.querySelector('.month-day[data-month-day="' + state.selected + '"]') ||
      [...box.querySelectorAll(".month-day")].find(d => d.dataset.monthDay >= today) || null;
    box.scrollTop = target ? Math.max(0, target.offsetTop - box.offsetTop) : 0;
  }
  // Mostra a programação do dia sem precisar descer a página: só rola se ela estiver fora da tela
  function showDayPanel() {
    const panel = $("calendarDayPanel");
    if (!panel?.getBoundingClientRect) return;
    const r = panel.getBoundingClientRect(), vh = window.innerHeight || 0;
    if (vh && (r.top > vh - 120 || r.top < 0)) panel.scrollIntoView({ behavior: "smooth", block: "start" });
  }
  function render() {
    $("calendarMonthLabel").textContent = monthLabel();
    $("calendarYearLabel").textContent = String(state.year);
    $("calendarDatePicker").value = state.selected;
    const first = new Date(state.year, state.month, 1);
    const offset = (first.getDay() + 6) % 7;
    const days = new Date(state.year, state.month + 1, 0).getDate();
    const cells = [];
    for (let i = 0; i < offset; i++) cells.push('<div class="calendar-cell calendar-empty" aria-hidden="true"></div>');
    for (let day = 1; day <= days; day++) {
      const date = new Date(state.year, state.month, day);
      const key = localDateKey(date);
      const entries = lessonsOn(key);
      const classes = ["calendar-cell", key === state.selected ? "selected" : "", key === localDateKey(new Date()) ? "today" : ""].filter(Boolean).join(" ");
      cells.push('<button type="button" class="' + classes + '" data-calendar-day="' + key + '"><span>' + day + '</span>' +
        (entries.length ? '<i class="calendar-dot" aria-label="' + entries.length + ' agendamento(s)"></i>' : '') +
        (entries.length > 1 ? '<small>' + entries.length + '</small>' : '') + '</button>');
    }
    $("calendarGrid").innerHTML = cells.join("");
    const selected = new Date(state.selected + "T12:00:00");
    $("calendarSelectedLabel").textContent = selected.toLocaleDateString("pt-BR", { weekday: "long", day: "numeric", month: "long", year: "numeric" });
    const dayLessons = lessonsOn(state.selected);
    $("calendarDayCount").textContent = dayLessons.length + (dayLessons.length === 1 ? " aula" : " aulas");
    $("calendarDayLessons").innerHTML = dayLessons.length ? dayLessons.map(item => lessonCard(item, false)).join("") : '<div class="empty">Nenhuma aula agendada para este dia.</div>';
    const monthTotal = visible().filter(x => x.status !== "cancelled").length;
    $("calendarMonthCount").textContent = monthTotal + (monthTotal === 1 ? " aula neste mês" : " aulas neste mês");
    renderTeachers();
    renderMonthList();
  }
  function changeMonth(amount) {
    const next = new Date(state.year, state.month + amount, 1);
    state.year = next.getFullYear(); state.month = next.getMonth();
    state.selected = localDateKey(new Date(state.year, state.month, 1));
    loadMonth().catch(showError);
  }
  function showError(error) {
    console.error("[KWMT] Erro no calendário:", error);
    $("calendarStatus").textContent = "Não foi possível carregar: " + (error?.message || "erro desconhecido");
    $("calendarDayLessons").innerHTML = '<div class="empty">Verifique sua conexão e tente atualizar.</div>';
  }
  $("calendarPrev").addEventListener("click", () => changeMonth(-1));
  $("calendarNext").addEventListener("click", () => changeMonth(1));
  $("calendarToday").addEventListener("click", () => {
    const now = new Date(); state.year = now.getFullYear(); state.month = now.getMonth(); state.selected = localDateKey(now);
    loadMonth().catch(showError);
  });
  $("calendarRefresh").addEventListener("click", () => loadMonth().then(() => { $("calendarStatus").textContent = "Agenda atualizada."; }).catch(showError));
  $("calendarDatePicker").addEventListener("change", event => {
    if (!event.target.value) return;
    const [year, month] = event.target.value.split("-").map(Number);
    state.year = year; state.month = month - 1; state.selected = event.target.value;
    loadMonth().catch(showError);
  });
  $("teacherTabs")?.addEventListener("click", event => {
    const tab = event.target.closest("[data-teacher-tab]");
    if (!tab) return;
    state.teacher = tab.dataset.teacherTab;
    render();
  });
  $("calendarGrid").addEventListener("click", event => {
    const button = event.target.closest("[data-calendar-day]");
    if (!button) return;
    state.selected = button.dataset.calendarDay;
    render();
    showDayPanel();
  });
  // tocar numa aula (ou no dia) da lista do mês abre a programação daquele dia
  $("teacherMonthList")?.addEventListener("click", event => {
    const row = event.target.closest("[data-month-day]");
    if (!row) return;
    state.selected = row.dataset.monthDay;
    render();
    showDayPanel();
  });
  document.querySelectorAll('[data-tab="calendar"]').forEach(button => button.addEventListener("click", () => {
    if (!state.loaded) { state.loaded = true; loadMonth().catch(showError); }
  }));
  // aula editada ou apagada (lesson-edit.js), agendada ou mudada em outra tela: recarrega o mês
  document.addEventListener("kwmt:lessons-changed", () => loadMonth().catch(showError));
  loadMonth().then(() => { $("calendarStatus").textContent = "Agenda carregada do banco de dados."; state.loaded = true; }).catch(showError);
})();
