// KWMT · SAY — configuração central do cérebro (modelo, limites, preços).
// Para trocar o modelo, mude o segredo SAY_MODEL no Supabase (sem novo deploy).
// Nada aqui é segredo; a chave da OpenAI fica só no segredo OPENAI_API_KEY.

const env = (name: string): string | undefined => {
  try { return Deno.env.get(name) ?? undefined; } catch { return undefined; }
};
const num = (name: string, fallback: number): number => {
  const v = Number(env(name));
  return Number.isFinite(v) && v > 0 ? v : fallback;
};

export const SAY_CONFIG = {
  // GPT-6.1 Terra: bom raciocínio com ferramentas, rápido e barato (US$ 1 / 1M entrada, US$ 5 / 1M saída).
  model: env("SAY_MODEL") ?? "gpt-6.1-terra",
  // "low" basta para perguntas de gestão; "medium" pensa mais (mais lento e caro).
  reasoningEffort: env("SAY_REASONING") ?? "low",
  maxOutputTokens: num("SAY_MAX_OUTPUT_TOKENS", 1500),
  maxModelRounds: 5,          // idas e voltas com o modelo por pergunta
  maxToolCallsPerTurn: 8,     // ferramentas por pergunta (evita laço infinito)
  timeoutMs: num("SAY_TIMEOUT_MS", 50000),
  openaiCallTimeoutMs: 30000,
  toolTimeoutMs: 12000,
  toolResultMaxChars: 14000,  // corta resultados enormes antes de mandar ao modelo
  // preços em US$ por 1M tokens, só para o registro de custo estimado
  priceInputPerM: num("SAY_PRICE_INPUT", 1.0),
  priceOutputPerM: num("SAY_PRICE_OUTPUT", 5.0),
  timeZone: "America/Sao_Paulo",
};

export type SayConfig = typeof SAY_CONFIG;
