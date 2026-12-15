/* KWMT — login único: entrar, convite, conta de proprietário, recuperação de senha
   e escolha de escola. Depois do login o perfil é identificado pelo banco. */
(() => {
  "use strict";
  const K = window.KWMT;
  const $ = (id) => document.getElementById(id);
  const PENDING_INVITE = "kwmt_pending_invite_v2";
  const PENDING_SCHOOL = "kwmt_pending_school_v2";
  let client;

  function notice(text, kind = "info") {
    const el = $("notice");
    el.className = "notice" + (kind === "error" ? " error" : kind === "ok" ? " ok" : "");
    el.textContent = text;
    el.hidden = !text;
  }
  function show(mode) {
    document.querySelectorAll("[data-mode]").forEach(f => { f.hidden = f.dataset.mode !== mode; });
    const first = document.querySelector(`[data-mode="${mode}"] input`);
    if (first && matchMedia("(min-width: 900px)").matches) first.focus();
  }
  const email = (id) => $(id).value.trim().toLowerCase();
  function requireValid(form) {
    for (const el of form.querySelectorAll("input")) {
      if (el.closest("[hidden]")) continue;
      if (!el.checkValidity()) { el.reportValidity(); throw new Error(el.validationMessage || "Confira os campos destacados."); }
    }
  }

  /* --- depois de autenticar: aceitar convite pendente, criar escola pendente, ir ao portal --- */
  async function afterSignIn(user) {
    await K.syncProfileFromMetadata(user);
    const invite = K.store.get(PENDING_INVITE);
    if (invite && invite.email === String(user.email).toLowerCase()) {
      K.store.del(PENDING_INVITE); // usado uma única vez, mesmo se falhar
      // O código não diz o tipo: tenta como aluno e, se não for, como professor.
      const s = await client.rpc("claim_student_access", { invite_code: invite.code });
      if (s.error && !/already has an app link/i.test(s.error.message)) {
        const t = await client.rpc("claim_teacher_access", { invite_code: invite.code });
        if (t.error) throw t.error;
      }
    }
    const school = K.store.get(PENDING_SCHOOL);
    let contexts = await K.loadContexts();
    if (school && school.email === String(user.email).toLowerCase() && !contexts.some(c => c.role === "owner")) {
      const { error } = await client.rpc("create_school", { school_name: school.name, operation_kind: "surf_school" });
      if (error) throw error;
      K.store.del(PENDING_SCHOOL);
      contexts = await K.loadContexts();
    }
    route(contexts);
  }

  function route(contexts) {
    if (!contexts.length) {
      notice("Sua conta entrou, mas ainda não está ligada a nenhuma escola. Se recebeu um convite, use “Recebi um convite da escola”. Se é dono de escola, crie a conta de proprietário.", "error");
      client.auth.signOut();
      show("login");
      return;
    }
    const active = K.activeFrom(contexts);
    if (contexts.length === 1 || (active && new URLSearchParams(location.search).get("escolher") !== "1")) {
      const ctx = active || contexts[0];
      K.setActive(ctx);
      location.replace(K.pageFor(ctx.role));
      return;
    }
    $("ctxList").innerHTML = contexts.map((c, i) =>
      `<button type="button" data-ctx="${i}"><span><b>${K.esc(c.school_name)}</b><span class="mute small">${K.esc(K.ROLE_LABEL[c.role] || c.role)}</span></span><span aria-hidden="true">›</span></button>`).join("");
    $("ctxList").querySelectorAll("[data-ctx]").forEach(b => b.addEventListener("click", () => {
      const ctx = contexts[Number(b.dataset.ctx)];
      K.setActive(ctx);
      location.replace(K.pageFor(ctx.role));
    }));
    notice("");
    show("choose");
  }

  /* --- formulários --- */
  $("fLogin").addEventListener("submit", (e) => {
    e.preventDefault();
    K.run($("loginBtn"), "Entrando…", async () => {
      requireValid($("fLogin"));
      const { data, error } = await client.auth.signInWithPassword({ email: email("loginEmail"), password: $("loginPassword").value });
      if (error) throw error;
      notice("Login confirmado. Identificando seu acesso…", "ok");
      await afterSignIn(data.user);
    });
  });

  let invHave = false;
  function setInvMode(have) {
    invHave = have;
    $("invNew").setAttribute("aria-pressed", String(!have));
    $("invHave").setAttribute("aria-pressed", String(have));
    $("invNewFields").hidden = have;
    $("invPassLabel").textContent = have ? "Sua senha" : "Criar senha (mínimo 8 caracteres)";
    $("invPassword").autocomplete = have ? "current-password" : "new-password";
    $("invBtn").textContent = have ? "Entrar e ativar convite" : "Ativar meu acesso";
  }
  $("invNew").addEventListener("click", () => setInvMode(false));
  $("invHave").addEventListener("click", () => setInvMode(true));
  K.bindPhoneInput($("invPhone"), $("invPhoneHint"));
  K.bindPhoneInput($("ownPhone"), $("ownPhoneHint"));

  $("fInvite").addEventListener("submit", (e) => {
    e.preventDefault();
    K.run($("invBtn"), "Ativando…", async () => {
      requireValid($("fInvite"));
      const code = $("invCode").value.replace(/\s|·|-/g, "").toUpperCase();
      if (code.length < 6) throw new Error("Confira o código do convite.");
      const addr = email("invEmail");
      // O tipo do convite é descoberto ao ativar: tenta aluno e, se não for, professor.
      K.store.set(PENDING_INVITE, { code, email: addr, kind: "student" });
      if (invHave) {
        const { data, error } = await client.auth.signInWithPassword({ email: addr, password: $("invPassword").value });
        if (error) throw error;
        await afterSignIn(data.user);
        return;
      }
      const phone = K.parsePhone($("invPhone").value);
      if (!phone.ok) throw new Error(phone.error);
      const { data, error } = await client.auth.signUp({
        email: addr, password: $("invPassword").value,
        options: { data: { full_name: $("invName").value.trim(), phone: phone.e164 }, emailRedirectTo: K.authRedirectUrl() }
      });
      if (error) throw error;
      if (data.session) { await afterSignIn(data.user); return; }
      notice("Conta criada! Enviamos um e-mail de confirmação para " + addr + ". Abra o link e depois entre com seu e-mail e senha: o convite será ativado automaticamente neste aparelho.", "ok");
      show("login");
      $("loginEmail").value = addr;
    });
  });

  $("fOwner").addEventListener("submit", (e) => {
    e.preventDefault();
    K.run($("ownBtn"), "Criando…", async () => {
      requireValid($("fOwner"));
      const phone = K.parsePhone($("ownPhone").value);
      if (!phone.ok) throw new Error(phone.error);
      const addr = email("ownEmail");
      K.store.set(PENDING_SCHOOL, { name: $("ownSchool").value.trim(), email: addr });
      const { data, error } = await client.auth.signUp({
        email: addr, password: $("ownPassword").value,
        options: { data: { full_name: $("ownName").value.trim(), phone: phone.e164 }, emailRedirectTo: K.authRedirectUrl() }
      });
      if (error) throw error;
      if (data.session) { await afterSignIn(data.user); return; }
      notice("Conta criada! Confirme o e-mail enviado para " + addr + " e depois entre. A escola será criada no primeiro acesso, sem duplicar.", "ok");
      show("login");
      $("loginEmail").value = addr;
    });
  });

  $("fForgot").addEventListener("submit", (e) => {
    e.preventDefault();
    K.run($("fgBtn"), "Enviando…", async () => {
      requireValid($("fForgot"));
      const { error } = await client.auth.resetPasswordForEmail(email("fgEmail"), { redirectTo: K.authRedirectUrl() });
      if (error) throw error;
      notice("Se este e-mail tiver conta, você vai receber um link para criar uma nova senha. Use sempre o link mais recente e confira o spam.", "ok");
      show("login");
    });
  });

  $("fResend").addEventListener("submit", (e) => {
    e.preventDefault();
    K.run($("rsBtn"), "Enviando…", async () => {
      requireValid($("fResend"));
      const { error } = await client.auth.resend({ type: "signup", email: email("rsEmail"), options: { emailRedirectTo: K.authRedirectUrl() } });
      if (error) throw error;
      notice("Enviamos um novo link de confirmação. Abra a mensagem mais recente.", "ok");
      show("login");
    });
  });

  $("fNewPass").addEventListener("submit", (e) => {
    e.preventDefault();
    K.run($("npBtn"), "Salvando…", async () => {
      requireValid($("fNewPass"));
      if ($("npPass").value !== $("npPass2").value) throw new Error("As duas senhas não são iguais.");
      const { error } = await client.auth.updateUser({ password: $("npPass").value });
      if (error) throw error;
      const { data } = await client.auth.getSession();
      notice("Senha atualizada.", "ok");
      if (data.session) await afterSignIn(data.session.user); else show("login");
    });
  });

  $("chooseOut").addEventListener("click", () => K.signOut());
  document.querySelectorAll("[data-go]").forEach(b => b.addEventListener("click", () => {
    notice("");
    const carry = email("loginEmail");
    show(b.dataset.go);
    ["fgEmail", "rsEmail", "invEmail", "ownEmail"].forEach(id => { if (carry && !$(id).value) $(id).value = carry; });
  }));

  /* --- início --- */
  (async () => {
    K.environmentBanner();
    try { client = K.client(); } catch (e) { notice(K.message(e), "error"); return; }
    const params = new URLSearchParams(location.search);
    if (params.get("sem-vinculo")) notice("Esta conta não tem acesso ativo a nenhuma escola. Fale com a escola para receber um convite.", "error");
    if (params.get("convite")) { show("invite"); $("invCode").value = params.get("convite"); }
    let recovering = /type=recovery/.test(location.hash);
    client.auth.onAuthStateChange((event) => {
      if (event === "PASSWORD_RECOVERY") { recovering = true; show("newpass"); }
    });
    if (recovering) { show("newpass"); return; }
    const s = await K.session().catch(() => null);
    if (s?.user && !recovering) {
      notice("Você já está conectado. Abrindo seu acesso…");
      try { await afterSignIn(s.user); } catch (e) { notice(K.message(e), "error"); }
    }
  })();
})();
