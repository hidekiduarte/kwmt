// KWMT · SAY — conversa com o Gemini (Google) pela rota compatível com OpenAI (chat/completions).
// O laço da SAY (core.ts) fala o formato da OpenAI Responses API; aqui traduzimos ida e volta,
// sem mudar nada no laço nem nas ferramentas. A chave fica só no segredo GEMINI_API_KEY.
//
// Detalhe importante do Gemini 3: as chamadas de ferramenta trazem uma "assinatura de pensamento"
// (extra_content.google.thought_signature) que precisa voltar igual na rodada seguinte. Por isso a
// mensagem do modelo é guardada inteira (item "chat_message") e devolvida sem alteração.

import { ModelError, type CallModel, type ModelRequest, type ModelResponse } from "./core.ts";

const BASE = "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions";

type ChatMessage = Record<string, unknown>;
type ToolCall = { id?: string; type?: string; function?: { name?: string; arguments?: string }; [k: string]: unknown };

// Gemini aceita JSON Schema, mas tira campos que algumas versões recusam
function cleanSchema(s: unknown): unknown {
  if (Array.isArray(s)) return s.map(cleanSchema);
  if (!s || typeof s !== "object") return s;
  const out: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(s as Record<string, unknown>)) {
    if (k === "additionalProperties" || k === "strict") continue;
    out[k] = cleanSchema(v);
  }
  return out;
}

/** Formato Responses (usado pelo laço) → corpo chat/completions do Gemini. */
export function toChatBody(body: ModelRequest, model: string, maxTokens: number): Record<string, unknown> {
  const messages: ChatMessage[] = [];
  if (typeof body.instructions === "string" && body.instructions) messages.push({ role: "system", content: body.instructions });
  for (const item of (body.input as Record<string, unknown>[] | undefined) ?? []) {
    if (item.type === "chat_message") messages.push(item.message as ChatMessage);
    else if (item.type === "function_call") continue; // já está dentro da chat_message
    else if (item.type === "function_call_output") messages.push({ role: "tool", tool_call_id: item.call_id, content: String(item.output ?? "") });
    else if ((item.role === "user" || item.role === "assistant") && typeof item.content === "string") messages.push({ role: item.role, content: item.content });
  }
  const tools = ((body.tools as Record<string, unknown>[] | undefined) ?? []).map(t => ({
    type: "function",
    function: { name: t.name, description: t.description, parameters: cleanSchema(t.parameters) },
  }));
  const out: Record<string, unknown> = { model, messages, max_tokens: maxTokens, reasoning_effort: "low" };
  if (tools.length) {
    out.tools = tools;
    out.tool_choice = body.tool_choice === "none" ? "none" : "auto";
  }
  return out;
}

/** Resposta chat/completions do Gemini → formato Responses (usado pelo laço). */
export function fromChatResponse(data: Record<string, unknown>): ModelResponse {
  const choice = ((data.choices as Record<string, unknown>[] | undefined) ?? [])[0] ?? {};
  const msg = { ...((choice.message as ChatMessage | undefined) ?? {}) };
  msg.role = "assistant";
  const calls = Array.isArray(msg.tool_calls) ? (msg.tool_calls as ToolCall[]) : [];
  // garante um id para cada chamada (o resultado precisa apontar para ela)
  calls.forEach((c, i) => { if (!c.id) c.id = "call_" + i + "_" + Math.random().toString(36).slice(2, 8); });
  if (!calls.length) delete msg.tool_calls;
  const text = typeof msg.content === "string" ? msg.content.trim() : "";
  const usage = (data.usage as Record<string, number> | undefined) ?? {};
  return {
    output: [
      { type: "chat_message", message: msg },
      ...calls.map(c => ({ type: "function_call", call_id: c.id, name: c.function?.name ?? "", arguments: c.function?.arguments ?? "{}" })),
    ],
    output_text: text,
    usage: { input_tokens: usage.prompt_tokens ?? 0, output_tokens: usage.completion_tokens ?? 0 },
  };
}

/** Chamada real ao Gemini. Se o modelo não existir ou estiver sobrecarregado, tenta de novo e passa para os de reserva. */
export function geminiCaller(apiKey: string, models: string[], maxTokens: number, fetcher: typeof fetch = fetch, retryDelayMs = 900): CallModel {
  let working: string | null = null;
  const sleep = (ms: number, signal: AbortSignal) => new Promise<void>((res, rej) => {
    const t = setTimeout(res, ms);
    signal.addEventListener("abort", () => { clearTimeout(t); rej(new ModelError("Pergunta interrompida.")); }, { once: true });
  });
  return async (body, signal) => {
    const list = working ? [working, ...models.filter(m => m !== working)] : models;
    let lastStatus = 0, busy = false;
    for (const model of list) {
      for (let attempt = 0; attempt < 2; attempt++) {
        const r = await fetcher(BASE, {
          method: "POST",
          headers: { "Authorization": "Bearer " + apiKey, "Content-Type": "application/json" },
          body: JSON.stringify(toChatBody(body, model, maxTokens)),
          signal,
        });
        if (r.ok) { working = model; return fromChatResponse(await r.json()); }
        const text = await r.text().catch(() => "");
        lastStatus = r.status;
        // sobrecarga passageira do Google: espera um pouco e tenta de novo; na 2ª vez, vai para o próximo modelo
        if (r.status === 503 || r.status === 500 || r.status === 502 || r.status === 504 || /UNAVAILABLE|overloaded|high demand/i.test(text)) {
          busy = true;
          if (attempt === 0) { await sleep(retryDelayMs, signal); continue; }
          break;
        }
        if (r.status === 404 || (r.status === 400 && /model/i.test(text) && /not found|not supported|unknown|invalid/i.test(text))) break;
        if (r.status === 401 || r.status === 403 || /api key not valid|API_KEY_INVALID|permission/i.test(text)) throw new ModelError("Chave do Gemini inválida no servidor.");
        if (r.status === 429) throw new ModelError("O Gemini está limitando as chamadas agora (limite grátis do dia ou por minuto). Tente em instantes.");
        throw new ModelError("Gemini respondeu " + r.status + ": " + text.slice(0, 200));
      }
    }
    if (busy) throw new ModelError("O Gemini está sobrecarregado agora (muita gente usando ao mesmo tempo). Tente de novo em instantes.");
    throw new ModelError("Nenhum modelo do Gemini disponível (" + lastStatus + ").");
  };
}
