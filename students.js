/* KWMT — alunos fixos e avulsos (migration 012).
 * - Listas de alunos agrupadas: "Alunos da escola" e "Avulsos".
 * - Celular: ao digitar, avisa se o número já é de alguém ("quem voltou").
 * - Painel "Alunos avulsos" na Escolinha: aulas feitas, última aula,
 *   celular, WhatsApp e "Criar pacote" no mesmo cadastro.
 * O celular só é lido pelo proprietário, via RPCs do banco.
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
  const digits = v => String(v || "").replace(/\D/g, "");
  const formatPhone = phone => {
    const d = digits(phone).replace(/^55(?=\d{10,11}$)/, "");
    if (d.length === 11) return "(" + d.slice(0, 2) + ") " + d.slice(2, 7) + "-" + d.slice(7);
    if (d.length === 10) return "(" + d.slice(0, 2) + ") " + d.slice(2, 6) + "-" + d.slice(6);
    return phone || "";
  };
  const shortDate = v => v ? new Date(v).toLocaleDateString("pt-BR", { day: "2-digit", month: "2-digit", year: "2-digit" }) : "";
  const lessonsText = s => {
    const n = Number(s.lessons_done || 0), next = Number(s.lessons_upcoming || 0);
    const parts = [n === 1 ? "1 aula feita" : n + " aulas feitas"];
    if (s.last_lesson_at) parts.push("última em " + shortDate(s.last_lesson_at));
    if (next) parts.push(next === 1 ? "1 marcada" : next + " marcadas");
    return parts.join(" · ");
  };
  const toast = message => {
    const el = $("toast");
    if (!el) return;
    el.textContent = message; el.style.display = "block";
    clearTimeout(toast.timer); toast.timer = setTimeout(() => { el.style.display = "none"; }, 3500);
  };
  const messageOf = e => {
    const m = String(e?.message || "");
    if (/row-level security|permission denied/i.test(m)) return "Sua conta não tem permissão para esta operação.";
    return m || "Não foi possível concluir. Tente novamente.";
  };
  async function rpc(name, args) {
    const { data, error } = await client.rpc(name, args || {});
    if (error) throw error;
    return data;
  }

  // ---------------------------------------------------------------- lista (com cache curto)
  let cache = null, cacheAt = 0, pending = null;
  async function list(force) {
    if (!force && cache && Date.now() - cacheAt < 15000) return cache;
    if (!pending) pending = rpc("list_school_students").then(rows => { cache = rows || []; cacheAt = Date.now(); return cache; }).finally(() => { pending = null; });
    return pending;
  }
  const byId = id => (cache || []).find(s => s.id === id);

  // Preenche um <select> com dois grupos. firstOption: [valor, texto] da 1ª opção.
  function fillGrouped(select, students, firstOption) {
    if (!select) return;
    const keep = select.value;
    select.replaceChildren();
    if (firstOption) { const o = new Option(firstOption[1], firstOption[0]); select.append(o); }
    const groups = [["fixo", "Alunos da escola"], ["avulso", "Avulsos"]];
    for (const [kind, label] of groups) {
      const rows = students.filter(s => s.kind === kind);
      if (!rows.length) continue;
      const g = document.createElement("optgroup"); g.label = label;
      rows.forEach(s => g.append(new Option(s.name + (s.phone ? " · " + formatPhone(s.phone) : ""), s.id)));
      select.append(g);
    }
    if (keep && [...select.options].some(o => o.value === keep)) select.value = keep;
  }

  // ---------------------------------------------------------------- celular: "esse número é do João"
  // selectId: <select> de aluno (valor "" = novo aluno); phoneId: <input> do celular; hintId: <p> do aviso.
  function attachPhoneLookup({ selectId, phoneId, hintId, newValue = "" }) {
    const select = $(selectId), phone = $(phoneId), hint = $(hintId);
    if (!select || !phone || !hint) return;
    let timer = null, lastQuery = "";
    const hide = () => { hint.hidden = true; hint.innerHTML = ""; };

    const syncWithSelected = () => {
      const s = select.value && select.value !== newValue ? byId(select.value) : null;
      if (s && s.phone) {
        phone.value = formatPhone(s.phone); phone.disabled = true;
        hint.hidden = false;
        hint.innerHTML = '<span class="pill ' + (s.kind === "avulso" ? "warn" : "good") + '">' + (s.kind === "avulso" ? "Avulso" : "Aluno da escola") + "</span> " + esc(lessonsText(s));
      } else {
        if (phone.disabled) { phone.disabled = false; phone.value = ""; }
        if (s) { hint.hidden = false; hint.innerHTML = '<span class="pill ' + (s.kind === "avulso" ? "warn" : "good") + '">' + (s.kind === "avulso" ? "Avulso" : "Aluno da escola") + "</span> " + esc(lessonsText(s)) + " · sem celular: se digitar, fica salvo no cadastro."; }
        else hide();
      }
    };
    select.addEventListener("change", syncWithSelected);

    phone.addEventListener("input", () => {
      clearTimeout(timer);
      const d = digits(phone.value);
      if (d.length < 10) { lastQuery = ""; if (!select.value || select.value === newValue) hide(); return; }
      timer = setTimeout(async () => {
        if (d === lastQuery) return;
        lastQuery = d;
        try {
          const found = await rpc("find_student_by_phone", { p_phone: phone.value });
          if (!found) {
            hint.hidden = false;
            hint.innerHTML = select.value && select.value !== newValue
              ? "Número novo: fica salvo no cadastro deste aluno."
              : "Número novo: vamos criar o cadastro com este celular.";
            return;
          }
          if (select.value === found.id) { syncWithSelected(); return; }
          hint.hidden = false;
          hint.innerHTML = "Esse celular já é de <strong>" + esc(found.name) + "</strong> · " + esc(lessonsText(found)) +
            ' <button type="button" class="secondary phone-use" data-use-student="' + esc(found.id) + '">Usar cadastro de ' + esc(String(found.name).split(" ")[0]) + "</button>";
          if (!byId(found.id)) await list(true);
        } catch (error) {
          hint.hidden = false;
          hint.textContent = messageOf(error);
        }
      }, 350);
    });

    hint.addEventListener("click", event => {
      const button = event.target.closest("[data-use-student]");
      if (!button) return;
      const id = button.dataset.useStudent;
      if (![...select.options].some(o => o.value === id)) fillGrouped(select, cache || [], [...select.options][0] ? [select.options[0].value, select.options[0].text] : null);
      select.value = id;
      select.dispatchEvent(new Event("change", { bubbles: true }));
    });
    return { sync: syncWithSelected };
  }

  // ---------------------------------------------------------------- remover / excluir
  const removeLabel = s => s.can_delete ? "Excluir" : "Remover";
  const removeButton = s => '<button class="secondary danger-soft" type="button" data-remove-student="' + esc(s.id) + '">' + removeLabel(s) + "</button>";
  async function removeStudent(id) {
    const s = byId(id);
    if (!s) return;
    if (Number(s.lessons_upcoming) > 0) {
      toast(s.name + " tem aula marcada. Cancele a aula antes de remover.");
      return;
    }
    const text = s.can_delete
      ? "Excluir " + s.name + "?\n\nO cadastro é apagado de vez. Não dá para desfazer."
      : "Remover " + s.name + "?\n\nO nome e o celular são apagados e o acesso ao app é desligado." +
        (Number(s.active_packages) > 0 ? " Pacotes ativos são encerrados." : "") +
        " Aulas que já passaram e não foram marcadas como realizadas são canceladas." +
        " Aulas realizadas e pagamentos continuam no financeiro como “Aluno removido”. Não dá para desfazer.";
    if (!window.confirm(text)) return;
    const result = await rpc("remove_student", { p_student_id: id });
    const cleared = Number(result?.lessons_cancelled) || 0;
    toast((result?.action === "deleted" ? s.name + " foi excluído." : s.name + " foi removido.") +
      (cleared ? " " + cleared + (cleared === 1 ? " aula passada saiu" : " aulas passadas saíram") + " da lista." : ""));
    if (cleared) document.dispatchEvent(new CustomEvent("kwmt:lessons-changed", { detail: { action: "cancelled" } }));
    await refreshAll(true);
    document.dispatchEvent(new CustomEvent("kwmt:students-changed-external"));
  }

  // ---------------------------------------------------------------- mudar o nome do aluno (rápido)
  // Janela pequena com o nome já preenchido. Só o dono da escola consegue (regra do banco: só a coluna "name").
  const cleanName = v => String(v || "").replace(/\s+/g, " ").trim();
  function renameStudent(id, currentName) {
    return new Promise(resolve => {
      document.getElementById("renameSheet")?.remove();
      const wrap = document.createElement("div");
      wrap.id = "renameSheet"; wrap.className = "rename-sheet"; wrap.setAttribute("role", "dialog"); wrap.setAttribute("aria-modal", "true"); wrap.setAttribute("aria-labelledby", "renameTitle");
      wrap.innerHTML = '<div class="rename-backdrop" data-rename-cancel></div><form class="rename-box" novalidate>' +
        '<h2 id="renameTitle">Mudar nome</h2><label>Nome do aluno<input id="renameInput" maxlength="80" autocomplete="off" autocapitalize="words" enterkeyhint="done"></label>' +
        '<p class="rename-err" id="renameErr" role="alert" hidden></p>' +
        '<div class="rename-actions"><button type="button" class="secondary" data-rename-cancel>Cancelar</button><button type="submit" class="primary">Salvar</button></div></form>';
      document.body.appendChild(wrap);
      const input = wrap.querySelector("#renameInput"), err = wrap.querySelector("#renameErr"), btn = wrap.querySelector('button[type="submit"]');
      input.value = currentName || "";
      const close = result => { wrap.remove(); document.removeEventListener("keydown", onKey); resolve(result); };
      const onKey = e => { if (e.key === "Escape") close(null); };
      document.addEventListener("keydown", onKey);
      wrap.addEventListener("click", e => { if (e.target.closest("[data-rename-cancel]")) close(null); });
      setTimeout(() => { input.focus?.(); input.select?.(); }, 30);
      wrap.querySelector("form").addEventListener("submit", async e => {
        e.preventDefault();
        const name = cleanName(input.value);
        const fail = msg => { err.textContent = msg; err.hidden = false; btn.disabled = false; btn.textContent = "Salvar"; };
        if (name.length < 2) return fail("Escreva o nome do aluno (pelo menos 2 letras).");
        if (name === cleanName(currentName)) return close(null);
        btn.disabled = true; btn.textContent = "Salvando...";
        try {
          const { data, error } = await client.from("students").update({ name }).eq("id", id).select("id,name");
          if (error) throw error;
          if (!data?.length) return fail("Não foi possível mudar: só o dono da escola pode mudar o nome.");
          toast("Nome mudado para " + name + ".");
          document.dispatchEvent(new CustomEvent("kwmt:student-renamed", { detail: { id, name } }));
          document.dispatchEvent(new CustomEvent("kwmt:students-changed"));
          close(name);
        } catch (error) { fail("Não foi possível mudar o nome: " + messageOf(error)); }
      });
    });
  }
  const renameButton = s => '<button class="secondary" type="button" data-rename-student="' + esc(s.id) + '">Mudar nome</button>';

  async function refreshStudentList(force) {
    const target = $("studentList");
    if (!target) return;
    try {
      const rows = (await list(force)).filter(s => s.kind === "fixo");
      const count = $("studentCount");
      if (count) count.textContent = rows.length ? String(rows.length) : "";
      target.className = rows.length ? "" : "empty";
      target.innerHTML = rows.length ? rows.map(s => {
        const tags = [];
        if (Number(s.active_packages) > 0) tags.push('<span class="pill good">' + s.active_packages + (Number(s.active_packages) === 1 ? " pacote ativo" : " pacotes ativos") + "</span>");
        if (s.has_app) tags.push('<span class="pill">no app</span>');
        return '<div class="item"><strong>' + esc(s.name) + " " + tags.join(" ") + "</strong>" +
          '<div class="sub">' + (s.phone ? esc(formatPhone(s.phone)) : "Sem celular") + " · " + esc(lessonsText(s)) + "</div>" +
          '<div class="request-actions">' +
          renameButton(s) +
          '<button class="secondary" type="button" data-walkin-phone="' + esc(s.id) + '">' + (s.phone ? "Editar celular" : "Adicionar celular") + "</button>" +
          removeButton(s) + "</div></div>";
      }).join("") : "Nenhum aluno com pacote ou app ainda.";
    } catch (error) {
      target.className = "empty";
      target.textContent = "Não foi possível carregar os alunos: " + messageOf(error);
    }
  }

  // ---------------------------------------------------------------- painel de avulsos
  async function refreshWalkIns(force) {
    const target = $("walkInList");
    if (!target) return;
    try {
      const rows = (await list(force)).filter(s => s.kind === "avulso")
        .sort((a, b) => String(b.last_lesson_at || "").localeCompare(String(a.last_lesson_at || "")));
      const count = $("walkInCount");
      if (count) count.textContent = rows.length ? String(rows.length) : "";
      target.className = rows.length ? "" : "empty";
      target.innerHTML = rows.length ? rows.map(s => {
        const wa = s.phone ? '<a class="secondary walkin-wa" href="https://wa.me/' + esc(digits(s.phone)) + '" target="_blank" rel="noopener">WhatsApp</a>' : "";
        return '<div class="item"><strong>' + esc(s.name) + "</strong>" +
          '<div class="sub">' + (s.phone ? esc(formatPhone(s.phone)) : "Sem celular") + " · " + esc(lessonsText(s)) + "</div>" +
          '<div class="request-actions">' +
          '<button class="secondary" type="button" data-walkin-package="' + esc(s.id) + '">Criar pacote</button>' + renameButton(s) +
          '<button class="secondary" type="button" data-walkin-phone="' + esc(s.id) + '">' + (s.phone ? "Editar celular" : "Adicionar celular") + "</button>" +
          wa + removeButton(s) + "</div></div>";
      }).join("") : "Nenhum aluno avulso. Quem faz aula particular sem pacote aparece aqui.";
    } catch (error) {
      target.className = "empty";
      target.textContent = "Não foi possível carregar os avulsos: " + messageOf(error);
    }
  }

  async function onListClick(event) {
    const rn = event.target.closest("[data-rename-student]");
    if (rn) { await renameStudent(rn.dataset.renameStudent, byId(rn.dataset.renameStudent)?.name); return; }
    const rm = event.target.closest("[data-remove-student]");
    if (rm) {
      rm.disabled = true;
      try { await removeStudent(rm.dataset.removeStudent); }
      catch (error) { toast(messageOf(error)); }
      finally { rm.disabled = false; }
      return;
    }
    const pkg = event.target.closest("[data-walkin-package]");
    if (pkg) {
      const select = $("packageStudent");
      if (select) {
        await refreshPackageStudents();
        select.value = pkg.dataset.walkinPackage;
        select.dispatchEvent(new Event("change", { bubbles: true }));
        const form = $("packageForm");
        if (form && typeof form.scrollIntoView === "function") form.scrollIntoView({ behavior: "smooth", block: "start" });
        $("unitPrice")?.focus?.();
      }
      return;
    }
    const ph = event.target.closest("[data-walkin-phone]");
    if (ph) {
      const s = byId(ph.dataset.walkinPhone);
      const value = window.prompt("Celular de " + (s?.name || "aluno") + " (DDD + número). Deixe vazio para apagar.", s?.phone ? formatPhone(s.phone) : "");
      if (value === null) return;
      ph.disabled = true;
      try {
        await rpc("set_student_phone", { p_student_id: ph.dataset.walkinPhone, p_phone: value });
        toast(value.trim() ? "Celular salvo." : "Celular apagado.");
        await refreshAll(true);
      } catch (error) { toast(messageOf(error)); }
      finally { ph.disabled = false; }
    }
  }
  $("walkInList")?.addEventListener("click", onListClick);
  $("studentList")?.addEventListener("click", onListClick);

  // ---------------------------------------------------------------- formulário de pacote
  async function refreshPackageStudents() {
    const select = $("packageStudent");
    if (!select) return;
    fillGrouped(select, await list(), ["", "＋ Novo aluno (digite o nome abaixo)"]);
    syncPackageStudent();
  }
  let packageLookup = null;
  function syncPackageStudent() {
    const select = $("packageStudent"), wrap = $("packageNewStudentWrap"), name = $("student");
    if (!select || !wrap || !name) return;
    const isNew = !select.value;
    wrap.hidden = !isNew;
    name.required = isNew;
    packageLookup?.sync();
  }
  $("packageStudent")?.addEventListener("change", syncPackageStudent);

  async function refreshAll(force) {
    await list(force);
    await Promise.all([refreshWalkIns(false), refreshStudentList(false), refreshPackageStudents()]);
  }

  document.addEventListener("kwmt:tab", e => {
    if (e.detail === "school") refreshAll(true).catch(err => toast(messageOf(err)));
  });
  // Atualiza depois de salvar pacote ou aula particular.
  document.addEventListener("kwmt:students-changed", () => refreshAll(true).catch(() => {}));

  packageLookup = attachPhoneLookup({ selectId: "packageStudent", phoneId: "packageStudentPhone", hintId: "packagePhoneHint" });

  window.KWMTStudents = Object.freeze({ rename: renameStudent, list, fillGrouped, attachPhoneLookup, refreshWalkIns, refreshAll, formatPhone, byId });

  client.auth.getSession().then(({ data }) => { if (data.session) refreshAll(true).catch(() => {}); });
})();
