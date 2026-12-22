// Testes do Gemini sem rede: um "fetch" falso imita a rota chat/completions do Google.
import { assert, assertEquals, assertMatch, assertStringIncludes } from "./asserts.ts";
import { runTurn } from "../core.ts";
import { SAY_CONFIG, pickProvider } from "../config.ts";
import { fromChatResponse, geminiCaller, toChatBody } from "../gemini.ts";
import type { Db, Query } from "../tools.ts";

const NOW = new Date("2026-12-20T15:30:00Z");
const SCHOOL = "11111111-1111-1111-1111-111111111111";
const cfg = { ...SAY_CONFIG, model: "gemini-teste", timeoutMs: 3000, openaiCallTimeoutMs: 2000, toolTimeoutMs: 500 };

const db: Db = {
  async rpc(name) {
    if (name === "get_owner_dashboard") return { received_month: 1500, received_total: 9000, expenses_month: 200, expenses_total: 900, balance: 4000, teacher_paid: 700, teacher_due: 350, package_alerts: [], expenses: [] };
    return null;
  },
  async query(_t: string, _q: Query) { return []; },
};

type Sent = { url: string; headers: Record<string, string>; body: Record<string, unknown> };
function fakeFetch(...replies: { status?: number; json?: unknown; text?: string }[]) {
  const sent: Sent[] = [];
  const f = (async (url: string, init: RequestInit) => {
    sent.push({ url, headers: init.headers as Record<string, string>, body: JSON.parse(String(init.body)) });
    const r = replies.shift() ?? { status: 500, text: "sem resposta" };
    const status = r.status ?? 200;
    return new Response(r.json !== undefined ? JSON.stringify(r.json) : (r.text ?? ""), { status });
  }) as unknown as typeof fetch;
  return { f, sent };
}
const chatText = (t: string) => ({ choices: [{ message: { role: "assistant", content: t } }], usage: { prompt_tokens: 120, completion_tokens: 15 } });
const chatTool = (name: string, args: unknown, sig = "SIG-123") => ({
  choices: [{ message: { role: "assistant", content: null, tool_calls: [{ id: "fc_1", type: "function", function: { name, arguments: JSON.stringify(args) }, extra_content: { google: { thought_signature: sig } } }] } }],
  usage: { prompt_tokens: 300, completion_tokens: 25 },
});
const turn = (history: { role: "user" | "assistant"; content: string }[], f: typeof fetch, models = ["gemini-teste"]) =>
  runTurn({ history, schoolId: SCHOOL, schoolName: "Escola HD", userName: "Hideki", now: NOW },
    { callModel: geminiCaller("CHAVE-FALSA", models, 4000, f), db, config: cfg });

Deno.test("gemini: conversa simples com o pedido no formato certo", async () => {
  const { f, sent } = fakeFetch({ json: chatText("Oi, Hideki! Tudo bem por aí?") });
  const r = await turn([{ role: "user", content: "oi" }], f);
  assertEquals(r.status, "ok");
  assertEquals(r.reply, "Oi, Hideki! Tudo bem por aí?");
  assertEquals(r.inputTokens, 120);
  const s = sent[0];
  assertStringIncludes(s.url, "generativelanguage.googleapis.com/v1beta/openai/chat/completions");
  assertEquals(s.headers.Authorization, "Bearer CHAVE-FALSA");
  assertEquals(s.body.model, "gemini-teste");
  const msgs = s.body.messages as Record<string, unknown>[];
  assertEquals(msgs[0].role, "system");
  assertStringIncludes(String(msgs[0].content), "Escola HD");
  assertEquals(msgs[1], { role: "user", content: "oi" });
  assertEquals(s.body.tool_choice, "auto");
  const tools = s.body.tools as { function: { name: string; parameters: Record<string, unknown> } }[];
  assert(tools.length >= 10, "manda as ferramentas");
  assert(!JSON.stringify(tools).includes("additionalProperties"), "sem additionalProperties");
  // nada de campos que só a OpenAI entende
  assert(!("store" in s.body) && !("include" in s.body) && !("input" in s.body), "sem campos da Responses API");
});

Deno.test("gemini: usa ferramenta e devolve a assinatura de pensamento igual", async () => {
  const { f, sent } = fakeFetch(
    { json: chatTool("get_financial_summary", { month: "2026-12" }) },
    { json: chatText("Em dezembro entraram R$ 1.500,00.") },
  );
  const r = await turn([{ role: "user", content: "quanto entrou este mês?" }], f);
  assertEquals(r.status, "ok");
  assertEquals(r.tools, ["get_financial_summary"]);
  assertMatch(r.reply, /1\.500/);
  const msgs = sent[1].body.messages as Record<string, unknown>[];
  const assistant = msgs.find(m => m.role === "assistant" && Array.isArray(m.tool_calls)) as { tool_calls: Record<string, unknown>[] };
  assert(assistant, "mensagem do modelo volta no histórico");
  assertEquals((assistant.tool_calls[0].extra_content as { google: { thought_signature: string } }).google.thought_signature, "SIG-123");
  const tool = msgs.find(m => m.role === "tool") as Record<string, unknown>;
  assertEquals(tool.tool_call_id, "fc_1");
  assertStringIncludes(String(tool.content), "1500");
  assertEquals(r.inputTokens, 420);
});

