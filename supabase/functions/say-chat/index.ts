// KWMT · SAY — Edge Function `say-chat`.
// POST { message: string, conversation_id?: uuid }  (cabeçalho Authorization: Bearer <JWT do Supabase>)
// 1) confere o JWT e a pessoa; 2) say_begin_turn confere dono/escola/cota e grava a pergunta;
// 3) conversa com a IA (Gemini ou OpenAI) usando ferramentas de leitura (sempre com o token da pessoa, nunca service_role);
// 4) say_finish_turn grava a resposta e o consumo. As chaves só existem aqui (segredos GEMINI_API_KEY / OPENAI_API_KEY).

import { createClient, type SupabaseClient } from "npm:@supabase/supabase-js@2";
import { GEMINI_CONFIG, SAY_CONFIG, pickProvider } from "./config.ts";
import { openAiCaller, runTurn } from "./core.ts";
import { geminiCaller } from "./gemini.ts";
import type { Db, Query } from "./tools.ts";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json; charset=utf-8" } });
const log = (event: string, data: Record<string, unknown>) => console.log(JSON.stringify({ fn: "say-chat", event, ...data }));

export function supabaseDb(client: SupabaseClient): Db {
  return {
    async rpc(name, args) {
      const { data, error } = await client.rpc(name, args ?? {});
      if (error) throw error;
      return data;
    },
    async query(table: string, q: Query) {
      // deno-lint-ignore no-explicit-any
      let b: any = client.from(table).select(q.select);
      for (const [k, v] of Object.entries(q.eq ?? {})) b = b.eq(k, v);
      for (const [k, v] of Object.entries(q.gte ?? {})) b = b.gte(k, v);
      for (const [k, v] of Object.entries(q.lt ?? {})) b = b.lt(k, v);
      for (const [k, v] of Object.entries(q.lte ?? {})) b = b.lte(k, v);
      for (const [k, v] of Object.entries(q.ilike ?? {})) b = b.ilike(k, v);
      for (const [k, v] of Object.entries(q.in ?? {})) b = b.in(k, v);
      for (const k of q.isNull ?? []) b = b.is(k, null);
      for (const k of q.notNull ?? []) b = b.not(k, "is", null);
      if (q.order) b = b.order(q.order.column, { ascending: q.order.ascending !== false });
      b = b.limit(Math.min(q.limit ?? 100, 500));
      const { data, error } = await b;
      if (error) throw error;
      return data ?? [];
    },
  };
}

const friendly = (e: unknown): string => {
  const m = e && typeof e === "object" && "message" in e ? String((e as { message: unknown }).message) : String(e);
  return m.slice(0, 300);
};

Deno.serve(async req => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json(405, { error: "Use POST." });
  const started = Date.now();

  const url = Deno.env.get("SUPABASE_URL");
  const anon = Deno.env.get("SUPABASE_ANON_KEY") ?? Deno.env.get("SUPABASE_PUBLISHABLE_KEY");
  const jwt = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  if (!url || !anon) return json(500, { error: "Servidor sem configuração do Supabase." });
  if (!jwt) return json(401, { error: "Entre na sua conta para usar a SAY." });

  let body: { message?: unknown; conversation_id?: unknown; check?: unknown; voice?: unknown };
  try { body = await req.json(); } catch { return json(400, { error: "Pedido inválido." }); }

  const client = createClient(url, anon, {
    global: { headers: { Authorization: "Bearer " + jwt } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: who, error: authError } = await client.auth.getUser(jwt);
  if (authError || !who?.user) return json(401, { error: "Sessão expirada. Entre de novo." });

  const brain = pickProvider();
  const modelName = brain?.provider === "gemini" ? GEMINI_CONFIG.models[0] : SAY_CONFIG.model;
  // "check": o app pergunta se a IA está ligada, sem gastar cota
  if (body.check === true) return json(200, { ready: !!brain, provider: brain?.provider ?? null, model: brain ? modelName : null });
  if (!brain) return json(503, { error: "A SAY com IA ainda não foi ligada: falta configurar a chave da IA (Gemini ou OpenAI) no servidor.", code: "not_configured" });

  const message = typeof body.message === "string" ? body.message : "";
  const conversationId = typeof body.conversation_id === "string" && /^[0-9a-f-]{36}$/i.test(body.conversation_id) ? body.conversation_id : null;

  // 1) dono, escola, cota e memória
  const { data: begin, error: beginError } = await client.rpc("say_begin_turn", { p_conversation_id: conversationId, p_text: message });
  if (beginError) {
    const msg = friendly(beginError);
    const status = /limite|seguidas/i.test(msg) ? 429 : /dono da escola|Entre na sua conta|desligada/i.test(msg) ? 403 : 400;
    log("refused", { user: who.user.id, status, reason: msg });
    return json(status, { error: msg, code: status === 429 ? "limit" : "refused" });
  }
  const b = begin as { usage_id: number; conversation_id: string; school_id: string; school_name: string; user_name: string; history: { role: "user" | "assistant"; content: string }[]; remaining_today: number };

  // 2) conversa com o modelo e ferramentas
  const result = await runTurn(
    { history: b.history, schoolId: b.school_id, schoolName: b.school_name, userName: b.user_name, voice: body.voice === true },
    {
      callModel: brain.provider === "gemini" ? geminiCaller(brain.key, GEMINI_CONFIG.models, GEMINI_CONFIG.maxOutputTokens) : openAiCaller(brain.key),
      db: supabaseDb(client), signal: req.signal,
      config: { ...SAY_CONFIG, model: modelName },
    },
  );
  const duration = Date.now() - started;
  // Gemini no nível grátis não cobra; o custo estimado só vale para a OpenAI
  const cost = brain.provider === "gemini" ? 0 : (result.inputTokens * SAY_CONFIG.priceInputPerM + result.outputTokens * SAY_CONFIG.priceOutputPerM) / 1e6;

  // 3) grava resposta e consumo
  const { error: finishError } = await client.rpc("say_finish_turn", {
    p_usage_id: b.usage_id, p_reply: result.status === "ok" ? result.reply : null,
    p_cards: result.cards.length ? result.cards : null, p_tools: result.tools, p_model: result.model,
    p_input_tokens: result.inputTokens, p_output_tokens: result.outputTokens, p_tool_calls: result.toolCalls,
    p_duration_ms: duration, p_status: req.signal.aborted ? "stopped" : result.status, p_error: result.error ?? null,
  });
  log(result.status, {
    user: who.user.id, school: b.school_id, usage: b.usage_id, provider: brain.provider, model: result.model, rounds: result.rounds,
    tools: result.tools, tool_calls: result.toolCalls, in: result.inputTokens, out: result.outputTokens,
    usd: Number(cost.toFixed(5)), ms: duration, error: result.error ?? null, finish_error: finishError ? friendly(finishError) : null,
  });

  if (result.status !== "ok") {
    return json(502, { error: (result.error ?? "A SAY não conseguiu responder.").replace(/\s*\(.*\)$/, ""), code: "model_error", conversation_id: b.conversation_id });
  }
  return json(200, {
    conversation_id: b.conversation_id, reply: result.reply, cards: result.cards, tools: result.tools,
    remaining_today: b.remaining_today,
  });
});
