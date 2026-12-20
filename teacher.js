/* KWMT — área do professor (migration 017).
 * Agenda com alunos e celular, quanto recebe por aula, o que já foi pago e o resumo do mês.
 * Os dados vêm de get_teacher_portal: só as aulas do professor logado.
 */
(() => {
  "use strict";
  const $ = id => document.getElementById(id);
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  if (!cfg.url || !cfg.publishableKey || !window.supabase?.createClient) return showFatal("A conexão com o sistema não está disponível.");
  const client = window.supabase.createClient(cfg.url, cfg.publishableKey, { auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true } });
  let teacher = null;
  let month = new Date(); month = new Date(month.getFullYear(), month.getMonth(), 1);
  const esc = v => String(v ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
  const money = v => new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(Number(v) || 0);
  const fmtDate = v => new Date(v).toLocaleString("pt-BR", { weekday: "short", day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit" });
  const fmtDay = v => new Date(v).toLocaleDateString("pt-BR", { day: "2-digit", month: "2-digit" });
  const statusName = { scheduled: "Agendada", completed: "Realizada", cancelled: "Cancelada" };
  const KIND = { avulsa: "Aula avulsa", pacote: "Aula de pacote", grupo: "Aula em grupo" };
  const AUD = { adulto: "Adulto", crianca: "Criança" };
  const monthKey = d => d.getFullYear() + "-" + String(d.getMonth() + 1).padStart(2, "0") + "-01";
  const phoneText = p => {
    const d = String(p || "").replace(/\D/g, "").replace(/^55(?=\d{10,11}$)/, "");
    return d.length === 11 ? "(" + d.slice(0, 2) + ") " + d.slice(2, 7) + "-" + d.slice(7) : d.length === 10 ? "(" + d.slice(0, 2) + ") " + d.slice(2, 6) + "-" + d.slice(6) : p;
  };
  function showFatal(msg) { const s = $("teacherStatus"); if (s) s.textContent = msg; document.body.style.visibility = "visible"; }
  function message(msg) { $("teacherStatus").textContent = msg; }

  async function getTeacher() {
    const { data: { session }, error } = await client.auth.getSession(); if (error) throw error;
    if (!session?.user) { location.replace("./login.html"); return null; }
    const { data, error: queryError } = await client.from("teachers").select("id,school_id,name").eq("user_id", session.user.id).eq("active", true).limit(1);
    if (queryError) throw queryError;
    if (!data?.length) { await client.auth.signOut(); location.replace("./login.html"); return null; }
    return data[0];
  }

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
  function lessonItem(l) {
    const status = l.status || "scheduled";
    const canConfirm = status === "scheduled" && new Date(l.ends_at).getTime() <= Date.now();
    const kind = (KIND[l.kind] || "Aula") + (AUD[l.audience] ? " · " + AUD[l.audience] : "");
    return '<article class="item portal-item"><strong>' + esc(fmtDate(l.starts_at)) + ' <span class="pill ' + (status === "completed" ? "good" : status === "cancelled" ? "bad" : "warn") + '">' + esc(statusName[status] || status) + "</span></strong>" +
      '<div class="portal-meta">' + esc(kind) + " · " + esc(l.location || "Local a confirmar") + "</div>" +
      studentsList(l) + payoutLine(l) +
      (canConfirm ? '<div class="request-actions"><button class="secondary" data-confirm="' + esc(l.lesson_id) + '" type="button">Confirmar presença</button></div>' : "") + "</article>";
  }

  async function loadPortal() {
    const { data, error } = await client.rpc("get_teacher_portal", { p_month: monthKey(month) });
    if (error) throw error;
    const s = data.summary || {};
    if (data.teacher?.school) $("teacherSchool").textContent = String(data.teacher.school).toUpperCase();
    const label = month.toLocaleDateString("pt-BR", { month: "long", year: "numeric" });
    $("monthLabel").textContent = label.charAt(0).toUpperCase() + label.slice(1);
    $("statLessons").textContent = String(s.lessons_month || 0);
    $("statPaid").textContent = money(s.paid_month);
    $("statDue").textContent = money(s.to_receive);
    $("statExpected").textContent = money(s.expected_month);
    $("missingRate").hidden = !s.missing_rate;
    const start = month.getTime(), end = new Date(month.getFullYear(), month.getMonth() + 1, 1).getTime(), now = Date.now();
    const rows = data.lessons || [];
    const upcoming = rows.filter(x => x.status === "scheduled" && new Date(x.ends_at).getTime() >= now);
    const history = rows.filter(x => !upcoming.includes(x) && x.status !== "cancelled" &&
      ((new Date(x.starts_at).getTime() >= start && new Date(x.starts_at).getTime() < end) || (x.payout_final && !x.paid))).reverse();
    $("teacherUpcoming").className = ""; $("teacherUpcoming").innerHTML = upcoming.length ? upcoming.map(lessonItem).join("") : '<div class="empty">Você não tem próximas aulas marcadas.</div>';
    $("teacherHistory").className = ""; $("teacherHistory").innerHTML = history.length ? history.map(lessonItem).join("") : '<div class="empty">Nenhuma aula dada neste mês.</div>';
  }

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
    target.className = ""; target.innerHTML = data?.length ? data.map(requestItem).join("") : '<div class="empty">Nenhuma solicitação pendente.</div>';
  }
  async function refresh() {
    try { await Promise.all([loadRequests(), loadPortal()]); message("Agenda atualizada."); }
    catch (e) { console.error("[KWMT professor]", e); message("Não foi possível atualizar: " + (e.message || "erro desconhecido")); }
  }

  document.querySelectorAll("[data-portal-tab]").forEach(btn => btn.addEventListener("click", () => {
    document.querySelectorAll(".portal-section").forEach(s => s.classList.toggle("active", s.id === btn.dataset.portalTab));
    document.querySelectorAll("[data-portal-tab]").forEach(b => { b.classList.toggle("primary", b === btn); b.classList.toggle("secondary", b !== btn); });
  }));
  $("monthPrev").addEventListener("click", () => { month = new Date(month.getFullYear(), month.getMonth() - 1, 1); loadPortal().catch(e => message(e.message)); });
  $("monthNext").addEventListener("click", () => { month = new Date(month.getFullYear(), month.getMonth() + 1, 1); loadPortal().catch(e => message(e.message)); });
  document.addEventListener("click", async e => {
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
      try {
        const { error } = await client.rpc("confirm_lesson_attendance", { target_lesson: confirmBtn.dataset.confirm });
        if (error) throw error;
        message("Presença confirmada.");
        await refresh();
      } catch (err) { message("Não foi possível confirmar: " + (err.message || "erro")); confirmBtn.disabled = false; }
    }
  });
  $("refreshTeacherRequests").addEventListener("click", refresh);
  $("refreshTeacherLessons").addEventListener("click", refresh);
  $("teacherSignOut").addEventListener("click", async () => { await client.auth.signOut({ scope: "local" }); location.replace("./login.html"); });
  (async () => {
    try {
      teacher = await getTeacher(); if (!teacher) return;
      $("teacherGreeting").textContent = "Olá, " + teacher.name + "!";
      await refresh();
      document.body.style.visibility = "visible";
    } catch (e) { console.error(e); showFatal("Não foi possível validar seu acesso de professor: " + (e.message || "erro")); }
  })();
})();
