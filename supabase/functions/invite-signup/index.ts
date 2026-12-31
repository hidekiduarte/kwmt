// KWMT · Edge Function `invite-signup` — entrar pelo convite sem precisar abrir e-mail de confirmação.
// POST { code, email, password, name? } → { status: "created" | "confirmed" | "exists", kind } ou { error }.
// Sem login (verify_jwt desligado): quem chama ainda não tem conta. Só cria ou confirma conta quando o
// convite vale e o e-mail é exatamente o do convite (conferido no banco por invite_signup_check).
// A chave de serviço é a que o Supabase injeta no servidor; nunca vai para o navegador.

import { createClient } from "npm:@supabase/supabase-js@2";
import { handle } from "./core.ts";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json; charset=utf-8" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json(405, { error: "Use POST." });
  const url = Deno.env.get("SUPABASE_URL"), key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !key) return json(500, { error: "Servidor sem configuração." });
  const admin = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
  let body: unknown = null;
  try { body = await req.json(); } catch { return json(400, { error: "Pedido inválido." }); }
  try {
    const r = await handle(body, {
      async check(code, email) {
        const { data, error } = await admin.rpc("invite_signup_check", { p_code: code, p_email: email });
        if (error) throw error;
        return data;
      },
      async createUser(u) {
        const { error } = await admin.auth.admin.createUser(u);
        if (error) throw error;
      },
      async confirmUser(id, password) {
        const { error } = await admin.auth.admin.updateUserById(id, { password, email_confirm: true });
        if (error) throw error;
      },
    });
    console.log(JSON.stringify({ fn: "invite-signup", status: r.status, result: r.body.status ?? "erro" }));
    return json(r.status, r.body);
  } catch (e) {
    const msg = String((e as Error)?.message ?? e);
    console.log(JSON.stringify({ fn: "invite-signup", event: "falha", msg: msg.slice(0, 200) }));
    if (/already (been )?registered|already exists/i.test(msg)) return json(200, { status: "exists" });
    if (/password/i.test(msg)) return json(400, { error: "Essa senha não foi aceita. Use pelo menos 8 caracteres, misturando letras e números." });
    return json(500, { error: "Não foi possível criar a conta agora. Tente de novo em instantes." });
  }
});
