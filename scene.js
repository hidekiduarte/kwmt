/* KWMT — paisagem de fundo em tela cheia (só visual).
 * Cria atrás do conteúdo duas camadas de imagem que se alternam com
 * transição suave quando a cena muda. A imagem vertical (celular) ou
 * horizontal (computador) é escolhida pelo CSS (pasta scenes/v2).
 * Cena inicial: <body data-scene="..."> (padrão "home").
 * Trocar: window.KWMTScene.set("agenda").
 */
(() => {
  "use strict";
  const SCENES = ["home", "agenda", "school", "private", "finance", "say", "settings", "login", "booking", "showcase", "tdawn", "tgold", "tblue"];
  const root = document.createElement("div");
  root.className = "scene-bg";
  root.setAttribute("aria-hidden", "true");
  root.innerHTML = '<div class="scene-layer"></div><div class="scene-layer"></div><div class="scene-shade"></div>';
  document.body.insertBefore(root, document.body.firstChild);
  document.body.classList.add("has-scene");
  const layers = root.querySelectorAll(".scene-layer");
  let front = 0, current = null;

  function set(name) {
    if (!SCENES.includes(name) || name === current) return;
    current = name;
    document.body.dataset.scene = name;
    const next = layers[1 - front], prev = layers[front];
    next.dataset.scene = name;
    // força o navegador a aplicar a imagem antes de iniciar a transição
    void next.offsetWidth;
    next.classList.add("show");
    prev.classList.remove("show");
    front = 1 - front;
  }

  set(document.body.dataset.scene || "home");
  window.KWMTScene = Object.freeze({ set, get: () => current, list: SCENES.slice() });
})();
