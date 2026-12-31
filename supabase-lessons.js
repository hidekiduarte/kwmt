/* KWMT — integração do agendamento com Supabase STAGING.
 * Cuida de pacotes, agendamento da Escolinha, professores, locais, convites,
 * regras de repasse e pedidos dos alunos. O painel, as particulares, o financeiro
 * e as modalidades ficam em owner.js; nada é guardado só no aparelho.
 */
(() => {
  "use strict";
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  const money = value => new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(Number(value) || 0);
  const toast = message => {
    const el = document.getElementById("toast");
    if (el) { el.textContent = message; el.style.display = "block"; }
  };
  if (!cfg.url || !cfg.publishableKey || !window.supabase?.createClient) {
    console.error("[KWMT] Supabase não inicializado.");
    return;
  }
  const client = window.supabase.createClient(cfg.url, cfg.publishableKey, {
    auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
  });
  const fail = (message, cause) => { const e = new Error(message); e.cause = cause; throw e; };
  function friendlyError(error) {
    const m = String(error?.message || "");
    if (error?.code === "23P01" || /exclusion constraint|overlap/i.test(m)) return "Esse professor já tem uma aula nesse horário. Escolha outro horário.";
    if (/already has an active app account/i.test(m)) return "Este aluno já tem acesso ao app. Não precisa de um novo convite.";
    if (/valid student email/i.test(m)) return "Informe um e-mail válido para o aluno.";
    if (/Student not found for this school/i.test(m)) return "Aluno não encontrado nesta escola. Atualize a página e tente de novo.";
    if (/expired/i.test(m)) return "Este pacote está vencido. Selecione outro pacote válido.";
    if (/package.*not active|cancelled, expired or completed package/i.test(m)) return "Este pacote não está ativo para novos agendamentos.";
    if (/does not belong to the lesson student/i.test(m)) return "O pacote selecionado não pertence a este aluno.";
    if (/not authorized|row-level security|permission denied/i.test(m)) return "Sua conta não tem permissão para realizar esta operação.";
    return m || "Não foi possível concluir a operação. Tente novamente.";
  }
  async function requireOwnerSchool() {
    const { data, error } = await client.auth.getSession();
    if (error) fail("Não foi possível verificar sua sessão.", error);
    const user = data.session?.user;
    if (!user) fail("Sua sessão expirou. Entre novamente.");
    const result = await client.from("school_members").select("school_id")
      .eq("user_id", user.id).eq("role", "owner").eq("active", true).limit(2);
    if (result.error) fail(friendlyError(result.error), result.error);
    if (!result.data?.length) fail("Sua conta não está vinculada como proprietária de uma escola.");
    if (result.data.length > 1) fail("Sua conta administra mais de uma escola. A seleção precisa ser definida antes de agendar.");
    return { user, schoolId: result.data[0].school_id };
  }
  async function loadStudents() {
    const { schoolId } = await requireOwnerSchool();
    const { data, error } = await client.from("students").select("id,name").eq("school_id", schoolId).is("removed_at", null).order("name");
    if (error) fail(friendlyError(error), error);
    return data || [];
  }
  async function loadTeachers() {
    const { schoolId } = await requireOwnerSchool();
    const { data, error } = await client.from("teachers").select("id,name").eq("school_id", schoolId).eq("active", true).order("name");
    if (error) fail(friendlyError(error), error);
    return data || [];
  }
  async function loadLessonTypes() {
    const { schoolId } = await requireOwnerSchool();
    const { data, error } = await client.from("lesson_types").select("id,name,duration_minutes,price").eq("school_id", schoolId).eq("active", true).order("name");
    if (error) fail(friendlyError(error), error);
    return data || [];
  }
  async function loadLocations() {
    const { schoolId } = await requireOwnerSchool();
    const { data, error } = await client.from("school_locations")
      .select("id,location_name,city,state,is_primary")
      .eq("school_id", schoolId).eq("active", true)
      .order("is_primary", { ascending: false }).order("location_name");
    if (error) fail(friendlyError(error), error);
    return data || [];
  }
  async function createSchoolLocation({ name, city, state }) {
    const { schoolId } = await requireOwnerSchool();
    const locations = await loadLocations();
    const { data, error } = await client.from("school_locations").insert({
      school_id: schoolId, location_name: name.trim(), city: city.trim(),
      state: state.trim().toUpperCase(), is_primary: locations.length === 0,
      active: true
    }).select("id,location_name,city,state,is_primary").single();
    if (error) fail(friendlyError(error), error);
    return data;
  }
  async function createSchoolTeacher({ name, payoutType, payoutValue }) {
    const { data, error } = await client.rpc("create_school_teacher", {
      teacher_name: name, p_payout_type: payoutType, p_payout_value: Number(payoutValue)
    });
    if (error) fail(friendlyError(error), error);
    return data;
  }
  async function saveTeacherPayoutRule({ teacherId, lessonTypeId, payoutType, payoutValue }) {
    const { data, error } = await client.rpc("save_teacher_payout_rule", {
      target_teacher: teacherId, target_lesson_type: lessonTypeId || null,
      p_payout_type: payoutType, p_payout_value: Number(payoutValue)
    });
    if (error) fail(friendlyError(error), error);
    return data;
  }
  async function createStudent(name) {
    const { schoolId } = await requireOwnerSchool();
    const clean = String(name || "").trim().replace(/\s+/g, " ");
    if (clean.length < 2) fail("Informe o nome do novo aluno.");
    const { data: existing, error: findError } = await client.from("students").select("id,name")
      .eq("school_id", schoolId).is("removed_at", null).ilike("name", clean).limit(1);
    if (findError) fail(friendlyError(findError), findError);
    if (existing?.length) return existing[0];
    const { data, error } = await client.from("students").insert({ school_id: schoolId, name: clean }).select("id,name").single();
    if (error) fail(friendlyError(error), error);
    return data;
  }
  async function createStudentInvite(studentId, email) {
    const { data, error } = await client.rpc("create_student_access_invite", { target_student: studentId, student_email: email });
    if (error) fail(friendlyError(error), error);
    return data;
  }
  async function createTeacherInvite(teacherId, email) {
    const { data, error } = await client.rpc("create_teacher_access_invite", { target_teacher: teacherId, teacher_email: email });
    if (error) fail(friendlyError(error), error);
    return data;
  }
  async function loadBookingRequests() {
    const { schoolId } = await requireOwnerSchool();
    const { data, error } = await client.from("booking_requests")
      .select("id,starts_at,ends_at,note,status,students(name),teachers(name),lesson_types(name),school_locations(location_name)")
      .eq("school_id", schoolId).eq("status", "pending").order("starts_at", { ascending: true });
    if (error) fail(friendlyError(error), error);
    return data || [];
  }
  function renderBookingRequests(rows) {
    const target = $("bookingRequests");
    if (!target) return;
    target.className = "";
    target.innerHTML = rows.length ? rows.map(row => {
      const start = new Date(row.starts_at), end = new Date(row.ends_at);
      const date = start.toLocaleString("pt-BR", { dateStyle: "full", timeStyle: "short" });
      const endTime = end.toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit" });
      return '<article class="item"><strong>' + escapeHtml(row.students?.name || "Aluno") + ' <span class="pill warn">Aguardando</span></strong>' +
        '<div class="sub">' + escapeHtml(date + "–" + endTime) + '<br>Professor: ' + escapeHtml(row.teachers?.name || "Não informado") +
        '<br>Aula: ' + escapeHtml(row.lesson_types?.name || "Não informada") +
        '<br>Local: ' + escapeHtml(row.school_locations?.location_name || "Não informado") +
        (row.note ? '<br>Observação: ' + escapeHtml(row.note) : '') + '</div>' +
        '<div class="quick"><button class="primary" type="button" data-booking-review="approve" data-id="' + escapeHtml(row.id) + '">Aprovar horário</button>' +
        '<button class="secondary" type="button" data-booking-review="reject" data-id="' + escapeHtml(row.id) + '">Recusar</button></div></article>';
    }).join("") : '<div class="empty">Nenhuma solicitação pendente dos alunos.</div>';
  }
  async function refreshBookingRequests() {
    const target = $("bookingRequests");
    if (target) { target.className = "empty"; target.textContent = "Carregando solicitações..."; }
    try { renderBookingRequests(await loadBookingRequests()); }
    catch (error) {
      if (target) { target.className = "empty"; target.textContent = "Não foi possível carregar: " + friendlyError(error); }
      console.error("[KWMT] Falha ao carregar solicitações:", error);
    }
  }
  async function reviewBookingRequest(requestId, approve) {
    const { error } = await client.rpc("review_student_booking_request", { p_request_id: requestId, p_approve: approve, p_note: null });
    if (error) fail(friendlyError(error), error);
  }
  async function refreshTeacherTeam() {
    const [{ schoolId }, teachers, rules, lessonTypes] = await Promise.all([
      requireOwnerSchool(), loadTeachers(),
      (async () => { const { schoolId } = await requireOwnerSchool(); const r = await client.from("teacher_payout_rules").select("teacher_id,lesson_type_id,payout_type,payout_value").eq("school_id", schoolId); if (r.error) fail(friendlyError(r.error), r.error); return r.data || []; })(),
      loadLessonTypes()
    ]);
    const team = window.KWMTTeam ? null : $("team");
    if (window.KWMTTeam) window.KWMTTeam.renderTeam();
    if (team) team.innerHTML = teachers.length ? teachers.map(t => {
      const own = rules.filter(r => r.teacher_id === t.id);
      const general = own.find(r => !r.lesson_type_id);
      const specific = own.filter(r => r.lesson_type_id);
      const payoutLabel = r => r.payout_type === "percentage" ? Number(r.payout_value) + "%" : money(r.payout_value);
      return '<div class="item"><strong>' + escapeHtml(t.name) + '</strong><div class="sub">Regra geral: ' + (general ? payoutLabel(general) : "não configurada") + ' · ' + specific.length + ' regra(s) específica(s)</div></div>';
    }).join("") : '<div class="empty">Nenhum professor cadastrado.</div>';
    const teacherSelect = $("teacherRuleTeacher"), typeSelect = $("teacherRuleLessonType");
    if (teacherSelect) { teacherSelect.replaceChildren(makeOption("", "Selecione o professor")); teachers.forEach(t => teacherSelect.append(makeOption(t.id,t.name))); }
    if (typeSelect) { typeSelect.replaceChildren(makeOption("", "Selecione a modalidade")); lessonTypes.forEach(t => typeSelect.append(makeOption(t.id, t.name + " · " + t.duration_minutes + " min"))); }
    return { teachers, lessonTypes };
  }
  async function loadPackages(studentId) {
    if (!studentId) return [];
    const { schoolId } = await requireOwnerSchool();
    const now = new Date().toISOString();
    const { data, error } = await client.from("student_packages")
      .select("id,student_id,lessons_purchased,lessons_used,expires_at,status,package_offers(name)")
      .eq("school_id", schoolId).eq("student_id", studentId).eq("status", "active")
      .or(`expires_at.is.null,expires_at.gt.${now}`).order("purchased_at", { ascending: false });
    if (error) fail(friendlyError(error), error);
    return (data || []).filter(p => Number(p.lessons_used || 0) < Number(p.lessons_purchased));
  }
  function localDateTimeToIso(date, time) {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(date || "") || !/^\d{2}:\d{2}$/.test(time || "")) fail("Informe uma data e um horário válidos.");
    const value = new Date(`${date}T${time}:00`);
    if (Number.isNaN(value.getTime())) fail("Data ou horário inválido.");
    return value.toISOString();
  }
  async function schedulePackageLesson({ studentId, teacherId, packageId, locationId, lessonTypeId, date, time }) {
    if (!studentId || !teacherId || !packageId || !locationId || !lessonTypeId) fail("Selecione aluno, professor, pacote, adulto/criança e local de atendimento.");
    const { schoolId } = await requireOwnerSchool();
    const lessonTypes = await loadLessonTypes();
    const lessonType = lessonTypes.find(type => type.id === lessonTypeId);
    if (!lessonType) fail("Esse tipo de aula não está ativo. Confira os preços em Ajustes.");
    const startsAt = localDateTimeToIso(date, time);
    const endsAt = new Date(new Date(startsAt).getTime() + Number(lessonType.duration_minutes) * 60000).toISOString();
    const { data: pkg, error: packageError } = await client.from("student_packages")
      .select("id,student_id,status,expires_at,lessons_purchased,lessons_used")
      .eq("school_id", schoolId).eq("id", packageId).eq("student_id", studentId).maybeSingle();
    if (packageError) fail(friendlyError(packageError), packageError);
    if (!pkg || pkg.status !== "active") fail("O pacote não está ativo ou não pertence a este aluno.");
    if (pkg.expires_at && new Date(endsAt) > new Date(pkg.expires_at)) fail("A aula termina depois da validade do pacote.");
    if (Number(pkg.lessons_used || 0) >= Number(pkg.lessons_purchased)) fail("Este pacote não tem aulas disponíveis.");
    const { data, error } = await client.from("lessons").insert({
      school_id: schoolId, student_id: studentId, teacher_id: teacherId,
      student_package_id: packageId, lesson_type_id: lessonTypeId, location_id: locationId,
      starts_at: startsAt, ends_at: endsAt, status: "scheduled"
    }).select("id,student_id,teacher_id,student_package_id,lesson_type_id,location_id,starts_at,ends_at,status").single();
    if (error) fail(friendlyError(error), error);
    return data;
  }
  async function confirmAttendance(lessonId) {
    if (!lessonId) fail("Aula não identificada.");
    const { error } = await client.rpc("confirm_lesson_attendance", { target_lesson: lessonId });
    if (error) fail(friendlyError(error), error);
    return true;
  }

  function escapeHtml(value) {
    return String(value ?? "").replace(/[&<>"']/g, char => ({
      "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
    })[char]);
  }
  async function loadSchoolHistory() {
    const { schoolId } = await requireOwnerSchool();
    const { data, error } = await client.from("lessons")
      .select("id,starts_at,ends_at,status,students(name),teachers(name),lesson_types(name),school_locations(location_name,city,state)")
      .eq("school_id", schoolId)
      .order("starts_at", { ascending: false });
    if (error) fail(friendlyError(error), error);
    return data || [];
  }
  function renderSchoolHistory(rows) {
    const target = $("schoolHistory");
    if (!target) return;
    if (!rows.length) {
      target.className = "empty";
      target.textContent = "Nenhuma aula registrada no banco.";
      return;
    }
    target.className = "";
    const now = Date.now();
    target.innerHTML = rows.map(lesson => {
      const start = new Date(lesson.starts_at);
      const end = new Date(lesson.ends_at);
      const dateLabel = Number.isNaN(start.getTime()) ? "Data não informada" : start.toLocaleString("pt-BR", {
        dateStyle: "short", timeStyle: "short"
      });
      const endLabel = Number.isNaN(end.getTime()) ? "" : end.toLocaleTimeString("pt-BR", {
        hour: "2-digit", minute: "2-digit"
      });
      const location = lesson.school_locations
        ? [lesson.school_locations.location_name, lesson.school_locations.city, lesson.school_locations.state].filter(Boolean).join(" · ")
        : "Local não informado";
      const statusLabels = { scheduled: "Agendada", completed: "Realizada", cancelled: "Cancelada" };
      const status = statusLabels[lesson.status] || lesson.status || "Não informada";
      const canConfirm = lesson.status === "scheduled" && !Number.isNaN(end.getTime()) && end.getTime() <= now;
      const action = canConfirm
        ? '<button type="button" class="secondary" data-confirm-lesson="' + escapeHtml(lesson.id) + '">Confirmar presença</button>'
        : "";
      return '<article class="item"><strong>' + escapeHtml(lesson.students?.name || "Aluno não identificado") +
        ' <span class="pill ' + (lesson.status === "completed" ? "good" : lesson.status === "cancelled" ? "bad" : "warn") + '">' + escapeHtml(status) +
        '</span></strong><div class="sub">' +
        escapeHtml(dateLabel + (endLabel ? " · término " + endLabel : "")) + '<br>' +
        'Professor: ' + escapeHtml(lesson.teachers?.name || "Não informado") + '<br>' +
        'Modalidade: ' + escapeHtml(lesson.lesson_types?.name || "Modalidade não informada") + '<br>' +
        'Local: ' + escapeHtml(location) + '</div>' + action + '</article>';
    }).join("");
  }
  async function refreshSchoolHistory() {
    const target = $("schoolHistory");
    if (target) {
      target.className = "empty";
      target.textContent = "Carregando histórico do banco...";
    }
    try {
      const rows = await loadSchoolHistory();
      renderSchoolHistory(rows);
    } catch (error) {
      if (target) {
        target.className = "empty";
        target.textContent = "Não foi possível carregar o histórico: " + friendlyError(error);
      }
      console.error("[KWMT] Falha ao carregar histórico:", error.cause || error);
    }
  }
  window.KWMTLessons = Object.freeze({ loadStudents, loadTeachers, loadLocations, loadPackages, schedulePackageLesson, confirmAttendance, createStudentPackage, createSchoolTeacher, createSchoolLocation, createStudentInvite, createTeacherInvite, reviewBookingRequest, refreshBookingRequests, saveTeacherPayoutRule, refreshPackageList, refreshTeacherTeam, friendlyError });

  async function createStudentPackage({ studentName, unitPrice, lessonCount, isPaid, paymentMethod, purchaseDate, targetStudent = null, studentPhone = null, payChannel = "direct", payInstallments = 1 }) {
    const { data, error } = await client.rpc("create_student_package", {
      pay_channel: isPaid ? payChannel : "direct",
      pay_installments: isPaid ? payInstallments : 1,
      target_student: targetStudent || null,
      student_phone: studentPhone || null,
      student_name: targetStudent ? null : studentName,
      unit_price: Number(unitPrice),
      lesson_count: Number(lessonCount),
      is_paid: Boolean(isPaid),
      payment_method: isPaid ? paymentMethod : null,
      purchase_date: purchaseDate
    });
    if (error) fail(friendlyError(error), error);
    return data;
  }
  async function refreshPackageList() {
    const { schoolId } = await requireOwnerSchool();
    const { data, error } = await client.from("student_packages")
      .select("id,lessons_purchased,lessons_used,contracted_amount,purchased_at,status,students(name),package_offers(name)")
      .eq("school_id", schoolId).order("purchased_at", { ascending: false });
    if (error) fail(friendlyError(error), error);
    const target = $("packageList");
    if (!target) return;
    target.innerHTML = (data || []).length ? data.map(p => {
      const remaining = Number(p.lessons_purchased) - Number(p.lessons_used || 0);
      const studentName = escapeHtml(p.students?.name || "Aluno");
      const packageName = escapeHtml(p.package_offers?.name || "Pacote");
      const statusLabel = escapeHtml(p.status === "active" ? "Ativo" : p.status || "Situação não informada");
      const date = p.purchased_at ? new Date(p.purchased_at).toLocaleDateString("pt-BR") : "";
      return `<div class="item"><strong>${studentName} <span class="pill ${remaining <= 1 ? "bad" : remaining <= 5 ? "warn" : "good"}">${remaining} restantes</span></strong><div class="sub">${packageName} · ${money(p.contracted_amount)} · ${date}<br>${Number(p.lessons_used || 0)}/${p.lessons_purchased} utilizadas · ${statusLabel}</div></div>`;
    }).join("") : '<div class="empty">Nenhum pacote cadastrado no banco.</div>';
  }

  const $ = id => document.getElementById(id);
  const makeOption = (value, label) => { const o = document.createElement("option"); o.value = value; o.textContent = label; return o; };
  async function connectForm() {
    const form = $("schoolLessonForm"), student = $("schoolStudent"), pack = $("schoolPackage"), teacher = $("teacher"), lessonType = $("schoolLessonType"), location = $("schoolLocation");
    if (!form || !student || !pack || !teacher || !lessonType || !location) return;
    const setOptions = (select, placeholder, rows, label) => {
      if (!select) return;
      select.replaceChildren(makeOption("", placeholder));
      rows.forEach(row => select.append(makeOption(row.id, label(row))));
    };

    const historyTarget = $("schoolHistory");
    if (historyTarget) {
      historyTarget.className = "empty";
      historyTarget.textContent = "Carregando histórico do banco...";
      historyTarget.addEventListener("click", async event => {
        const button = event.target.closest("[data-confirm-lesson]");
        if (!button || button.disabled) return;
        const lessonId = button.getAttribute("data-confirm-lesson");
        button.disabled = true;
        button.textContent = "Confirmando...";
        try {
          await confirmAttendance(lessonId);
          toast("Presença confirmada. Aula registrada como realizada.");
          await refreshSchoolHistory();
        } catch (error) {
          console.error("[KWMT] Falha ao confirmar presença:", error.cause || error);
          toast(friendlyError(error));
          button.disabled = false;
          button.textContent = "Confirmar presença";
        }
      });
    }
    const historyRefresh = $("refreshSchoolHistory");
    if (historyRefresh) historyRefresh.addEventListener("click", refreshSchoolHistory);

    const locationForm = $("locationForm");
    if (locationForm) locationForm.addEventListener("submit", async event => {
      event.preventDefault(); event.stopImmediatePropagation();
      const button = locationForm.querySelector("button[type=submit]");
      if (button) { button.disabled = true; button.textContent = "Salvando..."; }
      try {
        await createSchoolLocation({ name: $("newLocationName").value, city: $("newLocationCity").value, state: $("newLocationState").value });
        locationForm.reset();
        const locations = await loadLocations();
        setOptions(location, "Selecione o local de atendimento", locations,
          x => x.location_name + " · " + x.city + "/" + x.state + (x.is_primary ? " · Principal" : ""));
        toast("Local de atendimento cadastrado.");
      } catch (error) { console.error("[KWMT] Falha ao cadastrar local:", error.cause || error); toast(friendlyError(error)); }
      finally { if (button) { button.disabled = false; button.textContent = "＋ Adicionar local"; } }
    }, true);
    const teacherForm = $("teacherForm");
    if (teacherForm) teacherForm.addEventListener("submit", async event => {
      event.preventDefault(); event.stopImmediatePropagation();
      const button = teacherForm.querySelector("button[type=submit]");
      if (button) { button.disabled = true; button.textContent = "Salvando..."; }
      try {
        const rates = window.KWMTTeam ? window.KWMTTeam.readNewRates() : [];
        const first = rates.find(r => r.payout_value !== "");
        if (!first) fail("Informe quanto o professor recebe em pelo menos um tipo de aula.");
        const created = await createSchoolTeacher({ name: $("newTeacherName").value.trim(), payoutType: first.payout_type, payoutValue: first.payout_value });
        if (window.KWMTTeam && created?.teacher_id) await window.KWMTTeam.saveNewTeacherRates(created.teacher_id);
        teacherForm.reset();
        await refreshTeacherTeam();
        const teachers = await loadTeachers();
        setOptions(teacher, teachers.length ? "Selecione o professor" : "Cadastre professores no banco", teachers, x => x.name);
        setOptions(inviteTeacher, teachers.length ? "Selecione o professor" : "Cadastre primeiro um professor", teachers, x => x.name);
        toast("Professor cadastrado com os valores que ele recebe.");
      } catch (error) { console.error("[KWMT] Falha ao cadastrar professor:", error.cause || error); toast(friendlyError(error)); }
      finally { if (button) { button.disabled = false; button.textContent = "＋ Adicionar professor"; } }
    }, true);
    const inviteTeacher = $("inviteTeacher"), inviteStudent = $("inviteStudent");
    const studentInviteForm = $("studentInviteForm");
    const NEW_STUDENT = "__novo__";
    const formatCode = code => String(code || "").toUpperCase().replace(/[^0-9A-F]/g, "").replace(/(.{4})(?=.)/g, "$1-");
    const fillInviteStudents = (students, selectedId) => {
      if (!inviteStudent) return;
      setOptions(inviteStudent, students.length ? "Selecione o aluno" : "Nenhum aluno ainda — escolha “Novo aluno”", students, x => x.name);
      inviteStudent.append(makeOption(NEW_STUDENT, "＋ Novo aluno"));
      if (selectedId) inviteStudent.value = selectedId;
      else if (!students.length) inviteStudent.value = NEW_STUDENT;
      inviteStudent.dispatchEvent(new Event("change"));
    };
    if (inviteStudent) inviteStudent.addEventListener("change", () => {
      const isNew = inviteStudent.value === NEW_STUDENT;
      $("inviteNewStudentWrap").hidden = !isNew;
      $("inviteNewStudentName").required = isNew;
    });
    const showStudentInvite = (studentName, code) => {
      const link = new URL("login.html?convite=" + encodeURIComponent(code), window.location.href).href;
      const firstName = String(studentName || "").trim().split(" ")[0] || "";
      const email = String($("studentInviteEmail")?.value || "").trim().toLowerCase();
      const message = "Oi" + (firstName ? ", " + firstName : "") + "! 🤙 Seu convite para o app da escola de surf (suas aulas, pacote e pagamentos):\n👉 " + link +
        "\n\n1️⃣ Toque no link\n2️⃣ Use este e-mail: " + (email || "o mesmo que você passou para a escola") + "\n3️⃣ Crie uma senha e pronto: já entra, sem precisar abrir e-mail.\n\nVale por 7 dias. Depois é só entrar com o mesmo e-mail e senha em qualquer aparelho." +
        "\nCódigo, se pedir: " + formatCode(code);
      $("studentInviteCode").value = formatCode(code);
      $("studentInviteLink").value = link;
      $("studentInviteFor").textContent = "Convite de " + studentName + ". Vale por 7 dias e serve uma vez só.";
      $("inviteWhatsApp").href = "https://wa.me/?text=" + encodeURIComponent(message);
      $("inviteWhatsApp").dataset.message = message;
      $("shareStudentInvite").hidden = !navigator.share;
      $("studentInviteResult").hidden = false;
      const box = $("studentInviteResult");
      if (typeof box.scrollIntoView === "function") box.scrollIntoView({ behavior: "smooth", block: "center" });
    };
    if (studentInviteForm) studentInviteForm.addEventListener("submit", async event => {
      event.preventDefault(); event.stopImmediatePropagation();
      const button = studentInviteForm.querySelector('button[type="submit"]');
      button.disabled = true; button.textContent = "Gerando convite...";
      try {
        const email = $("studentInviteEmail").value.trim().toLowerCase();
        let studentId = inviteStudent.value, studentName = inviteStudent.selectedOptions[0]?.textContent || "";
        if (!studentId) fail("Escolha o aluno ou “Novo aluno”.");
        if (studentId === NEW_STUDENT) {
          const created = await createStudent($("inviteNewStudentName").value);
          studentId = created.id; studentName = created.name;
          const students = await loadStudents();
          fillInviteStudents(students, studentId);
          setOptions($("schoolStudent"), "Selecione o aluno", students, x => x.name);
          $("inviteNewStudentName").value = "";
        }
        const code = await createStudentInvite(studentId, email);
        showStudentInvite(studentName, code);
        toast("Convite pronto. Toque em “Enviar pelo WhatsApp”.");
      } catch (error) { toast(friendlyError(error)); console.error("[KWMT] Convite do aluno:", error.cause || error); }
      finally { button.disabled = false; button.textContent = "Gerar convite"; }
    }, true);
    const copyText = async (text, okMessage) => {
      try { await navigator.clipboard.writeText(text); toast(okMessage); }
      catch { $("studentInviteCode").focus(); $("studentInviteCode").select(); toast("Não deu para copiar automaticamente. Selecione e copie."); }
    };
    if ($("copyStudentInviteLink")) $("copyStudentInviteLink").addEventListener("click", () => copyText($("inviteWhatsApp").dataset.message || $("studentInviteLink").value, "Convite copiado. Cole na conversa com o aluno."));
    if ($("shareStudentInvite")) $("shareStudentInvite").addEventListener("click", async () => {
      try { await navigator.share({ title: "Convite KWMT", text: $("inviteWhatsApp").dataset.message }); } catch (_) { /* cancelado */ }
    });
    const requestTarget = $("bookingRequests");
    if (requestTarget) requestTarget.addEventListener("click", async event => {
      const button = event.target.closest("[data-booking-review]");
      if (!button || button.disabled) return;
      const approve = button.dataset.bookingReview === "approve";
      button.disabled = true; button.textContent = approve ? "Aprovando..." : "Recusando...";
      try {
        await reviewBookingRequest(button.dataset.id, approve);
        toast(approve ? "Horário aprovado e incluído na agenda." : "Solicitação recusada.");
        await Promise.all([refreshBookingRequests(), refreshSchoolHistory()]);
      } catch (error) { toast(friendlyError(error)); button.disabled = false; }
    });
    const requestRefresh = $("refreshBookingRequests");
    if (requestRefresh) requestRefresh.addEventListener("click", refreshBookingRequests);
    const teacherRuleForm = $("teacherRuleForm");
    if (teacherRuleForm) teacherRuleForm.addEventListener("submit", async event => {
      event.preventDefault(); event.stopImmediatePropagation();
      const button = teacherRuleForm.querySelector("button[type=submit]");
      if (button) { button.disabled = true; button.textContent = "Salvando..."; }
      try {
        await saveTeacherPayoutRule({ teacherId: $("teacherRuleTeacher").value, lessonTypeId: $("teacherRuleLessonType").value, payoutType: $("teacherRulePayoutType").value, payoutValue: $("teacherRulePayoutValue").value });
        teacherRuleForm.reset(); await refreshTeacherTeam();
        toast("Regra específica de repasse salva.");
      } catch (error) { console.error("[KWMT] Falha ao salvar regra:", error.cause || error); toast(friendlyError(error)); }
      finally { if (button) { button.disabled = false; button.textContent = "Salvar regra específica"; } }
    }, true);
    const packageForm = $("packageForm");
    if (packageForm) {
      const paidSelect = $("packagePaid"), methodSelect = $("packagePaymentMethod");
      const syncPaymentMethod = () => { if (methodSelect) methodSelect.disabled = paidSelect.value !== "paid"; };
      if (paidSelect) { paidSelect.addEventListener("change", syncPaymentMethod); syncPaymentMethod(); }
      const packagePay = window.KWMTPayments?.attach({
        methodSelect: methodSelect, instWrap: $("packageInstWrap"), instSelect: $("packageInstallments"), quoteEl: $("packageQuote"),
        amount: () => (Number($("unitPrice").value) || 0) * (Number($("packageLessonCount").value) || 0), paidSelect
      });
      ["unitPrice", "packageLessonCount"].forEach(id => $(id)?.addEventListener("input", () => packagePay?.update()));
      packageForm.addEventListener("submit", async event => {
        event.preventDefault();
        event.stopImmediatePropagation();
        const button = packageForm.querySelector('button[type="submit"],button:not([type])');
        if (button) { button.disabled = true; button.textContent = "Salvando no banco..."; }
        try {
          const phoneInput = $("packageStudentPhone");
          const result = await createStudentPackage({
            targetStudent: $("packageStudent")?.value || null,
            studentPhone: phoneInput && !phoneInput.disabled ? phoneInput.value.trim() : null,
            studentName: $("student").value.trim(),
            unitPrice: $("unitPrice").value,
            lessonCount: $("packageLessonCount").value,
            isPaid: $("packagePaid").value === "paid",
            paymentMethod: packagePay ? packagePay.values().method : ($("packagePaymentMethod")?.value || null),
            payChannel: packagePay ? packagePay.values().channel : "direct",
            payInstallments: packagePay ? packagePay.values().installments : 1,
            purchaseDate: $("packageDate").value
          });
          toast("Pacote de " + result.student_name + " cadastrado." +
            (result.quote && Number(result.quote.fee) > 0 ? " Aluno pagou " + new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(result.quote.charged) + "." : ""));
          if ($("packageQuote")) $("packageQuote").hidden = true;
          packageForm.reset();
          document.dispatchEvent(new CustomEvent("kwmt:students-changed"));
          $("packageDate").value = new Date().toLocaleDateString("en-CA");
          syncPaymentMethod();
          await refreshPackageList();
          const students = await loadStudents();
          const studentSelect = $("schoolStudent");
          if (studentSelect) {
            studentSelect.replaceChildren(makeOption("", "Selecione o aluno"));
            students.forEach(s => studentSelect.append(makeOption(s.id, s.name)));
            fillInviteStudents(students);
            studentSelect.value = result.student_id;
            studentSelect.dispatchEvent(new Event("change"));
          }
        } catch (error) {
          console.error("[KWMT] Falha ao cadastrar aluno/pacote:", error.cause || error);
          toast(friendlyError(error));
        } finally { if (button) { button.disabled = false; button.textContent = "Criar pacote"; } }
      }, true);
    }
    try {
      const [students, teachers, lessonTypes, locations] = await Promise.all([loadStudents(), loadTeachers(), loadLessonTypes(), loadLocations()]);
      setOptions(student, students.length ? "Selecione o aluno" : "Cadastre alunos no banco", students, x => x.name);
      setOptions(teacher, teachers.length ? "Selecione o professor" : "Cadastre professores no banco", teachers, x => x.name);
      setOptions(lessonType, lessonTypes.length ? "Selecione a modalidade" : "Cadastre modalidades no banco", lessonTypes, x => x.name + " · " + x.duration_minutes + " min");
      setOptions(location, locations.length ? "Selecione o local de atendimento" : "Cadastre um local de atendimento", locations,
        x => x.location_name + " · " + x.city + "/" + x.state + (x.is_primary ? " · Principal" : ""));
      setOptions(pack, "Selecione primeiro o aluno", [], () => "");
      fillInviteStudents(students);
      setOptions(inviteTeacher, teachers.length ? "Selecione o professor" : "Cadastre primeiro um professor", teachers, x => x.name);
      await refreshPackageList();
      await refreshTeacherTeam();
      await refreshSchoolHistory();
      await refreshBookingRequests();
    } catch (error) {
      console.error("[KWMT] Falha ao carregar dados do agendamento:", error);
      toast(friendlyError(error));
    }
    student.addEventListener("change", async () => {
      pack.disabled = true;
      pack.replaceChildren(makeOption("", "Carregando pacotes..."));
      try {
        const packages = await loadPackages(student.value);
        pack.replaceChildren(makeOption("", packages.length ? "Selecione o pacote" : "Nenhum pacote válido disponível"));
        packages.forEach(p => {
          const remaining = Number(p.lessons_purchased) - Number(p.lessons_used || 0);
          pack.append(makeOption(p.id, `${p.package_offers?.name || "Pacote"} · ${remaining} aula(s) restantes`));
        });
      } catch (error) { pack.replaceChildren(makeOption("", friendlyError(error))); }
      finally { pack.disabled = false; }
    });
    // Capture impede o listener antigo do app.js de gravar a mesma aula no localStorage.
    form.addEventListener("submit", async event => {
      event.preventDefault();
      event.stopImmediatePropagation();
      const button = form.querySelector('button[type="submit"],button:not([type])');
      if (button) { button.disabled = true; button.textContent = "Agendando..."; }
      try {
        const lesson = await schedulePackageLesson({ studentId: student.value, teacherId: teacher.value,
          packageId: pack.value, lessonTypeId: lessonType.value, locationId: location.value,
          date: $("schoolDate").value, time: $("schoolTime").value });
        toast("Aula agendada no Supabase staging. Código: " + lesson.id.slice(0, 8));
        form.reset();
        await refreshSchoolHistory();
        $("schoolDate").value = new Date().toLocaleDateString("en-CA");
        pack.replaceChildren(makeOption("", "Selecione primeiro o aluno"));
      } catch (error) {
        console.error("[KWMT] Agendamento recusado:", error.cause || error);
        toast(friendlyError(error));
      } finally { if (button) { button.disabled = false; button.textContent = "Registrar aula"; } }
    }, true);
  }
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", connectForm, { once: true });
  else connectForm();
})();
