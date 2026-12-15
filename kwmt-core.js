/* KWMT — núcleo comum das três áreas (proprietário, professor e aluno).
   Conexão, sessão, escola ativa, perfis, telefone, datas e mensagens em português. */
(() => {
  "use strict";
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  const PAGES = { owner: "./index.html", teacher: "./teacher.html", student: "./student.html" };
  const ROLE_LABEL = { owner: "Proprietário", teacher: "Professor", student: "Aluno" };
  const ACTIVE_KEY = "kwmt_active_context_v1";
  const TZ = cfg.timezone || "America/Sao_Paulo";

  const store = {
    get(key) { try { return JSON.parse(localStorage.getItem(key) || "null"); } catch { return null; } },
    set(key, value) { try { localStorage.setItem(key, JSON.stringify(value)); } catch { /* modo privado */ } },
    del(key) { try { localStorage.removeItem(key); } catch { /* modo privado */ } }
  };

  let client = null;
  function getClient() {
    if (client) return client;
    if (!cfg.url || !cfg.publishableKey || !window.supabase?.createClient) {
      throw new Error("Não foi possível iniciar a conexão. Verifique a internet e recarregue a página.");
    }
    client = window.supabase.createClient(cfg.url, cfg.publishableKey, {
      auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
    });
    return client;
  }

  const isOfficialHost = () => (cfg.officialHosts || []).includes(location.hostname);
  function environmentBanner() {
    if (!document.body) { document.addEventListener("DOMContentLoaded", environmentBanner, { once: true }); return; }
    if (isOfficialHost() || document.getElementById("kwmtEnvBanner")) return;
    const bar = document.createElement("div");
    bar.id = "kwmtEnvBanner";
    bar.className = "env-banner";
    bar.textContent = "Versão de teste do site · conectada ao banco oficial do KWMT";
    document.body.prepend(bar);
  }

  // Endereço de retorno dos e-mails (confirmação e recuperação): o próprio site.
  const authRedirectUrl = () => new URL("./login.html", location.href).href.split("#")[0].split("?")[0];

  /* ---------- mensagens em português ---------- */
  const MESSAGES = [
    [/invalid login credentials/i, "E-mail ou senha incorretos. Confira os dados ou use “Esqueci minha senha”."],
    [/email not confirmed/i, "Seu e-mail ainda não foi confirmado. Abra a mensagem de confirmação e depois entre."],
    [/already registered|user already exists/i, "Este e-mail já tem uma conta KWMT. Use “Entrar” ou, se recebeu convite, “Já tenho conta”."],
    [/password should be at least|weak password/i, "Use uma senha com pelo menos 8 caracteres, misturando letras e números."],
    [/after \d+ seconds|rate limit|too many requests/i, "Muitas tentativas seguidas. Aguarde um minuto e tente novamente."],
    [/jwt expired|invalid jwt|session.*missing|auth session missing/i, "Sua sessão expirou. Entre novamente."],
    [/failed to fetch|load failed|networkerror|network request failed/i, "Sem conexão com o servidor. Verifique a internet e tente de novo."],
    [/lessons_teacher_no_overlap|conflicting key value violates exclusion/i, "O professor já tem outra aula neste horário."],
    [/row-level security|permission denied/i, "Você não tem permissão para esta ação."],
    [/Could not find the function|PGRST202/i, "Esta função ainda não está disponível no banco. Avise o suporte do KWMT."],
    [/Invitation code is invalid, expired or already used/i, "Convite inválido, expirado ou já utilizado."],
    [/Sign in with the same email address that received the invitation/i, "Entre com o mesmo e-mail que recebeu o convite."],
    [/This account or student already has an app link/i, "Esta conta ou este aluno já tem acesso ao aplicativo."],
    [/profiles_phone_e164/i, "Telefone inválido. Use DDD + número, por exemplo (48) 99876-5432."]
  ];
  function message(error) {
    const raw = String(error?.message || error || "");
    for (const [re, text] of MESSAGES) if (re.test(raw) || re.test(String(error?.code || ""))) return text;
    if (error instanceof TypeError) return MESSAGES[6][1];
    // Mensagens das funções do KWMT já vêm em português.
    return raw.replace(/^ERROR:\s*/, "") || "Não foi possível concluir. Tente novamente.";
  }

  /* ---------- telefone / WhatsApp ---------- */
  const DDD = new Set("11 12 13 14 15 16 17 18 19 21 22 24 27 28 31 32 33 34 35 37 38 41 42 43 44 45 46 47 48 49 51 53 54 55 61 62 63 64 65 66 67 68 69 71 73 74 75 77 79 81 82 83 84 85 86 87 88 89 91 92 93 94 95 96 97 98 99".split(" "));
  // Devolve { ok, e164, display, error }.
  function parsePhone(input) {
    const raw = String(input || "").trim();
    if (!raw) return { ok: false, error: "Informe um telefone com DDD." };
    let digits = raw.replace(/\D/g, "");
    if (raw.startsWith("+") && !digits.startsWith("55")) {
      return digits.length >= 10 && digits.length <= 15
        ? { ok: true, e164: "+" + digits, display: "+" + digits }
        : { ok: false, error: "Telefone internacional inválido." };
    }
    if (digits.startsWith("55") && digits.length >= 12) digits = digits.slice(2);
    if (digits.startsWith("0")) digits = digits.replace(/^0+/, "");
    if (digits.length !== 10 && digits.length !== 11) return { ok: false, error: "Use DDD + número, por exemplo (48) 99876-5432." };
    const ddd = digits.slice(0, 2), num = digits.slice(2);
    if (!DDD.has(ddd)) return { ok: false, error: "DDD " + ddd + " não existe." };
    if (num.length === 9 && num[0] !== "9") return { ok: false, error: "Celular com 9 dígitos deve começar com 9." };
    if (num.length === 8 && /^[9]/.test(num)) return { ok: false, error: "Celular precisa ter o 9 na frente: (" + ddd + ") 9" + num.slice(0, 4) + "-" + num.slice(4) + "." };
    const display = "(" + ddd + ") " + (num.length === 9 ? num.slice(0, 5) + "-" + num.slice(5) : num.slice(0, 4) + "-" + num.slice(4));
    return { ok: true, e164: "+55" + digits, display, mobile: num.length === 9 };
  }
  function formatPhone(e164) {
    if (!e164) return "";
    const p = parsePhone(e164);
    return p.ok ? p.display : e164;
  }
  const whatsappLink = (e164) => e164 ? "https://wa.me/" + String(e164).replace(/\D/g, "") : null;
  // Máscara enquanto digita.
  function bindPhoneInput(input, hint) {
    if (!input) return;
    const check = () => {
      const p = parsePhone(input.value);
      input.setCustomValidity(input.value && !p.ok ? p.error : "");
      if (hint) { hint.textContent = input.value ? (p.ok ? "✓ " + p.display + (p.mobile ? " · WhatsApp" : "") : p.error) : ""; hint.dataset.ok = String(!!p.ok); }
    };
    input.addEventListener("input", check);
    input.addEventListener("blur", () => { const p = parsePhone(input.value); if (p.ok && !input.value.startsWith("+")) input.value = p.display; check(); });
  }

  /* ---------- datas no fuso da escola ---------- */
  const fmt = (opts) => new Intl.DateTimeFormat("pt-BR", { timeZone: TZ, ...opts });
  const dateTime = {
    time: (v) => fmt({ hour: "2-digit", minute: "2-digit" }).format(new Date(v)),
    day: (v) => fmt({ weekday: "short", day: "numeric", month: "short" }).format(new Date(v)),
    long: (v) => fmt({ weekday: "long", day: "numeric", month: "long" }).format(new Date(v)),
    full: (v) => fmt({ weekday: "long", day: "numeric", month: "long", hour: "2-digit", minute: "2-digit" }).format(new Date(v)),
    // "AAAA-MM-DD" do dia no fuso da escola.
    key: (v) => { const p = fmt({ year: "numeric", month: "2-digit", day: "2-digit" }).formatToParts(new Date(v)); const g = t => p.find(x => x.type === t).value; return g("year") + "-" + g("month") + "-" + g("day"); },
    // Horas decimais no fuso da escola (para posicionar no calendário).
    hours: (v) => { const p = fmt({ hour: "2-digit", minute: "2-digit", hourCycle: "h23" }).formatToParts(new Date(v)); return Number(p.find(x => x.type === "hour").value) + Number(p.find(x => x.type === "minute").value) / 60; },
    // Converte data local da escola + hora em Date (considera horário de verão se houver).
    at: (dayKey, hh = 0, mm = 0) => {
      const guess = new Date(dayKey + "T" + String(hh).padStart(2, "0") + ":" + String(mm).padStart(2, "0") + ":00Z");
      const offsetMin = (d) => { const p = fmt({ timeZoneName: "longOffset" }).formatToParts(d).find(x => x.type === "timeZoneName").value; const m = p.match(/GMT([+-])(\d{2}):?(\d{2})?/); return m ? (m[1] === "-" ? -1 : 1) * (Number(m[2]) * 60 + Number(m[3] || 0)) : 0; };
      return new Date(guess.getTime() - offsetMin(guess) * 60000);
    },
    addDays: (dayKey, n) => { const d = new Date(dayKey + "T12:00:00Z"); d.setUTCDate(d.getUTCDate() + n); return d.toISOString().slice(0, 10); },
    weekday: (dayKey) => new Date(dayKey + "T12:00:00Z").getUTCDay()
  };
  dateTime.today = () => dateTime.key(new Date());

  /* ---------- sessão e perfis ---------- */
  async function session() {
    const { data, error } = await getClient().auth.getSession();
    if (error) throw error;
    return data.session;
  }

  // Lista de { school_id, school_name, role, teacher_id, student_id }.
  async function loadContexts() {
    const c = getClient();
    const { data, error } = await c.rpc("get_my_contexts");
    if (!error) return data || [];
    if (!/PGRST202|Could not find the function/i.test(error.code + " " + error.message)) throw error;
    // Compatibilidade enquanto a migration 010 não estiver aplicada.
    const uid = (await session())?.user?.id;
    const out = [];
    const [members, teachers, students] = await Promise.all([
      c.from("school_members").select("school_id,role").eq("user_id", uid).eq("active", true),
      c.from("teachers").select("id,school_id").eq("user_id", uid).eq("active", true),
      c.from("student_accounts").select("school_id,student_id").eq("user_id", uid).eq("active", true)
    ]);
    for (const r of [members, teachers, students]) if (r.error) throw r.error;
    (members.data || []).forEach(m => {
      const t = (teachers.data || []).find(x => x.school_id === m.school_id);
      if (m.role === "owner" || t) out.push({ school_id: m.school_id, school_name: "Minha escola", role: m.role, teacher_id: t?.id || null, student_id: null });
    });
    (students.data || []).forEach(s => out.push({ school_id: s.school_id, school_name: "Minha escola", role: "student", teacher_id: null, student_id: s.student_id }));
    return out;
  }

  const ctxKey = (c) => c.school_id + ":" + c.role;
  function setActive(ctx) { store.set(ACTIVE_KEY, { key: ctxKey(ctx), school_id: ctx.school_id, role: ctx.role }); }
  function activeFrom(contexts) {
    const saved = store.get(ACTIVE_KEY);
    return contexts.find(c => saved && ctxKey(c) === saved.key) || (contexts.length === 1 ? contexts[0] : null);
  }
  const pageFor = (role) => PAGES[role] || "./login.html";

  // Se houver dados do cadastro (telefone) guardados no Auth e ainda não no perfil, grava no perfil.
  async function syncProfileFromMetadata(user) {
    const meta = user?.user_metadata || {};
    if (!meta.phone && !meta.full_name) return;
    const c = getClient();
    const { data, error } = await c.from("profiles").select("full_name,phone").eq("id", user.id).maybeSingle();
    if (error || !data) return; // coluna phone pode ainda não existir (antes da 010)
    const patch = {};
    if (!data.full_name && meta.full_name) patch.full_name = meta.full_name;
    if (!data.phone && meta.phone) patch.phone = meta.phone;
    if (Object.keys(patch).length) await c.from("profiles").update(patch).eq("id", user.id);
  }

  /* Protege uma página do portal. Uso: const app = await KWMT.guard("student");
     Devolve { client, user, ctx, contexts }. Redireciona quando não pode entrar. */
  async function guard(role) {
    environmentBanner();
    let s;
    try { s = await session(); } catch { location.replace("./login.html"); return new Promise(() => {}); }
    if (!s?.user) { location.replace("./login.html"); return new Promise(() => {}); }
    const contexts = await loadContexts();
    let ctx = activeFrom(contexts);
    if (ctx && ctx.role !== role) {
      const same = contexts.filter(c => c.role === role);
      if (same.length === 1) ctx = same[0];
    }
    if (!ctx || ctx.role !== role) {
      if (contexts.length === 0) { await getClient().auth.signOut(); location.replace("./login.html?sem-vinculo=1"); }
      else if (ctx) location.replace(pageFor(ctx.role));
      else location.replace("./login.html?escolher=1");
      return new Promise(() => {});
    }
    setActive(ctx);
    document.documentElement.classList.add("kwmt-ready");
    return { client: getClient(), user: s.user, ctx, contexts };
  }

  async function signOut() {
    store.del(ACTIVE_KEY);
    try { await getClient().auth.signOut(); } finally { location.replace("./login.html"); }
  }

  /* ---------- utilidades de interface ---------- */
  const esc = (v) => String(v ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
  function toast(text, kind = "info") {
    let el = document.getElementById("kwmtToast");
    if (!el) { el = document.createElement("div"); el.id = "kwmtToast"; el.setAttribute("role", "status"); el.setAttribute("aria-live", "polite"); document.body.append(el); }
    el.className = "toast " + kind;
    el.textContent = text;
    el.hidden = false;
    clearTimeout(el._t);
    el._t = setTimeout(() => { el.hidden = true; }, kind === "error" ? 7000 : 4000);
  }
  // Executa uma ação com botão em estado "carregando" e mensagem amigável em caso de erro.
  async function run(button, label, fn) {
    const old = button?.textContent;
    if (button) { button.disabled = true; if (label) button.textContent = label; }
    try { return await fn(); }
    catch (e) { console.error("[KWMT]", e); toast(message(e), "error"); return undefined; }
    finally { if (button) { button.disabled = false; if (label) button.textContent = old; } }
  }

  window.KWMT = Object.freeze({
    config: cfg, client: getClient, session, loadContexts, setActive, activeFrom, pageFor, guard, signOut,
    syncProfileFromMetadata, environmentBanner, authRedirectUrl, isOfficialHost,
    message, parsePhone, formatPhone, whatsappLink, bindPhoneInput, dt: dateTime, esc, toast, run,
    ROLE_LABEL, store, TZ
  });
})();
