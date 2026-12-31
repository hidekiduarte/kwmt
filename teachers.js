/* KWMT — aba "Professores" (migration 030).
 * Cartão de cada professor e uma tela para editar: perfil (foto, função, idade, anos de surf,
 * apresentação, especialidades, conquistas, Instagram, se aparece na página da escola),
 * quanto recebe por aula, convite para o app e excluir.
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
    clearTimeout(toast.timer); toast.timer = setTimeout(() => { el.style.display = "none"; }, 4000);
  };
  const messageOf = e => String(e?.message || e || "Algo deu errado.");
  async function rpc(name, args) {
    const { data, error } = await client.rpc(name, args || {});
    if (error) throw error;
    return data;
  }
  const BUCKET = "school-media";
  const photoUrl = path => cfg.url + "/storage/v1/object/public/" + BUCKET + "/" + String(path).split("/").map(encodeURIComponent).join("/");
  const initials = name => String(name || "?").trim().split(/\s+/).slice(0, 2).map(w => w[0] || "").join("").toUpperCase();
  const plural = (n, one, many) => n + " " + (Number(n) === 1 ? one : many);
  const SUGGEST = ["Iniciantes", "Crianças", "Intermediário", "Pranchinha", "Longboard", "Competição", "Técnica", "Pranchas"];
  const Team = () => window.KWMTTeam;
  const rateText = r => !r ? "—" : r.payout_type === "percentage" ? Number(r.payout_value) + "%" : money(r.payout_value);

  let list = [];
  let absences = [];    // ausências atuais e futuras (043)
  let pendingAbs = null; // ausência esperando confirmação (professor tem aulas no período)
  let current = null;   // professor aberto (cópia editável)
  let schoolId = null;
  let loading = false;
  let absAvailable = true;

  // ------------------------------------------------------------------ ausências (045)
  const ddmm = iso => { const [y, m, d] = String(iso).split("-"); return d + "/" + m; };
  const ddmmyy = iso => { const [y, m, d] = String(iso).split("-"); return d + "/" + m + "/" + y; };
  const todayIso = () => new Intl.DateTimeFormat("en-CA", { timeZone: "America/Sao_Paulo" }).format(new Date());
  const absOf = id => absences.filter(a => a.teacher_id === id && !a.past);
  function absTag(id) {
    const a = absOf(id)[0];
    if (!a) return "";
    return a.active_now ? '<span class="pay-tag warn">🏖️ ausente até ' + esc(ddmm(a.ends_on)) + "</span>"
      : '<span class="pay-tag muted">ausente de ' + esc(ddmm(a.starts_on)) + " a " + esc(ddmm(a.ends_on)) + "</span>";
  }
  const absPeriod = a => a.starts_on === a.ends_on ? "dia " + ddmmyy(a.starts_on) : ddmmyy(a.starts_on) + " a " + ddmmyy(a.ends_on);
  function renderAbsences() {
    const box = $("tchAbs");
    if (!box || !current) return;
    if (!absAvailable) { box.innerHTML = '<p class="note">As ausências ainda não estão disponíveis neste servidor.</p>'; return; }
    const mine = absOf(current.teacher_id);
    const first = current.name.split(" ")[0];
    const list = mine.length ? '<ul class="tch-abs-list">' + mine.map(a => "<li><div><b>" + esc(absPeriod(a)) + "</b>" +
        (a.active_now ? ' <span class="pill warn">agora</span>' : "") +
        "<small>" + esc(a.days + (Number(a.days) === 1 ? " dia" : " dias")) + (a.reason ? " · " + esc(a.reason) : "") + "</small></div>" +
        '<button type="button" class="secondary" data-abs-del="' + esc(a.id) + '">Apagar</button></li>').join("") + "</ul>"
      : '<p class="note">' + esc(first) + " não tem ausência marcada.</p>";
    const confirmBox = pendingAbs ? '<div class="tch-abs-confirm" role="alert"><p><b>' + esc(first) + " tem " + pendingAbs.conflict_count +
        (pendingAbs.conflict_count === 1 ? " aula marcada" : " aulas marcadas") + " nesse período:</b></p><ul>" +
        pendingAbs.conflicts.slice(0, 8).map(c => "<li>" + esc(new Date(c.starts_at).toLocaleString("pt-BR", { timeZone: "America/Sao_Paulo", weekday: "short", day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit" })) + " · " + esc(c.student) + "</li>").join("") +
        (pendingAbs.conflict_count > 8 ? "<li>… e mais " + (pendingAbs.conflict_count - 8) + "</li>" : "") + "</ul>" +
        '<p class="note">Essas aulas continuam marcadas, com <b>professor a definir</b>: depois é só escolher quem vai dar cada uma (em Aulas). ' + esc(first) + " recebe o aviso de que saiu delas.</p>" +
        '<div class="invite-actions"><button type="button" class="primary" data-abs-confirm>Marcar ausência e deixar as aulas “a definir”</button>' +
        '<button type="button" class="secondary" data-abs-cancel>Voltar</button></div></div>' : "";
    box.innerHTML = list + confirmBox +
      '<div class="form tch-abs-form"' + (pendingAbs ? " hidden" : "") + '><div class="pkg-sched-row"><label>Primeiro dia<input type="date" id="tchAbsFrom" min="' + todayIso() + '"></label>' +
      '<label>Último dia<input type="date" id="tchAbsTo" min="' + todayIso() + '"></label></div>' +
      '<label>Motivo (opcional)<input id="tchAbsReason" maxlength="200" placeholder="Ex.: férias, viagem, campeonato"></label>' +
      '<button type="button" class="primary" data-abs-add>Marcar ausência</button></div>' +
      '<p class="note">Durante a ausência não dá para marcar aula com ' + esc(first) + " e ele não aparece nos horários do agendamento online. Para um dia só, use o mesmo dia nos dois campos.</p>";
  }
  async function createAbsence(conflicts) {
    const args = pendingAbs && conflicts === "unassign" ? pendingAbs.args
      : { p_teacher_id: current.teacher_id, p_starts_on: $("tchAbsFrom").value, p_ends_on: $("tchAbsTo").value || $("tchAbsFrom").value, p_reason: ($("tchAbsReason").value || "").trim() || null };
    if (!args.p_starts_on) { toast("Escolha o primeiro dia da ausência."); return; }
    const r = await rpc("create_teacher_absence", Object.assign({}, args, { p_conflicts: conflicts }));
    if (r && r.created === false) { pendingAbs = Object.assign({}, r, { args }); renderAbsences(); return; }
    pendingAbs = null;
    toast("Ausência de " + current.name.split(" ")[0] + " marcada" + (Number(r?.unassigned) ? ". " + r.unassigned + (Number(r.unassigned) === 1 ? " aula ficou" : " aulas ficaram") + " com professor a definir." : "."));
    if (Number(r?.unassigned)) document.dispatchEvent(new CustomEvent("kwmt:lessons-changed", { detail: { action: "updated" } }));
    await load(); renderAbsences();
  }

  async function load() {
    if (loading) return;
    loading = true;
    try {
      const [rows, status, abs] = await Promise.all([rpc("list_teacher_profiles"), rpc("list_teacher_app_status").catch(() => []),
        rpc("list_teacher_absences").catch(() => null)]);
      absences = Array.isArray(abs) ? abs : [];
      absAvailable = Array.isArray(abs);
      const st = new Map((status || []).map(x => [x.teacher_id, x]));
      list = (rows || []).map(t => Object.assign({}, t, { app: st.get(t.teacher_id) || null }));
      renderList();
    }
    catch (e) {
      const box = $("tchList");
      if (box) { box.className = "empty"; box.textContent = /list_teacher_profiles|function/i.test(messageOf(e)) ? "A aba de professores ainda não está disponível neste servidor." : messageOf(e); }
    } finally { loading = false; }
  }

  function avatar(t, cls) {
    return t.photo ? '<img class="tch-avatar ' + (cls || "") + '" src="' + esc(photoUrl(t.photo)) + '" alt="">' : '<span class="tch-avatar tch-initials ' + (cls || "") + '" aria-hidden="true">' + esc(initials(t.name)) + "</span>";
  }
  const facts = t => [t.age != null ? t.age + " anos" : "", t.surf_years != null ? plural(t.surf_years, "ano", "anos") + " de surf" : ""].filter(Boolean).join(" · ");

  function renderList() {
    const box = $("tchList");
    if (!box) return;
    const onSite = list.filter(t => t.show_on_site).length;
    if ($("tchStats")) $("tchStats").innerHTML =
      '<article class="stat dark"><small>Professores</small><strong>' + list.length + "</strong></article>" +
      '<article class="stat"><small>Na página da escola</small><strong>' + onSite + "</strong></article>" +
      '<article class="stat"><small>Com avisos no celular</small><strong>' + list.filter(t => Number(t.app?.push_devices)).length + " de " + list.length + "</strong></article>" +
      '<article class="stat"><small>Aulas dadas no mês</small><strong>' + list.reduce((s, t) => s + Number(t.lessons_month || 0), 0) + "</strong></article>";
    if (!list.length) { box.className = "empty"; box.textContent = "Nenhum professor ainda. Toque em “＋ Novo professor”."; return; }
    box.className = "tch-list";
    box.innerHTML = list.map(t => '<article class="item tch-card" role="button" tabindex="0" data-tch-open="' + esc(t.teacher_id) + '" aria-label="Abrir ' + esc(t.name) + '">' +
      '<div class="tch-card-top">' + avatar(t) + '<div class="tch-card-id"><strong>' + esc(t.name) + "</strong>" +
        (t.role ? "<small>" + esc(t.role) + "</small>" : "") + (facts(t) ? '<small class="tch-facts">' + esc(facts(t)) + "</small>" : "") + "</div></div>" +
      ((t.specialties || []).length ? '<div class="hist-tags">' + t.specialties.map(s => '<span class="pill">' + esc(s) + "</span>").join("") + "</div>" : "") +
      '<small class="tch-rates">Recebe: avulsa ' + rateText(t.rates?.avulsa) + " · pacote " + rateText(t.rates?.pacote) + " · grupo " + rateText(t.rates?.grupo) + "</small>" +
      '<small>' + plural(t.lessons_month || 0, "aula", "aulas") + " no mês · " + plural(t.lessons_upcoming || 0, "próxima", "próximas") + "</small>" +
      '<div class="hist-tags">' + (t.show_on_site ? '<span class="pay-tag good">na página da escola</span>' : '<span class="pay-tag muted">fora da página</span>') +
        (t.has_app ? '<span class="pay-tag good">usa o app</span>' : t.invite_pending ? '<span class="pay-tag warn">convite enviado</span>' : '<span class="pay-tag muted">sem o app</span>') +
        (t.has_app && t.app ? (Number(t.app.push_devices) ? '<span class="pay-tag good">🔔 avisos ligados</span>' : '<span class="pay-tag warn">🔕 avisos desligados</span>') : "") +
        (!t.bio ? '<span class="pay-tag warn">sem apresentação</span>' : "") + absTag(t.teacher_id) + "</div>" +
      "</article>").join("");
  }

  // ------------------------------------------------------------------ app e avisos do professor
  const whenText = iso => { const d = new Date(iso); return d.toLocaleDateString("pt-BR", { day: "2-digit", month: "2-digit" }) + " às " + d.toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit" }); };
  function appStatus(t) {
    const a = t.app; if (!a) return "";
    const dev = Number(a.push_devices || 0);
    return '<ul class="tch-app-status">' +
      "<li>" + (dev ? "🔔 Avisos ligados em " + plural(dev, "celular", "celulares") + (a.push_last_ok ? " · último aviso entregue " + esc(whenText(a.push_last_ok)) : "") : "🔕 Avisos no celular ainda <b>não</b> estão ligados — mande as instruções.") + "</li>" +
      "<li>⏰ Lembrete das aulas de amanhã: " + (a.reminder_hour == null ? "desligado" : "às " + a.reminder_hour + "h") + "</li></ul>";
  }
  const appLink = () => new URL("teacher.html", window.location.href).href;
  const STEPS = "\n\n📱 *Como instalar no celular*\n" +
    "• iPhone: abra o link no *Safari* → toque em Compartilhar (quadrado com a seta) → *Adicionar à Tela de Início*. Depois abra o KWMT pelo ícone novo e entre com seu e-mail e senha.\n" +
    "• Android: abra no *Chrome* → menu ⋮ → *Instalar app* (ou Adicionar à tela inicial).\n\n" +
    "🔔 *Para receber os avisos*\nNo app, toque em *Avisos* → *Ativar avisos neste celular* → Permitir. Depois toque em *Enviar aviso de teste* para conferir.\n\n" +
    "Você vai receber: aula marcada, remarcada ou cancelada, pagamento recebido e o lembrete das aulas do dia seguinte (o horário você escolhe em *Perfil*).";
  const howtoMessage = t => "Oi, " + t.name.split(" ")[0] + "! Este é o app dos professores da escola, com a sua agenda, seus alunos e quanto você vai receber:\n" + appLink() + STEPS;

  // ------------------------------------------------------------------ tela do professor
  function open(id) {
    const t = list.find(x => x.teacher_id === id);
    if (!t) return;
    current = JSON.parse(JSON.stringify(t));
    pendingAbs = null;
    $("tchSheet").hidden = false; document.body.classList.add("sheet-open");
    renderSheet();
  }
  function close() {
    if (!$("tchSheet") || $("tchSheet").hidden) return;
    $("tchSheet").hidden = true; document.body.classList.remove("sheet-open"); current = null;
  }

  function renderSheet() {
    const t = current;
    $("tchSheetTitle").textContent = t.name;
    $("tchSheetSub").textContent = [t.role, facts(t)].filter(Boolean).join(" · ");
    const spec = t.specialties || [];
    const chips = [...new Set([...SUGGEST, ...spec])].map(s => '<button type="button" class="pkg-day tch-chip" data-spec="' + esc(s) + '" aria-pressed="' + (spec.includes(s) ? "true" : "false") + '">' + esc(s) + "</button>").join("");
    $("tchDetail").className = "pkg-detail";
    $("tchDetail").innerHTML =
      '<form class="panel pkg-block form" id="tchProfileForm" novalidate><div class="pkg-block-head"><h3>Perfil</h3>' + (t.show_on_site ? '<span class="pill good">na página</span>' : "") + "</div>" +
        '<div class="tch-photo-row">' + avatar(t, "big") + '<div class="tch-photo-actions"><label class="secondary sc-file">' + (t.photo ? "Trocar foto" : "Enviar foto") +
          '<input type="file" accept="image/*" id="tchPhotoInput" hidden></label>' + (t.photo ? '<button type="button" class="secondary" data-tch-photo-clear>Tirar foto</button>' : "") + "</div></div>" +
        '<label>Nome<input id="tchName" maxlength="80" value="' + esc(t.name) + '" required></label>' +
        '<label>Função na escola<input id="tchRole" maxlength="200" value="' + esc(t.role || "") + '" placeholder="Ex.: Head coach, Instrutor de longboard"></label>' +
        '<div class="pkg-sched-row"><label>Nascimento<input id="tchBirth" type="date" value="' + esc(t.birth_date || "") + '"></label>' +
          '<label>Anos de surf<input id="tchSince" type="text" inputmode="numeric" maxlength="4" value="' + esc(t.surf_years != null ? t.surf_years : "") + '" placeholder="Ex.: 20"></label></div>' +
        '<p class="note">Em “Anos de surf”, escreva há quantos anos ele surfa (ex.: 20) ou o ano em que começou (ex.: 2005). Na página da escola aparece só a idade e os anos de surf, nunca a data de nascimento.</p>' +
        '<fieldset class="pkg-days"><legend>Especialidades</legend><div class="tch-chips">' + chips + "</div>" +
          '<div class="tch-chip-add"><input id="tchSpecNew" maxlength="40" placeholder="Outra especialidade"><button type="button" class="secondary" data-spec-add>Adicionar</button></div></fieldset>' +
        '<label>Apresentação<textarea id="tchBio" rows="8" maxlength="4000" placeholder="Quem é, de onde vem, como dá aula, o que gosta no surf…">' + esc(t.bio || "") + "</textarea></label>" +
        '<label>Conquistas e experiência (uma por linha, até 20)<textarea id="tchAch" rows="5" maxlength="6500" placeholder="Ex.: Campeão catarinense 2019">' + esc((t.achievements || []).join("\n")) + "</textarea></label>" +
        '<div class="pkg-sched-row"><label>Instagram (só o nome)<input id="tchInsta" maxlength="31" value="' + esc(t.instagram || "") + '" placeholder="Ex.: gustavolucascoach"></label>' +
          '<label>Ordem na página<input id="tchOrder" type="number" min="0" max="999" value="' + esc(t.sort_order ?? 100) + '"></label></div>' +
        '<label class="check"><input id="tchOnSite" type="checkbox"' + (t.show_on_site ? " checked" : "") + "> Mostrar na página da escola (vitrine)</label>" +
        '<button class="primary" type="submit">Salvar perfil</button></form>' +

      '<div class="panel pkg-block"><h3>Ausências</h3><div id="tchAbs"></div></div>' +
      '<div class="panel pkg-block" id="tchRatesBlock"><h3>Quanto recebe por aula</h3>' +
        (Team() ? '<div class="rate-grid">' + Team().ratesEditor(t.teacher_id, t.rates) + "</div>" + (Team().RATE_NOTE || "") +
          '<button class="primary" type="button" data-tch-save-rates>Salvar valores</button>' : '<p class="note">Edite os valores em Ajustes → Equipe.</p>') +
        '<p class="note">Este mês: ' + plural(t.lessons_month || 0, "aula dada", "aulas dadas") + " · " + plural(t.lessons_upcoming || 0, "aula marcada", "aulas marcadas") + " · " + plural(t.lessons_done || 0, "aula", "aulas") + " no total.</p></div>" +

      // 044: professor especial (preços próprios e motivos) — preenchido por teacher-special.js
      '<div class="panel pkg-block tsp-block" id="tchSpecialBlock" data-teacher="' + esc(t.teacher_id) + '" hidden></div>' +
      '<div class="panel pkg-block"><h3>App do professor</h3>' +
        (t.has_app ? '<p class="note">' + esc(t.name.split(" ")[0]) + " já usa o app: vê as aulas dele, os alunos e quanto vai receber.</p>" + appStatus(t) +
          '<button class="primary" type="button" data-tch-howto>Mandar instruções pelo WhatsApp</button>' +
          '<p class="note">Mensagem pronta com o link do app e o passo a passo para instalar no celular e ligar os avisos.</p>' :
          '<p class="note">' + (t.invite_pending ? "Convite enviado e ainda não usado. Você pode mandar outro." : "Mande um convite para ele ver as aulas, os alunos e quanto vai receber.") + "</p>" +
          '<div class="form"><label>E-mail do professor<input type="email" id="tchInviteEmail" autocomplete="off" placeholder="professor@email.com"></label></div>' +
          '<button class="secondary" type="button" data-tch-invite>Gerar convite</button><div id="tchInviteResult"></div>') +
      "</div>" +
      '<div class="panel pkg-block"><button type="button" class="danger-link" data-tch-remove>Excluir professor da equipe</button>' +
        '<p class="note">Aulas e pagamentos antigos continuam guardados. Se ele tiver aula marcada ou valor a receber, o app avisa antes.</p></div>';
    renderAbsences();
    document.dispatchEvent(new CustomEvent("kwmt:teacher-sheet", { detail: { teacher_id: t.teacher_id } }));
  }

  // "Anos de surf": aceita há quantos anos surfa (ex.: 20) ou o ano em que começou (ex.: 2005)
  function sinceYear(raw, strict) {
    const v = String(raw || "").replace(/\D/g, "");
    if (!v) return null;
    const n = Number(v), year = new Date().getFullYear();
    if (n <= 100) return String(year - n);
    if (n >= 1940 && n <= year) return String(n);
    if (!strict) return v;
    throw new Error("Em “Anos de surf”, escreva há quantos anos ele surfa (ex.: 20) ou o ano em que começou (ex.: 2005).");
  }
  function readProfile() {
    return {
      name: $("tchName").value, role: $("tchRole").value, birth_date: $("tchBirth").value || null, surfing_since: sinceYear($("tchSince").value),
      specialties: [...document.querySelectorAll("#tchProfileForm .tch-chip[aria-pressed='true']")].map(b => b.dataset.spec),
      bio: $("tchBio").value, achievements: $("tchAch").value.split("\n").map(s => s.trim()).filter(Boolean).slice(0, 20),
      instagram: $("tchInsta").value, sort_order: $("tchOrder").value || 100, show_on_site: $("tchOnSite").checked, photo: current.photo || null,
    };
  }

  // ------------------------------------------------------------------ foto
  async function ensureSchool() {
    if (schoolId) return schoolId;
    const s = await rpc("get_showcase");
    schoolId = s?.school_id;
    if (!schoolId) throw new Error("Não encontrei a escola para guardar a foto.");
    return schoolId;
  }
  function resizeImage(file, max = 1000) {
    return new Promise((resolve, reject) => {
      if (typeof document.createElement("canvas").toBlob !== "function" || !window.URL?.createObjectURL) return reject(new Error("sem canvas"));
      const img = new Image();
      img.onload = () => {
        const scale = Math.min(1, max / Math.max(img.width, img.height));
        const canvas = document.createElement("canvas");
        canvas.width = Math.round(img.width * scale); canvas.height = Math.round(img.height * scale);
        const ctx = canvas.getContext("2d");
        if (!ctx) return reject(new Error("sem canvas"));
        ctx.drawImage(img, 0, 0, canvas.width, canvas.height);
        canvas.toBlob(b => b ? resolve(b) : reject(new Error("falhou")), "image/jpeg", 0.84);
        URL.revokeObjectURL(img.src);
      };
      img.onerror = () => reject(new Error("imagem inválida"));
      img.src = URL.createObjectURL(file);
    });
  }
  async function uploadPhoto(file) {
    if (!/^image\//.test(file.type)) throw new Error("Escolha um arquivo de imagem.");
    const sid = await ensureSchool();
    let blob = file, type = file.type;
    try { blob = await resizeImage(file); type = "image/jpeg"; } catch (_) { /* envia o original */ }
    if (!["image/jpeg", "image/png", "image/webp"].includes(type)) throw new Error("Use foto em JPG, PNG ou WEBP.");
    if (blob.size > 5 * 1024 * 1024) throw new Error("Foto muito grande (máximo 5 MB).");
    const ext = type === "image/png" ? "png" : type === "image/webp" ? "webp" : "jpg";
    const path = sid + "/prof-" + Date.now().toString(36) + "-" + Math.random().toString(36).slice(2, 7) + "." + ext;
    const { error } = await client.storage.from(BUCKET).upload(path, blob, { contentType: type, upsert: false, cacheControl: "31536000" });
    if (error) throw error;
    return path;
  }

  async function saveProfile(extra) {
    const data = Object.assign(readProfile(), extra || {});
    const r = await rpc("save_teacher_profile", { p_teacher_id: current.teacher_id, p: data });
    await load();
    if (r) { current = Object.assign(JSON.parse(JSON.stringify(r)), { app: list.find(x => x.teacher_id === r.teacher_id)?.app || null }); renderSheet(); }
    document.dispatchEvent(new CustomEvent("kwmt:lesson-types-changed"));
    return r;
  }

  // ------------------------------------------------------------------ eventos
  document.addEventListener("click", async event => {
    const t = event.target;
    const o = t.closest("[data-tch-open]");
    if (o) { open(o.dataset.tchOpen); return; }
    if (t.closest("[data-tch-close]")) { close(); return; }
    if (t.closest("#tchNewBtn")) { $("tchNewWrap").hidden = false; $("tchNewBtn").hidden = true; $("tchNewName")?.focus?.(); return; }
    if (t.closest("[data-tch-new-close]")) { $("tchNewWrap").hidden = true; $("tchNewBtn").hidden = false; return; }
    if (!current || !t.closest("#tchSheet")) return;
    const absBtn = t.closest("[data-abs-add], [data-abs-confirm]");
    if (absBtn) {
      absBtn.disabled = true;
      try { await createAbsence(absBtn.matches("[data-abs-confirm]") ? "unassign" : "ask"); }
      catch (e) { toast(messageOf(e)); absBtn.disabled = false; }
      return;
    }
    if (t.closest("[data-abs-cancel]")) { pendingAbs = null; renderAbsences(); return; }
    const absDel = t.closest("[data-abs-del]");
    if (absDel) {
      const a = absences.find(x => x.id === absDel.dataset.absDel);
      if (!a || !window.confirm("Apagar a ausência de " + current.name.split(" ")[0] + " (" + absPeriod(a) + ")?\nEle volta a ficar disponível nesses dias. Aulas que ficaram “a definir” continuam assim.")) return;
      absDel.disabled = true;
      try { await rpc("delete_teacher_absence", { p_absence_id: a.id }); toast("Ausência apagada."); await load(); renderAbsences(); }
      catch (e) { toast(messageOf(e)); absDel.disabled = false; }
      return;
    }
    const chip = t.closest(".tch-chip");
    if (chip) {
      const on = chip.getAttribute("aria-pressed") !== "true";
      if (on && document.querySelectorAll("#tchProfileForm .tch-chip[aria-pressed='true']").length >= 12) { toast("No máximo 12 especialidades."); return; }
      chip.setAttribute("aria-pressed", String(on)); return;
    }
    if (t.closest("[data-spec-add]")) {
      const v = ($("tchSpecNew").value || "").trim().slice(0, 40);
      if (!v) return;
      const form = readProfile();
      if (!form.specialties.includes(v)) form.specialties.push(v);
      Object.assign(current, form, { specialties: form.specialties.slice(0, 12) });
      renderSheet(); return;
    }
    if (t.closest("[data-tch-photo-clear]")) {
      Object.assign(current, readProfile(), { photo: null });
      try { await saveProfile({ photo: null }); toast("Foto retirada."); } catch (e) { toast(messageOf(e)); }
      return;
    }
    const sr = t.closest("[data-tch-save-rates]");
    if (sr && Team()) {
      sr.disabled = true;
      try {
        await rpc("set_teacher_rates", { p_teacher_id: current.teacher_id, p: Team().readRates($("tchRatesBlock"), current.teacher_id) });
        toast("Valores de " + current.name + " salvos.");
        await load();
        const fresh = list.find(x => x.teacher_id === current.teacher_id);
        if (fresh) { current.rates = fresh.rates; }
        Team().renderTeam?.();
      } catch (e) { toast(messageOf(e)); }
      finally { sr.disabled = false; }
      return;
    }
    if (t.closest("[data-tch-howto]")) {
      window.open("https://wa.me/?text=" + encodeURIComponent(howtoMessage(current)), "_blank", "noopener");
      return;
    }
    const inv = t.closest("[data-tch-invite]");
    if (inv) {
      const email = ($("tchInviteEmail").value || "").trim().toLowerCase();
      if (!email.includes("@")) { toast("Informe o e-mail do professor."); return; }
      inv.disabled = true;
      try {
        const code = await rpc("create_teacher_access_invite", { target_teacher: current.teacher_id, teacher_email: email });
        const link = new URL("login.html?convite=" + encodeURIComponent(code) + "&papel=professor", window.location.href).href;
        const first = current.name.split(" ")[0];
        const msg = "Oi, " + first + "! 🤙 Seu convite de professor no app da escola de surf:\n👉 " + link +
          "\n\n1️⃣ Toque no link\n2️⃣ Use este e-mail: " + email + "\n3️⃣ Crie uma senha e pronto: já entra, sem precisar abrir e-mail.\n\nVale por 7 dias. Depois, para usar como app: " + appLink() + STEPS;
        $("tchInviteResult").innerHTML = '<a class="primary invite-whatsapp" target="_blank" rel="noopener" href="https://wa.me/?text=' + encodeURIComponent(msg) + '">Enviar pelo WhatsApp</a><p class="note">Vale por 7 dias e serve uma vez só.</p>';
        toast("Convite gerado. Mande pelo WhatsApp.");
        load();
      } catch (e) { toast(/already has a linked/i.test(messageOf(e)) ? "Este professor já usa o app." : messageOf(e)); }
      finally { inv.disabled = false; }
      return;
    }
    if (t.closest("[data-tch-remove]")) {
      if (!window.confirm("Excluir " + current.name + " da equipe?\nEle sai da lista de professores e perde o acesso ao app. Aulas e pagamentos antigos continuam guardados.")) return;
      try {
        await rpc("remove_school_teacher", { p_teacher_id: current.teacher_id });
        toast(current.name + " foi excluído da equipe.");
        close(); await load();
        Team()?.renderTeam?.();
        document.dispatchEvent(new CustomEvent("kwmt:lesson-types-changed"));
      } catch (e) { toast(messageOf(e)); }
    }
  });
  document.addEventListener("change", async event => {
    if (event.target.id !== "tchPhotoInput" || !event.target.files?.length || !current) return;
    toast("Enviando foto…");
    try {
      const keep = readProfile();
      const path = await uploadPhoto(event.target.files[0]);
      Object.assign(current, keep, { photo: path });
      await saveProfile({ photo: path });
      toast("Foto salva.");
    } catch (e) { toast(messageOf(e)); }
  });
  document.addEventListener("submit", async event => {
    const form = event.target;
    if (form.id === "tchProfileForm") {
      event.preventDefault();
      const btn = form.querySelector('button[type="submit"]'); btn.disabled = true; btn.textContent = "Salvando...";
      try { sinceYear($("tchSince").value, true); await saveProfile(); toast("Perfil salvo."); }
      catch (e) { toast(messageOf(e)); btn.disabled = false; btn.textContent = "Salvar perfil"; }
      return;
    }
    if (form.id === "tchNewForm") {
      event.preventDefault();
      const btn = form.querySelector('button[type="submit"]'); btn.disabled = true;
      try {
        const name = $("tchNewName").value.trim();
        if (name.length < 2) throw new Error("Escreva o nome do professor.");
        const rates = Team() ? Team().readRates(form, "tchnovo") : [];
        const first = rates.find(r => r.payout_value !== "");
        if (!first) throw new Error("Informe quanto o professor recebe em pelo menos um tipo de aula.");
        const created = await rpc("create_school_teacher", { teacher_name: name, p_payout_type: first.payout_type, p_payout_value: Number(first.payout_value) });
        if (created?.teacher_id) await rpc("set_teacher_rates", { p_teacher_id: created.teacher_id, p: rates });
        form.reset(); $("tchNewWrap").hidden = true; $("tchNewBtn").hidden = false;
        toast(name + " entrou na equipe. Complete o perfil dele.");
        await load();
        Team()?.renderTeam?.();
        document.dispatchEvent(new CustomEvent("kwmt:lesson-types-changed"));
        if (created?.teacher_id) open(created.teacher_id);
      } catch (e) { toast(messageOf(e)); }
      finally { btn.disabled = false; }
    }
  });
  document.addEventListener("keydown", e => {
    if (e.key === "Escape" && $("tchSheet") && !$("tchSheet").hidden) close();
    if ((e.key === "Enter" || e.key === " ") && e.target.matches?.("[data-tch-open]")) { e.preventDefault(); e.target.click(); }
  });

  function fillNewRates() { if ($("tchNewRates") && Team()) $("tchNewRates").innerHTML = Team().ratesEditor("tchnovo", null); }
  document.addEventListener("kwmt:tab", e => { if (e.detail === "teachers") { fillNewRates(); load(); } });
  window.KWMTTeachers = { load, open };
})();
