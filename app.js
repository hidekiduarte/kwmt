/* KWMT — navegação, SAY e calculadora de preços.
 * Nenhum dado de negócio é guardado no aparelho: tudo vem do Supabase
 * (supabase-lessons.js, calendar.js e owner.js). Assim o app mostra o mesmo
 * conteúdo em qualquer celular ou computador.
 */
const $ = id => document.getElementById(id);
const money = n => new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(Number(n) || 0);
function toast(text) {
  const el = $("toast");
  if (!el) return;
  el.textContent = text;
  el.style.display = "block";
  clearTimeout(toast.timer);
  toast.timer = setTimeout(() => { el.style.display = "none"; }, 2600);
}

// Dados antigos gravados só neste aparelho (versão anterior) não são mais usados.
try { localStorage.removeItem("kwmt_say_v1"); } catch (_) { /* navegador sem storage */ }

function go(tab) {
  document.querySelectorAll(".view").forEach(x => x.classList.toggle("active", x.id === tab));
  document.querySelectorAll("nav button[data-tab]").forEach(x => x.classList.toggle("active", x.dataset.tab === tab));
  // Áreas que ficam no "Mais" acendem o botão Mais
  const more = document.getElementById("navMore");
  if (more) more.classList.toggle("active", !!document.querySelector('#moreSheet [data-tab="' + tab + '"]'));
  document.querySelectorAll("#moreSheet [data-tab]").forEach(x => x.classList.toggle("active", x.dataset.tab === tab));
  closeMore();
  window.scrollTo(0, 0);
  document.dispatchEvent(new CustomEvent("kwmt:tab", { detail: tab }));
}
// Menu "Mais" (Aluguel, Pacotes, Vitrine, SAY, Ajustes): folha que sobe de baixo.
function openMore() {
  const sheet = document.getElementById("moreSheet");
  if (!sheet) return;
  sheet.hidden = false;
  requestAnimationFrame(() => sheet.classList.add("open"));
  document.getElementById("navMore")?.setAttribute("aria-expanded", "true");
  sheet.querySelector(".more-grid button")?.focus();
}
function closeMore() {
  const sheet = document.getElementById("moreSheet");
  if (!sheet || sheet.hidden) return;
  sheet.classList.remove("open");
  sheet.hidden = true;
  document.getElementById("navMore")?.setAttribute("aria-expanded", "false");
}
document.getElementById("navMore")?.addEventListener("click", () => {
  const sheet = document.getElementById("moreSheet");
  if (sheet && !sheet.hidden) closeMore(); else openMore();
});
document.querySelectorAll("[data-more-close]").forEach(b => b.addEventListener("click", () => { closeMore(); document.getElementById("navMore")?.focus(); }));
document.addEventListener("keydown", e => { if (e.key === "Escape") closeMore(); });
document.querySelectorAll("[data-tab]").forEach(b => b.addEventListener("click", () => {
  go(b.dataset.tab);
  // Atalhos que levam a um bloco dos Ajustes já abrem o bloco.
  const group = b.dataset.open && document.getElementById(b.dataset.open);
  if (group) { group.open = true; if (typeof group.scrollIntoView === "function") group.scrollIntoView({ block: "start" }); }
}));

// Cada aba mostra um momento da mesma onda no topo (imagens em scenes/).
// Cada aba tem a sua paisagem de fundo (scene.js + scenes/v2).
const SCENE_BY_TAB = { home: "home", calendar: "agenda", school: "school", private: "private", rental: "booking",
  finance: "finance", say: "say", settings: "settings", showcase: "showcase" };
document.addEventListener("kwmt:tab", e => {
  window.KWMTScene?.set(SCENE_BY_TAB[e.detail] || "home");
  const header = $("sceneHeader");
  if (header) header.classList.toggle("compact", e.detail !== "home");
});

