// Testes da SAY sem rede: modelo falso + banco falso. Rodar: deno test supabase/functions/say-chat/test
import { assert, assertEquals, assertMatch, assertStringIncludes } from "./asserts.ts";
import { runTurn, type CallModel, type ModelRequest } from "../core.ts";
import { SAY_CONFIG } from "../config.ts";
import { runTool, TOOL_DEFS, type Db, type Query } from "../tools.ts";

const NOW = new Date("2026-12-20T15:30:00Z"); // 12:30 em São Paulo, domingo
const SCHOOL = "11111111-1111-1111-1111-111111111111";
const cfg = { ...SAY_CONFIG, model: "modelo-teste", timeoutMs: 3000, openaiCallTimeoutMs: 2000, toolTimeoutMs: 500 };

type Call = { kind: "rpc" | "query"; name: string; args: unknown };
function fakeDb(over: Partial<{ rpc: Record<string, unknown>; tables: Record<string, Record<string, unknown>[]>; fail: string }> = {}) {
  const calls: Call[] = [];
  const db: Db = {
    async rpc(name, args) {
      calls.push({ kind: "rpc", name, args });
      if (over.fail === name) throw new Error("fetch failed: ECONNRESET");
      if (over.rpc && name in over.rpc) return over.rpc[name];
      if (name === "get_owner_dashboard") return { received_month: 1500, received_total: 9000, expenses_month: 200, expenses_total: 900, balance: 4000, teacher_paid: 700, teacher_due: 350, package_alerts: [{ student: "Ana", available: 2 }], expenses: [] };
      if (name === "get_payment_fee_summary") return { fees_month: 12.5 };
      return null;
    },
    async query(table: string, q: Query) {
      calls.push({ kind: "query", name: table, args: q });
      if (over.fail === table) throw new Error("permission denied for table " + table);
      return over.tables?.[table] ?? [];
    },
  };
  return { db, calls };
}

const text = (t: string, usage = { input_tokens: 100, output_tokens: 20 }) => ({ output: [{ type: "message", content: [{ type: "output_text", text: t }] }], usage });
const fnCall = (name: string, args: unknown, id = "c1") => ({
  output: [{ type: "reasoning", id: "rs_1", encrypted_content: "xyz" }, { type: "function_call", call_id: id, name, arguments: typeof args === "string" ? args : JSON.stringify(args) }],
  usage: { input_tokens: 300, output_tokens: 30 },
});
function script(...responses: unknown[]) {
  const bodies: ModelRequest[] = [];
  const call: CallModel = async body => {
    bodies.push(structuredClone(body));
    const r = responses.shift();
    if (r instanceof Error) throw r;
    if (typeof r === "function") return await (r as () => Promise<never>)();
    return r as never;
  };
  return { call, bodies };
}
const turn = (history: { role: "user" | "assistant"; content: string }[], call: CallModel, db: Db, signal?: AbortSignal) =>
  runTurn({ history, schoolId: SCHOOL, schoolName: "Escola HD", userName: "Hideki", now: NOW }, { callModel: call, db, config: cfg, signal });

Deno.test("conversa simples: responde sem ferramentas e manda o pedido certo à OpenAI", async () => {
  const { db, calls } = fakeDb();
  const m = script(text("Olá, Hideki! Como posso ajudar?"));
  const r = await turn([{ role: "user", content: "oi" }], m.call, db);
  assertEquals(r.status, "ok");
  assertEquals(r.reply, "Olá, Hideki! Como posso ajudar?");
  assertEquals(calls.length, 0);
  const b = m.bodies[0];
  assertEquals(b.model, "modelo-teste");
  assertEquals(b.store, false);
  assertEquals((b.reasoning as { effort: string }).effort, cfg.reasoningEffort);
  assertEquals((b.tools as unknown[]).length, TOOL_DEFS.length);
  assertStringIncludes(String(b.instructions), "Escola HD");
  assertStringIncludes(String(b.instructions), "domingo, 20/12/2026, 12:30");
  assertStringIncludes(String(b.instructions), "Nunca invente");
  assertStringIncludes(String(b.instructions), "qualquer assunto");
  assert(!String(b.instructions).includes("RESPOSTA FALADA"), "sem voz, sem regras de fala");
});

