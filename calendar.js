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
  const visible = () => state.teacher ? state.lessons.filter(x => x.teacher_id === state.teacher) : state.lessons;
  function lessonsOn(day) { return visible().filter(item => localDateKey(new Date(item.starts_at)) === day); }
  const firstName = n => String(n || "Sem professor").trim().split(/\s+/)[0];
  const statusLabels = { scheduled: "Agendada", completed: "Realizada", cancelled: "Cancelada" };
  function teacherStats() {
    const map = new Map();
    for (const x of state.lessons) {
      const id = x.teacher_id || "none";
      if (!map.has(id)) map.set(id, { id, name: x.teachers?.name || "Sem professor", done: 0, scheduled: 0, cancelled: 0 });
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
      '<div class="sub"><b>' + when + '</b><br>Professor: ' + escapeHtml(item.teachers?.name || "Não informado") +
      '<br>Modalidade: ' + escapeHtml(item.lesson_types?.name || "Não informada") +
      '<br>Local: ' + escapeHtml(item.school_locations?.location_name || "Não informado") + '</div></article>';
  }
  function renderMonthList() {
    const box = $("teacherMonthList");
    if (!box) return;
    const t = state.lessons.find(x => x.teacher_id === state.teacher)?.teachers?.name;
    if ($("teacherMonthTitle")) $("teacherMonthTitle").textContent = state.teacher ? "Aulas de " + (t || "professor") + " no mês" : "Todas as aulas do mês";
    const rows = visible();
    box.className = rows.length ? "" : "empty";
    box.innerHTML = rows.length ? rows.map(x => lessonCard(x, true)).join("") : "Nenhuma aula neste mês.";
    renderCube(rows);
  }

  // ---- Cubo de notas: uma aula por face, gira no lugar (só visual; usa as mesmas aulas da lista) ----
  const cube = { rows: [], step: 0, base: 0, view: "cube", key: "" };  // aula mostrada = (step + base) mod n
  const mod = (a, n) => ((a % n) + n) % n;
  function noteFace(item) {
    const start = new Date(item.starts_at), end = new Date(item.ends_at);
    const hm = d => d.toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit" });
    const status = item.status || "scheduled";
    const wd = start.toLocaleDateString("pt-BR", { weekday: "short" }).replace(".", "");
    return '<div class="note note-' + status + '"><div class="note-date"><small>' + escapeHtml(wd) + "</small><b>" + pad(start.getDate()) +
      "</b><small>" + escapeHtml(start.toLocaleDateString("pt-BR", { month: "short" }).replace(".", "")) + "</small></div>" +
      '<div class="note-body"><div class="note-top"><span class="note-time">' + hm(start) + "–" + hm(end) + '</span><span class="note-status">' + escapeHtml(statusLabels[status] || status) + "</span></div>" +
      "<strong>" + escapeHtml(item.students?.name || "Aluno não identificado") + (item.lesson_types?.kind === "grupo" ? " · turma" : "") + "</strong>" +
      "<p>" + escapeHtml(item.teachers?.name || "Professor não informado") + "</p>" +
      "<p>" + escapeHtml(item.lesson_types?.name || "Modalidade não informada") + " · " + escapeHtml(item.school_locations?.location_name || "Local não informado") + "</p></div></div>";
  }
  function nextIndex(rows) {
    const now = Date.now();
    const i = rows.findIndex(x => x.status !== "cancelled" && new Date(x.ends_at || x.starts_at).getTime() >= now);
    return i >= 0 ? i : Math.max(0, rows.length - 1);
  }
  function cubeSize() {
    const stage = $("monthCubeStage");
    const w = stage?.offsetWidth || 320;
    $("monthCubeBody")?.style.setProperty("--half", (w / 2) + "px");
  }
  function placeCube(animate, keepFace) {
    const body = $("monthCubeBody"), n = cube.rows.length;
    if (!body || !n) return;
    const faces = body.children;
    // frente = aula atual; lados = anterior e próxima; fundo = a seguinte.
    // A face que está saindo (keepFace) não muda enquanto gira.
    const i = mod(cube.step + cube.base, n);
    for (const off of [0, 1, -1, 2]) {
      const f = mod(cube.step + off, 4);
      if (f !== keepFace) faces[f].innerHTML = n > 1 || off === 0 ? noteFace(cube.rows[mod(i + off, n)]) : "";
    }
    body.classList.toggle("no-anim", !animate);
    body.style.setProperty("--turn", (-cube.step * 90) + "deg");
    for (let k = 0; k < 4; k++) faces[k].classList.toggle("front", k === mod(cube.step, 4));
    $("monthCubeCount").textContent = (i + 1) + " de " + n;
    $("monthCubeBar").style.width = ((i + 1) / n * 100) + "%";
    $("monthCubeStage").setAttribute("aria-label", "Aula " + (i + 1) + " de " + n + ". Use as setas para girar.");
    document.querySelectorAll("[data-cube-step]").forEach(b => { b.disabled = n < 2; });
  }
  function renderCube(rows) {
    const wrap = $("monthCube");
    if (!wrap) return;
    cube.rows = rows;
    const key = state.year + "-" + state.month + "-" + state.teacher + "-" + rows.length;
    wrap.hidden = cube.view !== "cube";
    $("teacherMonthList").hidden = cube.view === "cube" && rows.length > 0;
    if (!rows.length) { wrap.hidden = true; return; }
    if (key !== cube.key) { cube.key = key; cube.step = 0; cube.base = nextIndex(rows); }  // mês/professor novo: começa na próxima aula
    cubeSize();
    placeCube(false);
  }
  function turn(delta) {
    if (cube.rows.length < 2) return;
    const leaving = mod(cube.step, 4);
    cube.step += delta;
    placeCube(true, leaving);
  }
  function setView(view) {
    cube.view = view;
    document.querySelectorAll("[data-month-view]").forEach(b => { const on = b.dataset.monthView === view; b.classList.toggle("selected", on); b.setAttribute("aria-pressed", on); });
    renderCube(visible());
  }
  document.querySelectorAll("[data-month-view]").forEach(b => b.addEventListener("click", () => setView(b.dataset.monthView)));
  document.querySelectorAll("[data-cube-step]").forEach(b => b.addEventListener("click", () => turn(Number(b.dataset.cubeStep))));
  $("monthCubeNext")?.addEventListener("click", () => {
    const n = cube.rows.length; if (!n) return;
    const target = nextIndex(cube.rows), cur = mod(cube.step + cube.base, n);
    let d = target - cur; if (d > n / 2) d -= n; if (d < -n / 2) d += n;
    if (!d) return;
    cube.base += d - Math.sign(d);  // pula direto: gira uma face só e ela já mostra a próxima aula
    turn(Math.sign(d));
  });
  const stage = $("monthCubeStage");
  if (stage) {
    stage.addEventListener("keydown", e => {
      if (e.key === "ArrowRight") { e.preventDefault(); turn(1); }
      else if (e.key === "ArrowLeft") { e.preventDefault(); turn(-1); }
    });
    // arrastar para o lado gira; arrastar para cima/baixo continua rolando a página
    // enquanto arrasta, o cubo acompanha o dedo; ao soltar, completa o giro ou volta
    let sx = null, sy = 0, dragging = false;
    const body = $("monthCubeBody");
    stage.addEventListener("pointerdown", e => { if (cube.rows.length < 2) return; sx = e.clientX; sy = e.clientY; dragging = false; });
    stage.addEventListener("pointermove", e => {
      if (sx === null) return;
      const dx = e.clientX - sx, dy = e.clientY - sy;
      if (!dragging && Math.abs(dx) > 8 && Math.abs(dx) > Math.abs(dy)) { dragging = true; stage.setPointerCapture?.(e.pointerId); body.classList.add("no-anim"); }
      if (dragging) body.style.setProperty("--turn", (-cube.step * 90 + Math.max(-80, Math.min(80, dx * 0.4))) + "deg");
    });
    const release = e => {
      if (sx === null) return;
      const dx = e.clientX - sx, dy = e.clientY - sy; sx = null;
      const was = dragging; dragging = false;
      body.classList.remove("no-anim");
      if (Math.abs(dx) > 36 && Math.abs(dx) > Math.abs(dy)) turn(dx < 0 ? 1 : -1);
      else if (was) body.style.setProperty("--turn", (-cube.step * 90) + "deg");
    };
    stage.addEventListener("pointerup", release);
    stage.addEventListener("pointercancel", () => { sx = null; dragging = false; body.classList.remove("no-anim"); body.style.setProperty("--turn", (-cube.step * 90) + "deg"); });
    window.addEventListener("resize", cubeSize);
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
  });
  document.querySelectorAll('[data-tab="calendar"]').forEach(button => button.addEventListener("click", () => {
    if (!state.loaded) { state.loaded = true; loadMonth().catch(showError); }
  }));
  loadMonth().then(() => { $("calendarStatus").textContent = "Agenda carregada do banco de dados."; state.loaded = true; }).catch(showError);
})();
