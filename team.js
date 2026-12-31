/* KWMT — preços das aulas (adulto/criança) e quanto cada professor recebe (migration 015).
 * Tipos fixos: aula avulsa, aula de pacote e aula em grupo (preço por aluno),
 * cada um para adulto e criança. Professor: valor fixo (R$) ou % para
 * avulsa, pacote e grupo (valor fixo = por aula de 1h, também na turma; 30 min = metade).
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
    clearTimeout(toast.timer); toast.timer = setTimeout(() => { el.style.display = "none"; }, 3500);
  };
  async function rpc(name, args) {
    const { data, error } = await client.rpc(name, args || {});
    if (error) throw error;
    return data;
  }
  const KINDS = [
    ["avulsa", "Aula avulsa", "por aula de 1h"],
    ["pacote", "Aula de pacote", "por aula de 1h"],
    ["grupo", "Aula em grupo", "por aula de 1h"]
  ];
  const AUD = { adulto: "Adulto", crianca: "Criança" };
  const RATE_NOTE = '<p class="note rate-note">Valor em R$ é por aula de 1 hora: aula de 30 min paga a metade (ex.: R$ 70 → R$ 35). Em % acompanha o preço da aula.</p>';

  // ---------------------------------------------------------------- preços
  // Cada tipo (avulsa/pacote/grupo × adulto/criança) pode ter mais de uma
  // duração, cada uma com o seu preço (ex.: avulsa adulto 60 min R$200 e 30 min R$100).
  const priceRow = (kind, audience, r, defDuration) =>
    '<div class="price-row" data-price-row="' + kind + "|" + audience + '" data-id="' + esc(r?.lesson_type_id || "") + '">' +
    "<span>" + AUD[audience] + "</span>" +
    '<label>R$<input type="number" min="0" step="0.01" inputmode="decimal" data-price value="' + (r && r.active ? Number(r.price) : "") + '" placeholder="—" aria-label="Preço ' + AUD[audience] + '"></label>' +
    '<label><input type="number" min="15" max="600" step="5" inputmode="numeric" data-duration value="' + Number(r?.duration_minutes || defDuration || 30) + '" aria-label="Duração em minutos"> min</label>' +
    '<button type="button" class="price-del" data-price-del title="Excluir este preço" aria-label="Excluir preço ' + AUD[audience] + (r ? " de " + Number(r.duration_minutes) + " min" : "") + '">✕</button>' +
    (kind === "grupo" ? '<small class="group-hint" data-group-hint>' + groupHint(r && r.active ? r.price : "") + "</small>" : "") + "</div>";
  // Aula em grupo: o preço é POR PESSOA. Mostra o total da turma para não haver dúvida.
  function groupHint(price) {
    const v = Number(String(price).replace(",", "."));
    if (!v) return "por pessoa · ex.: R$150 → turma de 2 = R$300";
    return "por pessoa → turma de 2 = " + money(v * 2) + " · de 4 = " + money(v * 4);
  }
  async function renderPrices() {
    const target = $("priceSettings");
    if (!target) return;
    try {
      const rows = await rpc("get_lesson_prices");
      target.className = "";
      target.innerHTML = KINDS.map(([kind, label]) =>
        '<div class="fee-group"><h3>' + label + (kind === "grupo" ? " <small>(preço por pessoa, turma de 2 a 10 — ex.: R$150 × 4 pessoas = R$600)</small>" : kind === "pacote" ? " <small>(preço por aula, sugerido no pacote)</small>" : "") + "</h3>" +
        Object.keys(AUD).map(audience => {
          const list = rows.filter(r => r.kind === kind && r.audience === audience && r.active)
            .sort((a, b) => Number(a.duration_minutes) - Number(b.duration_minutes));
          return list.map(r => priceRow(kind, audience, r)).join("") +
            '<button class="link-button add-duration" type="button" data-add-duration="' + kind + "|" + audience + '">+ Outra duração · ' + AUD[audience] + "</button>";
        }).join("") + "</div>").join("") +
        '<p class="note">Ex.: aula de 60 min por R$200 e outra de 30 min por R$100. Para tirar um preço, toque no ✕ ao lado dele.</p>';
    } catch (error) {
      target.className = "empty";
      target.textContent = "Não foi possível carregar os preços: " + (error?.message || "");
    }
  }
  $("priceSettings")?.addEventListener("input", event => {
    const row = event.target.closest('[data-price-row^="grupo|"]');
    const hint = row?.querySelector("[data-group-hint]");
    if (hint && event.target.matches("[data-price]")) hint.textContent = groupHint(event.target.value);
  });
  $("priceSettings")?.addEventListener("click", async event => {
    const del = event.target.closest("[data-price-del]");
    if (del) {
      const row = del.closest("[data-price-row]");
      const [kind, audience] = row.dataset.priceRow.split("|");
      const minutes = Number(row.querySelector("[data-duration]").value || 60);
      if (!row.dataset.id) { row.remove(); return; }  // linha nova, ainda não salva
      const label = (KINDS.find(k => k[0] === kind) || [, "Aula"])[1] + " · " + AUD[audience] + " · " + minutes + " min";
      if (!window.confirm("Excluir o preço de " + label + "?\nEle some das opções de aula e do agendamento online. As aulas já feitas continuam no histórico.")) return;
      del.disabled = true;
      try {
        await rpc("set_lesson_prices", { p: [{ kind, audience, lesson_type_id: row.dataset.id, price: "", duration_minutes: minutes }] });
        toast("Preço excluído.");
        await renderPrices();
        document.dispatchEvent(new CustomEvent("kwmt:lesson-types-changed"));
      } catch (error) { toast(error?.message || "Não foi possível excluir o preço."); del.disabled = false; }
      return;
    }
    const add = event.target.closest("[data-add-duration]");
    if (!add) return;
    const [kind, audience] = add.dataset.addDuration.split("|");
    const hasRows = !!add.parentElement.querySelector('[data-price-row="' + kind + "|" + audience + '"]');
    add.insertAdjacentHTML("beforebegin", priceRow(kind, audience, null, hasRows ? 30 : 60));
    add.previousElementSibling.querySelector("[data-price]").focus();
  });
  $("priceForm")?.addEventListener("submit", async event => {
    event.preventDefault();
    const button = $("priceForm").querySelector('button[type="submit"]');
    button.disabled = true;
    try {
      const rowsEls = [...$("priceSettings").querySelectorAll("[data-price-row]")];
      const payload = rowsEls.map(row => {
        const [kind, audience] = row.dataset.priceRow.split("|");
        const price = row.querySelector("[data-price]").value;
        return { kind, audience, lesson_type_id: row.dataset.id || null,
          price: price === "" ? "" : Number(String(price).replace(",", ".")),
          duration_minutes: Number(row.querySelector("[data-duration]").value || 60) };
      });
      const seen = new Set();
      for (const p of payload) {
        if (p.price === "" && !p.lesson_type_id) continue;
        const key = p.kind + "|" + p.audience + "|" + p.duration_minutes;
        if (seen.has(key)) throw new Error("Há duas linhas de " + p.duration_minutes + " min no mesmo tipo de aula. Use durações diferentes.");
        seen.add(key);
      }
      await rpc("set_lesson_prices", { p: payload });
      toast("Preços salvos.");
      await renderPrices();
      document.dispatchEvent(new CustomEvent("kwmt:lesson-types-changed"));
    } catch (error) { toast(error?.message || "Não foi possível salvar os preços."); }
    finally { button.disabled = false; }
  });

  // ---------------------------------------------------------------- quanto o professor recebe
  const rateRow = (prefix, kind, label, unit, rate) => {
    const type = rate?.payout_type || "fixed_amount";
    return '<div class="rate-row"><span>' + label + " <small>" + unit + "</small></span>" +
      '<select data-rate-type="' + prefix + "|" + kind + '" aria-label="R$ ou %"><option value="fixed_amount"' + (type === "fixed_amount" ? " selected" : "") + '>R$</option><option value="percentage"' + (type === "percentage" ? " selected" : "") + ">%</option></select>" +
      '<input type="number" min="0" step="0.01" inputmode="decimal" data-rate-value="' + prefix + "|" + kind + '" value="' + (rate ? Number(rate.payout_value) : "") + '" placeholder="valor"></div>';
  };
  const ratesEditor = (prefix, rates) => KINDS.map(([k, l, u]) => rateRow(prefix, k, l, u, rates?.[k])).join("");
  const readRates = (root, prefix) => KINDS.map(([kind]) => ({
    kind,
    payout_type: root.querySelector('[data-rate-type="' + prefix + "|" + kind + '"]')?.value || "fixed_amount",
    payout_value: (root.querySelector('[data-rate-value="' + prefix + "|" + kind + '"]')?.value ?? "").trim()
  }));
  const rateText = r => !r ? "—" : r.payout_type === "percentage" ? Number(r.payout_value) + "%" : money(r.payout_value);

  async function renderTeam() {
    const target = $("team");
    if (!target) return;
    try {
      const teachers = (await rpc("get_teacher_rates")).filter(t => t.active !== false);
      target.innerHTML = teachers.length ? teachers.map(t =>
        '<div class="item teacher-card" data-teacher="' + esc(t.teacher_id) + '"><strong>' + esc(t.name) +
        (t.has_app ? ' <span class="pill good">no app</span>' : t.invite_pending ? ' <span class="pill warn">convite enviado</span>' : "") + "</strong>" +
        '<div class="sub">Avulsa ' + rateText(t.rates.avulsa) + " · Pacote " + rateText(t.rates.pacote) + " · Grupo " + rateText(t.rates.grupo) + " por aula de 1h (30 min = metade)</div>" +
        '<details><summary>Editar quanto recebe</summary><div class="rate-grid">' + ratesEditor(t.teacher_id, t.rates) + "</div>" + RATE_NOTE +
        '<button class="primary" type="button" data-save-rates="' + esc(t.teacher_id) + '">Salvar valores</button></details>' +
        (t.has_app ? "" :
          '<details class="teacher-invite"><summary>' + (t.invite_pending ? "Mandar novo convite" : "Convidar para o app") + '</summary>' +
          '<p class="note">O professor recebe um link pelo WhatsApp, cria a senha com este e-mail e passa a ver as aulas dele, os alunos e quanto vai receber.</p>' +
          '<label class="invite-email">E-mail do professor<input type="email" autocomplete="off" placeholder="professor@email.com" data-invite-email="' + esc(t.teacher_id) + '"></label>' +
          '<button class="primary" type="button" data-invite-teacher="' + esc(t.teacher_id) + '" data-name="' + esc(t.name) + '">Gerar convite</button>' +
          '<div class="invite-result" data-invite-result="' + esc(t.teacher_id) + '" hidden></div></details>') +
        '<button class="link-button teacher-del" type="button" data-remove-teacher="' + esc(t.teacher_id) + '" data-name="' + esc(t.name) + '">Excluir professor</button>' +
        '</div>'
      ).join("") : '<div class="empty">Nenhum professor cadastrado.</div>';
    } catch (error) {
      target.innerHTML = '<div class="empty">Não foi possível carregar a equipe: ' + esc(error?.message || "") + "</div>";
    }
  }
  // ---------------------------------------------------------------- convite do professor
  const formatCode = v => String(v || "").toUpperCase().replace(/[^0-9A-F]/g, "").replace(/(.{4})(?=.)/g, "$1-");
  const inviteError = error => {
    const msg = String(error?.message || "");
    if (/valid teacher email/i.test(msg)) return "Informe um e-mail válido do professor.";
    if (/already has a linked app account/i.test(msg)) return "Este professor já usa o app.";
    if (/Active teacher not found/i.test(msg)) return "Professor não encontrado ou inativo.";
    return msg || "Não foi possível gerar o convite.";
  };
  async function copyText(text, done) {
    try { await navigator.clipboard.writeText(text); toast(done); }
    catch (_) { window.prompt("Copie o texto abaixo:", text); }
  }
  async function inviteTeacher(button) {
    const id = button.dataset.inviteTeacher;
    const email = ($("team").querySelector('[data-invite-email="' + id + '"]')?.value || "").trim().toLowerCase();
    if (!email || !email.includes("@")) { toast("Informe o e-mail do professor."); return; }
    button.disabled = true;
    try {
      const code = await rpc("create_teacher_access_invite", { target_teacher: id, teacher_email: email });
      const link = new URL("login.html?convite=" + encodeURIComponent(code) + "&papel=professor", window.location.href).href;
      const first = String(button.dataset.name || "").trim().split(" ")[0];
      const message = "Oi" + (first ? ", " + first : "") + "! 🤙 Seu convite de professor no app da escola de surf (suas aulas, alunos e quanto vai receber):\n👉 " + link +
        "\n\n1️⃣ Toque no link\n2️⃣ Use este e-mail: " + email + "\n3️⃣ Crie uma senha e pronto: já entra, sem precisar abrir e-mail.\n\nVale por 7 dias. Depois é só entrar com o mesmo e-mail e senha em qualquer aparelho." +
        "\nCódigo, se pedir: " + formatCode(code);
      const box = $("team").querySelector('[data-invite-result="' + id + '"]');
      box.innerHTML = '<p class="eyebrow">CONVITE PRONTO</p><p class="note">Vale por 7 dias e serve uma vez só.</p>' +
        '<a class="primary invite-whatsapp" target="_blank" rel="noopener" href="https://wa.me/?text=' + encodeURIComponent(message) + '">Enviar pelo WhatsApp</a>' +
        '<div class="invite-actions"><button class="secondary" type="button" data-copy-invite>Copiar convite</button></div>' +
        '<label class="invite-code-label">Código<input readonly value="' + esc(formatCode(code)) + '"></label>';
      box.querySelector("[data-copy-invite]").dataset.message = message;
      box.hidden = false;
      toast("Convite gerado. Mande pelo WhatsApp.");
    } catch (error) { toast(inviteError(error)); }
    finally { button.disabled = false; }
  }

  $("team")?.addEventListener("click", async event => {
    const copy = event.target.closest("[data-copy-invite]");
    if (copy) { copyText(copy.dataset.message, "Convite copiado. Cole na conversa com o professor."); return; }
    const invite = event.target.closest("[data-invite-teacher]");
    if (invite) { inviteTeacher(invite); return; }
    const remove = event.target.closest("[data-remove-teacher]");
    if (remove) {
      const name = remove.dataset.name || "este professor";
      if (!window.confirm("Excluir " + name + " da equipe?\nEle sai da lista de professores e perde o acesso ao app. Aulas e pagamentos antigos continuam guardados no histórico.")) return;
      remove.disabled = true;
      try {
        const r = await rpc("remove_school_teacher", { p_teacher_id: remove.dataset.removeTeacher });
        toast((r?.name || name) + " foi excluído da equipe.");
        await renderTeam();
        document.dispatchEvent(new CustomEvent("kwmt:lesson-types-changed"));
      } catch (error) { toast(error?.message || "Não foi possível excluir o professor."); remove.disabled = false; }
      return;
    }
    const button = event.target.closest("[data-save-rates]");
    if (!button) return;
    button.disabled = true;
    try {
      const id = button.dataset.saveRates;
      await rpc("set_teacher_rates", { p_teacher_id: id, p: readRates($("team"), id) });
      toast("Valores do professor salvos.");
      await renderTeam();
    } catch (error) { toast(error?.message || "Não foi possível salvar."); button.disabled = false; }
  });

  // Formulário de novo professor: as 3 linhas de valor.
  if ($("newTeacherRates")) $("newTeacherRates").innerHTML = ratesEditor("novo", null);
  const readNewRates = () => readRates($("newTeacherRates") || document, "novo");
  async function saveNewTeacherRates(teacherId) {
    const rates = readNewRates();
    if (rates.some(r => r.payout_value !== "")) await rpc("set_teacher_rates", { p_teacher_id: teacherId, p: rates });
    $("newTeacherRates").innerHTML = ratesEditor("novo", null);
    await renderTeam();
  }

  document.addEventListener("kwmt:tab", e => { if (e.detail === "settings") { renderPrices(); renderTeam(); } });
  client.auth.getSession().then(({ data }) => { if (data.session) { renderPrices(); renderTeam(); } });

  window.KWMTTeam = Object.freeze({ renderPrices, renderTeam, readNewRates, saveNewTeacherRates, AUD, ratesEditor, readRates, RATE_NOTE });
})();
