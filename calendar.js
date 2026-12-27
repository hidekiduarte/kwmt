/* KWMT — calendário mensal de aulas do Supabase staging */
(() => {
  "use strict";
  const $ = id => document.getElementById(id);
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  if (!cfg.url || !cfg.publishableKey || !window.supabase?.createClient) return;
  // Usa a mesma conexão do núcleo (kwmt-core.js) para não abrir várias sessões ao mesmo tempo.
  const client = window.KWMT ? window.KWMT.client() : window.supabase.createClient(cfg.url, cfg.publishableKey, {
    auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
  });
  // "pad" e "localDateKey" precisam existir antes de "state" (que já usa a data de hoje).
  const pad = n => String(n).padStart(2, "0");
  function localDateKey(date) { return date.getFullYear() + "-" + pad(date.getMonth() + 1) + "-" + pad(date.getDate()); }
  const state = { year: new Date().getFullYear(), month: new Date().getMonth(), selected: localDateKey(new Date()), lessons: [] };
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
      .select("id,starts_at,ends_at,status,students(name),teachers(name),lesson_types(name),school_locations(location_name)")
      .eq("school_id", memberships[0].school_id)
      .gte("starts_at", start.toISOString()).lt("starts_at", end.toISOString())
      .order("starts_at", { ascending: true });
    if (error) throw error;
    state.lessons = data || [];
    render();
  }
  function lessonsOn(day) { return state.lessons.filter(item => localDateKey(new Date(item.starts_at)) === day); }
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
    const statusLabels = { scheduled: "Agendada", completed: "Realizada", cancelled: "Cancelada" };
    $("calendarDayLessons").innerHTML = dayLessons.length ? dayLessons.map(item => {
      const start = new Date(item.starts_at), end = new Date(item.ends_at);
      const time = start.toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit" }) + "–" + end.toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit" });
      const status = item.status || "scheduled";
      const pill = status === "completed" ? "good" : status === "cancelled" ? "bad" : "warn";
      return '<article class="item calendar-lesson"><div class="calendar-lesson-top"><strong>' + escapeHtml(item.students?.name || "Aluno não identificado") + '</strong><span class="pill ' + pill + '">' + escapeHtml(statusLabels[status] || status) + '</span></div>' +
        '<div class="sub"><b>' + time + '</b><br>Professor: ' + escapeHtml(item.teachers?.name || "Não informado") +
        '<br>Modalidade: ' + escapeHtml(item.lesson_types?.name || "Não informada") +
        '<br>Local: ' + escapeHtml(item.school_locations?.location_name || "Não informado") + '</div></article>';
    }).join("") : '<div class="empty">Nenhuma aula agendada para este dia.</div>';
    const monthTotal = state.lessons.filter(x => x.status !== "cancelled").length;
    $("calendarMonthCount").textContent = monthTotal + (monthTotal === 1 ? " aula neste mês" : " aulas neste mês");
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