// ---------------------------------------------------------------- SAY
async function say(question) {
  const s = question.toLowerCase();
  if (s.includes("oi") || s.includes("olá") || s.includes("ola")) return "Olá! Eu sou a SAY. O que você gostaria de consultar?";
  if (!window.KWMTOwner) return "Ainda estou carregando os dados da escola. Tente de novo em instantes.";
  const d = await window.KWMTOwner.getDashboard();
  if (!d) return "Não consegui acessar os dados da escola agora. Verifique a conexão e tente novamente.";
  if (s.includes("alert") || s.includes("restante") || s.includes("aula") || s.includes("pacote")) {
    const a = d.package_alerts || [];
    return a.length
      ? "Pacotes com poucos créditos livres: " + a.map(x => x.student + " (" + x.available + ")").join(", ") + "."
      : "Nenhum pacote está com três créditos livres ou menos.";
  }
  if (s.includes("recebeu") || s.includes("receita") || s.includes("fatur")) {
    return "Neste mês a escola recebeu " + money(d.received_month) + ". No total, " + money(d.received_total) +
      ". Saldo depois de repasses pagos e despesas: " + money(d.balance) + ".";
  }
  if (s.includes("professor") || s.includes("pagar") || s.includes("repasse")) {
    return "Faltam " + money(d.teacher_due) + " em repasses a professores. Já foram pagos " + money(d.teacher_paid) + ".";
  }
  if (s.includes("despesa") || s.includes("gasto")) {
    return "Despesas no mês: " + money(d.expenses_month) + ". Total lançado: " + money(d.expenses_total) + ".";
  }
  return "Posso consultar alertas de pacotes, receita recebida, despesas e valores a pagar aos professores.";
}
async function answer() {
  const input = $("sayInput");
  const q = input ? input.value.trim() : "";
  if (!q) return;
  $("sayStatus").textContent = "SAY está consultando...";
  const reply = await say(q);
  $("sayReply").textContent = reply;
  $("sayStatus").textContent = "SAY respondeu";
  if ("speechSynthesis" in window) {
    const u = new SpeechSynthesisUtterance(reply);
    u.lang = "pt-BR";
    speechSynthesis.cancel();
    speechSynthesis.speak(u);
  }
}
if ($("sendSay")) $("sendSay").onclick = answer;
if ($("sayInput")) $("sayInput").addEventListener("keydown", e => { if (e.key === "Enter") answer(); });
document.querySelectorAll("[data-question]").forEach(b => { b.onclick = () => { $("sayInput").value = b.dataset.question; answer(); }; });
if ($("mic")) $("mic").onclick = () => {
  const SR = window.SpeechRecognition || window.webkitSpeechRecognition;
  if (!SR) { toast("Ditado por voz não disponível neste navegador."); return; }
  const rec = new SR();
  rec.lang = "pt-BR";
  rec.onresult = e => { $("sayInput").value = e.results[0][0].transcript; answer(); };
  rec.onerror = () => toast("Não consegui ouvir. Tente novamente.");
  rec.start();
};

// ---------------------------------------------------------------- calculadora Mercado Pago
function updateRentalPricing() {
  if (!$("mpPixFee")) return;
  const pixFee = Math.max(0, Math.min(99, Number($("mpPixFee").value) || 0)) / 100;
  const cardFee = Math.max(0, Math.min(99, Number($("mpCardFee").value) || 0)) / 100;
  const fmtPrice = v => money(Math.round((v + Number.EPSILON) * 100) / 100);
  [["Hour", "rentalHourBase"], ["Day", "rentalDayBase"]].forEach(([key, id]) => {
    const base = Math.max(0, Number($(id).value) || 0);
    const pixNet = base * (1 - pixFee);
    const card = cardFee < 1 ? pixNet / (1 - cardFee) : 0;
    $("rental" + key + "Pix").textContent = fmtPrice(base);
    $("rental" + key + "Card").textContent = cardFee < 1 ? fmtPrice(card) : "Taxa inválida";
  });
  const sample = Math.max(0, Number($("rentalHourBase").value) || 0) * (1 - pixFee);
  $("pricingNetNote").textContent = "Recebimento líquido estimado no Pix: " + fmtPrice(sample) +
    " por hora. O preço do cartão é calculado para aproximar esse mesmo líquido. Taxas editáveis; confirme as condições da sua conta Mercado Pago.";
}
["rentalHourBase", "rentalDayBase", "mpPixFee", "mpCardFee"].forEach(id => { if ($(id)) $(id).addEventListener("input", updateRentalPricing); });
updateRentalPricing();

if ("serviceWorker" in navigator && location.protocol.startsWith("http")) navigator.serviceWorker.register("./sw.js").catch(() => {});

// Datas iniciais dos formulários da Escolinha.
["packageDate", "schoolDate"].forEach(id => { if ($(id) && !$(id).value) $(id).value = new Date().toLocaleDateString("en-CA"); });
