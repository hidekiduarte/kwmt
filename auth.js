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
    $("studentFields").hidden = !["student", "teacher"].includes(role) || flow !== "signup";
    $("inviteCode").required = flow === "signup" && role !== "owner";
    $("forgotPassword").hidden = flow !== "login" || recoveryMode;
    $("authForm").hidden = recoveryMode;
    $("recoveryForm").hidden = !recoveryMode;
    $("authTitle").textContent = flow === "signup"
      ? role === "owner" ? "Vamos criar seu acesso." : role === "teacher" ? "Ative seu acesso de professor." : "Crie seu acesso de aluno."
      : role === "owner" ? "Bem-vindo de volta." : role === "teacher" ? "Acesse sua agenda." : "Entre na sua área de aluno.";
    $("authDescription").textContent = flow === "signup"
      ? role === "owner" ? "Cadastre sua conta de proprietário em poucos passos." : "Use o código de convite enviado pela escola e o mesmo e-mail que recebeu o convite."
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
      else if (data.session && !recoveryMode) status("Você já está conectado. O próximo passo é abrir seu painel KWMT.");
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
          const inviteCode = $("inviteCode").value.trim().toUpperCase();
          if (!inviteCode) throw new Error("Informe o código de convite enviado pela escola.");
          const key = role === "teacher" ? "kwmt_pending_teacher_invite" : "kwmt_pending_student_invite";
          localStorage.setItem(key, JSON.stringify({ email, code: inviteCode }));
          const { data, error } = await client.auth.signUp({
            email, password, options: { emailRedirectTo: AUTH_REDIRECT_URL }
          });
          if (error) throw error;
          if (data.session) {
            const rpc = role === "teacher" ? "claim_teacher_access" : "claim_student_access";
            const { error: claimError } = await client.rpc(rpc, { invite_code: inviteCode });
            if (claimError) throw claimError;
            localStorage.removeItem(key);
            window.location.replace(role === "teacher" ? "./teacher.html" : "./student.html");
          } else {
            status("Enviamos a confirmação para seu e-mail. Confirme a mensagem e depois entre em “Já tenho conta” usando o mesmo e-mail e escolhendo seu perfil. O código ficará salvo neste aparelho.");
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
          const key = role === "teacher" ? "kwmt_pending_teacher_invite" : "kwmt_pending_student_invite";
          const pendingRaw = localStorage.getItem(key);
          if (pendingRaw) {
            let pending;
            try { pending = JSON.parse(pendingRaw); } catch { throw new Error("O convite salvo neste aparelho está inválido. Peça um novo código à escola."); }
            if (String(pending.email || "").toLowerCase() !== email) throw new Error("Entre com o mesmo e-mail usado quando recebeu o convite.");
            const rpc = role === "teacher" ? "claim_teacher_access" : "claim_student_access";
            const { error: claimError } = await client.rpc(rpc, { invite_code: pending.code });
            if (claimError) throw claimError;
            localStorage.removeItem(key);
          }
          if (role === "teacher") {
            const { data: membership, error: memberError } = await client.from("school_members").select("school_id")
              .eq("user_id", data.user.id).in("role", ["teacher", "owner"]).eq("active", true).limit(1);
            if (memberError) throw memberError;
            const { data: teacherRow, error: teacherError } = await client.from("teachers").select("id")
              .eq("user_id", data.user.id).eq("active", true).limit(1);
            if (teacherError) throw teacherError;
            if (!membership?.length || !teacherRow?.length) throw new Error("Esta conta ainda não está vinculada a uma escola como professor. Confira o código de convite.");
            window.location.replace("./teacher.html");
          } else {
            const { data: account, error: accountError } = await client.from("student_accounts").select("student_id")
              .eq("user_id", data.user.id).eq("active", true).maybeSingle();
            if (accountError) throw accountError;
            if (!account) throw new Error("Esta conta ainda não está vinculada a um cadastro de aluno. Peça um convite à escola.");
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