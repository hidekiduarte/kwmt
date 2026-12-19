/* KWMT — preços das aulas (adulto/criança) e quanto cada professor recebe (migration 015).
 * Tipos fixos: aula avulsa, aula de pacote e aula em grupo (preço por aluno),
 * cada um para adulto e criança. Professor: valor fixo (R$) ou % para
 * avulsa, pacote e grupo (grupo = por aluno).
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
    ["avulsa", "Aula avulsa", "por aula"],
    ["pacote", "Aula de pacote", "por aula"],
    ["grupo", "Aula em grupo", "por aluno"]
  ];
  const AUD = { adulto: "Adulto", crianca: "Criança" };

  // ---------------------------------------------------------------- preços
  async function renderPrices() {
    const target = $("priceSettings");
    if (!target) return;
    try {
      const rows = await rpc("get_lesson_prices");
      target.className = "";
      target.innerHTML = KINDS.map(([kind, label]) =>
        '<div class="fee-group"><h3>' + label + (kind === "grupo" ? " <small>(preço por aluno, turma de 2 a 3)</small>" : kind === "pacote" ? " <small>(preço por aula, sugerido no pacote)</small>" : "") + "</h3>" +
        rows.filter(r => r.kind === kind).map(r =>
          '<div class="price-row"><span>' + AUD[r.audience] + "</span>" +
          '<label>R$<input type="number" min="0" step="0.01" inputmode="decimal" data-price="' + kind + "|" + r.audience + '" value="' + (r.active ? Number(r.price) : "") + '" placeholder="—"></label>' +
          '<label><input type="number" min="15" max="600" step="5" data-duration="' + kind + "|" + r.audience + '" value="' + Number(r.duration_minutes || 60) + '"> min</label></div>'
        ).join("") + "</div>").join("");
    } catch (error) {
      target.className = "empty";
      target.textContent = "Não foi possível carregar os preços: " + (error?.message || "");
    }
  }
  $("priceForm")?.addEventListener("submit", async event => {
    event.preventDefault();
    const button = $("priceForm").querySelector('button[type="submit"]');
    button.disabled = true;
    try {
      const payload = [...$("priceSettings").querySelectorAll("[data-price]")].map(input => {
        const [kind, audience] = input.dataset.price.split("|");
        const duration = $("priceSettings").querySelector('[data-duration="' + input.dataset.price + '"]');
        return { kind, audience, price: input.value === "" ? "" : Number(String(input.value).replace(",", ".")), duration_minutes: Number(duration?.value || 60) };
      });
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
      const teachers = await rpc("get_teacher_rates");
      target.innerHTML = teachers.length ? teachers.map(t =>
        '<div class="item teacher-card" data-teacher="' + esc(t.teacher_id) + '"><strong>' + esc(t.name) +
        (t.has_app ? ' <span class="pill good">no app</span>' : t.invite_pending ? ' <span class="pill warn">convite enviado</span>' : "") + "</strong>" +
        '<div class="sub">Avulsa ' + rateText(t.rates.avulsa) + " · Pacote " + rateText(t.rates.pacote) + " · Grupo " + rateText(t.rates.grupo) + " por aluno</div>" +
        '<details><summary>Editar quanto recebe</summary><div class="rate-grid">' + ratesEditor(t.teacher_id, t.rates) + "</div>" +
        '<button class="primary" type="button" data-save-rates="' + esc(t.teacher_id) + '">Salvar valores</button></details>' +
        (t.has_app ? "" :
          '<details class="teacher-invite"><summary>' + (t.invite_pending ? "Mandar novo convite" : "Convidar para o app") + '</summary>' +
          '<p class="note">O professor recebe um link pelo WhatsApp, cria a senha com este e-mail e passa a ver as aulas dele, os alunos e quanto vai receber.</p>' +
          '<label class="invite-email">E-mail do professor<input type="email" autocomplete="off" placeholder="professor@email.com" data-invite-email="' + esc(t.teacher_id) + '"></label>' +
          '<button class="primary" type="button" data-invite-teacher="' + esc(t.teacher_id) + '" data-name="' + esc(t.name) + '">Gerar convite</button>' +
          '<div class="invite-result" data-invite-result="' + esc(t.teacher_id) + '" hidden></div></details>') +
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
      const message = "Oi" + (first ? ", " + first : "") + "! Este é o seu convite de professor no app da escola de surf: " + link +
        "\nToque no link, use este e-mail (" + email + ") e crie uma senha. Lá você vê suas aulas, os alunos e quanto vai receber. Código, se pedir: " + formatCode(code);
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

  window.KWMTTeam = Object.freeze({ renderPrices, renderTeam, readNewRates, saveNewTeacherRates, AUD });
})();