Deno.test("gemini: última rodada desliga ferramentas", () => {
  const b = toChatBody({ instructions: "x", input: [{ role: "user", content: "oi" }], tools: [{ type: "function", name: "a", description: "d", parameters: { type: "object", properties: {}, additionalProperties: false } }], tool_choice: "none" }, "m", 100);
  assertEquals(b.tool_choice, "none");
  assertEquals((b.tools as { function: { parameters: unknown } }[])[0].function.parameters, { type: "object", properties: {} });
});

Deno.test("gemini: chamada sem id ganha um id", () => {
  const r = fromChatResponse({ choices: [{ message: { content: "", tool_calls: [{ type: "function", function: { name: "x", arguments: "{}" } }] } }] });
  const call = (r.output ?? []).find(o => o.type === "function_call") as Record<string, unknown>;
  assert(typeof call.call_id === "string" && (call.call_id as string).length > 4);
  const msg = (r.output ?? [])[0].message as { tool_calls: { id: string }[] };
  assertEquals(msg.tool_calls[0].id, call.call_id);
});

Deno.test("gemini: modelo inexistente → tenta o de reserva e guarda o que funcionou", async () => {
  const { f, sent } = fakeFetch(
    { status: 404, text: "models/gemini-x is not found" },
    { json: chatText("Oi!") },
    { json: chatText("De novo!") },
  );
  const call = geminiCaller("K", ["gemini-x", "gemini-flash-latest"], 1000, f);
  const r1 = await runTurn({ history: [{ role: "user", content: "oi" }], schoolId: SCHOOL, schoolName: "E", userName: "H", now: NOW }, { callModel: call, db, config: cfg });
  assertEquals(r1.reply, "Oi!");
  await runTurn({ history: [{ role: "user", content: "oi" }], schoolId: SCHOOL, schoolName: "E", userName: "H", now: NOW }, { callModel: call, db, config: cfg });
  assertEquals(sent.map(s => s.body.model), ["gemini-x", "gemini-flash-latest", "gemini-flash-latest"]);
});

Deno.test("gemini: sobrecarga (503) tenta de novo e depois troca de modelo", async () => {
  const busy = { status: 503, text: '{"error":{"code":503,"message":"This model is currently experiencing high demand.","status":"UNAVAILABLE"}}' };
  const { f, sent } = fakeFetch(busy, busy, { json: chatText("Agora foi!") });
  const call = geminiCaller("K", ["gemini-a", "gemini-b"], 1000, f, 5);
  const r = await runTurn({ history: [{ role: "user", content: "oi" }], schoolId: SCHOOL, schoolName: "E", userName: "H", now: NOW }, { callModel: call, db, config: cfg });
  assertEquals(r.reply, "Agora foi!");
  assertEquals(sent.map(s => s.body.model), ["gemini-a", "gemini-a", "gemini-b"]);
});

Deno.test("gemini: sobrecarga em todos vira mensagem clara", async () => {
  const busy = { status: 503, text: "UNAVAILABLE" };
  const { f, sent } = fakeFetch(busy, busy, busy, busy);
  const call = geminiCaller("K", ["gemini-a", "gemini-b"], 1000, f, 5);
  const r = await runTurn({ history: [{ role: "user", content: "oi" }], schoolId: SCHOOL, schoolName: "E", userName: "H", now: NOW }, { callModel: call, db, config: cfg });
  assertEquals(r.status, "error");
  assertStringIncludes(r.error ?? "", "sobrecarregado");
  assertEquals(sent.length, 4);
});

Deno.test("gemini: chave errada e limite viram mensagens claras", async () => {
  const bad = await turn([{ role: "user", content: "oi" }], fakeFetch({ status: 400, text: "API key not valid. Please pass a valid API key." }).f);
  assertEquals(bad.status, "error");
  assertStringIncludes(bad.error ?? "", "Chave do Gemini inválida");
  const lim = await turn([{ role: "user", content: "oi" }], fakeFetch({ status: 429, text: "RESOURCE_EXHAUSTED" }).f);
  assertStringIncludes(lim.error ?? "", "limitando");
});

Deno.test("escolha da IA pela chave que existe", () => {
  const env = (o: Record<string, string>) => (n: string) => o[n];
  assertEquals(pickProvider(env({})), null);
  assertEquals(pickProvider(env({ GEMINI_API_KEY: "g" }))?.provider, "gemini");
  assertEquals(pickProvider(env({ OPENAI_API_KEY: "o" }))?.provider, "openai");
  assertEquals(pickProvider(env({ GEMINI_API_KEY: "g", OPENAI_API_KEY: "o" }))?.provider, "gemini");
  assertEquals(pickProvider(env({ GEMINI_API_KEY: "g", OPENAI_API_KEY: "o", SAY_PROVIDER: "openai" }))?.key, "o");
  assertEquals(pickProvider(env({ GEMINI_API_KEY: "  " })), null);
});
