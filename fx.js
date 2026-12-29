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
    press("button, .btn, a.primary", el => {
      animate(el, { scale: 0.96 }, { duration: 0.12 });
      return () => animate(el, { scale: 1 }, { type: "spring", stiffness: 520, damping: 22 });
    });
  });

  window.KWMTfx = { revealTitle, revealBlocks, revealSection };
})();
