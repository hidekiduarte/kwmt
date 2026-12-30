/* Página do Gustavo: partes interativas (quiz, contagem da trip, fotos ampliadas, cartões que reagem). */
(() => {
  "use strict";
  const calm = matchMedia("(prefers-reduced-motion: reduce)").matches;
  const fine = matchMedia("(hover: hover) and (pointer: fine)").matches;
  const WHATS = "5512978130938";
  const wa = t => "https://wa.me/" + WHATS + "?text=" + encodeURIComponent(t);

  /* ===== 1. Quiz "Qual aula combina com você?" ===== */
  const quiz = document.getElementById("quiz");
  if (quiz) {
    const steps = [...quiz.querySelectorAll(".qz-step")];
    const bar = quiz.querySelector(".qz-bar i");
    const out = quiz.querySelector(".qz-result");
    const ans = {};
    let at = 0;
    const go = i => {
      at = i;
      steps.forEach((s, k) => { s.hidden = k !== i; });
      out.hidden = i < steps.length;
      bar.style.width = Math.round((Math.min(i, steps.length) / steps.length) * 100) + "%";
      quiz.querySelector(".qz-back").hidden = i === 0;
      quiz.querySelector(".qz-count").textContent = i < steps.length ? "Pergunta " + (i + 1) + " de " + steps.length : "Pronto!";
    };
    const RESULT = () => {
      const kid = ans.quem === "crianca", fam = ans.quem === "familia";
      const lvl = ans.nivel, obj = ans.obj;
      let title, text, tag;
      if (obj === "competir") { title = "Treino de performance"; tag = "Para quem quer pódio"; text = "Análise de ondas em vídeo, posicionamento e estratégia de bateria, com o mesmo método que leva o Renan e o Pedro às finais."; }
      else if (lvl === "nunca") { title = kid ? "Primeira aula · criança" : fam ? "Primeira aula em família" : "Primeira aula de surf"; tag = "Do zero ao primeiro drop"; text = "Teoria na areia, aquecimento e prática no mar com o instrutor do lado o tempo todo. Prancha e lycra por nossa conta."; }
      else if (lvl === "empe") { title = kid ? "Aula de evolução · criança" : "Aula de evolução"; tag = "Da espuma para a onda verde"; text = "Remada, leitura do mar e posição na prancha corrigidas para você sair da espuma e começar a pegar onda de verdade."; }
      else { title = "Aula de manobras"; tag = "Seu surf filmado e revisto"; text = "Vídeo onda a onda, correção de base e consultoria de prancha para destravar as manobras."; }
      if (obj === "diversao" && lvl !== "nunca" && obj !== "competir") tag = "Mais ondas, mais diversão";
      const msg = "Oi! Fiz o teste no site: " + title + " (" + ({ nunca: "nunca surfei", empe: "já fico em pé", onda: "já pego onda" })[lvl] + ", " + ({ adulto: "adulto", crianca: "criança", familia: "família/grupo" })[ans.quem] + "). Quero saber horários! 🤙";
      out.querySelector(".qz-tag").textContent = tag;
      out.querySelector(".qz-title").textContent = title;
      out.querySelector(".qz-text").textContent = text;
      out.querySelector(".qz-wa").href = wa(msg);
      window.KWMTTrack?.("gustavo-lucas", "landing_quiz_done");
    };
    quiz.addEventListener("click", e => {
      const opt = e.target.closest(".qz-opt");
      if (opt) {
        const step = opt.closest(".qz-step");
        step.querySelectorAll(".qz-opt").forEach(o => o.setAttribute("aria-pressed", String(o === opt)));
        ans[step.dataset.key] = opt.dataset.v;
        opt.classList.add("pop");
        setTimeout(() => { opt.classList.remove("pop"); if (at + 1 >= steps.length) RESULT(); go(at + 1); }, calm ? 0 : 260);
        return;
      }
      if (e.target.closest(".qz-back")) go(Math.max(0, at - 1));
      if (e.target.closest(".qz-again")) { Object.keys(ans).forEach(k => delete ans[k]); quiz.querySelectorAll(".qz-opt").forEach(o => o.setAttribute("aria-pressed", "false")); go(0); }
    });
    go(0);
  }

  /* ===== 2. Contagem regressiva da próxima surf trip ===== */
  const cd = document.getElementById("tripCount");
  const trips = window.GL_TRIPS || [];
  if (cd && trips[0]) {
    const t = trips[0], target = new Date(t.date + "T07:00:00-03:00").getTime();
    cd.querySelector(".tc-place").textContent = t.place;
    const pad = n => String(n).padStart(2, "0");
    const tick = () => {
      let s = Math.max(0, Math.floor((target - Date.now()) / 1000));
      const d = Math.floor(s / 86400); s %= 86400;
      const h = Math.floor(s / 3600); s %= 3600;
      const m = Math.floor(s / 60); s %= 60;
      cd.querySelector("[data-u=d]").textContent = d;
      cd.querySelector("[data-u=h]").textContent = pad(h);
      cd.querySelector("[data-u=m]").textContent = pad(m);
      cd.querySelector("[data-u=s]").textContent = pad(s);
    };
    tick(); setInterval(tick, 1000);
    cd.hidden = false;
    const [y, mo, da] = t.date.split("-");
    cd.querySelector(".tc-go").href = wa("Oi! Vi a contagem no site e quero garantir minha vaga na surf trip pra " + t.place + " (saída " + da + "/" + mo + "/" + y + "). 🤙");
  }

  /* ===== 3. Cartões que inclinam e brilham com o mouse ===== */
  if (fine && !calm) {
    const sel = ".ath-gal figure,.does .card,.dates li a,.pillar,.icard,.qz-opt,.sgrid li";
    document.addEventListener("pointermove", e => {
      const el = e.target.closest(sel);
      document.querySelectorAll(".tilt-on").forEach(o => { if (o !== el) { o.classList.remove("tilt-on"); o.style.transform = ""; } });
      if (!el) return;
      const r = el.getBoundingClientRect(), x = (e.clientX - r.left) / r.width, y = (e.clientY - r.top) / r.height;
      const k = el.matches(".ath-gal figure") ? 8 : 5;
      el.classList.add("tilt-on");
      el.style.setProperty("--gx", (x * 100).toFixed(1) + "%");
      el.style.setProperty("--gy", (y * 100).toFixed(1) + "%");
      el.style.transform = "perspective(800px) rotateX(" + ((0.5 - y) * k).toFixed(2) + "deg) rotateY(" + ((x - 0.5) * k).toFixed(2) + "deg) translateY(-3px)";
    }, { passive: true });
    document.addEventListener("pointerleave", () => document.querySelectorAll(".tilt-on").forEach(o => { o.classList.remove("tilt-on"); o.style.transform = ""; }));
    /* botões vermelhos "magnéticos" */
    document.querySelectorAll(".btn:not(.gold)").forEach(b => {
      b.addEventListener("pointermove", e => { const r = b.getBoundingClientRect(); b.style.translate = ((e.clientX - r.left - r.width / 2) * 0.18).toFixed(1) + "px " + ((e.clientY - r.top - r.height / 2) * 0.25).toFixed(1) + "px"; });
      b.addEventListener("pointerleave", () => { b.style.translate = ""; });
    });
  }

  /* ===== 4. Aparecer ao rolar (para quem não tem a animação principal) ===== */
  if (!calm && "IntersectionObserver" in window) {
    const io = new IntersectionObserver(es => es.forEach(en => { if (en.isIntersecting) { en.target.classList.add("in"); io.unobserve(en.target); } }), { rootMargin: "0px 0px -10% 0px" });
    document.querySelectorAll(".ath-gal figure,.qz-card,.trip-count").forEach((el, i) => { el.classList.add("rise"); el.style.transitionDelay = (i % 3) * 90 + "ms"; io.observe(el); });
  }
})();
