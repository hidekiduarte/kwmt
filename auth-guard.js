/* KWMT — proteção do painel do proprietário. Usa o núcleo comum (kwmt-core.js):
   sem sessão vai para o login; professor e aluno vão para os seus portais. */
(() => {
  "use strict";
  if (!window.KWMT) { location.replace("./login.html"); return; }
  window.KWMT_OWNER = window.KWMT.guard("owner").then((app) => {
    document.body.style.visibility = "visible";
    return app;
  }).catch((error) => {
    console.error("[KWMT] proteção do painel:", error);
    document.body.innerHTML = '<main style="min-height:100vh;display:grid;place-items:center;padding:24px;font:16px system-ui;text-align:center"><section><h1>KWMT</h1><p id="g"></p><a href="./login.html">Ir para o login</a></section></main>';
    document.getElementById("g").textContent = window.KWMT.message(error);
    document.body.style.visibility = "visible";
  });
})();
