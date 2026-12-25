/* KWMT — Editar e apagar aula (migration 035).
 * Qualquer botão com data-lesson-edit="<id da aula>" abre a folha de edição:
 * dia, horário, professor, tipo, local e aluno; e "Apagar aula" para o que foi lançado por engano.
 * Tudo é conferido no banco (update_lesson / delete_lesson): professor já pago, pagamentos do aluno,
 * crédito de pacote e aviso ao professor. Depois de salvar, avisa o resto da tela com "kwmt:lessons-changed".
 */
(() => {
  "use strict";
  const $ = id => document.getElementById(id);
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  if (!cfg.url || !cfg.publishableKey || !window.supabase?.createClient) return;
  const client = window.supabase.createClient(cfg.url, cfg.publishableKey, { auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: false } });

  const esc = v => String(v ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
  const money = v => new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(Number(v) || 0);
  const toast = msg => {
    if (typeof window.toast === "function") return window.toast(msg);
    const el = $("toast"); if (!el) return;
    el.textContent = msg; el.style.display = "block";
    clearTimeout(toast.timer); toast.timer = setTimeout(() => { el.style.display = "none"; }, 4000);
  };
  const messageOf = e => {
    const m = String(e?.message || e || "");
    if (/row-level security|permission denied|vinculada como proprietária/i.test(m)) return "Só o dono da escola pode mudar as aulas.";
    if (/lessons_teacher_no_overlap|já tem uma aula nesse horário/i.test(m)) return "Este professor já tem uma aula nesse horário. Escolha outro horário ou outro professor.";
    if (/Completed lesson location/i.test(m)) return "O local de uma aula já dada só muda por aqui, salvando de novo.";
    return m.replace(/^.*?:\s(?=[A-ZÁÉÍÓÚÂÊÔÃÕÇ])/, "") || "Não foi possível concluir. Tente de novo.";
  };
  async function rpc(name, args) {
    const { data, error } = await client.rpc(name, args || {});
    if (error) throw error;
    return data;
  }
  const pad = n => String(n).padStart(2, "0");
  const dateKey = d => d.getFullYear() + "-" + pad(d.getMonth() + 1) + "-" + pad(d.getDate());
  const timeKey = d => pad(d.getHours()) + ":" + pad(d.getMinutes());
  const longWhen = iso => { const d = new Date(iso); return d.toLocaleDateString("pt-BR", { weekday: "long", day: "2-digit", month: "2-digit" }) + " às " + timeKey(d); };
  const STATUS = { scheduled: "Agendada", completed: "Já dada", cancelled: "Cancelada" };
  const NEW = "__novo__";

  let data = null, busy = false;

  function close() {
    $("lessonEditSheet")?.remove();
    document.removeEventListener("keydown", onKey);
    if (!document.querySelector(".history-sheet:not([hidden])")) document.body.classList.remove("sheet-open");
  }
  function onKey(e) { if (e.key === "Escape" && !busy) close(); }
  function changed(detail) {
    document.dispatchEvent(new CustomEvent("kwmt:lessons-changed", { detail }));
    document.dispatchEvent(new CustomEvent("kwmt:payouts-changed"));
  }

  function options(list, value, label) {
    return list.map(o => '<option value="' + esc(o.id) + '"' + (o.id === value ? " selected" : "") + ">" + esc(label(o)) + "</option>").join("");
  }
  function typeLabel(t) {
    const aud = t.audience === "crianca" ? "criança" : t.audience === "adulto" ? "adulto" : "";
    return t.name + (t.minutes ? " · " + t.minutes + " min" : "") + (Number(t.price) > 0 ? " · " + money(t.price) : "") + (aud && !/adult|crian/i.test(t.name) ? " · " + aud : "");
  }

  function render() {
    const L = data.lesson, F = data.flags, O = data.options;
    const start = new Date(L.starts_at);
    const done = L.status === "completed", cancelled = L.status === "cancelled";
    const lockMoney = F.teacher_paid;                  // professor já recebeu: não muda professor, tipo nem data
    const studentLocked = L.group || L.package || cancelled;
    const types = O.types.filter(t => L.package ? t.kind !== "grupo" : (t.kind === "grupo") === L.group);
    const notes = [];
    if (cancelled) notes.push("Aula cancelada não é editada. Se precisar, lance uma aula nova.");
    if (lockMoney) notes.push("O professor já recebeu por esta aula: dá para mudar só o local e o aluno. Para mudar o resto, desmarque o pagamento ao professor em Financeiro → Professores.");
    else if (done) notes.push("Aula já dada: se mudar o professor ou o tipo, o valor do professor é recalculado. O dia e o horário não podem ir para o futuro.");
    if (L.group) notes.push("Turma: para mudar os alunos, apague e lance de novo.");
    if (L.package) notes.push("Aula de pacote: o aluno é o dono do pacote.");
    if (F.from_site) notes.push("Esta aula veio do agendamento pelo site.");

    const studentField = studentLocked
      ? '<div class="le-static"><small>' + (L.group ? "Alunos da turma" : "Aluno") + "</small><b>" + esc(L.group ? (L.students || []).join(", ") : L.student) + "</b></div>"
      : '<label>Aluno<select id="leStudent">' + options(O.students, L.student_id, s => s.name) + '<option value="' + NEW + '">+ Outro aluno (novo)</option></select></label>' +
        '<label id="leNewWrap" hidden>Nome do aluno novo<input id="leNewName" maxlength="80" autocomplete="off" autocapitalize="words"></label>';

    let del;
    if (F.teacher_paid) del = '<p class="le-del-why">Não dá para apagar: o professor já recebeu por esta aula. Desmarque o pagamento ao professor no Financeiro primeiro.</p>';
    else if (F.from_site) del = '<p class="le-del-why">Esta aula veio do agendamento pelo site. Para tirar da agenda, use "Cancelar aula" na lista (o registro do agendamento fica guardado).</p>';
    else {
      const effects = [];
      if (Number(F.payments) > 0) effects.push("Esta aula tem pagamento de <b>" + money(F.paid_amount) + "</b>. Pagamentos não são apagados: o valor será <b>estornado</b> e a aula fica como <b>cancelada</b>.");
      else if (F.any_receipt) effects.push("Esta aula já teve pagamento (estornado). Ela fica como <b>cancelada</b>, para não perder o registro do dinheiro.");
      else effects.push("A aula <b>sai da agenda, do histórico e do financeiro</b>. Fica uma cópia guardada, só por segurança.");
      if (done && L.package) effects.push("O crédito volta para o pacote do aluno.");
      if (done && !L.package && !F.any_receipt) effects.push("O valor do professor por esta aula sai do relatório.");
      if (L.status === "scheduled" && start > new Date()) effects.push("O professor recebe o aviso de que a aula saiu da agenda.");
      del = '<button type="button" class="le-del-open" data-le-del-open>Apagar aula (lançada errada)</button>' +
        '<div class="le-del-box" id="leDelBox" hidden><p class="le-del-title">Apagar esta aula?</p><ul>' + effects.map(x => "<li>" + x + "</li>").join("") + "</ul>" +
        '<label>Motivo (opcional)<input id="leDelReason" maxlength="300" placeholder="Ex.: lancei duas vezes"></label>' +
        '<div class="rename-actions"><button type="button" class="secondary" data-le-del-cancel>Voltar</button><button type="button" class="danger" data-le-del-ok>Sim, apagar</button></div></div>';
    }

    $("lessonEditSheet").querySelector(".le-body").innerHTML =
      '<p class="eyebrow">EDITAR AULA · ' + esc(STATUS[L.status] || L.status) + "</p>" +
      '<h2 id="leTitle">' + esc(L.group ? "Turma" : L.student || "Aula") + "</h2>" +
      '<p class="le-when">' + esc(longWhen(L.starts_at)) + (L.minutes ? " · " + L.minutes + " min" : "") + (L.total != null ? " · " + money(L.total) : "") +
        (L.teacher_amount != null ? " · professor " + money(L.teacher_amount) : "") + "</p>" +
      (notes.length ? '<div class="le-notes">' + notes.map(n => "<p>" + esc(n) + "</p>").join("") + "</div>" : "") +
      (cancelled ? "" :
        '<form id="leForm" class="le-form" novalidate>' +
        studentField +
        '<div class="le-two"><label>Dia<input id="leDate" type="date" value="' + dateKey(start) + '"' + (lockMoney ? " disabled" : "") + "></label>" +
        '<label>Horário<input id="leTime" type="time" step="300" value="' + timeKey(start) + '"' + (lockMoney ? " disabled" : "") + "></label></div>" +
        '<label>Professor<select id="leTeacher"' + (lockMoney ? " disabled" : "") + ">" + (L.status === "scheduled" || !L.teacher_id ? '<option value=""' + (L.teacher_id ? "" : " selected") + '>A definir (escolher até a hora da aula)</option>' : "") + options(O.teachers, L.teacher_id, t => t.name) + "</select></label>" +
        (types.length ? '<label>Tipo de aula<select id="leType"' + (lockMoney ? " disabled" : "") + ">" +
          (L.lesson_type_id ? "" : '<option value="">Sem tipo</option>') + options(types, L.lesson_type_id, typeLabel) + "</select></label>" : "") +
        '<label>Local<select id="leLocation">' + (L.location_id ? "" : '<option value="">Sem local</option>') + options(O.locations, L.location_id, x => x.name) + "</select></label>" +
        '<p class="rename-err" id="leErr" role="alert" hidden></p>' +
        '<div class="rename-actions"><button type="button" class="secondary" data-le-close>Fechar</button><button type="submit" class="primary" id="leSave">Salvar mudanças</button></div>' +
        "</form>") +
      '<div class="le-del">' + del + "</div>" +
      (cancelled ? '<div class="rename-actions"><button type="button" class="secondary" data-le-close>Fechar</button></div>' : "");

    $("leStudent")?.addEventListener("change", e => { const nw = e.target.value === NEW; $("leNewWrap").hidden = !nw; if (nw) setTimeout(() => $("leNewName")?.focus(), 30); });
    $("leForm")?.addEventListener("submit", save);
  }

  async function open(id) {
    if (!id) return;
    close();
    const wrap = document.createElement("div");
    wrap.id = "lessonEditSheet"; wrap.className = "rename-sheet le-sheet";
    wrap.setAttribute("role", "dialog"); wrap.setAttribute("aria-modal", "true"); wrap.setAttribute("aria-labelledby", "leTitle");
    wrap.innerHTML = '<div class="rename-backdrop" data-le-close></div><div class="rename-box le-box"><div class="le-body"><p class="note">Carregando a aula…</p></div></div>';
    document.body.appendChild(wrap);
    document.body.classList.add("sheet-open");
    document.addEventListener("keydown", onKey);
    wrap.addEventListener("click", onClick);
    try {
      data = await rpc("get_lesson_for_edit", { p_lesson_id: id });
      if (!$("lessonEditSheet")) return;
      render();
    } catch (e) {
      wrap.querySelector(".le-body").innerHTML = '<p class="rename-err">' + esc(messageOf(e)) + '</p><div class="rename-actions"><button type="button" class="secondary" data-le-close>Fechar</button></div>';
    }
  }

  async function save(e) {
    e.preventDefault();
    if (busy) return;
    const L = data.lesson;
    const err = $("leErr"), btn = $("leSave");
    const fail = msg => { err.textContent = msg; err.hidden = false; busy = false; btn.disabled = false; btn.textContent = "Salvar mudanças"; };
    err.hidden = true;
    const args = { p_lesson_id: L.id };
    const date = $("leDate")?.value, time = $("leTime")?.value;
    if (!date || !time) return fail("Informe o dia e o horário.");
    const start = new Date(date + "T" + time + ":00");
    if (Number.isNaN(start.getTime())) return fail("Dia ou horário inválido.");
    if (start.getTime() !== new Date(L.starts_at).getTime()) args.p_starts_at = start.toISOString();
    const teacher = $("leTeacher")?.value; if (teacher && teacher !== L.teacher_id) args.p_teacher_id = teacher;
    const clearTeacher = $("leTeacher") && !teacher && !!L.teacher_id && L.status === "scheduled";   // voltar para "a definir" (042)
    const type = $("leType")?.value; if (type && type !== L.lesson_type_id) args.p_lesson_type_id = type;
    const loc = $("leLocation")?.value; if (loc && loc !== L.location_id) args.p_location_id = loc;
    const st = $("leStudent")?.value;
    if (st === NEW) {
      const name = String($("leNewName").value || "").replace(/\s+/g, " ").trim();
      if (name.length < 2) return fail("Escreva o nome do aluno novo.");
      args.p_student_name = name;
    } else if (st && st !== L.student_id) args.p_student_id = st;
    if (Object.keys(args).length === 1 && !clearTeacher) { close(); return; }
    if (L.status === "completed" && (args.p_teacher_id || args.p_lesson_type_id) &&
        !window.confirm("Esta aula já foi dada. O valor do professor vai ser recalculado. Salvar?")) return;
    busy = true; btn.disabled = true; btn.textContent = "Salvando…";
    try {
      const r = Object.keys(args).length > 1 ? await rpc("update_lesson", args) : { changed: [] };
      if (clearTeacher) { await rpc("set_lesson_teacher", { p_lesson_id: L.id, p_teacher_id: null }); r.changed = (r.changed || []).concat("professor a definir"); r.teacher_notified = true; }
      const what = (r?.changed || []).map(c => ({ horario: "horário", professor: "professor", tipo: "tipo", local: "local", aluno: "aluno" })[c] || c);
      let msg = what.length ? "Aula atualizada (" + what.join(", ") + ")." : "Nada mudou.";
      if (r?.teacher_notified) msg += " O professor foi avisado.";
      if (Number(r?.payments_moved) > 0) msg += " O pagamento passou para o aluno certo.";
      if (r?.teacher_amount != null) msg += " Professor: " + money(r.teacher_amount) + ".";
      busy = false;
      close();
      toast(msg);
      changed({ id: L.id, action: "updated" });
    } catch (error) { fail(messageOf(error)); }
  }

  async function remove(btn) {
    if (busy) return;
    const L = data.lesson;
    busy = true; btn.disabled = true; btn.textContent = "Apagando…";
    try {
      const r = await rpc("delete_lesson", { p_lesson_id: L.id, p_reason: $("leDelReason")?.value?.trim() || null });
      let msg = r?.mode === "cancelled"
        ? "Pagamento estornado" + (Number(r.voided_amount) > 0 ? " (" + money(r.voided_amount) + ")" : "") + " e aula cancelada."
        : "Aula apagada.";
      if (r?.package_credit_returned) msg += " O crédito voltou para o pacote.";
      if (r?.teacher_notified) msg += " O professor foi avisado.";
      busy = false;
      close();
      toast(msg);
      changed({ id: L.id, action: r?.mode === "cancelled" ? "cancelled" : "deleted" });
    } catch (error) {
      busy = false; btn.disabled = false; btn.textContent = "Sim, apagar";
      const box = $("leDelBox"); let p = box?.querySelector(".rename-err");
      if (box && !p) { p = document.createElement("p"); p.className = "rename-err"; p.setAttribute("role", "alert"); box.appendChild(p); }
      if (p) p.textContent = messageOf(error);
    }
  }

  function onClick(e) {
    if (e.target.closest("[data-le-close]") && !busy) { close(); return; }
    if (e.target.closest("[data-le-del-open]")) {
      $("leDelBox").hidden = false; e.target.closest("[data-le-del-open]").hidden = true;
      $("leDelBox").scrollIntoView?.({ block: "nearest", behavior: "smooth" }); return;
    }
    if (e.target.closest("[data-le-del-cancel]")) { $("leDelBox").hidden = true; document.querySelector("[data-le-del-open]").hidden = false; return; }
    const ok = e.target.closest("[data-le-del-ok]");
    if (ok) remove(ok);
  }

  // Botões "Editar" em qualquer lista de aulas
  document.addEventListener("click", e => {
    const b = e.target.closest("[data-lesson-edit]");
    if (!b) return;
    e.preventDefault(); e.stopPropagation();
    open(b.dataset.lessonEdit);
  });

  window.KWMTLessonEdit = Object.freeze({ open, button: (id, label) => '<button type="button" class="secondary le-btn" data-lesson-edit="' + esc(id) + '">' + esc(label || "Editar") + "</button>" });
})();
