/* KWMT — sócios da escola (migration 021).
 * Ajustes → "Acesso e sócios": lista quem administra a escola, convida outra
 * pessoa pelo e-mail (link para o WhatsApp), cancela convite e remove sócio.
 * A pessoa convidada entra com a própria conta, em qualquer aparelho.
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
  const toast = message => {
    const el = $("toast"); if (!el) return;
    el.textContent = message; el.style.display = "block";
    clearTimeout(toast.timer); toast.timer = setTimeout(() => { el.style.display = "none"; }, 3500);
  };
  const formatCode = v => String(v || "").toUpperCase().replace(/[^0-9A-F]/g, "").replace(/(.{4})(?=.)/g, "$1-");
  const dateBR = v => { try { return new Date(v).toLocaleDateString("pt-BR", { day: "2-digit", month: "2-digit" }); } catch (_) { return ""; } };
  async function rpc(name, args) {
    const { data, error } = await client.rpc(name, args || {});
    if (error) throw error;
    return data;
  }

  async function render() {
    const box = $("ownersList");
    if (!box) return;
    try {
      const data = await rpc("list_school_owners");
      const owners = data?.owners || [], invites = data?.invites || [];
      box.className = "";
      box.innerHTML =
        owners.map(o => '<div class="item owner-row"><strong>' + esc(o.name) + (o.me ? ' <span class="pill good">você</span>' : "") + "</strong>" +
          '<div class="sub">' + esc(o.email) + "</div>" +
          (o.me ? "" : '<button class="secondary" type="button" data-remove-owner="' + esc(o.user_id) + '" data-name="' + esc(o.name) + '">Remover acesso</button>') + "</div>").join("") +
        invites.map(i => '<div class="item owner-row"><strong>' + esc(i.name || i.email) + ' <span class="pill warn">convite enviado</span></strong>' +
          '<div class="sub">' + esc(i.email) + " · vale até " + dateBR(i.expires_at) + "</div>" +
          '<button class="secondary" type="button" data-revoke-owner-invite="' + esc(i.id) + '">Cancelar convite</button></div>').join("");
    } catch (error) {
      box.className = "empty";
      box.textContent = "Não foi possível carregar os sócios: " + (error?.message || "");
    }
  }

  async function copyText(text) {
    try { await navigator.clipboard.writeText(text); toast("Convite copiado. Cole na conversa."); }
    catch (_) { window.prompt("Copie o texto abaixo:", text); }
  }

  $("ownerInviteForm")?.addEventListener("submit", async event => {
    event.preventDefault();
    const button = $("ownerInviteForm").querySelector('button[type="submit"]');
    const email = $("ownerInviteEmail").value.trim().toLowerCase();
    const name = $("ownerInviteName").value.trim();
    if (!email.includes("@")) { toast("Informe o e-mail da pessoa."); return; }
    button.disabled = true;
    try {
      const code = await rpc("create_owner_access_invite", { p_email: email, p_name: name || null });
      const link = new URL("login.html?convite=" + encodeURIComponent(code) + "&papel=socio", window.location.href).href;
      const first = name.split(" ")[0];
      const message = "Oi" + (first ? ", " + first : "") + "! 🤙 Seu convite para administrar a escola comigo no app:\n👉 " + link +
        "\n\n1️⃣ Toque no link\n2️⃣ Use este e-mail: " + email + "\n3️⃣ Crie uma senha e pronto: já entra, sem precisar abrir e-mail.\n\nVale por 7 dias. Depois é só entrar com o mesmo e-mail e senha em qualquer aparelho." +
        "\nSe você já tem conta com esse e-mail, é só digitar a senha dela. Código, se pedir: " + formatCode(code);
      const box = $("ownerInviteResult");
      box.innerHTML = '<p class="eyebrow">CONVITE PRONTO</p><p class="note">Vale por 7 dias, serve uma vez só e só funciona com ' + esc(email) + ".</p>" +
        '<a class="primary invite-whatsapp" target="_blank" rel="noopener" href="https://wa.me/?text=' + encodeURIComponent(message) + '">Enviar pelo WhatsApp</a>' +
        '<div class="invite-actions"><button class="secondary" type="button" data-copy-owner-invite>Copiar convite</button></div>' +
        '<label class="invite-code-label">Código<input readonly value="' + esc(formatCode(code)) + '"></label>';
      box.querySelector("[data-copy-owner-invite]").dataset.message = message;
      box.hidden = false;
      $("ownerInviteForm").reset();
      toast("Convite de sócio gerado. Mande pelo WhatsApp.");
      await render();
    } catch (error) { toast(error?.message || "Não foi possível gerar o convite."); }
    finally { button.disabled = false; }
  });

  $("ownersPanel")?.addEventListener("click", async event => {
    const copy = event.target.closest("[data-copy-owner-invite]");
    if (copy) { copyText(copy.dataset.message); return; }
    const revoke = event.target.closest("[data-revoke-owner-invite]");
    if (revoke) {
      revoke.disabled = true;
      try { await rpc("revoke_owner_invite", { p_invite_id: revoke.dataset.revokeOwnerInvite }); toast("Convite cancelado."); await render(); }
      catch (error) { toast(error?.message || "Não foi possível cancelar."); revoke.disabled = false; }
      return;
    }
    const remove = event.target.closest("[data-remove-owner]");
    if (remove) {
      if (!confirm("Remover o acesso de " + (remove.dataset.name || "esta pessoa") + " à escola? Ela deixa de ver o painel. Os dados da escola continuam.")) return;
      remove.disabled = true;
      try { await rpc("remove_school_owner", { p_user_id: remove.dataset.removeOwner }); toast("Acesso removido."); await render(); }
      catch (error) { toast(error?.message || "Não foi possível remover."); remove.disabled = false; }
    }
  });

  // Sair desta conta (só neste aparelho; os outros aparelhos continuam conectados)
  document.addEventListener("click", async event => {
    const btn = event.target.closest("[data-signout]");
    if (!btn) return;
    if (!confirm("Sair desta conta neste aparelho? Para voltar, entre com o mesmo e-mail e senha.")) return;
    btn.disabled = true;
    try { await client.auth.signOut({ scope: "local" }); }
    catch (_) { /* sai mesmo assim */ }
    ["kwmt_pending_school", "kwmt_pending_owner_invite", "kwmt_pending_teacher_invite", "kwmt_pending_student_invite"].forEach(k => localStorage.removeItem(k));
    window.location.replace("./login.html");
  });

  document.addEventListener("kwmt:tab", e => { if (e.detail === "settings") render(); });
  client.auth.getSession().then(({ data }) => {
    if (!data.session) return;
    if ($("accountEmail")) $("accountEmail").textContent = data.session.user.email || "—";
    render();
  });
  window.KWMTOwners = Object.freeze({ render });
})();
