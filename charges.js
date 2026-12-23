/* KWMT — Cobranças (migration 034).
 * Quem está devendo, quanto e de quê: aulas avulsas/em grupo sem pagamento e saldo de pacote.
 * "Cobrar no WhatsApp" abre a conversa com a mensagem pronta (aulas, valores e o Pix da escola) e
 * registra a cobrança. "Recebi" dá baixa em várias aulas (e no pacote) de uma vez.
 * Tudo vem do Supabase; nada de dinheiro é guardado no aparelho.
 */
(() => {
  "use strict";
  const $ = id => document.getElementById(id);
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  if (!$("charges") || !cfg.url || !cfg.publishableKey || !window.supabase?.createClient) return;
  const client = window.supabase.createClient(cfg.url, cfg.publishableKey, { auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: false } });

  const esc = v => String(v ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
  const money = v => new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(Number(v) || 0);
  const toast = msg => { if (typeof window.toast === "function") return window.toast(msg); const el = $("toast"); if (el) { el.textContent = msg; el.style.display = "block"; } };
  const messageOf = e => String(e?.message || e || "erro").replace(/^.*?:\s(?=[A-ZÁÉÍÓÚÂÊÔÃÕÇ])/, "");
  async function rpc(name, args) {
    const { data, error } = await client.rpc(name, args || {});
    if (error) throw error;
    return data;
  }
  const KIND = { avulsa: "Aula avulsa", grupo: "Aula em grupo", pacote: "Aula de pacote" };
  const PIX_TYPE = { cpf: "CPF", cnpj: "CNPJ", email: "e-mail", phone: "celular", random: "chave aleatória" };
  const day = iso => { const d = new Date(iso); return d.toLocaleDateString("pt-BR", { weekday: "short", day: "2-digit", month: "2-digit" }).replace(".", ""); };
  const cap = s => s.charAt(0).toUpperCase() + s.slice(1);
  const ago = iso => {
    if (!iso) return "";
    const days = Math.floor((Date.now() - new Date(iso).getTime()) / 864e5);
    return days <= 0 ? "cobrado hoje" : days === 1 ? "cobrado ontem" : "cobrado há " + days + " dias";
  };

  let rows = [], loading = false, openPay = null;
  const withScheduled = () => !!$("chIncludeScheduled")?.checked;

  // Itens que entram na cobrança deste aluno (aulas dadas + pacotes; aulas marcadas se a caixinha estiver marcada)
  function itemsOf(s) {
    const lessons = (s.lessons || []).filter(l => l.status === "completed" || withScheduled());
    const packages = s.packages || [];
    const total = lessons.reduce((t, l) => t + Number(l.amount || 0), 0) + packages.reduce((t, p) => t + Number(p.outstanding || 0), 0);
    return { lessons, packages, total: Math.round(total * 100) / 100 };
  }

  async function load() {
    if (loading) return;
    loading = true;
    try {
      rows = (await rpc("list_student_debts")) || [];
      render();
    } catch (e) {
      const box = $("chList"); box.className = "empty";
      box.textContent = /list_student_debts|function/i.test(messageOf(e)) ? "A página de cobranças ainda não está disponível neste servidor." : "Não foi possível carregar: " + messageOf(e);
    } finally { loading = false; }
    window.KWMTPayments?.loadSettings().catch(() => {});
  }

  function render() {
    const q = ($("chSearch")?.value || "").trim().toLowerCase();
    const list = rows.map(s => ({ s, it: itemsOf(s) })).filter(x => x.it.total > 0 && (!q || String(x.s.name).toLowerCase().includes(q)));
    const totalDue = rows.reduce((t, s) => t + Number(s.total || 0), 0);
    const owing = rows.filter(s => Number(s.total) > 0).length;
    const sched = rows.reduce((t, s) => t + Number(s.scheduled_total || 0), 0);
    $("chStats").innerHTML =
      '<article class="stat dark"><small>Em aberto (aulas dadas + pacotes)</small><strong>' + money(totalDue) + "</strong></article>" +
      '<article class="stat"><small>Alunos devendo</small><strong>' + owing + "</strong></article>" +
      '<article class="stat"><small>Aulas marcadas ainda sem pagar</small><strong>' + money(sched) + "</strong></article>";
    const box = $("chList");
    if (!list.length) {
      box.className = "empty";
      box.textContent = q ? "Nenhum aluno com esse nome devendo." : "Ninguém devendo agora. 🤙" + (sched > 0 && !withScheduled() ? " Marque “Incluir aulas marcadas” para cobrar adiantado." : "");
      return;
    }
    box.className = "ch-list";
    box.innerHTML = list.map(({ s, it }) => {
      const lines = it.lessons.map(l => "<li><span>" + esc(cap(day(l.starts_at))) + " · " + esc(KIND[l.kind] || "Aula") + (l.group ? " (sua parte)" : "") +
          (l.status === "scheduled" ? ' <em class="ch-sched">marcada</em>' : "") + "</span><b>" + money(l.amount) + "</b></li>")
        .concat(it.packages.map(p => "<li><span>Pacote de " + esc(p.lessons_purchased) + " aulas · falta pagar</span><b>" + money(p.outstanding) + "</b></li>")).join("");
      const tags = (s.last_charge_at ? '<span class="pay-tag warn">' + esc(ago(s.last_charge_at)) + "</span>" : '<span class="pay-tag muted">ainda não cobrado</span>') +
        (s.phone ? "" : '<span class="pay-tag muted">sem celular</span>') + (s.removed ? '<span class="pay-tag muted">removido</span>' : "");
      return '<article class="item ch-card" data-ch="' + esc(s.student_id) + '">' +
        '<div class="ch-top"><div><strong>' + esc(s.name) + '</strong><div class="hist-tags">' + tags + '</div></div><span class="ch-total">' + money(it.total) + "</span></div>" +
        '<ul class="ch-items">' + lines + "</ul>" +
        '<div class="request-actions"><button class="primary" type="button" data-ch-stmt="' + esc(s.student_id) + '">Enviar demonstrativo</button>' +
        '<button class="secondary" type="button" data-ch-whats="' + esc(s.student_id) + '">Só mensagem no WhatsApp</button>' +
        '<button class="secondary" type="button" data-ch-copy="' + esc(s.student_id) + '">Copiar mensagem</button>' +
        '<button class="secondary" type="button" data-ch-pay="' + esc(s.student_id) + '">Recebi</button></div>' +
        (openPay === s.student_id ? payForm(s, it) : "") + "</article>";
    }).join("");
    if (openPay) attachPay();
  }

  // ------------------------------------------------------------------ mensagem de cobrança
  function message(s) {
    const it = itemsOf(s);
    const first = String(s.name || "").trim().split(/\s+/)[0] || "";
    const lines = it.lessons.map(l => "• " + cap(day(l.starts_at)) + " — " + (KIND[l.kind] || "Aula") + (l.group ? " (sua parte)" : "") + (l.status === "scheduled" ? " (marcada)" : "") + " — " + money(l.amount))
      .concat(it.packages.map(p => "• Pacote de " + p.lessons_purchased + " aulas — falta " + money(p.outstanding)));
    let pix = "";
    const ps = paySettings;
    if (ps?.pix_key) pix += "\n\nPix: " + ps.pix_key + (PIX_TYPE[ps.pix_key_type] ? " (" + PIX_TYPE[ps.pix_key_type] + ")" : "") + (ps.pix_holder ? " — " + ps.pix_holder : "");
    if (ps?.pix_link) pix += (pix ? "\n" : "\n\n") + "Link para pagar: " + ps.pix_link;
    return "Oi, " + first + "! Tudo bem? 🤙\nPassando para lembrar " + (lines.length === 1 ? "do valor que ficou em aberto" : "dos valores que ficaram em aberto") + " na escola:\n\n" +
      lines.join("\n") + "\n\n*Total: " + money(it.total) + "*" + pix + "\n\nQuando pagar, me manda o comprovante, por favor. Obrigado!";
  }
  let paySettings = null;
  async function ensureSettings() { try { paySettings = await window.KWMTPayments?.loadSettings(); } catch (_) { /* sem Pix cadastrado */ } }
  async function logCharge(s, channel) {
    const it = itemsOf(s);
    try {
      await rpc("log_student_charge", { p_student_id: s.student_id, p_amount: it.total, p_items: it.lessons.length + it.packages.length, p_channel: channel });
      s.last_charge_at = new Date().toISOString(); s.charges = Number(s.charges || 0) + 1;
      render();
    } catch (e) { console.warn("[KWMT cobranças]", e); }
  }

  // ------------------------------------------------------------------ demonstrativo (modelo Gustavo Lucas Surf Coach)
  // Fundo: cobranca/demonstrativo.jpg (página 1300×1008 pt desenhada em 1,5×). Posições = campos do PDF original.
  const TPL = { src: "cobranca/demonstrativo.jpg", w: 1950, h: 1512, scale: 1.5, pageH: 1008, rows: 8 };
  const COLS = [[52, 206], [212, 366], [372, 738], [744, 1008], [1014, 1248]];
  const rowY = i => [605 - 44 * i, 643 - 44 * i];
  const box = (x1, y1, x2, y2) => ({ x: x1 * TPL.scale, y: (TPL.pageH - y2) * TPL.scale, w: (x2 - x1) * TPL.scale, h: (y2 - y1) * TPL.scale });
  const hm = iso => new Date(iso).toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit", timeZone: "America/Sao_Paulo" });
  const dm = iso => new Date(iso).toLocaleDateString("pt-BR", { day: "2-digit", month: "2-digit", timeZone: "America/Sao_Paulo" });
  // Linhas do demonstrativo: cada aula (data, horário, aluno, professor, valor) e cada pacote em aberto
  function statementRows(s) {
    const it = itemsOf(s), first = String(s.name || "").trim();
    return it.lessons.map(l => [dm(l.starts_at), hm(l.starts_at), first + (l.group ? " (turma)" : "") + (l.status === "scheduled" ? " · marcada" : ""), l.teacher || "—", money(l.amount)])
      .concat(it.packages.map(p => [p.purchased_at ? dm(p.purchased_at) : "—", "—", first + " · pacote " + p.lessons_purchased + " aulas (falta)", "—", money(p.outstanding)]));
  }
  function fitText(ctx, text, maxW, size, weight) {
    let t = String(text ?? ""), sz = size;
    const font = () => (weight || "500") + " " + sz + "px Helvetica, Arial, sans-serif";
    ctx.font = font();
    while (ctx.measureText(t).width > maxW && sz > size * 0.72) { sz -= 1; ctx.font = font(); }
    if (ctx.measureText(t).width > maxW) { while (t.length > 1 && ctx.measureText(t + "…").width > maxW) t = t.slice(0, -1); t += "…"; }
    return t;
  }
  function cellText(ctx, b, text, opts = {}) {
    const pad = 12, t = fitText(ctx, text, b.w - pad * 2, opts.size || 27, opts.weight);
    ctx.fillStyle = opts.color || "#111"; ctx.textBaseline = "middle";
    ctx.textAlign = opts.align || "center";
    const x = opts.align === "left" ? b.x + pad : opts.align === "right" ? b.x + b.w - pad : b.x + b.w / 2;
    ctx.fillText(t, x, b.y + b.h / 2 + 1);
  }
  // Desenha uma folha (pode ser chamada por testes com um contexto de canvas qualquer)
  function drawStatement(ctx, img, data) {
    ctx.drawImage(img, 0, 0, TPL.w, TPL.h);
    cellText(ctx, box(255, 710, 1245, 740), data.responsible, { align: "left", size: 30, weight: "600" });
    data.rows.forEach((r, i) => {
      const [y1, y2] = rowY(i);
      r.forEach((v, c) => cellText(ctx, box(COLS[c][0], y1, COLS[c][1], y2), v, { align: c === 4 ? "right" : c === 2 || c === 3 ? "left" : "center", weight: c === 4 ? "700" : "500" }));
    });
    const tb = box(339, 227, 1239, 269);
    if (data.last) cellText(ctx, tb, data.total, { align: "left", size: 36, weight: "800" });
    else cellText(ctx, tb, "continua na folha " + (data.page + 1) + " de " + data.pages, { align: "left", size: 27, weight: "600", color: "#555" });
    if (data.pages > 1) cellText(ctx, box(1060, 227, 1239, 269), "folha " + data.page + "/" + data.pages, { align: "right", size: 22, color: "#777" });
  }
  let tplImg = null;
  const loadTemplate = () => tplImg ? Promise.resolve(tplImg) : new Promise((resolve, reject) => {
    const img = new Image();
    img.onload = () => { tplImg = img; resolve(img); };
    img.onerror = () => reject(new Error("modelo do demonstrativo não carregou"));
    setTimeout(() => { if (!tplImg) reject(new Error("modelo do demonstrativo demorou para carregar")); }, 15000);
    img.src = TPL.src;
  });
  async function buildStatement(s) {
    const rows = statementRows(s), pages = Math.max(1, Math.ceil(rows.length / TPL.rows));
    const probe = document.createElement("canvas");
    if (typeof probe.toBlob !== "function" || !probe.getContext?.("2d")) throw new Error("este navegador não gera imagens");
    const img = await loadTemplate();
    const total = money(itemsOf(s).total), files = [];
    const safe = String(s.name || "aluno").normalize("NFD").replace(/[\u0300-\u036f]/g, "").replace(/[^A-Za-z0-9]+/g, "-").replace(/^-|-$/g, "").slice(0, 40) || "aluno";
    for (let p = 0; p < pages; p++) {
      const canvas = document.createElement("canvas"); canvas.width = TPL.w; canvas.height = TPL.h;
      const ctx = canvas.getContext("2d"); if (!ctx || typeof canvas.toBlob !== "function") throw new Error("este navegador não gera imagens");
      drawStatement(ctx, img, { responsible: s.name, rows: rows.slice(p * TPL.rows, (p + 1) * TPL.rows), total, page: p + 1, pages, last: p === pages - 1 });
      const blob = await new Promise((res, rej) => canvas.toBlob(b => b ? res(b) : rej(new Error("falhou")), "image/jpeg", 0.9));
      files.push(new File([blob], "Demonstrativo-" + safe + (pages > 1 ? "-" + (p + 1) : "") + ".jpg", { type: "image/jpeg" }));
    }
    return files;
  }
  function shortMessage(s) {
    const it = itemsOf(s), first = String(s.name || "").trim().split(/\s+/)[0] || "";
    const ps = paySettings;
    const pix = ps?.pix_key ? "\nPix: " + ps.pix_key + (PIX_TYPE[ps.pix_key_type] ? " (" + PIX_TYPE[ps.pix_key_type] + ")" : "") + (ps.pix_holder ? " — " + ps.pix_holder : "") : "";
    return "Oi, " + first + "! Tudo bem? 🤙\nSegue o demonstrativo " + (it.lessons.length + it.packages.length === 1 ? "do valor em aberto" : "das aulas em aberto") + ".\n*Total: " + money(it.total) + "*" + pix + "\n\nQuando pagar, me manda o comprovante, por favor. Obrigado!";
  }
  async function openStatement(s) {
    await ensureSettings();
    let files;
    try { files = await buildStatement(s); }
    catch (e) { toast("Não foi possível montar o demonstrativo: " + messageOf(e) + ". Use “Só mensagem no WhatsApp”."); return; }
    document.getElementById("stmtSheet")?.remove();
    const urls = files.map(f => URL.createObjectURL(f));
    const canShareFiles = !!(navigator.canShare && navigator.share && navigator.canShare({ files }));
    const phone = String(s.phone || "").replace(/\D/g, "");
    const wrap = document.createElement("div");
    wrap.id = "stmtSheet"; wrap.className = "rename-sheet"; wrap.setAttribute("role", "dialog"); wrap.setAttribute("aria-modal", "true"); wrap.setAttribute("aria-label", "Demonstrativo de " + s.name);
    wrap.innerHTML = '<div class="rename-backdrop" data-stmt-close></div><div class="rename-box stmt-box"><h2>Demonstrativo · ' + esc(s.name) + "</h2>" +
      '<div class="stmt-pages">' + urls.map((u, i) => '<img src="' + u + '" alt="Demonstrativo folha ' + (i + 1) + '">').join("") + "</div>" +
      '<div class="rename-actions stmt-actions">' +
      (canShareFiles ? '<button type="button" class="primary" data-stmt-share>Enviar pelo WhatsApp</button>' : "") +
      '<button type="button" class="' + (canShareFiles ? "secondary" : "primary") + '" data-stmt-download>Baixar imagem' + (files.length > 1 ? "ns" : "") + "</button>" +
      (canShareFiles ? "" : '<a class="button secondary" target="_blank" rel="noopener" data-stmt-wa href="https://wa.me/' + phone + "?text=" + encodeURIComponent(shortMessage(s)) + '">Abrir WhatsApp</a>') +
      '<button type="button" class="secondary" data-stmt-close>Fechar</button></div>' +
      '<p class="note">' + (canShareFiles ? "Escolha o WhatsApp e a conversa do aluno. A mensagem com o total e o Pix vai junto." : "Baixe a imagem, abra o WhatsApp e anexe na conversa do aluno (a mensagem já vai escrita).") + "</p></div>";
    document.body.appendChild(wrap);
    const close = () => { urls.forEach(u => URL.revokeObjectURL(u)); wrap.remove(); };
    wrap.addEventListener("click", async e => {
      if (e.target.closest("[data-stmt-close]")) return close();
      if (e.target.closest("[data-stmt-share]")) {
        try { await navigator.share({ files, text: shortMessage(s), title: "Demonstrativo" }); logCharge(s, "whatsapp"); close(); }
        catch (err) { if (err?.name !== "AbortError") toast("Não deu para compartilhar: baixe a imagem e envie pelo WhatsApp."); }
        return;
      }
      if (e.target.closest("[data-stmt-download]")) {
        files.forEach((f, i) => { const a = document.createElement("a"); a.href = urls[i]; a.download = f.name; document.body.appendChild(a); a.click(); a.remove(); });
        logCharge(s, "copy");
        return;
      }
      if (e.target.closest("[data-stmt-wa]")) logCharge(s, "whatsapp");
    });
  }

  // ------------------------------------------------------------------ "Recebi"
  function payForm(s, it) {
    const lessons = it.lessons.map(l => '<label class="check"><input type="checkbox" data-ch-item="lesson" value="' + esc(l.lesson_id) + '" data-amount="' + Number(l.amount) + '" checked> ' +
      esc(cap(day(l.starts_at))) + " · " + esc(KIND[l.kind] || "Aula") + " · " + money(l.amount) + "</label>").join("");
    const pkgs = it.packages.map(p => '<label class="check"><input type="checkbox" data-ch-item="package" value="' + esc(p.package_id) + '" data-amount="' + Number(p.outstanding) + '" checked> ' +
      "Pacote de " + esc(p.lessons_purchased) + " aulas · " + money(p.outstanding) + "</label>").join("");
    return '<form class="ch-pay form" id="chPayForm" novalidate><p class="sub-title">O que ' + esc(String(s.name).split(" ")[0]) + " pagou</p>" + lessons + pkgs +
      '<label>Forma de pagamento<select id="chMethod"></select></label><label id="chInstWrap" hidden>Parcelas<select id="chInst"></select></label><p id="chQuote" class="pay-quote" hidden></p>' +
      '<div class="request-actions"><button type="button" class="secondary" data-ch-pay-cancel>Cancelar</button><button type="submit" class="primary" id="chPayGo">Confirmar</button></div></form>';
  }
  let payCtl = null;
  const checkedTotal = () => [...document.querySelectorAll("#chPayForm [data-ch-item]:checked")].reduce((t, x) => t + Number(x.dataset.amount || 0), 0);
  function syncPayBtn() {
    const n = document.querySelectorAll("#chPayForm [data-ch-item]:checked").length, go = $("chPayGo");
    if (!go) return;
    go.disabled = !n; go.textContent = n ? "Confirmar " + money(checkedTotal()) : "Escolha o que foi pago";
    payCtl?.update();
  }
  function attachPay() {
    payCtl = window.KWMTPayments?.attach({ methodSelect: $("chMethod"), instWrap: $("chInstWrap"), instSelect: $("chInst"), quoteEl: $("chQuote"), amount: checkedTotal }) || null;
    if (!payCtl && $("chMethod")) $("chMethod").innerHTML = '<option value="pix|direct">Pix</option><option value="cash|direct">Dinheiro</option>';
    syncPayBtn();
  }
  async function submitPay(form) {
    const s = rows.find(x => x.student_id === openPay); if (!s) return;
    const lessonIds = [...form.querySelectorAll('[data-ch-item="lesson"]:checked')].map(x => x.value);
    const packages = [...form.querySelectorAll('[data-ch-item="package"]:checked')].map(x => ({ id: x.value, amount: Number(x.dataset.amount) }));
    const v = payCtl ? payCtl.values() : (() => { const [method, channel] = String($("chMethod").value || "pix|direct").split("|"); return { method, channel: channel || "direct", installments: 1 }; })();
    const go = $("chPayGo"); go.disabled = true; go.textContent = "Registrando...";
    let total = 0, done = 0;
    try {
      if (lessonIds.length) {
        const r = await rpc("record_student_payment", { p_student_id: s.student_id, p_lesson_ids: lessonIds, p_method: v.method, p_channel: v.channel, p_installments: v.installments });
        total += Number(r?.amount || 0); done += Number(r?.lessons || 0);
      }
      for (const p of packages) {
        await rpc("record_package_payment", { p_package_id: p.id, p_amount: p.amount, p_method: v.method, p_channel: v.channel, p_installments: v.installments });
        total += p.amount; done += 1;
      }
      toast("Recebido de " + String(s.name).split(" ")[0] + ": " + money(total) + ".");
      openPay = null;
      document.dispatchEvent(new CustomEvent("kwmt:payments-changed"));
      await load();
    } catch (e) {
      toast("Não foi possível registrar: " + messageOf(e) + (done ? " (parte já foi registrada)" : ""));
      if (done) { openPay = null; await load(); } else { go.disabled = false; syncPayBtn(); }
    }
  }

  // ------------------------------------------------------------------ eventos
  document.addEventListener("click", async e => {
    const t = e.target;
    const st = t.closest("[data-ch-stmt]");
    if (st) {
      const s = rows.find(x => x.student_id === st.dataset.chStmt); if (!s) return;
      st.disabled = true; try { await openStatement(s); } finally { st.disabled = false; }
      return;
    }
    const wa = t.closest("[data-ch-whats]");
    if (wa) {
      const s = rows.find(x => x.student_id === wa.dataset.chWhats); if (!s) return;
      await ensureSettings();
      const phone = String(s.phone || "").replace(/\D/g, "");
      window.open("https://wa.me/" + (phone || "") + "?text=" + encodeURIComponent(message(s)), "_blank", "noopener");
      logCharge(s, "whatsapp");
      return;
    }
    const cp = t.closest("[data-ch-copy]");
    if (cp) {
      const s = rows.find(x => x.student_id === cp.dataset.chCopy); if (!s) return;
      await ensureSettings();
      try { await navigator.clipboard.writeText(message(s)); toast("Mensagem copiada. Cole na conversa com o aluno."); logCharge(s, "copy"); }
      catch (_) { window.prompt("Copie a mensagem:", message(s)); logCharge(s, "copy"); }
      return;
    }
    const pay = t.closest("[data-ch-pay]");
    if (pay) { openPay = openPay === pay.dataset.chPay ? null : pay.dataset.chPay; render(); return; }
    if (t.closest("[data-ch-pay-cancel]")) { openPay = null; render(); }
  });
  document.addEventListener("change", e => { if (e.target.closest?.("#chPayForm [data-ch-item]")) syncPayBtn(); });
  document.addEventListener("submit", e => { if (e.target.id === "chPayForm") { e.preventDefault(); submitPay(e.target); } });
  $("chSearch")?.addEventListener("input", render);
  $("chIncludeScheduled")?.addEventListener("change", () => { openPay = null; render(); });
  document.addEventListener("kwmt:tab", e => { if (e.detail === "charges") load(); });
  ["kwmt:payments-changed", "kwmt:students-changed", "kwmt:lessons-changed"].forEach(ev =>
    document.addEventListener(ev, () => { if ($("charges").classList.contains("active")) load(); }));
  window.KWMTCharges = Object.freeze({ load, message: s => message(s), statementRows, drawStatement, TPL });
})();
