(() => {
  const $ = (id) => document.getElementById(id);
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  const validConfig = cfg.url && cfg.publishableKey && cfg.url.startsWith("https://");
  // Links de e-mail (confirmar conta, trocar senha) voltam para o mesmo endereço em que a pessoa está.
  const AUTH_REDIRECT_URL = new URL("login.html", (document.currentScript && document.currentScript.src) || location.href).href.split("?")[0];
  let client = null;
  let role = "owner";
  // Quem já tem conta é a maioria: abre em "Já tenho conta". Convites e o cadastro
  // de escola nova trocam para "Primeiro acesso".
  let flow = "login";
  let ownerInvite = "";
  let recoveryMode = false;
  // Convite aberto pelo link: tela simples (de quem é o convite + e-mail + senha) e entrada sem e-mail de confirmação.
  let inviteMode = false, inviteCode = "", inviteKind = "", invitePreview = null;

  const status = (message, error = false) => {
    const el = $("authStatus");
    el.textContent = message;
    el.classList.toggle("error", error);
    el.hidden = false;
  };
  const friendlyError = (error) => {
    const msg = String(error?.message || "");
    if (/after \d+ seconds|rate limit|too many requests/i.test(msg)) {
      const seconds = msg.match(/(\d+) seconds/i)?.[1];
      return "O Supabase está limitando novas tentativas por segurança" +
        (seconds ? ". Aguarde " + seconds + " segundos" : "") +
        " e tente novamente uma única vez. Não precisa preencher tudo de novo.";
    }
    if (/already registered|user already exists/i.test(msg)) {
      return "Este e-mail já tem uma conta. Escolha “Já tenho conta” e entre com sua senha.";
    }
    if (/email not confirmed/i.test(msg)) {
      return "Seu e-mail ainda não foi confirmado. Toque em “Reenviar link de confirmação” logo abaixo e abra a mensagem mais recente (veja também Spam e Promoções). Depois volte aqui e entre.";
    }
    if (/invalid login credentials/i.test(msg)) {
      return "E-mail ou senha não conferem. Se você esqueceu a senha, toque em “Esqueci minha senha”. Se ainda não tem conta, escolha “Primeiro acesso”.";
    }
    if (/failed to fetch|load failed|networkerror|network request failed/i.test(msg) || error instanceof TypeError) {
      return "O navegador não conseguiu alcançar o Supabase. Verifique a conexão e se o domínio atual está autorizado nas configurações de URL do Supabase. Nenhuma conta foi confirmada por esta mensagem.";
    }
    return msg || "Não foi possível concluir. Confira os dados e tente novamente.";
  };

  // Código do convite: aceita com ou sem traços/espaços (A3F0-9C77-B21E ou a3f09c77b21e).
  const normalizeCode = (value) => String(value || "").toUpperCase().replace(/[^0-9A-F]/g, "");
  const formatCode = (value) => normalizeCode(value).replace(/(.{4})(?=.)/g, "$1-");
  const claimMessage = (error) => {
    const msg = String(error?.message || "");
    if (/invalid, expired or already used/i.test(msg)) return "Este convite não vale mais (já foi usado ou passou de 7 dias). Peça um convite novo à escola.";
    if (/same email address/i.test(msg)) return "Use o mesmo e-mail que a escola colocou no convite.";
    if (/invitation code is required/i.test(msg)) return "Informe o código do convite.";
    return null;
  };

  // Liga a conta de aluno ao cadastro da escola usando o código (do campo, deste aparelho ou salvo na conta).
  async function linkStudentAccount(user, typedCode) {
    const { data: account, error: accountError } = await client.from("student_accounts").select("student_id")
      .eq("user_id", user.id).eq("active", true).maybeSingle();
    if (accountError) throw accountError;
    if (account) return true;
    let pendingCode = "";
    try { pendingCode = JSON.parse(localStorage.getItem("kwmt_pending_student_invite") || "{}").code || ""; } catch (_) { /* ignora */ }
    const code = normalizeCode(typedCode) || normalizeCode(pendingCode) || normalizeCode(user.user_metadata?.kwmt_invite_code);
    if (!code) throw new Error("Esta conta ainda não está ligada a um aluno da escola. Abra o link de convite que a escola mandou ou digite o código.");
    const { error: claimError } = await client.rpc("claim_student_access", { invite_code: code });
    if (claimError) {
      const friendly = claimMessage(claimError);
      throw friendly ? new Error(friendly) : claimError;
    }
    localStorage.removeItem("kwmt_pending_student_invite");
    return true;
  }

  // Liga a conta de professor ao cadastro da escola usando o código do convite.
  async function linkTeacherAccount(user, typedCode) {
    const { data: rows, error: teacherError } = await client.from("teachers").select("id")
      .eq("user_id", user.id).eq("active", true).limit(1);
    if (teacherError) throw teacherError;
    if (rows?.length) return true;
    let pendingCode = "";
    try { pendingCode = JSON.parse(localStorage.getItem("kwmt_pending_teacher_invite") || "{}").code || ""; } catch (_) { /* ignora */ }
    const code = normalizeCode(typedCode) || normalizeCode(pendingCode) || normalizeCode(user.user_metadata?.kwmt_invite_code);
    if (!code) throw new Error("Esta conta ainda não está ligada a uma escola como professor. Abra o link de convite que a escola mandou ou digite o código.");
    const { error: claimError } = await client.rpc("claim_teacher_access", { invite_code: code });
    if (claimError) {
      const friendly = claimMessage(claimError);
      throw friendly ? new Error(friendly) : claimError;
    }
    localStorage.removeItem("kwmt_pending_teacher_invite");
    return true;
  }

  // Sócio / outro proprietário: entra na MESMA escola com a própria conta.
  async function claimOwnerInvite(user, typedCode) {
    let pendingCode = "";
    try { pendingCode = JSON.parse(localStorage.getItem("kwmt_pending_owner_invite") || "{}").code || ""; } catch (_) { /* ignora */ }
    const metaCode = user.user_metadata?.kwmt_role === "owner_invite" ? user.user_metadata?.kwmt_invite_code : "";
    const code = normalizeCode(typedCode) || normalizeCode(pendingCode) || normalizeCode(metaCode);
    if (!code) return false;
    const { error } = await client.rpc("claim_owner_access", { invite_code: code });
    if (error) {
      // Convite já usado por esta mesma conta: segue normalmente se ela já é proprietária.
      if (/já usado|expirado/i.test(error.message || "") && await ownerSchoolOf(user.id)) {
        localStorage.removeItem("kwmt_pending_owner_invite");
        return true;
      }
      throw error;
    }
    localStorage.removeItem("kwmt_pending_owner_invite");
    // Um cadastro de escola nova deixado neste aparelho não deve criar outra escola.
    localStorage.removeItem("kwmt_pending_school");
    return true;
  }

  async function ownerSchoolOf(userId) {
    const { data, error } = await client.from("school_members").select("school_id")
      .eq("user_id", userId).eq("role", "owner").eq("active", true).limit(1);
    if (error) throw error;
    return data?.[0]?.school_id || null;
  }

  // Depois de entrar, abre a área certa pela conta (não pelo botão escolhido):
  // assim o mesmo e-mail e senha funcionam em qualquer aparelho.
  async function routeSignedIn(user) {
    if (await ownerSchoolOf(user.id)) return "./index.html";
    const { data: teacherRows, error: teacherError } = await client.from("teachers").select("id")
      .eq("user_id", user.id).eq("active", true).limit(1);
    if (teacherError) throw teacherError;
    if (teacherRows?.length) return "./teacher.html";
    const { data: account, error: accountError } = await client.from("student_accounts").select("student_id")
      .eq("user_id", user.id).eq("active", true).maybeSingle();
    if (accountError) throw accountError;
    if (account) return "./student.html";
    return null;
  }

  function render() {
    const socio = role === "owner" && !!ownerInvite;
    document.querySelectorAll("[data-role]").forEach((el) => {
      const selected = el.dataset.role === role;
      el.classList.toggle("selected", selected);
      el.setAttribute("aria-pressed", String(selected));
    });
    document.querySelectorAll("[data-flow]").forEach((el) => {
      const selected = el.dataset.flow === flow;
      el.classList.toggle("selected", selected);
      el.setAttribute("aria-pressed", String(selected));
    });
    $("ownerFields").hidden = role !== "owner" || flow !== "signup";
    $("schoolNameField").hidden = socio;
    $("studentFields").hidden = role === "owner" && !socio;
    $("inviteCode").required = flow === "signup" && (role !== "owner" || socio);
    $("inviteCode").placeholder = flow === "signup" ? "Código enviado pela escola" : "Só se for o primeiro acesso (opcional)";
    $("forgotPassword").hidden = flow !== "login" || recoveryMode;
    $("authForm").hidden = recoveryMode;
    $("recoveryForm").hidden = !recoveryMode;
    $("authTitle").textContent = socio
      ? flow === "signup" ? "Entre como sócio(a) da escola." : "Entre na escola como sócio(a)."
      : flow === "signup"
      ? role === "owner" ? "Vamos criar seu acesso." : role === "teacher" ? "Ative seu acesso de professor." : "Crie seu acesso de aluno."
      : role === "owner" ? "Bem-vindo de volta." : role === "teacher" ? "Acesse sua agenda." : "Entre na sua área de aluno.";
    $("authDescription").textContent = socio
      ? flow === "signup"
        ? "Crie sua senha com o mesmo e-mail do convite. Você vai ver a mesma escola, com sua própria conta."
        : "Já tem conta KWMT com o e-mail do convite? Entre com ela e a escola aparece no seu painel."
      : flow === "signup"
      ? role === "owner" ? "Cadastre sua conta de proprietário em poucos passos." : "Informe o mesmo e-mail que a escola usou no convite e crie uma senha."
      : "Entre com o e-mail e a senha da sua conta.";
    $("authSubmit").textContent = flow === "signup" ? "Criar minha conta" : "Entrar";
    $("password").autocomplete = flow === "signup" ? "new-password" : "current-password";
    $("password").placeholder = flow === "signup" ? "Crie uma senha com 8 caracteres ou mais" : "Sua senha";
    $("loginOnlyNote").hidden = flow !== "login";
    $("signupOnlyNote").hidden = flow !== "signup" || role !== "owner" || socio;
    $("inviteCodeNote").hidden = flow !== "signup" || (role === "owner" && !socio);
    renderInvite();
  }

  // ------------------------------------------------------------------ convite pelo link (046)
  const KIND_LABEL = { teacher: "PROFESSOR", student: "ALUNO", owner: "SÓCIO(A)" };
  const KIND_AREA = { teacher: "sua área de professor", student: "sua área de aluno", owner: "a escola" };
  function renderInvite() {
    document.body.classList.toggle("invite-mode", inviteMode && !recoveryMode);
    const card = $("inviteCard");
    if (!card) return;
    card.hidden = !inviteMode || recoveryMode;
    if (!inviteMode) return;
    const p = invitePreview;
    const esc = (v) => String(v ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
    if (p && p.ok === false) {
      card.innerHTML = '<p class="eyebrow">CONVITE</p><h2>Este convite não vale mais</h2><p>' + esc(p.message) + "</p>" +
        '<p class="note">Peça para a escola gerar um convite novo. Se você já criou sua conta antes, toque em “Entrar com minha conta”.</p>' +
        '<button type="button" class="login-signout" data-invite-exit>Entrar com minha conta</button>';
      $("authForm").hidden = true;
      return;
    }
    $("authForm").hidden = recoveryMode;
    const first = p?.person ? String(p.person).split(" ")[0] : "";
    card.innerHTML = '<p class="eyebrow">CONVITE DE ' + (KIND_LABEL[inviteKind] || "ACESSO") + "</p>" +
      "<h2>" + esc(p?.school || "Sua escola de surf") + "</h2>" +
      "<p>" + (first ? "Olá, " + esc(first) + "! " : "Olá! ") + "Crie sua senha e entre direto em " + (KIND_AREA[inviteKind] || "sua área") + ". Não precisa abrir e-mail.</p>" +
      (p?.email_hint ? '<p class="invite-email">Use o e-mail do convite: <b>' + esc(p.email_hint) + "</b></p>" : "") +
      '<p class="note">Já tem conta com esse e-mail? Digite a senha dela.</p>';
    $("authTitle").textContent = "Você foi convidado.";
    $("authDescription").textContent = "";
    $("authSubmit").textContent = "Entrar na escola";
    $("password").placeholder = "Crie uma senha (8 ou mais letras e números)";
    $("password").autocomplete = "new-password";
    $("forgotPassword").hidden = false;
    $("loginOnlyNote").hidden = true;
  }
  async function loadInvitePreview() {
    if (!client || !inviteCode) return;
    try {
      const { data, error } = await client.rpc("invite_preview", { p_code: inviteCode });
      if (error) throw error;
      invitePreview = data || null;
      if (data?.kind) inviteKind = data.kind;
    } catch (_) { invitePreview = null; }   // servidor antigo: segue sem a prévia
    render();
  }
  // Cria (ou confirma) a conta pelo servidor; devolve null se a função ainda não existe neste servidor.
  async function inviteSignup(email, password) {
    let res;
    try {
      res = await fetch(cfg.url.replace(/\/$/, "") + "/functions/v1/invite-signup", {
        method: "POST",
        headers: { "Content-Type": "application/json", apikey: cfg.publishableKey },
        body: JSON.stringify({ code: inviteCode, email, password, name: invitePreview?.person || "" })
      });
    } catch (_) { return null; }
    if (res.status === 404) return null;
    let body = {};
    try { body = await res.json(); } catch (_) { body = {}; }
    if (!res.ok) throw new Error(body.error || "Não foi possível criar a conta agora. Tente de novo em instantes.");
    return body;
  }
  async function enterByInvite(email, password) {
    if (password.length < 8) throw new Error("Use uma senha com pelo menos 8 caracteres.");
    const r = await inviteSignup(email, password);
    if (!r) return false;   // sem a função no servidor: usa o caminho antigo (com e-mail de confirmação)
    if (r.kind) inviteKind = r.kind;
    status(r.status === "exists" ? "Entrando com a sua conta…" : "Conta pronta! Entrando…");
    const { data, error } = await client.auth.signInWithPassword({ email, password });
    if (error) {
      if (/invalid login credentials/i.test(error.message || "")) {
        throw new Error("Este e-mail já tem uma conta. Digite a senha dessa conta — ou toque em “Esqueci minha senha” para criar outra.");
      }
      throw error;
    }
    const user = data.user;
    if (inviteKind === "owner") {
      await claimOwnerInvite(user, inviteCode);
      status("Pronto! Abrindo a escola…");
      window.location.replace("./index.html");
    } else if (inviteKind === "teacher") {
      await linkTeacherAccount(user, inviteCode);
      status("Pronto! Abrindo sua área de professor…");
      window.location.replace("./teacher.html");
    } else {
      await linkStudentAccount(user, inviteCode);
      status("Pronto! Abrindo sua área de aluno…");
      window.location.replace("./student.html");
    }
    return true;
  }

  document.querySelectorAll("[data-role]").forEach((el) =>
    el.addEventListener("click", () => { role = el.dataset.role; render(); })
  );
  const linkParams = new URLSearchParams(window.location.search);
  const inviteFromLink = normalizeCode(linkParams.get("convite"));
  const papel = linkParams.get("papel");
  if (inviteFromLink) {
    inviteMode = true; inviteCode = inviteFromLink;
    inviteKind = papel === "socio" ? "owner" : papel === "professor" ? "teacher" : "student";
  }
  if (inviteFromLink && papel === "socio") {
    role = "owner"; flow = "signup"; ownerInvite = inviteFromLink;
    $("inviteCode").value = formatCode(inviteFromLink);
    localStorage.setItem("kwmt_pending_owner_invite", JSON.stringify({ code: inviteFromLink }));
    history.replaceState(null, "", window.location.pathname);
    setTimeout(loadInvitePreview, 0);
  } else if (inviteFromLink) {
    role = papel === "professor" ? "teacher" : "student"; flow = "signup";
    $("inviteCode").value = formatCode(inviteFromLink);
    localStorage.setItem(role === "teacher" ? "kwmt_pending_teacher_invite" : "kwmt_pending_student_invite", JSON.stringify({ code: inviteFromLink }));
    history.replaceState(null, "", window.location.pathname);
    setTimeout(loadInvitePreview, 0);
  } else {
    try { ownerInvite = normalizeCode(JSON.parse(localStorage.getItem("kwmt_pending_owner_invite") || "{}").code); } catch (_) { ownerInvite = ""; }
    if (ownerInvite) $("inviteCode").value = formatCode(ownerInvite);
  }
  // Veio do painel porque a conta não está ligada a nenhuma escola: explica o que fazer
  if (linkParams.get("sem_escola") === "1") {
    let who = "";
    try { who = (sessionStorage.getItem("kwmt_sem_escola") || "").slice(0, 120); sessionStorage.removeItem("kwmt_sem_escola"); } catch (_) { who = ""; }
    history.replaceState(null, "", window.location.pathname);
    setTimeout(() => status("A conta " + (who ? who + " " : "") + "ainda não está ligada a nenhuma escola. " +
      "Recebeu um convite? Toque em “Aluno” ou “Professor”, entre e digite o código. " +
      "É dono e quer cadastrar sua escola? Toque em “Criar conta”.", true), 0);
  }
  document.querySelectorAll("[data-flow]").forEach((el) =>
    el.addEventListener("click", () => { flow = el.dataset.flow; render(); })
  );
  document.addEventListener("click", (event) => {
    if (event.target.closest("[data-invite-exit]")) {
      inviteMode = false; flow = "login"; $("authForm").hidden = false; render();
      $("authStatus").hidden = true;
    }
    const eye = event.target.closest("[data-toggle-password]");
    if (eye) {
      const input = $(eye.dataset.togglePassword);
      const show = input.type === "password";
      input.type = show ? "text" : "password";
      eye.textContent = show ? "Esconder" : "Mostrar";
      eye.setAttribute("aria-pressed", String(show));
    }
  });

  if (!validConfig) {
    status("A conexão do Supabase ainda não está configurada. Avise o suporte da KWMT.", true);
  } else if (!window.supabase?.createClient) {
    status("Não foi possível carregar a conexão. Verifique a internet e recarregue a página.", true);
  } else {
    client = window.supabase.createClient(cfg.url, cfg.publishableKey, {
      auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
    });
    client.auth.getSession().then(({ data, error }) => {
      if (error) status(friendlyError(error), true);
      else if (data.session && !recoveryMode) {
        const user = data.session.user;
        if (user.user_metadata?.kwmt_role === "owner_invite" || ownerInvite) {
          status("E-mail confirmado! Abrindo a escola…");
          claimOwnerInvite(user, ownerInvite)
            .then(() => window.location.replace("./index.html"))
            .catch((err) => status(friendlyError(err), true));
        } else if (user.user_metadata?.kwmt_role === "teacher") {
          status("E-mail confirmado! Abrindo sua área de professor…");
          linkTeacherAccount(user, "")
            .then(() => window.location.replace("./teacher.html"))
            .catch((err) => status(friendlyError(err), true));
        } else if (user.user_metadata?.kwmt_role === "student") {
          status("E-mail confirmado! Abrindo sua área de aluno…");
          linkStudentAccount(user, "")
            .then(() => window.location.replace("./student.html"))
            .catch((err) => status(friendlyError(err), true));
        } else {
          routeSignedIn(user).then((target) => {
            if (target) { status("Você já está conectado. Abrindo seu painel…"); window.location.replace(target); }
            else status("Você está conectado, mas esta conta ainda não está ligada a nenhuma escola. Se recebeu um convite, abra o link dele.");
          }).catch((err) => status(friendlyError(err), true));
        }
      }
    });
    client.auth.onAuthStateChange((event) => {
      if (event === "PASSWORD_RECOVERY") {
        recoveryMode = true;
        $("authTitle").textContent = "Crie uma nova senha.";
        $("authDescription").textContent = "Escolha uma senha nova para acessar sua conta KWMT.";
        render();
        status("Link validado. Agora informe e confirme sua nova senha.");
      }
    });
  }

  async function ensureOwnerSchool(userId, pendingSchool) {
    if (!userId) throw new Error("Não foi possível identificar a conta autenticada.");
    const schoolName = String(pendingSchool?.name || "").trim();
    if (!schoolName) throw new Error("O nome da escola não foi encontrado. Volte a “Primeiro acesso” e informe o nome novamente.");

    const { data: memberships, error: memberError } = await client
      .from("school_members")
      .select("school_id")
      .eq("user_id", userId)
      .eq("role", "owner")
      .eq("active", true)
      .limit(1);
    if (memberError) throw memberError;
    if (memberships?.length) return { created: false, schoolId: memberships[0].school_id };

    const { data: schoolId, error: createError } = await client.rpc("create_school", {
      school_name: schoolName,
      operation_kind: pendingSchool.operation || "surf_school"
    });
    if (createError) throw createError;
    return { created: true, schoolId };
  }

  $("authForm").addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!client) {
      status("A conexão ainda não está disponível. Tente novamente mais tarde.", true);
      return;
    }
    const email = $("email").value.trim().toLowerCase();
    const password = $("password").value;
    const button = $("authSubmit");
    button.disabled = true;
    button.textContent = inviteMode ? "Entrando…" : flow === "signup" ? "Criando conta…" : "Entrando…";
    try {
      if (inviteMode && await enterByInvite(email, password)) return;
      if (inviteMode && role === "owner" && !$("ownerName").value.trim()) $("ownerName").value = invitePreview?.person || email.split("@")[0];
      if (flow === "signup") {
        if (password.length < 8) throw new Error("Use uma senha com pelo menos 8 caracteres.");
        if (role === "owner" && ownerInvite) {
          const fullName = $("ownerName").value.trim();
          if (!fullName) throw new Error("Preencha seu nome para continuar.");
          const code = normalizeCode($("inviteCode").value) || ownerInvite;
          if (code.length !== 12) throw new Error("Confira o código do convite: ele tem 12 letras e números.");
          localStorage.setItem("kwmt_pending_owner_invite", JSON.stringify({ email, code }));
          const { data, error } = await client.auth.signUp({
            email, password,
            options: { emailRedirectTo: AUTH_REDIRECT_URL, data: { full_name: fullName, kwmt_role: "owner_invite", kwmt_invite_code: code } }
          });
          if (error) throw error;
          if (data.session) {
            await claimOwnerInvite(data.session.user, code);
            window.location.replace("./index.html");
          } else {
            status("Quase lá! Enviamos um link para o seu e-mail. Toque nele para confirmar — a escola abre em seguida. Não chegou? Veja Spam/Promoções ou toque em “Reenviar link de confirmação”.");
          }
        } else if (role === "owner") {
          const fullName = $("ownerName").value.trim();
          const schoolName = $("schoolName").value.trim();
          if (!fullName || !schoolName) throw new Error("Preencha seu nome e o nome da escola para continuar.");
          const pendingSchool = { name: schoolName, operation: "surf_school", email };
          localStorage.setItem("kwmt_pending_school", JSON.stringify(pendingSchool));
          const { data, error } = await client.auth.signUp({
            email, password, options: { data: { full_name: fullName }, emailRedirectTo: AUTH_REDIRECT_URL }
          });
          if (error) throw error;
          if (data.session) {
            const result = await ensureOwnerSchool(data.user?.id, pendingSchool);
            localStorage.removeItem("kwmt_pending_school");
            status(result.created
              ? "Conta criada e escola cadastrada! Seu primeiro acesso foi concluído."
              : "Sua conta já estava vinculada a uma escola. Acesso recuperado com segurança.");
            window.location.replace("./index.html");
          } else {
            status("Quase pronto! Enviamos um link de confirmação. Confirme seu e-mail e depois entre em “Já tenho conta”. Não chegou? Veja Spam/Promoções ou toque em “Reenviar link de confirmação”.");
          }
        } else {
          const inviteCode = normalizeCode($("inviteCode").value);
          if (inviteCode.length !== 12) throw new Error("Confira o código do convite: ele tem 12 letras e números.");
          const isTeacher = role === "teacher";
          localStorage.setItem(isTeacher ? "kwmt_pending_teacher_invite" : "kwmt_pending_student_invite", JSON.stringify({ email, code: inviteCode }));
          const { data, error } = await client.auth.signUp({
            email, password,
            options: { emailRedirectTo: AUTH_REDIRECT_URL, data: { kwmt_role: isTeacher ? "teacher" : "student", kwmt_invite_code: inviteCode } }
          });
          if (error) throw error;
          if (data.session) {
            if (isTeacher) { await linkTeacherAccount(data.session.user, inviteCode); window.location.replace("./teacher.html"); }
            else { await linkStudentAccount(data.session.user, inviteCode); window.location.replace("./student.html"); }
          } else {
            status("Quase lá! Enviamos um link para o seu e-mail. Toque nele para confirmar — sua área de " + (isTeacher ? "professor" : "aluno") + " abre em seguida, em qualquer aparelho.");
          }
        }
      } else {
        const { data, error } = await client.auth.signInWithPassword({ email, password });
        if (error) throw error;
        const typed = normalizeCode($("inviteCode").value);
        // 1) convite de sócio (link, código digitado ou salvo na conta)
        if ((role === "owner" && (ownerInvite || typed)) || data.user.user_metadata?.kwmt_role === "owner_invite") {
          if (await claimOwnerInvite(data.user, role === "owner" ? typed || ownerInvite : "")) {
            status("Pronto! Abrindo a escola…");
            window.location.replace("./index.html");
            return;
          }
        }
        // 2) conta que já está ligada a uma escola: abre direto, seja qual for o botão escolhido
        if (!(role !== "owner" && typed)) {
          const target = await routeSignedIn(data.user);
          if (target) {
            localStorage.removeItem("kwmt_pending_school");
            status("Login confirmado! Abrindo seu painel…");
            window.location.replace(target);
            return;
          }
        }
        // Rascunho de "escola nova" guardado neste aparelho. Só vale para o mesmo
        // e-mail; rascunho velho ou de outro e-mail é descartado e nunca bloqueia o login.
        let school = null;
        const pending = role === "owner" ? localStorage.getItem("kwmt_pending_school") : null;
        if (pending) {
          try { school = JSON.parse(pending); } catch (_) { school = null; }
          const pendingEmail = String(school?.email || "").trim().toLowerCase();
          if (!school || (pendingEmail && pendingEmail !== email)) {
            localStorage.removeItem("kwmt_pending_school");
            school = null;
          }
        }
        if (school) {
          const result = await ensureOwnerSchool(data.user.id, school);
          localStorage.removeItem("kwmt_pending_school");
          status(result.created
            ? "Pronto! Seu e-mail foi confirmado e sua escola foi cadastrada."
            : "Sua conta já estava vinculada à escola. O cadastro foi recuperado sem duplicar a escola.");
          window.location.replace("./index.html");
          return;
        } else if (role === "owner") {
          const { data: memberships, error: memberError } = await client
            .from("school_members").select("role,school_id")
            .eq("user_id", data.user.id).eq("role", "owner").eq("active", true);
          if (memberError) throw memberError;
          if (!memberships?.length) throw new Error("Esta conta ainda não está ligada a uma escola. Se outra pessoa da escola te convidou como sócio(a), abra o link do convite que ela mandou. Se você vai cadastrar uma escola nova, use “Primeiro acesso”.");
          status("Login confirmado! Abrindo o painel do proprietário.");
          window.location.replace("./index.html");
          return;
        } else if (role === "teacher" || role === "student") {
          if (role === "teacher") {
            await linkTeacherAccount(data.user, $("inviteCode").value);
            const { data: membership, error: memberError } = await client.from("school_members").select("school_id")
              .eq("user_id", data.user.id).in("role", ["teacher", "owner"]).eq("active", true).limit(1);
            if (memberError) throw memberError;
            const { data: teacherRow, error: teacherError } = await client.from("teachers").select("id")
              .eq("user_id", data.user.id).eq("active", true).limit(1);
            if (teacherError) throw teacherError;
            if (!membership?.length || !teacherRow?.length) throw new Error("Esta conta ainda não está ligada a uma escola como professor. Fale com a escola.");
            window.location.replace("./teacher.html");
          } else {
            await linkStudentAccount(data.user, $("inviteCode").value);
            window.location.replace("./student.html");
          }
          return;
        }
      }
    } catch (error) {
      status(friendlyError(error), true);
    } finally {
      button.disabled = false;
      render();
    }
  });

  $("forgotPassword").addEventListener("click", async () => {
    if (!client) return status("A conexão ainda não está disponível.", true);
    const email = $("email").value.trim().toLowerCase();
    if (!email) return status("Digite seu e-mail antes de solicitar a recuperação.", true);
    const button = $("forgotPassword");
    button.disabled = true;
    try {
      const { error } = await client.auth.resetPasswordForEmail(email, {
        redirectTo: AUTH_REDIRECT_URL
      });
      if (error) throw error;
      status("Se esse e-mail estiver cadastrado, enviaremos um link para redefinir sua senha. Confira também o spam e use o link mais recente.");
    } catch (error) {
      status(friendlyError(error), true);
    } finally {
      button.disabled = false;
    }
  });

  $("recoveryForm").addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!client) return status("A conexão ainda não está disponível.", true);
    const password = $("newPassword").value;
    const confirmation = $("confirmNewPassword").value;
    if (password.length < 8) return status("A nova senha precisa ter pelo menos 8 caracteres.", true);
    if (password !== confirmation) return status("As duas senhas não são iguais. Confira e tente novamente.", true);
    const button = $("recoveryForm").querySelector("button[type='submit']");
    button.disabled = true;
    try {
      const { error } = await client.auth.updateUser({ password });
      if (error) throw error;
      await client.auth.signOut();
      recoveryMode = false;
      flow = "login";
      render();
      $("newPassword").value = "";
      $("confirmNewPassword").value = "";
      status("Senha atualizada com sucesso. Agora entre com seu e-mail e a nova senha.");
    } catch (error) {
      status(friendlyError(error), true);
    } finally {
      button.disabled = false;
    }
  });

  const resendButton = $("resendConfirmation");
  if (resendButton) {
    resendButton.addEventListener("click", async () => {
      if (!client) return status("A conexão ainda não está disponível.", true);
      const email = $("email").value.trim().toLowerCase();
      if (!email) return status("Digite seu e-mail antes de pedir outro link.", true);
      resendButton.disabled = true;
      try {
        const { error } = await client.auth.resend({
          type: "signup",
          email,
          options: { emailRedirectTo: AUTH_REDIRECT_URL }
        });
        if (error) throw error;
        status("Enviamos um novo link. Abra a mensagem mais recente do Supabase no seu e-mail.");
      } catch (error) {
        status(friendlyError(error), true);
      } finally {
        resendButton.disabled = false;
      }
    });
  }

  $("signOut").addEventListener("click", async () => {
    if (!client) return;
    const { error } = await client.auth.signOut({ scope: "local" });
    if (error) status(friendlyError(error), true);
    else status("Você saiu desta conta neste aparelho. Para entrar de novo, use “Já tenho conta”.");
  });

  render();
})();