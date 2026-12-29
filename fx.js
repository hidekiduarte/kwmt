/* Animações compartilhadas do site (mesmo estilo da apresentação do Gustavo).
   Usa a biblioteca Motion (vendor/motion-15.0.3.js), que é a versão do Framer Motion para sites sem React.
   Tudo é só visual: não muda dados nem o funcionamento das telas.
   Desligado quando o aparelho pede menos movimento. */
(() => {
  const M = window.Motion;
  if (!M || matchMedia("(prefers-reduced-motion: reduce)").matches) return;
  const { animate, inView, stagger, press } = M;
  const ease = [0.16, 1, 0.3, 1];
  document.documentElement.classList.add("fx-on");

  // Títulos: cada palavra sobe de trás de uma "máscara", como na apresentação.
  function splitWords(el) {
    if (!el || el.dataset.fxSplit) return [];
    el.dataset.fxSplit = "1";
    const words = [];
    const walk = node => {
      [...node.childNodes].forEach(n => {
        if (n.nodeType === 3) {
          const parts = n.textContent.split(/(\s+)/);
          if (!n.textContent.trim()) return;
          const frag = document.createDocumentFragment();
          parts.forEach(p => {
            if (!p) return;
            if (/^\s+$/.test(p)) { frag.appendChild(document.createTextNode(p)); return; }
            const outer = document.createElement("span"); outer.className = "fx-w";
            const inner = document.createElement("span"); inner.className = "fx-wi"; inner.textContent = p;
            outer.appendChild(inner); frag.appendChild(outer); words.push(inner);
          });
          n.replaceWith(frag);
        } else if (n.nodeType === 1 && n.tagName !== "BR" && !n.classList.contains("fx-w")) walk(n);
      });
    };
    walk(el);
    return words;
  }
  function revealTitle(el, delay = 0) {
    const words = splitWords(el);
    if (words.length) animate(words, { y: ["110%", "0%"] }, { duration: 0.9, delay: stagger(0.05, { startDelay: delay }), ease });
  }

  // Blocos de uma tela entram em sequência.
  function revealBlocks(list, delay = 0) {
    const items = [...list].filter(e => e.offsetParent !== null);
    if (!items.length) return;
    animate(items, { opacity: [0, 1], y: [26, 0], filter: ["blur(3px)", "blur(0px)"] }, { duration: 0.8, delay: stagger(0.06, { startDelay: delay }), ease });
  }

  const TITLES = ".portal-hero h1,.heading h1,.hero h1,.login-card h1,.sc-hero h1,.pv-main h1";
  const BLOCKS = ":scope > *";

  function revealSection(sec) {
    sec.querySelectorAll(".panel").forEach(p => { p.dataset.fxSeen = "1"; });
    sec.querySelectorAll(TITLES).forEach((t, i) => revealTitle(t, 0.05 + i * 0.1));
    revealBlocks(sec.querySelectorAll(BLOCKS), 0.08);
  }

  // 1) Ao abrir a página
  addEventListener("DOMContentLoaded", () => {
    if (document.body.dataset.fx === "manual") return; // a página do Gustavo tem a própria sequência
    animate(".scene-brand,.login-brand,.sc-brand", { opacity: [0, 1], x: [-16, 0] }, { duration: 0.9, ease });
    document.querySelectorAll(".login-card").forEach(c => revealSection(c));
    document.querySelectorAll(".portal-hero,.view.active,.portal-section.active").forEach(revealSection);
    const shell = document.querySelector("main") || document.body;
    if (!document.querySelector(".portal-hero,.view.active,.portal-section.active,.login-card")) {
      revealBlocks(shell.children, 0.1);
      const h = shell.querySelector("h1"); if (h) revealTitle(h, 0.1);
    }
    // barras de navegação: só aparecem (sem mover), para não perder a centralização feita no CSS
    animate("nav[aria-label], .tp-nav, .portal-nav", { opacity: [0, 1] }, { duration: 0.9, delay: 0.3, ease });

    // 2) Ao trocar de aba: a tela nova entra com a mesma sequência
    const mo = new MutationObserver(muts => muts.forEach(m => {
      const el = m.target;
      if (el.classList.contains("active") && !m.oldValue?.split(" ").includes("active")) revealSection(el);
    }));
    document.querySelectorAll(".view,.portal-section").forEach(v => mo.observe(v, { attributes: true, attributeFilter: ["class"], attributeOldValue: true }));

    // 3) Cartões mais abaixo aparecem ao rolar
    document.querySelectorAll(".panel").forEach(p => {
      inView(p, () => { if (!p.dataset.fxSeen) { p.dataset.fxSeen = "1"; animate(p, { opacity: [0, 1], y: [20, 0] }, { duration: 0.8, ease }); } }, { amount: 0.1 });
    });

    // 4) Toque nos botões: afunda e volta com mola
    press("button:not(nav button), .btn, a.primary", el => {
      animate(el, { scale: 0.96 }, { duration: 0.12 });
      return () => animate(el, { scale: 1 }, { type: "spring", stiffness: 520, damping: 22 });
    });
  });


  // 5) Barras de navegação com reação "cartoon": amassa, estica, pula e solta faíscas
  const NAVBTN = 'nav[aria-label="Menu principal"] button, .tp-nav button, .portal-nav button';
  const COLORS = ["#FF3B4D", "#FFFFFF", "#7FB2FF", "#FFD166"];
  function burst(x, y, tc) {
    const ring = document.createElement("span"); ring.className = "fx-ring";
    if (tc) ring.style.borderColor = tc;
    Object.assign(ring.style, { left: x - 6 + "px", top: y - 6 + "px", width: "12px", height: "12px" });
    document.body.appendChild(ring);
    animate(ring, { scale: [0.4, 4.2], opacity: [0.9, 0] }, { duration: 0.5, ease: "easeOut" }).finished.then(() => ring.remove());
    for (let i = 0; i < 9; i++) {
      const d = document.createElement("span"); d.className = "fx-pop";
      d.style.setProperty("--c", tc && i % 2 === 0 ? tc : COLORS[i % COLORS.length]);
      Object.assign(d.style, { left: x - 3 + "px", top: y - 3 + "px" });
      document.body.appendChild(d);
      const a = (Math.PI * 2 * i) / 9 + Math.random() * 0.5, r = 26 + Math.random() * 22;
      animate(d, { x: [0, Math.cos(a) * r], y: [0, Math.sin(a) * r - 10], scale: [1.2, 0], opacity: [1, 0] }, { duration: 0.55 + Math.random() * 0.2, ease: [0.2, 0.8, 0.3, 1] }).finished.then(() => d.remove());
    }
  }
  document.addEventListener("click", e => {
    const btn = e.target.closest(NAVBTN);
    if (!btn) return;
    const r = btn.getBoundingClientRect();
    burst(r.left + r.width / 2, r.top + r.height / 2, getComputedStyle(btn).getPropertyValue("--tc").trim());
    // amassa e estica como desenho animado
    animate(btn, { scaleX: [1, 1.25, 0.9, 1.06, 1], scaleY: [1, 0.75, 1.15, 0.96, 1] }, { duration: 0.55, ease: "easeOut" });
    const icon = btn.querySelector("svg");
    if (icon) animate(icon, { y: [0, -9, 0, -3, 0], rotate: [0, -12, 8, 0] }, { duration: 0.6, ease: "easeOut" });
  });

  window.KWMTfx = { revealTitle, revealBlocks, revealSection };
})();
