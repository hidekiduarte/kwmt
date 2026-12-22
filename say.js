/* KWMT — SAY: chat com a assistente (IA na Edge Function `say-chat`).
 * A chave da IA (Gemini ou OpenAI) fica só no servidor; aqui vai apenas o token da sessão do Supabase.
 * Sem IA ligada (ou fora do ar), a SAY responde no modo básico (window.KWMTSayLocal, em app.js).
 */
(() => {
  "use strict";
  const $ = id => document.getElementById(id);
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  if (!$("sayChat") || !cfg.url || !cfg.publishableKey || !window.supabase?.createClient) return;
  const client = window.supabase.createClient(cfg.url, cfg.publishableKey, {
    auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
  });
  const FN_URL = cfg.url.replace(/\/$/, "") + "/functions/v1/say-chat";
  const state = { conversation: null, busy: false, ctrl: null, mode: "unknown", checked: false, voice: true };
  const esc = v => String(v ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
  const toast = t => (window.toast ? window.toast(t) : null);
  const money = n => new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(Number(n) || 0);
  const log = $("sayLog");

  // ---------------------------------------------------------------- texto (markdown simples, sempre escapado)
  function inline(t) {
    return esc(t).replace(/\*\*(.+?)\*\*/g, "<b>$1</b>").replace(/(^|[\s(])_(.+?)_(?=[\s).,!?]|$)/g, "$1<i>$2</i>");
  }
  function format(text) {
    const out = []; let list = null;
    for (const raw of String(text || "").split(/\n/)) {
      const line = raw.trimEnd();
      const bullet = line.match(/^\s*[-•*]\s+(.*)$/), num = line.match(/^\s*(\d+)[.)]\s+(.*)$/);
      if (bullet || num) {
        const tag = bullet ? "ul" : "ol";
        if (!list || list.tag !== tag) { if (list) out.push("</" + list.tag + ">"); list = { tag }; out.push("<" + tag + ">"); }
        out.push("<li>" + inline(bullet ? bullet[1] : num[2]) + "</li>");
        continue;
      }
      if (list) { out.push("</" + list.tag + ">"); list = null; }
      if (!line.trim()) continue;
      const h = line.match(/^#{1,4}\s+(.*)$/);
      out.push(h ? "<p><b>" + inline(h[1]) + "</b></p>" : "<p>" + inline(line) + "</p>");
    }
    if (list) out.push("</" + list.tag + ">");
    return out.join("");
  }

  // ---------------------------------------------------------------- cartões e gráficos (SVG próprio, sem biblioteca)
  function chartSvg(c) {
    const W = 300, H = 140, pad = 22, n = c.values.length;
    const max = Math.max(...c.values, 0) || 1, min = Math.min(...c.values, 0);
    const span = max - min || 1, y = v => H - pad - ((v - min) / span) * (H - pad * 2);
    const step = (W - pad * 2) / n;
    const fmt = v => c.unit === "R$" ? money(v).replace(/,00$/, "") : (Math.round(v * 10) / 10).toLocaleString("pt-BR") + (c.unit && c.unit !== "R$" ? " " + c.unit : "");
    let body = "";
    if (c.type === "line") {
      const pts = c.values.map((v, i) => [pad + step * i + step / 2, y(v)]);
      body += '<polyline fill="none" stroke="var(--coral)" stroke-width="2.5" points="' + pts.map(p => p.join(",")).join(" ") + '"/>';
      pts.forEach((p, i) => { body += '<circle cx="' + p[0] + '" cy="' + p[1] + '" r="3.5" fill="var(--coral)"/><text x="' + p[0] + '" y="' + (p[1] - 8) + '" text-anchor="middle">' + esc(fmt(c.values[i])) + "</text>"; });
    } else {
      c.values.forEach((v, i) => {
        const x = pad + step * i + step * 0.18, w = step * 0.64, top = y(Math.max(v, 0)), base = y(Math.min(v, 0) || 0);
        body += '<rect x="' + x + '" y="' + Math.min(top, base) + '" width="' + w + '" height="' + Math.max(Math.abs(base - top), 1) + '" rx="4" fill="var(--coral)" opacity=".85"/>' +
          '<text x="' + (x + w / 2) + '" y="' + (Math.min(top, base) - 5) + '" text-anchor="middle">' + esc(fmt(v)) + "</text>";
      });
    }
    const labels = c.labels.map((l, i) => '<text class="lbl" x="' + (pad + step * i + step / 2) + '" y="' + (H - 4) + '" text-anchor="middle">' + esc(l) + "</text>").join("");
    return '<svg class="say-chart" viewBox="0 0 ' + W + " " + H + '" role="img" aria-label="Gráfico">' + body + labels + "</svg>";
  }
  function cardHtml(c) {
    if (!c || typeof c !== "object") return "";
    let h = '<div class="say-card"><b class="say-card-title">' + esc(c.title || "Relatório") + "</b>";
    if (c.summary) h += "<p>" + esc(c.summary) + "</p>";
    if (Array.isArray(c.items) && c.items.length) h += '<dl class="say-card-items">' + c.items.map(i => "<div><dt>" + esc(i.label) + "</dt><dd>" + esc(i.value) + "</dd></div>").join("") + "</dl>";
    if (c.chart && Array.isArray(c.chart.values) && c.chart.values.length >= 2) h += chartSvg(c.chart);
    return h + "</div>";
  }

  // ---------------------------------------------------------------- mensagens
  function scrollDown() { log.scrollTop = log.scrollHeight; }
  function addMessage(role, text, extra = {}) {
    const wrap = document.createElement("div");
    wrap.className = "say-msg " + (role === "user" ? "say-me" : "say-ai") + (extra.error ? " say-error" : "");
    let inner = role === "user" ? '<div class="say-bubble"><p>' + esc(text) + "</p></div>"
      : '<div class="sayorb">SAY</div><div class="say-bubble">' + format(text) + (extra.cards || []).map(cardHtml).join("") +
        (extra.local ? '<small class="say-tag">modo básico</small>' : "") +
        (text && !extra.error && "speechSynthesis" in window ? '<button type="button" class="say-listen" aria-label="Ouvir resposta">🔊 Ouvir</button>' : "") + "</div>";
    wrap.innerHTML = inner;
    if (role !== "user") wrap.querySelector(".say-listen")?.addEventListener("click", e => {
      const btn = e.currentTarget;
      if (speakingBtn === btn) { stopVoice(); return; }
      unlockVoice();
      speak(text, true, btn);
    });
    log.appendChild(wrap);
    scrollDown();
    return wrap;
  }
  function typing(on) {
    log.querySelector(".say-typing")?.remove();
    if (!on) return;
    const t = document.createElement("div");
    t.className = "say-msg say-ai say-typing";
    t.innerHTML = '<div class="sayorb">SAY</div><div class="say-bubble"><span class="dots" aria-label="SAY está pensando"><i></i><i></i><i></i></span></div>';
    log.appendChild(t);
    scrollDown();
  }
  function clearLog() {
    log.querySelectorAll(".say-msg:not(.say-welcome)").forEach(n => n.remove());
    log.querySelector(".say-welcome").hidden = false;
  }
  function setBusy(on) {
    state.busy = on;
    $("sendSay").hidden = on; $("sayStop").hidden = !on;
    $("sayInput").disabled = on;
    $("sayStatus").textContent = on ? "SAY está consultando os dados…" : (state.mode === "ai" ? "Pronta — com inteligência artificial" : "Pronta — modo básico");
    typing(on);
  }
  // ---------------------------------------------------------------- voz
  // Celular (principalmente iPhone) só deixa o site falar depois de um toque da pessoa:
  // no primeiro toque "destravamos" a voz com uma fala vazia; depois a resposta pode ser lida sozinha.
  const canSpeak = () => "speechSynthesis" in window && typeof window.SpeechSynthesisUtterance === "function";
  let voiceUnlocked = false, ptVoice = null, speakingBtn = null;
  // Voz FEMININA e o mais natural possível entre as vozes que o aparelho tem.
  // Nomes conhecidos de vozes femininas em português (Apple, Google, Microsoft, Samsung, Android).
  const FEMALE = /luciana|francisca|fernanda|vit[oó]ria|thalita|leila|raquel|helena|maria|joana|catarina|camila|leticia|let[ií]cia|brenda|manuela|giovanna|yara|elza|female|feminin|mulher|google portugu[eê]s do brasil/i;
  const MALE = /daniel|felipe|ant[oô]nio|ricardo|diego|fabio|f[aá]bio|julio|j[uú]lio|humberto|donato|nicolau|valerio|macerio|male\b|masculin|homem/i;
  const NATURAL = /natural|neural|online|enhanced|premium|aprimorad|siri|wavenet/i;
  function voiceScore(v) {
    let score = 0;
    if (/^pt[-_]BR/i.test(v.lang)) score += 100; else if (/^pt/i.test(v.lang)) score += 40; else return -1;
    if (FEMALE.test(v.name)) score += 50;
    if (MALE.test(v.name)) score -= 80;
    if (NATURAL.test(v.name)) score += 25;
    if (v.localService === false) score += 5;  // vozes da nuvem costumam soar melhor
    return score;
  }
  function pickVoice() {
    if (!canSpeak()) return null;
    const voices = (speechSynthesis.getVoices?.() || []).map(v => ({ v, s: voiceScore(v) })).filter(x => x.s >= 0).sort((a, b) => b.s - a.s);
    ptVoice = voices.length ? voices[0].v : null;
    return ptVoice;
  }
  if (canSpeak()) { pickVoice(); speechSynthesis.addEventListener?.("voiceschanged", pickVoice); }
  function unlockVoice() {
    if (voiceUnlocked || !canSpeak()) return;
    voiceUnlocked = true;
    try { const u = new SpeechSynthesisUtterance(" "); u.volume = 0; u.lang = "pt-BR"; speechSynthesis.speak(u); speechSynthesis.resume?.(); } catch { /* sem voz */ }
  }
  // Texto pensado para ouvir: dinheiro, datas e horas do jeito que a gente fala.
  const MESES = ["janeiro", "fevereiro", "março", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro"];
  function plainForVoice(text) {
    return String(text || "")
      .replace(/\*\*|__|`/g, "").replace(/^#+\s*/gm, "").replace(/^\s*[-•*]\s+/gm, "").replace(/^\s*\d+[.)]\s+/gm, "")
      .replace(/R\$\s?(\d{1,3}(?:\.\d{3})*|\d+)(?:,(\d{2}))?/g, (_, reais, cents) => {
        const r = reais.replace(/\./g, ""), c = cents && cents !== "00" ? Number(cents) : 0;
        return (r === "1" ? "1 real" : reais + " reais") + (c ? " e " + c + " centavos" : "");
      })
      .replace(/\b(\d{1,2})\/(\d{1,2})(?:\/(\d{2,4}))?\b/g, (m, d, mo, y) => {
        const mi = Number(mo) - 1;
        return mi >= 0 && mi < 12 && Number(d) >= 1 && Number(d) <= 31 ? Number(d) + " de " + MESES[mi] + (y ? " de " + y : "") : m;
      })
      .replace(/\b(\d{1,2})[:h](\d{2})\b/g, (_, h, mi) => Number(h) + (mi === "00" ? (Number(h) === 1 ? " hora" : " horas") : " e " + Number(mi)))
      .replace(/[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}\u{FE0F}]/gu, "")
      .replace(/\s*·\s*/g, ", ").replace(/\s+\n/g, "\n").trim().slice(0, 1500);
  }
  function stopVoice() {
    if (canSpeak()) speechSynthesis.cancel();
    if (speakingBtn) { speakingBtn.textContent = "🔊 Ouvir"; speakingBtn = null; }
  }
  function speak(text, force, btn) {
    if (!state.voice && !force) return;
    if (!canSpeak()) { if (force) toast("Este navegador não consegue ler em voz alta."); return; }
    stopVoice();
    // frases curtas: o Chrome corta falas longas no meio
    const parts = plainForVoice(text).split(/(?<=[.!?;:\n])\s+/).map(t => t.trim()).filter(Boolean);
    if (!parts.length) return;
    if (btn) { speakingBtn = btn; btn.textContent = "⏹ Parar"; }
    setTimeout(() => {
      parts.forEach((part, i) => {
        const u = new SpeechSynthesisUtterance(part);
        u.lang = "pt-BR";
        if (ptVoice || pickVoice()) u.voice = ptVoice;
        u.rate = 1;
        u.pitch = ptVoice && MALE.test(ptVoice.name) ? 1.25 : 1.05;  // se o aparelho só tem voz masculina, deixa mais aguda
        if (i === parts.length - 1) u.onend = u.onerror = () => { if (speakingBtn === btn && btn) { btn.textContent = "🔊 Ouvir"; speakingBtn = null; } };
        speechSynthesis.speak(u);
      });
      speechSynthesis.resume?.();
    }, 80);
  }

  // ---------------------------------------------------------------- servidor
  async function token() {
    const { data } = await client.auth.getSession();
    return data?.session?.access_token || null;
  }
  async function callFn(body, signal) {
    const jwt = await token();
    if (!jwt) throw Object.assign(new Error("Entre na sua conta para usar a SAY."), { code: "auth" });
    const r = await fetch(FN_URL, {
      method: "POST", signal,
      headers: { "Content-Type": "application/json", Authorization: "Bearer " + jwt, apikey: cfg.publishableKey },
      body: JSON.stringify(body)
    });
    let data = null;
    try { data = await r.json(); } catch { /* resposta sem JSON */ }
    if (!r.ok) throw Object.assign(new Error(data?.error || "A SAY não respondeu (" + r.status + ")."), { code: data?.code || (r.status === 404 ? "not_deployed" : "http"), status: r.status, data });
    return data;
  }
  async function checkMode() {
    if (state.checked) return state.mode;
    state.checked = true;
    try {
      const r = await callFn({ check: true });
      state.mode = r?.ready ? "ai" : "local";
    } catch { state.mode = "local"; }
    const note = $("sayMode");
    note.hidden = state.mode === "ai";
    note.textContent = state.mode === "ai" ? "" : "A inteligência artificial da SAY ainda não está ligada neste ambiente. Por enquanto respondo no modo básico (pacotes, receita, despesas e professores).";
    setBusy(false);
    return state.mode;
  }

  async function ask(question) {
    const q = String(question || "").trim();
    if (!q || state.busy) return;
    unlockVoice();
    log.querySelector(".say-welcome").hidden = true;
    addMessage("user", q);
    $("sayInput").value = ""; autosize();
    await checkMode();
    setBusy(true);
    try {
      if (state.mode !== "ai") {
        const reply = window.KWMTSayLocal ? await window.KWMTSayLocal(q) : "Modo básico indisponível.";
        typing(false);
        addMessage("ai", reply, { local: true });
        speak(reply);
        return;
      }
      state.ctrl = new AbortController();
      const r = await callFn({ message: q, conversation_id: state.conversation, voice: state.voice }, state.ctrl.signal);
      state.conversation = r.conversation_id || state.conversation;
      if (!$("sayTitle").dataset.fixed) { $("sayTitle").textContent = q.length > 42 ? q.slice(0, 40) + "…" : q; $("sayTitle").dataset.fixed = "1"; }
      typing(false);
      addMessage("ai", r.reply, { cards: r.cards });
      if (typeof r.remaining_today === "number") $("sayQuota").textContent = r.remaining_today <= 10 ? "Restam " + r.remaining_today + " perguntas hoje" : "";
      speak(r.reply);
    } catch (e) {
      typing(false);
      if (e.name === "AbortError") { addMessage("ai", "Ok, parei. Pode perguntar de novo quando quiser.", { error: true }); return; }
      if (e.code === "not_configured" || e.code === "not_deployed") {
        state.mode = "local"; state.checked = false;
        const reply = window.KWMTSayLocal ? await window.KWMTSayLocal(q) : "";
        addMessage("ai", reply || e.message, { local: true });
        return;
      }
      if (e.data?.conversation_id) state.conversation = e.data.conversation_id;
      addMessage("ai", e.message || "Não consegui responder agora.", { error: true });
    } finally {
      state.ctrl = null;
      setBusy(false);
      $("sayInput").focus({ preventScroll: true });
    }
  }

  // ---------------------------------------------------------------- histórico
  async function rpc(name, args) {
    const { data, error } = await client.rpc(name, args || {});
    if (error) throw error;
    return data;
  }
  async function openDrawer(open) {
    const d = $("sayDrawer");
    d.hidden = !open;
    $("sayHistoryBtn").setAttribute("aria-expanded", String(open));
    if (!open) return;
    const box = $("sayConvList");
    box.textContent = "Carregando...";
    try {
      const list = await rpc("say_list_conversations");
      box.innerHTML = (list || []).length ? list.map(c =>
        '<div class="say-conv"><button type="button" class="say-conv-open" data-conv="' + esc(c.id) + '"><b>' + esc(c.title) + "</b><small>" +
        esc(new Date(c.updated_at).toLocaleDateString("pt-BR", { day: "2-digit", month: "2-digit" })) + " · " + esc(c.last || "") + "</small></button>" +
        '<button type="button" class="say-conv-del" data-conv-del="' + esc(c.id) + '" aria-label="Apagar conversa">✕</button></div>').join("")
        : '<p class="note">Nenhuma conversa ainda.</p>';
    } catch (e) {
      box.innerHTML = '<p class="note">Histórico indisponível agora.</p>';
    }
  }
  async function loadConversation(id) {
    try {
      const c = await rpc("say_get_conversation", { p_conversation_id: id });
      if (!c) throw new Error("Conversa não encontrada.");
      clearLog();
      log.querySelector(".say-welcome").hidden = true;
      state.conversation = c.id;
      $("sayTitle").textContent = c.title; $("sayTitle").dataset.fixed = "1";
      for (const m of c.messages || []) addMessage(m.role === "user" ? "user" : "ai", m.content, { cards: m.cards || [] });
      openDrawer(false);
    } catch (e) { toast(e.message || "Não foi possível abrir a conversa."); }
  }
  function newConversation() {
    if (state.busy) return;
    state.conversation = null;
    $("sayTitle").textContent = "Nova conversa"; delete $("sayTitle").dataset.fixed;
    clearLog();
    openDrawer(false);
    $("sayInput").focus();
  }

  // ---------------------------------------------------------------- eventos
  function autosize() { const t = $("sayInput"); t.style.height = "auto"; t.style.height = Math.min(t.scrollHeight, 140) + "px"; }
  $("sayForm").addEventListener("submit", e => { e.preventDefault(); ask($("sayInput").value); });
  $("sayInput").addEventListener("input", autosize);
  $("sayInput").addEventListener("keydown", e => { if (e.key === "Enter" && !e.shiftKey) { e.preventDefault(); ask($("sayInput").value); } });
  $("sayStop").addEventListener("click", () => { state.ctrl?.abort(); stopVoice(); });
  $("saySuggest").addEventListener("click", e => { const b = e.target.closest("[data-question]"); if (b) ask(b.dataset.question); });
  $("sayNew").addEventListener("click", newConversation);
  $("sayHistoryBtn").addEventListener("click", () => openDrawer($("sayDrawer").hidden));
  $("sayDrawerClose").addEventListener("click", () => openDrawer(false));
  $("sayConvList").addEventListener("click", async e => {
    const del = e.target.closest("[data-conv-del]");
    if (del) {
      if (!window.confirm("Apagar esta conversa? Não dá para desfazer.")) return;
      try { await rpc("say_delete_conversation", { p_conversation_id: del.dataset.convDel }); if (state.conversation === del.dataset.convDel) newConversation(); openDrawer(true); }
      catch (err) { toast(err.message || "Não foi possível apagar."); }
      return;
    }
    const open = e.target.closest("[data-conv]");
    if (open) loadConversation(open.dataset.conv);
  });
  $("sayVoice").checked = state.voice;
  $("sayVoice").addEventListener("change", e => {
    state.voice = e.target.checked;
    if (state.voice) { unlockVoice(); speak("Pronto, vou ler as respostas em voz alta.", true); } else stopVoice();
  });
  if (!canSpeak()) { $("sayVoice").checked = false; $("sayVoice").disabled = true; $("sayVoice").parentElement.title = "Este navegador não tem leitura em voz alta."; }
  // ---------------------------------------------------------------- microfone (ditado)
  // O microfone e a voz da SAY disputam o áudio do celular: antes de ouvir, a SAY se cala,
  // e a voz é destravada em outro toque (abrir a SAY ou tocar na conversa), nunca no do microfone.
  const isStandalone = () => window.matchMedia?.("(display-mode: standalone)").matches || window.navigator.standalone === true;
  const isIOS = () => /iPhone|iPad|iPod/i.test(navigator.userAgent || "");
  const MIC_ERRORS = {
    "not-allowed": () => isIOS()
      ? "O microfone está bloqueado. No iPhone: Ajustes → Safari → Microfone → Permitir (ou toque em “aA” na barra do endereço → Ajustes do site → Microfone)."
      : "O microfone está bloqueado. Toque no cadeado ao lado do endereço → Permissões → Microfone → Permitir, e tente de novo.",
    "service-not-allowed": () => isIOS() && isStandalone()
      ? "No iPhone, o ditado não funciona com o app aberto pela tela inicial. Use o microfone do teclado (ao lado da barra de espaço) ou abra o KWMT pelo Safari."
      : "O ditado por voz não está liberado neste navegador. Use o microfone do teclado para ditar.",
    "no-speech": () => "Não ouvi nada. Toque no microfone e fale logo em seguida.",
    "audio-capture": () => "Não encontrei o microfone do aparelho. Confira se outro app não está usando.",
    "network": () => "O ditado precisa de internet. Confira a conexão e tente de novo.",
    "language-not-supported": () => "Este navegador não entende português no ditado. Use o microfone do teclado.",
  };
  let rec = null, heard = "";
  function micDone() {
    $("mic").classList.remove("listening");
    $("mic").setAttribute("aria-label", "Falar a pergunta");
    $("sayInput").placeholder = "Pergunte para a SAY…";
    rec = null;
  }
  $("mic").addEventListener("click", () => {
    if (rec) { try { rec.stop(); } catch { /* já parou */ } return; }  // tocar de novo = terminei de falar
    const SR = window.SpeechRecognition || window.webkitSpeechRecognition;
    if (!SR) {
      toast("Este navegador não faz ditado aqui. Use o microfone do teclado para falar a pergunta.");
      $("sayInput").focus();
      return;
    }
    stopVoice();
    heard = "";
    try {
      rec = new SR();
      rec.lang = "pt-BR";
      rec.interimResults = true;
      rec.continuous = false;
      rec.maxAlternatives = 1;
      rec.onstart = () => {
        $("mic").classList.add("listening");
        $("mic").setAttribute("aria-label", "Parar de ouvir");
        $("sayInput").value = ""; $("sayInput").placeholder = "Ouvindo… pode falar";
      };
      rec.onresult = e => {
        let text = "";
        for (let i = 0; i < e.results.length; i++) text += e.results[i][0].transcript;
        heard = text.trim();
        $("sayInput").value = heard; autosize();
      };
      rec.onerror = e => {
        const code = e?.error || "";
        if (code === "aborted") return;
        const msg = (MIC_ERRORS[code] || (() => "Não consegui ouvir (" + (code || "erro") + "). Tente de novo ou use o microfone do teclado."))();
        toast(msg);
        $("sayStatus").textContent = msg.length > 70 ? "Microfone indisponível — veja o aviso" : msg;
      };
      rec.onend = () => {
        const text = heard;
        micDone();
        if (text) ask(text);
      };
      rec.start();
    } catch (err) {
      micDone();
      toast("Não consegui ligar o microfone. Tente de novo ou use o microfone do teclado.");
    }
  });
  // destrava a voz num toque que não seja o do microfone
  $("sayChat").addEventListener("pointerdown", e => { if (!e.target.closest("#mic")) unlockVoice(); });
  document.addEventListener("click", e => { if (e.target.closest('[data-tab="say"]')) unlockVoice(); }, true);
  document.addEventListener("kwmt:tab", e => { if (e.detail === "say") checkMode(); });

  window.KWMTSay = { ask, newConversation, loadConversation, state, format };
})();
