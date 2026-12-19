(() => {
  const $ = (id) => document.getElementById(id);
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  const validConfig = cfg.url && cfg.publishableKey && cfg.url.startsWith("https://");
  const AUTH_REDIRECT_URL = "https://kwmt-git-feature-integracao-supabase-hideki-duarte.vercel.app/login.html";
  let client = null;
  let role = "owner";
  let flow = "signup";
  let recoveryMode = false;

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
      return "Seu e-mail ainda não foi confirmado. Abra a mensagem enviada pelo Supabase e confirme o cadastro antes de entrar.";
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

  function render() {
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
    $("studentFields").hidden = role === "owner";
    $("inviteCode").required = flow === "signup" && role !== "owner";
    $("inviteCode").placeholder = flow === "signup" ? "Código enviado pela escola" : "Só se for o primeiro acesso (opcional)";
    $("forgotPassword").hidden = flow !== "login" || recoveryMode;
    $("authForm").hidden = recoveryMode;
    $("recoveryForm").hidden = !recoveryMode;
    $("authTitle").textContent = flow === "signup"
      ? role === "owner" ? "Vamos criar seu acesso." : role === "teacher" ? "Ative seu acesso de professor." : "Crie seu acesso de aluno."
      : role === "owner" ? "Bem-vindo de volta." : role === "teacher" ? "Acesse sua agenda." : "Entre na sua área de aluno.";
    $("authDescription").textContent = flow === "signup"
      ? role === "owner" ? "Cadastre sua conta de proprietário em poucos passos." : "Informe o mesmo e-mail que a escola usou no convite e crie uma senha."
      : "Entre com o e-mail e a senha da sua conta.";
    $("authSubmit").textContent = flow === "signup" ? "Criar minha conta" : "Entrar";
    $("password").autocomplete = flow === "signup" ? "new-password" : "current-password";
    $("loginOnlyNote").hidden = flow !== "login";
    $("signupOnlyNote").hidden = flow !== "signup" || role !== "owner";
    $("inviteCodeNote").hidden = flow !== "signup" || role === "owner";
  }

  document.querySelectorAll("[data-role]").forEach((el) =>
    el.addEventListener("click", () => { role = el.dataset.role; render(); })
  );
  const linkParams = new URLSearchParams(window.location.search);
  const inviteFromLink = normalizeCode(linkParams.get("convite"));
  if (inviteFromLink) {
    role = linkParams.get("papel") === "professor" ? "teacher" : "student"; flow = "signup";
    $("inviteCode").value = formatCode(inviteFromLink);
    localStorage.setItem(role === "teacher" ? "kwmt_pending_teacher_invite" : "kwmt_pending_student_invite", JSON.stringify({ code: inviteFromLink }));
    history.replaceState(null, "", window.location.pathname);
    setTimeout(() => status("Convite da escola encontrado! Informe o mesmo e-mail do convite e crie uma senha."), 0);
  }
  document.querySelectorAll("[data-flow]").forEach((el) =>
    el.addEventListener("click", () => { flow = el.dataset.flow; render(); })
  );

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
        if (user.user_metadata?.kwmt_role === "teacher") {
          status("E-mail confirmado! Abrindo sua área de professor…");
          linkTeacherAccount(user, "")
            .then(() => window.location.replace("./teacher.html"))
            .catch((err) => status(friendlyError(err), true));
        } else if (user.user_metadata?.kwmt_role === "student") {
          status("E-mail confirmado! Abrindo sua área de aluno…");
          linkStudentAccount(user, "")
            .then(() => window.location.replace("./student.html"))
            .catch((err) => status(friendlyError(err), true));
        } else status("Você já está conectado. O próximo passo é abrir seu painel KWMT.");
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
    button.textContent = flow === "signup" ? "Criando conta…" : "Entrando…";
    try {
      if (flow === "signup") {
        if (password.length < 8) throw new Error("Use uma senha com pelo menos 8 caracteres.");
        if (role === "owner") {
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
            status("Quase pronto! Enviamos um link de confirmação. Confirme seu e-mail e depois entre em “Já tenho conta” como proprietário.");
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
        const pending = role === "owner" ? localStorage.getItem("kwmt_pending_school") : null;
        if (pending) {
          let school;
          try {
            school = JSON.parse(pending);
          } catch {
            throw new Error("Os dados pendentes da escola estão inválidos. Volte a “Primeiro acesso” e informe o cadastro novamente.");
          }
          const pendingEmail = String(school.email || "").trim().toLowerCase();
          if (pendingEmail && pendingEmail !== email) {
            throw new Error("Há um cadastro de escola pendente para outro e-mail neste navegador. Entre com o e-mail usado no primeiro cadastro.");
          }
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
          if (!memberships?.length) throw new Error("Esta conta ainda não está vinculada como proprietária. Se é seu primeiro cadastro, use “Primeiro acesso”.");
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
    const { error } = await client.auth.signOut();
    if (error) status(friendlyError(error), true);
    else status("Você saiu da sua conta.");
  });

  render();
})();