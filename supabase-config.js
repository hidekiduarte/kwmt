// Ambiente de integração: Supabase STAGING.
// Chave publishable é pública; nunca inserir service_role/secret key neste arquivo.
// Esta configuração existe somente na branch feature/integracao-supabase.
window.KWMT_SUPABASE_CONFIG = {
  url: "https://lttjqhnwaerwaqxuhgyh.supabase.co",
  publishableKey: "sb_publishable_fKdKQ8ydovJAFWyAFwTKtQ_ahYBjEDn"
};

// Uma conexão só por página: todas as partes do painel (agenda, aulas, pacotes...) passam a usar
// o mesmo cliente do Supabase. Antes cada parte criava o seu, e todos tentavam renovar o mesmo
// login ao mesmo tempo, o que podia derrubar a sessão sozinho.
(function () {
  var lib = window.supabase;
  if (!lib || typeof lib.createClient !== "function" || lib.__kwmtShared) return;
  var original = lib.createClient, cache = {};
  var shared = function (url, key, options) {
    var persist = !(options && options.auth && options.auth.persistSession === false);
    var id = url + "|" + key + "|" + persist;
    if (!cache[id]) cache[id] = original.call(lib, url, key, options);
    return cache[id];
  };
  window.supabase = Object.assign({}, lib, { createClient: shared, __kwmtShared: true });
})();