Deno.test("modo voz: instruções pedem fala natural, curta e sem listas", async () => {
  const { db } = fakeDb();
  const m = script(text("Hoje você tem duas aulas, às nove e às onze."));
  await runTurn({ history: [{ role: "user", content: "agenda?" }], schoolId: SCHOOL, schoolName: "Escola HD", userName: "Hideki Duarte", now: NOW, voice: true },
    { callModel: m.call, db, config: cfg });
  const ins = String(m.bodies[0].instructions);
  assertStringIncludes(ins, "RESPOSTA FALADA");
  assertStringIncludes(ins, "Nada de listas");
  assertStringIncludes(ins, "(Hideki)");
  assertStringIncludes(ins, "no feminino");
});

Deno.test("pergunta financeira: chama a ferramenta, devolve o resultado ao modelo e soma tokens", async () => {
  const { db, calls } = fakeDb();
  const m = script(fnCall("get_financial_summary", { month: "2026-12" }), text("Em dezembro você recebeu R$ 1.500,00."));
  const r = await turn([{ role: "user", content: "quanto recebi este mês?" }], m.call, db);
  assertEquals(r.status, "ok");
  assertEquals(r.tools, ["get_financial_summary"]);
  assertEquals(r.toolCalls, 1);
  assertEquals(r.inputTokens, 400);
  assertEquals(r.outputTokens, 50);
  assert(calls.some(c => c.name === "get_owner_dashboard" && (c.args as { p_reference: string }).p_reference === "2026-12-01"));
  const second = m.bodies[1].input as Record<string, unknown>[];
  assert(second.some(i => i.type === "reasoning"), "raciocínio cifrado volta ao modelo");
  const out = second.find(i => i.type === "function_call_output")!;
  assertEquals(out.call_id, "c1");
  assertStringIncludes(String(out.output), "\"recebido_no_mes\":1500");
});

Deno.test("memória: o histórico da conversa vai junto", async () => {
  const { db } = fakeDb();
  const m = script(text("Em novembro foram R$ 900,00."));
  await turn([
    { role: "user", content: "quanto recebi em dezembro?" },
    { role: "assistant", content: "R$ 1.500,00." },
    { role: "user", content: "e no mês anterior?" },
  ], m.call, db);
  const input = m.bodies[0].input as { role: string; content: string }[];
  assertEquals(input.map(i => i.role), ["user", "assistant", "user"]);
  assertEquals(input[1].content, "R$ 1.500,00.");
});

Deno.test("dados inválidos: JSON quebrado, data errada e ferramenta inexistente viram erro para o modelo, sem derrubar a conversa", async () => {
  const { db } = fakeDb();
  const m = script(
    { output: [
      { type: "function_call", call_id: "a", name: "get_available_slots", arguments: "{data:" },
      { type: "function_call", call_id: "b", name: "get_available_slots", arguments: JSON.stringify({ date: "20/12/2026" }) },
      { type: "function_call", call_id: "c", name: "apagar_tudo", arguments: "{}" },
    ], usage: {} },
    text("Não consegui consultar com essa data."),
  );
  const r = await turn([{ role: "user", content: "horários livres?" }], m.call, db);
  assertEquals(r.status, "ok");
  const outs = (m.bodies[1].input as Record<string, unknown>[]).filter(i => i.type === "function_call_output").map(i => String(i.output));
  assertStringIncludes(outs[0], "Argumentos inválidos");
  assertStringIncludes(outs[1], "AAAA-MM-DD");
  assertStringIncludes(outs[2], "Ferramenta desconhecida");
});

Deno.test("sem laço infinito: modelo que só pede ferramentas é parado e obrigado a responder", async () => {
  const { db } = fakeDb();
  const responses: unknown[] = [];
  for (let i = 0; i < 10; i++) responses.push(fnCall("get_package_alerts", {}, "x" + i));
  const m = script(...responses.slice(0, cfg.maxModelRounds - 1), text("Resumo com o que tenho."));
  const r = await turn([{ role: "user", content: "alertas" }], m.call, db);
  assertEquals(r.status, "ok");
  assert(r.rounds <= cfg.maxModelRounds);
  assert(r.toolCalls <= cfg.maxToolCallsPerTurn);
  assertEquals(m.bodies.at(-1)!.tool_choice, "none");
});

