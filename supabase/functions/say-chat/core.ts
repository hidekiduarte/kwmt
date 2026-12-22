// KWMT · SAY — o laço de conversa com o modelo (OpenAI Responses API) e as ferramentas.
// Sem dependência de rede própria: recebe `callModel` e `db` prontos, o que permite testar com falsos.

import { SAY_CONFIG, type SayConfig } from "./config.ts";
import { buildInstructions } from "./prompt.ts";
import { TOOL_DEFS, runTool, spDate, type Card, type Db } from "./tools.ts";

export type ModelRequest = Record<string, unknown>;
export type ModelResponse = {
  output?: Record<string, unknown>[];
  output_text?: string;
  usage?: { input_tokens?: number; output_tokens?: number };
  error?: unknown;
  status?: string;
};
export type CallModel = (body: ModelRequest, signal: AbortSignal) => Promise<ModelResponse>;

export type TurnInput = {
  history: { role: "user" | "assistant"; content: string }[];
  schoolId: string;
  schoolName: string;
  userName: string;
  now?: Date;
  voice?: boolean;  // a resposta vai ser lida em voz alta
};
export type TurnResult = {
  reply: string;
  cards: Card[];
  tools: string[];
  toolCalls: number;
  inputTokens: number;
  outputTokens: number;
  rounds: number;
  model: string;
  status: "ok" | "error";
  error?: string;
};

export class ModelError extends Error {}

const WEEKDAYS = ["domingo", "segunda-feira", "terça-feira", "quarta-feira", "quinta-feira", "sexta-feira", "sábado"];

function textOf(resp: ModelResponse): string {
  if (typeof resp.output_text === "string" && resp.output_text.trim()) return resp.output_text.trim();
  const parts: string[] = [];
  for (const item of resp.output || []) {
    if (item.type === "message" && Array.isArray(item.content)) {
      for (const c of item.content as Record<string, unknown>[]) {
        if ((c.type === "output_text" || c.type === "text") && typeof c.text === "string") parts.push(c.text);
      }
    }
  }
  return parts.join("\n").trim();
}

export async function runTurn(input: TurnInput, deps: { callModel: CallModel; db: Db; config?: SayConfig; signal?: AbortSignal }): Promise<TurnResult> {
  const cfg = deps.config ?? SAY_CONFIG;
  const now = input.now ?? new Date();
  const today = spDate(now);
  const sp = new Date(now.getTime() - 3 * 3600e3);
  const instructions = buildInstructions({
    schoolName: input.schoolName, userName: input.userName,
    today: today.split("-").reverse().join("/"), weekday: WEEKDAYS[sp.getUTCDay()],
    nowTime: sp.toISOString().slice(11, 16), voice: input.voice === true,
  });

  const cards: Card[] = [];
  const toolsUsed: string[] = [];
  let toolCalls = 0, inputTokens = 0, outputTokens = 0, rounds = 0;
  const ctx = { db: deps.db, schoolId: input.schoolId, now, cards };
  const conversation: Record<string, unknown>[] = input.history
    .filter(m => m && (m.role === "user" || m.role === "assistant") && typeof m.content === "string" && m.content.trim())
    .slice(-20)
    .map(m => ({ role: m.role, content: m.content }));

  const deadline = AbortSignal.timeout(cfg.timeoutMs);
  const signal = deps.signal ? AbortSignal.any([deps.signal, deadline]) : deadline;

  const base = {
    model: cfg.model,
    instructions,
    tools: TOOL_DEFS,
    max_output_tokens: cfg.maxOutputTokens,
    reasoning: { effort: cfg.reasoningEffort },
    store: false,
    include: ["reasoning.encrypted_content"],
  };

  try {
    while (true) {
      rounds++;
      const lastRound = rounds >= cfg.maxModelRounds || toolCalls >= cfg.maxToolCallsPerTurn;
      const body: ModelRequest = { ...base, input: conversation };
      if (lastRound) body.tool_choice = "none";
      const callSignal = AbortSignal.any([signal, AbortSignal.timeout(cfg.openaiCallTimeoutMs)]);
      const resp = await deps.callModel(body, callSignal);
      inputTokens += resp.usage?.input_tokens ?? 0;
      outputTokens += resp.usage?.output_tokens ?? 0;
      const output = Array.isArray(resp.output) ? resp.output : [];
      const calls = output.filter(i => i.type === "function_call");

      if (!calls.length || lastRound) {
        const reply = textOf(resp);
        if (!reply) throw new ModelError("O modelo não devolveu texto.");
        return { reply, cards, tools: toolsUsed, toolCalls, inputTokens, outputTokens, rounds, model: cfg.model, status: "ok" };
      }

      // devolve ao modelo tudo o que ele produziu (inclui o raciocínio cifrado) + o resultado de cada ferramenta
      conversation.push(...output);
      for (const call of calls) {
        const name = String(call.name ?? "");
        let result: { output: string; ok: boolean };
        if (toolCalls >= cfg.maxToolCallsPerTurn) {
          result = { output: JSON.stringify({ erro: "Limite de consultas desta pergunta atingido. Responda com o que já tem." }), ok: false };
        } else {
          toolCalls++;
          if (!toolsUsed.includes(name)) toolsUsed.push(name);
          result = await runTool(ctx, name, String(call.arguments ?? ""), cfg.toolResultMaxChars, cfg.toolTimeoutMs);
        }
        conversation.push({ type: "function_call_output", call_id: call.call_id, output: result.output });
      }
      if (signal.aborted) throw new ModelError(deadline.aborted ? "A SAY demorou demais para responder." : "Pergunta interrompida.");
    }
  } catch (e) {
    const aborted = signal.aborted;
    const msg = aborted
      ? (deadline.aborted ? "A SAY demorou demais para responder. Tente uma pergunta mais curta." : "Pergunta interrompida.")
      : e instanceof ModelError ? e.message : "Não consegui falar com a inteligência artificial agora.";
    return {
      reply: "", cards, tools: toolsUsed, toolCalls, inputTokens, outputTokens, rounds, model: cfg.model, status: "error",
      error: msg + (e instanceof Error && !(e instanceof ModelError) && !aborted ? " (" + e.message.slice(0, 160) + ")" : ""),
    };
  }
}

// ------------------------------------------------------------------ chamada real à OpenAI (Responses API)
export function openAiCaller(apiKey: string): CallModel {
  return async (body, signal) => {
    const send = (b: ModelRequest) => fetch("https://api.openai.com/v1/responses", {
      method: "POST",
      headers: { "Authorization": "Bearer " + apiKey, "Content-Type": "application/json" },
      body: JSON.stringify(b),
      signal,
    });
    let r = await send(body);
    if (r.status === 400) {
      // alguns modelos não aceitam raciocínio cifrado/esforço: tenta de novo sem esses campos
      const text = await r.text();
      if (/reasoning|include|encrypted/i.test(text)) {
        const { include: _i, reasoning: _r, ...rest } = body;
        r = await send(rest);
      } else throw new ModelError("OpenAI recusou o pedido (400): " + text.slice(0, 200));
    }
    if (r.status === 401) throw new ModelError("Chave da OpenAI inválida no servidor.");
    if (r.status === 429) throw new ModelError("A OpenAI está limitando as chamadas agora (limite ou saldo). Tente em instantes.");
    if (!r.ok) throw new ModelError("OpenAI respondeu " + r.status + ".");
    return await r.json() as ModelResponse;
  };
}
