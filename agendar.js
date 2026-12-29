/* KWMT — agendamento online sem conta (migrations 018 e 036: escolher o professor).
 * agendar.html?escola=<endereço>            → agendar
 * agendar.html?escola=<endereço>&reserva=X  → acompanhar a reserva
 */
(() => {
  "use strict";
  const $ = id => document.getElementById(id);
  const esc = v => String(v ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
  const money = v => new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(Number(v) || 0);
  const AUD = { adulto: ["Adulto", "a partir de 14 anos"], crianca: ["Criança", "até 13 anos"] };
  const DOW = ["dom", "seg", "ter", "qua", "qui", "sex", "sáb"];
  const MON = ["jan", "fev", "mar", "abr", "mai", "jun", "jul", "ago", "set", "out", "nov", "dez"];
  const DOW_LONG = ["Domingo", "Segunda", "Terça", "Quarta", "Quinta", "Sexta", "Sábado"];
  const LEVEL = { nunca: "Nunca surfou", poucas: "Já surfou algumas vezes", em_pe: "Já fica em pé", sozinho: "Surfa sozinho" };
  const LAST = 7;                     // 1 para quem · 2 adulto/criança · 3 experiência · 4 prancha · 5 professor · 6 dia/hora · 7 dados
  const BUCKET = "school-media";
  const params = new URLSearchParams(location.search);
  const pathSlug = (location.pathname.match(/^\/[ae]\/([a-z0-9-]+)/i) || [])[1];
  const slug = (pathSlug || params.get("escola") || "").trim().toLowerCase();
  const reserva = (params.get("reserva") || "").trim();

  // ------------------------------------------------------------ visual do site próprio da escola
  // Quando a escola tem site próprio, o agendamento ganha a mesma cara do site e um botão de voltar.
  const BRANDS = {
    "gustavo-lucas": { cls: "brand-gl", name: "GUSTAVO LUCAS", school: "Escola Gustavo Lucas Surf Coach", logo: "/site/gl/logo-96.png",
      home: "/gustavo-lucas.html", color: "#0a0a0a",
      fonts: "https://fonts.googleapis.com/css2?family=Anton&family=Inter:wght@400;500;600;700&display=swap" }
  };
  const brand = BRANDS[slug] || null;
  if (brand) applyBrand(brand);
  function applyBrand(b) {
    const body = document.body;
    body.classList.add("brand", b.cls);
    body.classList.remove("has-scene");
    document.querySelector(".scene-bg")?.remove();
    document.querySelector('meta[name="theme-color"]')?.setAttribute("content", b.color);
    document.title = "Agendar aula · " + b.school;
    if (b.fonts && !document.querySelector('link[data-brand-fonts]')) {
      const l = document.createElement("link"); l.rel = "stylesheet"; l.href = b.fonts; l.dataset.brandFonts = "1"; document.head.appendChild(l);
    }
    const top = document.createElement("header");
    top.className = "brand-top";
    top.innerHTML = '<div class="brand-wrap"><a class="brand-logo" href="' + b.home + '"><img src="' + b.logo + '" alt=""><b>' + b.name + "</b></a>" +
      '<a class="brand-home" href="' + b.home + '"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><path d="M19 12H5M11 6l-6 6 6 6"/></svg>Voltar para o site</a></div>';
    const app = document.querySelector(".app");
    app.insertBefore(top, app.firstChild);
    const foot = document.querySelector(".bk-foot");
    if (foot) foot.insertAdjacentHTML("afterbegin", '<a class="brand-foot-home" href="' + b.home + '">' + b.school + "</a><br>");
  }
  // com visual próprio, o nome mostrado é o da marca (não o cadastro interno)
  const schoolLabel = name => brand ? brand.school : name;
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  const client = cfg.url && cfg.publishableKey && window.supabase?.createClient
    ? window.supabase.createClient(cfg.url, cfg.publishableKey, { auth: { persistSession: false, autoRefreshToken: false } }) : null;

  let page = null, step = 1;
  const st = { for_whom: null, lesson_type_id: null, audience: null, level: null, has_board: null, teacher: null, date: null, slot: null };
  const ANY = "any";
  const teachers = () => page?.teachers || [];
  // passos que aparecem: sem escolha de adulto/criança quando só há um preço; sem professor quando nenhum aparece no site
  const order = () => [1, page.prices.length > 1 ? 2 : 0, 3, 4, teachers().length ? 5 : 0, 6, 7].filter(Boolean);
  const teacherById = id => teachers().find(t => t.id === id) || null;
  // 044: professor especial tem preço próprio para a aula individual (em branco = preço da escola)
  const priceWith = (typeId, teacherId) => {
    const base = page.prices.find(p => p.lesson_type_id === typeId);
    const t = teacherById(teacherId);
    const special = t && t.special && t.prices ? Number(t.prices[typeId]) : 0;
    return special > 0 ? special : Number(base?.price) || 0;
  };
  const photoUrl = path => cfg.url.replace(/\/$/, "") + "/storage/v1/object/public/" + BUCKET + "/" + String(path).split("/").map(encodeURIComponent).join("/");
  const initials = n => String(n || "").trim().split(/\s+/).slice(0, 2).map(w => w[0] || "").join("").toUpperCase();

  function fatal(msg) { const el = $("bkFatal"); el.textContent = msg; el.hidden = false; $("bkIntro").hidden = true; $("bkWizard").hidden = true; }
  function friendly(error) {
    const msg = String(error?.message || error || "");
    if (/failed to fetch|network/i.test(msg)) return "Sem conexão. Confira a internet e tente de novo.";
    return msg || "Não foi possível concluir. Tente de novo.";
  }
  async function rpc(name, args) {
    const { data, error } = await client.rpc(name, args);
    if (error) throw error;
    return data;
  }
  // Datas no fuso de São Paulo (o mesmo do servidor).
  function spToday() {
    const p = new Intl.DateTimeFormat("en-CA", { timeZone: "America/Sao_Paulo", year: "numeric", month: "2-digit", day: "2-digit" }).format(new Date());
    return p; // AAAA-MM-DD
  }
  function addDays(iso, n) { const [y, m, d] = iso.split("-").map(Number); const dt = new Date(Date.UTC(y, m - 1, d + n)); return dt.toISOString().slice(0, 10); }
  function dow(iso) { const [y, m, d] = iso.split("-").map(Number); return new Date(Date.UTC(y, m - 1, d)).getUTCDay(); }
  const dayLabel = iso => iso.slice(8, 10) + "/" + iso.slice(5, 7);
  const hoursText = p => {
    const days = (p.weekdays || []).map(Number).sort();
    const all = days.length === 7 ? "Segunda a domingo" : days.map(d => DOW_LONG[d]).join(", ");
    return all + " · " + p.open_time.replace(":00", "h") + " às " + p.close_time.replace(":00", "h");
  };

  // ------------------------------------------------------------ intro
  function renderIntro() {
    $("bkSchool").textContent = schoolLabel(page.school);
    document.title = "Agendar aula · " + schoolLabel(page.school);
    $("bkRegion").textContent = (page.region || "Aula de surf").toUpperCase();
    $("bkHours").textContent = hoursText(page); $("bkHours").hidden = false;
    $("bkPolicy").textContent = page.policy;
    // adulto antes de criança; dentro de cada um, a aula mais curta primeiro
    /* Aulas de 30 min: só o proprietário marca (no painel da escola). Aluno e público não veem essa opção. */
    page.prices = (page.prices || []).filter(x => Number(x.duration_minutes) > 30).slice().sort((x, y) => (x.audience === y.audience ? 0 : x.audience === "adulto" ? -1 : 1) || Number(x.duration_minutes) - Number(y.duration_minutes));
    $("bkPrices").innerHTML = page.prices.length ? page.prices.map(p =>
      '<div class="bk-price"><b>' + esc((AUD[p.audience] || [p.audience])[0]) + "</b><small>" + esc((AUD[p.audience] || ["", ""])[1]) + "</small>" +
      "<strong>" + money(p.price) + "</strong><small>aula de " + esc(p.duration_minutes) + " min</small></div>").join("")
      : '<p class="empty">A escola ainda não definiu os preços.</p>';
    $("bkStart").disabled = !page.prices.length;
    $("bkIntro").hidden = false;
  }

  // ------------------------------------------------------------ passos
  function selectOption(container, attr, value) {
    container.querySelectorAll(".bk-option").forEach(b => b.classList.toggle("selected", b.getAttribute(attr) === String(value)));
  }
  function stepValid() {
    switch (step) {
      case 1: return !!st.for_whom;
      case 2: return !!st.lesson_type_id;
      case 3: return !!st.level;
      case 4: { const w = Number($("bkWeight").value), h = Number($("bkHeight").value); return w >= 10 && w <= 200 && h >= 80 && h <= 230 && st.has_board !== null; }
      case 5: return !!st.teacher;
      case 6: return !!st.slot;
      case 7: return $("bkName").value.trim().length >= 2 && (st.for_whom === "self" || $("bkContact").value.trim().length >= 2) &&
        $("bkPhone").value.replace(/\D/g, "").length >= 10 && $("bkAgree").checked && $("bkPrivacy").checked;
    }
    return false;
  }
  function refreshNext() { $("bkNext").disabled = !stepValid(); }
  const track = st2 => { try { window.KWMTTrack?.(slug, st2); } catch (_) { /* ignora */ } };
  function showStep(n) {
    step = n;
    if (n === 6) track("booking_time");
    if (n === 7) track("booking_details");
    document.querySelectorAll("#bkWizard .bk-step").forEach(s => { s.hidden = Number(s.dataset.step) !== n; });
    const ord = order(), pos = ord.indexOf(n) + 1;
    $("bkStepLabel").textContent = "Passo " + pos + " de " + ord.length;
    $("bkBar").style.width = (pos / ord.length * 100) + "%";
    $("bkNext").textContent = n === LAST ? "Reservar horário" : "Continuar";
    $("bkError").hidden = true;
    const other = st.for_whom === "other";
    $("bkAudTitle").textContent = other ? "A aula é para adulto ou criança?" : "Adulto ou criança?";
    $("bkLevelTitle").textContent = other ? "Essa pessoa já surfou antes?" : "Você já surfou antes?";
    if (n === 5) { $("bkTeacherTitle").textContent = other ? "Com quem vai ser a aula?" : "Com quem você quer fazer a aula?"; renderTeachers(); }
    if (n === 6) {
      if (!$("bkDays").children.length) renderDays();
      const t = teacherById(st.teacher);
      $("bkTeacherPick").hidden = !t;
      if (t) $("bkTeacherPick").innerHTML = "Horários livres de <b>" + esc(t.name) + '</b> · <button type="button" class="link-button" data-change-teacher>trocar professor</button>';
    }
    if (n === 7) {
      $("bkNameLabel").firstChild.textContent = other ? "Nome de quem vai para a água" : "Seu nome";
      $("bkContactWrap").hidden = !other;
      const price = page.prices.find(p => p.lesson_type_id === st.lesson_type_id);
      $("bkSummary").innerHTML = "<b>" + esc(DOW_LONG[dow(st.date)]) + ", " + dayLabel(st.date) + " às " + esc(st.slot.label) + "</b>" +
        "<span>" + esc((AUD[st.audience] || [""])[0]) + " · " + esc(LEVEL[st.level]) + " · " + money(priceWith(st.lesson_type_id, st.teacher)) +
          (teacherById(st.teacher)?.special && priceWith(st.lesson_type_id, st.teacher) !== Number(price?.price) ? ' <span class="bk-special-pill">⭐ Professor especial</span>' : "") + "</span>" +
        "<span>" + (teacherById(st.teacher) ? "Professor: " + esc(teacherById(st.teacher).name) : "Professor: a escola escolhe o que estiver livre") + "</span>" +
        '<span class="note">' + esc(page.policy) + "</span>";
    }
    refreshNext();
    window.scrollTo?.({ top: 0, behavior: "smooth" });
  }
  function renderAudiences() {
    $("bkAudOptions").innerHTML = page.prices.map(p =>
      '<button type="button" class="bk-option" data-type="' + esc(p.lesson_type_id) + '" data-aud="' + esc(p.audience) + '"><b>' +
      esc((AUD[p.audience] || [p.audience])[0]) + " · " + esc(p.duration_minutes) + " min</b><small>" + esc((AUD[p.audience] || ["", ""])[1]) + " · " + money(p.price) + "</small></button>").join("");
  }
  // texto do professor sem marcas de formatação coladas (**negrito**, __x__, # título)
  const plain = v => String(v || "").replace(/\*\*|__/g, "").replace(/^\s*#+\s*/gm, "").replace(/[ \t]+/g, " ").trim();
  function avatar(t) {
    return t.photo ? '<img class="bk-teacher-photo" src="' + esc(photoUrl(t.photo)) + '" alt="Foto de ' + esc(t.name) + '" loading="lazy">'
      : '<span class="bk-teacher-photo bk-teacher-initials" aria-hidden="true">' + esc(initials(t.name)) + "</span>";
  }
  function specialBox(t) {
    if (!t.special) return "";
    const p = priceWith(st.lesson_type_id, t.id), base = Number(page.prices.find(x => x.lesson_type_id === st.lesson_type_id)?.price) || 0;
    const reasons = (t.reasons || []).filter(Boolean);
    return '<div class="bk-special">' +
      (p ? '<p class="bk-special-price"><strong>' + money(p) + '</strong> a aula' + (base && p !== base ? ' <small>· com os outros professores ' + money(base) + '</small>' : '') + '</p>' : '') +
      (reasons.length ? '<details class="bk-special-why"><summary>Por que é diferente?</summary><ul>' + reasons.map(r => '<li>' + esc(plain(r)) + '</li>').join('') + '</ul></details>' : '') +
      '</div>';
  }
  function renderTeachers() {
    const box = $("bkTeachers");
    box.innerHTML = teachers().map(t => {
      const facts = [t.age ? t.age + " anos" : "", t.surf_years ? "surfa há " + t.surf_years + " anos" : ""].filter(Boolean).join(" · ");
      const spec = (t.specialties || []).filter(Boolean).slice(0, 6);
      const bio = plain(t.bio);
      const long = bio.length > 170;
      return '<div class="bk-teacher' + (st.teacher === t.id ? " selected" : "") + '" role="listitem">' +
        '<button type="button" class="bk-teacher-pick" data-teacher="' + esc(t.id) + '" aria-pressed="' + (st.teacher === t.id) + '">' +
          avatar(t) +
          '<span class="bk-teacher-head"><b>' + esc(t.name) + (t.special ? ' <span class="bk-special-pill">⭐ Professor especial</span>' : "") + "</b>" + (t.role ? "<small>" + esc(plain(t.role)) + "</small>" : "") +
          (facts ? '<small class="bk-teacher-facts">' + esc(facts) + "</small>" : "") + "</span>" +
          '<span class="bk-teacher-check" aria-hidden="true"></span></button>' +
        specialBox(t) +
        (spec.length ? '<div class="bk-teacher-tags">' + spec.map(x => "<span>" + esc(x) + "</span>").join("") + "</div>" : "") +
        (bio ? '<p class="bk-teacher-bio' + (long ? " clamp" : "") + '">' + esc(bio) + "</p>" +
          (long ? '<button type="button" class="link-button" data-bio-more>ler mais</button>' : "") : "") +
        (t.instagram ? '<a class="bk-teacher-insta" href="https://instagram.com/' + esc(String(t.instagram).replace(/^@/, "")) + '" target="_blank" rel="noopener">@' + esc(String(t.instagram).replace(/^@/, "")) + "</a>" : "") +
        "</div>";
    }).join("") +
    '<div class="bk-teacher bk-teacher-any' + (st.teacher === ANY ? " selected" : "") + '" role="listitem"><button type="button" class="bk-teacher-pick" data-teacher="' + ANY + '" aria-pressed="' + (st.teacher === ANY) + '">' +
      '<span class="bk-teacher-photo bk-teacher-initials" aria-hidden="true">🤙</span><span class="bk-teacher-head"><b>Qualquer professor</b><small>A escola escolhe quem estiver livre · mais horários</small></span>' +
      '<span class="bk-teacher-check" aria-hidden="true"></span></button></div>';
  }
  function renderDays() {
    const today = spToday(), out = [];
    for (let i = 0; i <= page.max_days_ahead && out.length < 21; i++) {
      const d = addDays(today, i);
      if ((page.weekdays || []).map(Number).includes(dow(d))) out.push(d);
    }
    $("bkDays").innerHTML = out.map(d => '<button type="button" class="bk-day" data-date="' + d + '"><small>' + DOW[dow(d)] + "</small><b>" + d.slice(8, 10) + "</b><small>" + MON[Number(d.slice(5, 7)) - 1] + "</small></button>").join("");
  }
  async function loadSlots(date) {
    const box = $("bkSlots");
    box.innerHTML = '<p class="note">Procurando horários livres…</p>';
    try {
      const args = { p_slug: slug, p_date: date, p_lesson_type_id: st.lesson_type_id };
      if (teacherById(st.teacher)) args.p_teacher_id = st.teacher;
      const slots = await rpc("public_booking_slots", args);
      if (st.date !== date) return;
      box.innerHTML = slots.length
        ? slots.map(s => '<button type="button" class="bk-slot" data-start="' + esc(s.starts_at) + '" data-label="' + esc(s.label) + '">' + esc(s.label) + "</button>").join("")
        : '<p class="note">Sem horário livre neste dia' + (teacherById(st.teacher) ? " com " + esc(teacherById(st.teacher).name.split(" ")[0]) + '. Escolha outro dia ou <button type="button" class="link-button" data-change-teacher>outro professor</button>.' : ". Escolha outro dia.") + "</p>";
    } catch (e) { box.innerHTML = '<p class="bk-error">' + esc(friendly(e)) + "</p>"; }
  }

  async function submit() {
    const btn = $("bkNext");
    btn.disabled = true; btn.textContent = "Reservando…";
    try {
      const other = st.for_whom === "other";
      const res = await rpc("create_public_booking", { p_slug: slug, p: {
        lesson_type_id: st.lesson_type_id, starts_at: st.slot.starts_at, for_whom: st.for_whom,
        student_name: $("bkName").value.trim(), contact_name: other ? $("bkContact").value.trim() : null,
        phone: $("bkPhone").value.trim(), email: $("bkEmail").value.trim() || null,
        privacy_ok: $("bkPrivacy").checked, level: st.level, weight_kg: Number($("bkWeight").value), height_cm: Number($("bkHeight").value), has_board: st.has_board,
        teacher_id: teacherById(st.teacher) ? st.teacher : null
      } });
      try { localStorage.setItem("kwmt_booking_" + slug, res.code); } catch (_) { /* sem armazenamento */ }
      history.replaceState(null, "", location.pathname + "?escola=" + encodeURIComponent(slug) + "&reserva=" + encodeURIComponent(res.code));
      $("bkWizard").hidden = true;
      renderStatus(res, res.code, true);
    } catch (e) {
      const msg = friendly(e);
      $("bkError").textContent = msg; $("bkError").hidden = false;
      if (/não está mais disponível/i.test(msg)) { st.slot = null; showStep(6); loadSlots(st.date); }
      if (/professor não está disponível/i.test(msg)) { st.teacher = null; st.slot = null; showStep(teachers().length ? 5 : 6); }
      btn.textContent = "Reservar horário"; refreshNext();
    }
  }

  // ------------------------------------------------------------ acompanhar
  function statusLink(code) { return location.origin + location.pathname + "?escola=" + encodeURIComponent(slug) + "&reserva=" + encodeURIComponent(code); }
  function renderStatus(s, code, justCreated) {
    const box = $("bkStatus");
    const when = s.date_label + " às " + s.time_label;
    let html = "";
    if (s.status === "awaiting_payment") {
      const expires = new Date(s.expires_at).toLocaleString("pt-BR", { day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit" });
      const wa = s.whatsapp ? "https://wa.me/" + s.whatsapp + "?text=" + encodeURIComponent("Oi! Fiz o agendamento online para " + s.student_name + " em " + when +
        " (" + money(s.price) + "). Segue o comprovante do Pix. Acompanhar: " + statusLink(code)) : null;
      html = '<p class="eyebrow">' + (justCreated ? "HORÁRIO RESERVADO" : "AGUARDANDO PAGAMENTO") + "</p><h2>Falta só o Pix</h2>" +
        '<p class="bk-when"><b>' + esc(when) + "</b> · " + esc(s.student_name) + (s.teacher ? " · com " + esc(s.teacher) : "") + " · " + money(s.price) + "</p>" +
        '<p class="note">Seu horário fica guardado até <b>' + esc(expires) + "</b>. A aula é confirmada quando a escola conferir o pagamento.</p>";
      if (s.pix) {
        html += '<div class="pix-card"><p class="eyebrow">PIX DA ESCOLA · ' + money(s.price) + "</p>" +
          (s.pix.pix_key ? '<div class="pix-key">' + esc(s.pix.pix_key) + "</div>" : "") +
          (s.pix.pix_holder ? '<p class="note">Recebedor: ' + esc(s.pix.pix_holder) + "</p>" : "") +
          '<div class="invite-actions">' + (s.pix.pix_key ? '<button class="secondary" type="button" data-copy="' + esc(s.pix.pix_key) + '">Copiar chave</button>' : "") +
          (s.pix.pix_link ? '<a class="secondary bk-link" href="' + esc(s.pix.pix_link) + '" target="_blank" rel="noopener">Abrir link do Pix</a>' : "") + "</div></div>";
      } else html += '<p class="note">A escola vai te mandar os dados do Pix pelo WhatsApp.</p>';
      if (wa) html += '<a class="primary invite-whatsapp" href="' + esc(wa) + '" target="_blank" rel="noopener">Enviar comprovante pelo WhatsApp</a>';
    } else if (s.status === "confirmed") {
      html = '<p class="eyebrow">AULA CONFIRMADA</p><h2>Te vemos na água! 🤙</h2>' +
        '<p class="bk-when"><b>' + esc(when) + "</b> · " + esc(s.student_name) + (s.teacher ? " · com " + esc(s.teacher) : "") + "</p>" +
        '<p class="note">Chegue 10 minutos antes. A escola fornece prancha e lycra.</p>' +
        (s.whatsapp ? '<a class="secondary bk-link" href="https://wa.me/' + esc(s.whatsapp) + '" target="_blank" rel="noopener">Falar com a escola</a>' : "");
    } else if (s.status === "expired") {
      html = '<p class="eyebrow">PRAZO ENCERRADO</p><h2>A reserva expirou</h2><p class="note">O horário de ' + esc(when) +
        " foi liberado porque o pagamento não foi confirmado a tempo. Você pode agendar de novo.</p>" +
        '<a class="primary bk-link" href="agendar.html?escola=' + encodeURIComponent(slug) + '">Agendar de novo</a>';
    } else {
      html = '<p class="eyebrow">AGENDAMENTO CANCELADO</p><h2>Esta reserva foi cancelada</h2><p class="note">' + esc(when) +
        ". Se tiver dúvida, fale com a escola.</p>" + '<a class="primary bk-link" href="agendar.html?escola=' + encodeURIComponent(slug) + '">Agendar outro horário</a>';
    }
    html += '<details class="bk-policy"><summary>Cancelamento e remarcação</summary><p>' + esc(s.policy) + "</p></details>";
    if (s.status === "awaiting_payment" || s.status === "confirmed")
      html += '<button class="bk-back" type="button" data-copy="' + esc(statusLink(code)) + '">Copiar o link desta reserva</button>';
    box.innerHTML = html; box.hidden = false;
    $("bkIntro").hidden = true;
    if (s.school) $("bkSchool").textContent = schoolLabel(s.school);
  }

  // ------------------------------------------------------------ eventos
  document.addEventListener("click", async e => {
    const copy = e.target.closest("[data-copy]");
    if (copy) {
      try { await navigator.clipboard.writeText(copy.dataset.copy); copy.textContent = "Copiado!"; }
      catch (_) { window.prompt("Copie:", copy.dataset.copy); }
      return;
    }
    const opt = e.target.closest(".bk-option");
    if (opt) {
      const parent = opt.parentElement;
      if (opt.dataset.for) { st.for_whom = opt.dataset.for; selectOption(parent, "data-for", st.for_whom); }
      if (opt.dataset.type) { st.lesson_type_id = opt.dataset.type; st.audience = opt.dataset.aud; selectOption(parent, "data-type", st.lesson_type_id); st.slot = null; $("bkDays").innerHTML = ""; }
      if (opt.dataset.level) { st.level = opt.dataset.level; selectOption(parent, "data-level", st.level); }
      if (opt.dataset.board) { st.has_board = opt.dataset.board === "true"; selectOption(parent, "data-board", opt.dataset.board); }
      refreshNext();
      return;
    }
    const pick = e.target.closest("[data-teacher]");
    if (pick) {
      if (st.teacher !== pick.dataset.teacher) { st.teacher = pick.dataset.teacher; st.slot = null; st.date = null; $("bkDays").innerHTML = ""; $("bkSlots").innerHTML = '<p class="note">Escolha um dia.</p>'; }
      document.querySelectorAll(".bk-teacher").forEach(c => {
        const on = c.querySelector("[data-teacher]")?.dataset.teacher === st.teacher;
        c.classList.toggle("selected", on); c.querySelector("[data-teacher]")?.setAttribute("aria-pressed", String(on));
      });
      refreshNext(); return;
    }
    const more = e.target.closest("[data-bio-more]");
    if (more) { const bio = more.previousElementSibling; const open = bio.classList.toggle("clamp"); more.textContent = open ? "ler mais" : "ler menos"; return; }
    if (e.target.closest("[data-change-teacher]")) { showStep(5); return; }
    const day = e.target.closest(".bk-day");
    if (day) {
      st.date = day.dataset.date; st.slot = null;
      document.querySelectorAll(".bk-day").forEach(b => b.classList.toggle("selected", b === day));
      refreshNext(); loadSlots(st.date); return;
    }
    const slot = e.target.closest(".bk-slot");
    if (slot) {
      st.slot = { starts_at: slot.dataset.start, label: slot.dataset.label };
      document.querySelectorAll(".bk-slot").forEach(b => b.classList.toggle("selected", b === slot));
      refreshNext();
    }
  });
  ["bkWeight", "bkHeight", "bkName", "bkContact", "bkPhone", "bkAgree"].forEach(id => $(id).addEventListener("input", refreshNext));
  $("bkAgree").addEventListener("change", refreshNext);
  $("bkPrivacy").addEventListener("change", refreshNext);
  if (slug) ["bkPrivacyLink", "bkFootPrivacy"].forEach(id => { $(id).href = "privacidade.html?escola=" + encodeURIComponent(slug); });
  $("bkStart").addEventListener("click", () => {
    $("bkIntro").hidden = true; $("bkWizard").hidden = false;
    track("booking_start");
    renderAudiences();
    if (page.prices.length === 1) { st.lesson_type_id = page.prices[0].lesson_type_id; st.audience = page.prices[0].audience; selectOption($("bkAudOptions"), "data-type", st.lesson_type_id); }
    showStep(1);
  });
  $("bkBack").addEventListener("click", () => {
    const ord = order(), i = ord.indexOf(step);
    if (i <= 0) { $("bkWizard").hidden = true; $("bkIntro").hidden = false; return; }
    showStep(ord[i - 1]);
  });
  $("bkNext").addEventListener("click", () => {
    if (!stepValid()) return;
    if (step === LAST) { submit(); return; }
    const ord = order();
    showStep(ord[ord.indexOf(step) + 1]);
  });

  // ------------------------------------------------------------ início
  (async () => {
    if (!client) return fatal("A conexão com o sistema não está disponível.");
    if (!slug) return fatal("Link incompleto. Peça à escola o link de agendamento.");
    try {
      if (reserva) {
        const s = await rpc("public_booking_status", { p_code: reserva });
        renderStatus(s, reserva, false);
        return;
      }
      page = await rpc("public_booking_page", { p_slug: slug });
      renderIntro();
      track("booking_view");
    } catch (e) { fatal(friendly(e)); }
  })();
})();