Deno.test("limite de ferramentas por pergunta", async () => {
  const { db } = fakeDb();
  const many = { output: Array.from({ length: 12 }, (_, i) => ({ type: "function_call", call_id: "k" + i, name: "get_package_alerts", arguments: "{}" })), usage: {} };
  const m = script(many, text("ok"));
  const r = await turn([{ role: "user", content: "x" }], m.call, db);
  assertEquals(r.toolCalls, cfg.maxToolCallsPerTurn);
  const outs = (m.bodies[1].input as Record<string, unknown>[]).filter(i => i.type === "function_call_output");
  assertEquals(outs.length, 12);
  assertStringIncludes(String(outs.at(-1)!.output), "Limite de consultas");
});

Deno.test("falha do modelo: devolve erro amigável, sem resposta inventada", async () => {
  const { db } = fakeDb();
  const m = script(new Error("socket hang up"));
  const r = await turn([{ role: "user", content: "oi" }], m.call, db);
  assertEquals(r.status, "error");
  assertEquals(r.reply, "");
  assertMatch(r.error!, /Não consegui falar com a inteligência artificial/);
});

Deno.test("modelo sem texto conta como erro", async () => {
  const { db } = fakeDb();
  const r = await turn([{ role: "user", content: "oi" }], script({ output: [], usage: {} }).call, db);
  assertEquals(r.status, "error");
});

Deno.test("falha do Supabase: a ferramenta avisa o modelo e a conversa continua", async () => {
  const { db } = fakeDb({ fail: "get_owner_dashboard" });
  const m = script(fnCall("get_financial_summary", {}), text("O banco não respondeu agora, tente de novo."));
  const r = await turn([{ role: "user", content: "financeiro" }], m.call, db);
  assertEquals(r.status, "ok");
  const out = (m.bodies[1].input as Record<string, unknown>[]).find(i => i.type === "function_call_output")!;
  assertStringIncludes(String(out.output), "O banco não respondeu agora");
});

Deno.test("permissão negada no banco vira aviso claro", async () => {
  const { db } = fakeDb({ fail: "lessons" });
  const res = await runTool({ db, schoolId: SCHOOL, now: NOW, cards: [] }, "get_daily_schedule", "{}", 5000, 500);
  assertEquals(res.ok, false);
  assertStringIncludes(res.output, "Sem permissão");
});

Deno.test("tempo esgotado: a pergunta termina com aviso", async () => {
  const { db } = fakeDb();
  const slow: CallModel = (_b, signal) => new Promise((_, rej) => signal.addEventListener("abort", () => rej(new Error("aborted"))));
  const r = await runTurn({ history: [{ role: "user", content: "oi" }], schoolId: SCHOOL, schoolName: "E", userName: "U", now: NOW },
    { callModel: slow, db, config: { ...cfg, timeoutMs: 200, openaiCallTimeoutMs: 5000 } });
  assertEquals(r.status, "error");
  assertMatch(r.error!, /demorou demais/);
});

Deno.test("interromper: o app cancela e a SAY para", async () => {
  const { db } = fakeDb();
  const ctrl = new AbortController();
  const slow: CallModel = (_b, signal) => new Promise((_, rej) => signal.addEventListener("abort", () => rej(new Error("aborted"))));
  setTimeout(() => ctrl.abort(), 50);
  const r = await turn([{ role: "user", content: "oi" }], slow, db, ctrl.signal);
  assertEquals(r.status, "error");
  assertMatch(r.error!, /interrompida/);
});

Deno.test("isolamento: toda consulta a tabela filtra pela escola da pessoa", async () => {
  const { db, calls } = fakeDb({ tables: {
    students: [{ id: "s1", name: "Ana Souza", created_at: "2026-01-10T12:00:00Z" }],
    lessons: [{ id: "l1", starts_at: "2026-12-20T12:00:00Z", ends_at: "2026-12-20T13:00:00Z", status: "scheduled", students: { name: "Ana Souza" }, teachers: { name: "Allan" }, lesson_types: { name: "Avulsa", kind: "avulsa", duration_minutes: 60 }, school_locations: { location_name: "Praia" } }],
  } });
  const ctx = { db, schoolId: SCHOOL, now: NOW, cards: [] };
  for (const [name, args] of [["get_daily_schedule", {}], ["get_student_history", { student_name: "ana" }], ["get_expiring_packages", {}], ["get_pending_bookings", {}], ["get_school_performance", { months: 2 }]] as const) {
    await runTool(ctx, name, JSON.stringify(args), 20000, 1000);
  }
  const queries = calls.filter(c => c.kind === "query");
  assert(queries.length >= 8);
  for (const q of queries) assertEquals((q.args as Query).eq?.school_id, SCHOOL, "consulta sem escola: " + q.name);
});

