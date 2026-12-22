// KWMT · SAY — configuração central do cérebro (modelo, limites, preços).
// Dois "cérebros" possíveis, escolhidos pela chave que existir no servidor:
//   GEMINI_API_KEY → Gemini (Google), tem nível grátis;  OPENAI_API_KEY → OpenAI.
// Se as duas existirem, vale o segredo SAY_PROVIDER ("gemini" ou "openai"); sem ele, usa o Gemini.
// Para trocar o modelo, mude GEMINI_MODEL ou SAY_MODEL no Supabase (sem novo deploy).
// Nada aqui é segredo; as chaves ficam só nos segredos do Supabase.

const env = (name: string): string | undefined => {
  try { return Deno.env.get(name) ?? undefined; } catch { return undefined; }
};
const num = (name: string, fallback: number): number => {
  const v = Number(env(name));
  return Number.isFinite(v) && v > 0 ? v : fallback;
};

export type Provider = "gemini" | "openai";

/** Qual IA usar, pela chave que existe. null = nenhuma ligada. */
export function pickProvider(get: (n: string) => string | undefined = env): { provider: Provider; key: string } | null {
  const g = get("GEMINI_API_KEY")?.trim(), o = get("OPENAI_API_KEY")?.trim();
  const pref = (get("SAY_PROVIDER") ?? "").toLowerCase();
  if (g && o) return pref === "openai" ? { provider: "openai", key: o } : { provider: "gemini", key: g };
  if (g) return { provider: "gemini", key: g };
  if (o) return { provider: "openai", key: o };
  return null;
}

export const GEMINI_CONFIG = {
  // Gemini Flash: rápido, bom com ferramentas, tem nível gratuito. Os de reserva entram se o primeiro não existir.
  models: [env("GEMINI_MODEL") ?? "gemini-3.5-flash", "gemini-flash-latest", "gemini-2.5-flash"],
  maxOutputTokens: num("GEMINI_MAX_OUTPUT_TOKENS", 4000), // o "pensamento" do Gemini conta aqui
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
