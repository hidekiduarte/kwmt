/* KWMT — configuração do banco oficial.
   Banco único da plataforma: Supabase "kwmt-sistema-staging" (lttjqhnwaerwaqxuhgyh).
   Proprietário, professor, aluno, login, agenda, pacotes e financeiro usam este projeto.
   A chave abaixo é a chave PUBLICÁVEL (pública por natureza). Nunca coloque
   chaves secretas (sb_secret_ / service_role) em arquivos do site. */
window.KWMT_SUPABASE_CONFIG = Object.freeze({
  url: "https://lttjqhnwaerwaqxuhgyh.supabase.co",
  publishableKey: "sb_publishable_fKdKQ8ydovJAFWyAFwTKtQ_ahYBjEDn",
  projectRef: "lttjqhnwaerwaqxuhgyh",
  // Endereços oficiais do site. Fora deles (preview da Vercel, localhost) o site
  // continua no MESMO banco oficial, mas mostra um aviso de "versão de teste".
  officialHosts: ["hidekiduarte.github.io"],
  timezone: "America/Sao_Paulo"
});