Deno.test("agenda do dia: usa o dia de São Paulo e junta os alunos da turma", async () => {
  const { db, calls } = fakeDb({ tables: {
    lessons: [{ id: "g1", starts_at: "2026-12-20T12:00:00Z", ends_at: "2026-12-20T13:00:00Z", status: "scheduled", students: { name: "Ana" }, teachers: { name: "Allan" }, lesson_types: { name: "Grupo", kind: "grupo", duration_minutes: 60 }, school_locations: null }],
    lesson_group_students: [{ lesson_id: "g1", position: 1, students: { name: "Ana" } }, { lesson_id: "g1", position: 2, students: { name: "Bia" } }],
  } });
  const r = await runTool({ db, schoolId: SCHOOL, now: NOW, cards: [] }, "get_daily_schedule", "{}", 20000, 1000);
  const data = JSON.parse(r.output);
  assertEquals(data.de, "2026-12-20");
  assertEquals(data.aulas[0].inicio, "2026-12-20 09:00");
  assertEquals(data.aulas[0].alunos, ["Ana", "Bia"]);
  const q = calls.find(c => c.name === "lessons")!.args as Query;
  assertEquals(q.gte!.starts_at, "2026-12-20T00:00:00-03:00");
  assertEquals(q.lt!.starts_at, "2026-12-21T00:00:00-03:00");
});

Deno.test("relatório: create_report gera cartão com gráfico validado", async () => {
  const { db } = fakeDb();
  const m = script(
    fnCall("create_report", { title: "Receita por mês", items: [{ label: "Out", value: "R$ 1.000" }], chart: { type: "bar", labels: ["Out", "Nov", "Dez"], values: [1000, 1200, "x"] } }),
    fnCall("create_report", { title: "Professores", chart: { type: "line", labels: ["A", "B"], values: [10, 20] } }, "c2"),
    text("Veja os cartões."),
  );
  const r = await turn([{ role: "user", content: "relatório" }], m.call, db);
  assertEquals(r.cards.length, 2);
  assertEquals(r.cards[0].chart, undefined, "valor não numérico descarta o gráfico");
  assertEquals(r.cards[1].chart!.values, [10, 20]);
});

Deno.test("aluno pelo nome: prefere o nome exato e não expõe telefone", async () => {
  const { db } = fakeDb({ tables: {
    students: [{ id: "s1", name: "Ana Clara", created_at: "2026-01-01T12:00:00Z" }, { id: "s2", name: "Ana", created_at: "2026-02-01T12:00:00Z", phone: "48999" }],
    lessons: [{ starts_at: "2026-12-01T12:00:00Z", status: "completed", teachers: { name: "Allan" }, lesson_types: { name: "Avulsa" } }],
    student_packages: [{ lessons_purchased: 10, lessons_used: 4, contracted_amount: 1000, purchased_at: "2026-11-01T12:00:00Z", expires_at: null, status: "active" }],
  } });
  const r = await runTool({ db, schoolId: SCHOOL, now: NOW, cards: [] }, "get_student_history", JSON.stringify({ student_name: "ana" }), 20000, 1000);
  const data = JSON.parse(r.output);
  assertEquals(data.aluno, "Ana");
  assertEquals(data.outros_nomes_parecidos, ["Ana Clara"]);
  assertEquals(data.aulas_realizadas, 1);
  assert(!r.output.includes("48999"));
});

Deno.test("resultado grande é cortado antes de ir ao modelo", async () => {
  const big = Array.from({ length: 400 }, (_, i) => ({ starts_at: "2026-12-20T12:00:00Z", status: "pending", students: { name: "Aluno " + i }, teachers: { name: "Prof" }, created_at: "2026-12-19T12:00:00Z" }));
  const { db } = fakeDb({ tables: { booking_requests: big } });
  const r = await runTool({ db, schoolId: SCHOOL, now: NOW, cards: [] }, "get_pending_bookings", "{}", 2000, 1000);
  assert(r.output.length <= 2100);
  assertStringIncludes(r.output, "cortado");
});
