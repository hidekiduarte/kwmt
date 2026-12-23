// KWMT · Edge Function `teacher-push` — envia para o celular os avisos dos professores.
// GET  ?key=public → { publicKey } (chave pública para o celular se inscrever; não é segredo).
// POST {}          → envia os avisos pendentes (chamada pelo banco a cada aviso novo e de 10 em 10 minutos).
// Sem login (verify_jwt desligado): a função só lê a fila do próprio banco e não recebe dados de fora,
// então chamá-la à toa não envia nada novo. Usa a chave de serviço que o Supabase injeta no servidor.

import { createClient } from "npm:@supabase/supabase-js@2";
import { ensureKeys, flush } from "./core.ts";
import { sendPush } from "./webpush.ts";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
};
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json; charset=utf-8" } });
const SUBJECT = Deno.env.get("PUSH_SUBJECT") ?? "mailto:contato@kwmt.app";

Deno.serve(async req => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  const url = Deno.env.get("SUPABASE_URL");
  const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !service) return json(500, { error: "Servidor sem configuração." });
  const db = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });
  const rpc = async (name: string, args?: Record<string, unknown>) => {
    const { data, error } = await db.rpc(name, args ?? {});
    if (error) throw new Error(name + ": " + error.message);
    return data;
  };
  try {
    if (req.method === "GET") {
      const keys = await ensureKeys(rpc);
      return json(200, { publicKey: keys.publicKey });
    }
    if (req.method !== "POST") return json(405, { error: "Use GET ou POST." });
    const result = await flush(rpc, (sub, payload, keys) => sendPush(sub, payload, keys, SUBJECT));
    console.log(JSON.stringify({ fn: "teacher-push", ...result }));
    return json(200, result);
  } catch (e) {
    console.log(JSON.stringify({ fn: "teacher-push", error: String((e as Error)?.message || e).slice(0, 300) }));
    return json(500, { error: "Não foi possível enviar agora." });
  }
});
