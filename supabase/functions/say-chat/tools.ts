// KWMT · SAY — ferramentas (somente leitura nesta versão).
// Cada ferramenta usa o banco COM O TOKEN DA PESSOA (RLS e funções do próprio KWMT):
// a IA nunca tem acesso direto ao banco e só enxerga o que o dono já enxerga no app.
// Toda consulta também filtra pela escola da pessoa (defesa extra).

export type Query = {
  select: string;
  eq?: Record<string, unknown>;
  gte?: Record<string, unknown>;
  lt?: Record<string, unknown>;
  lte?: Record<string, unknown>;
  ilike?: Record<string, string>;
  in?: Record<string, unknown[]>;
  isNull?: string[];
  notNull?: string[];
  order?: { column: string; ascending?: boolean };
  limit?: number;
};
export interface Db {
  rpc(name: string, args?: Record<string, unknown>): Promise<unknown>;
  query(table: string, q: Query): Promise<Record<string, unknown>[]>;
}
export type ToolContext = { db: Db; schoolId: string; now: Date; cards: Card[] };
export type Card = {
  title: string;
  summary?: string;
  items?: { label: string; value: string }[];
  chart?: { type: "bar" | "line"; labels: string[]; values: number[]; unit?: string };
};

// ------------------------------------------------------------------ datas (São Paulo, UTC-3 o ano todo)
const SP_OFFSET = "-03:00";
export const spDate = (d: Date): string => new Date(d.getTime() - 3 * 3600e3).toISOString().slice(0, 10);
const addDays = (iso: string, n: number): string => {
  const d = new Date(iso + "T12:00:00Z"); d.setUTCDate(d.getUTCDate() + n); return d.toISOString().slice(0, 10);
};
const isIsoDate = (v: unknown): v is string => typeof v === "string" && /^\d{4}-\d{2}-\d{2}$/.test(v) && !Number.isNaN(Date.parse(v));
const monthStart = (v: unknown, now: Date): string => {
  if (typeof v === "string" && /^\d{4}-\d{2}$/.test(v)) return v + "-01";
  if (isIsoDate(v)) return v.slice(0, 8) + "01";
  return spDate(now).slice(0, 8) + "01";
};
const prevMonth = (first: string, back: number): string => {
  const [y, m] = first.split("-").map(Number);
  const d = new Date(Date.UTC(y, m - 1 - back, 1));
  return d.toISOString().slice(0, 10);
};
const spTime = (iso: unknown): string => {
  if (typeof iso !== "string") return "";
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return "";
  return new Date(d.getTime() - 3 * 3600e3).toISOString().slice(0, 16).replace("T", " ");
};
const clampInt = (v: unknown, min: number, max: number, dflt: number): number => {
  const n = Math.trunc(Number(v));
  return Number.isFinite(n) ? Math.min(max, Math.max(min, n)) : dflt;
};
const name = (v: unknown): string | null => (v && typeof v === "object" && "name" in v ? String((v as { name: unknown }).name ?? "") || null : null);
const trimList = <T>(list: T[] | undefined | null, max: number): T[] => (Array.isArray(list) ? list.slice(0, max) : []);

const STATUS_PT: Record<string, string> = { scheduled: "agendada", completed: "realizada", cancelled: "cancelada" };

export class ToolError extends Error {}

// ------------------------------------------------------------------ definições para o modelo
const obj = (properties: Record<string, unknown>, required: string[] = []) => ({ type: "object", properties, required, additionalProperties: false });

export const TOOL_DEFS = [
  {
    type: "function", name: "get_daily_schedule",
    description: "Aulas marcadas, realizadas e canceladas da escola num dia ou em alguns dias seguidos (agenda), com horário, aluno(s), professor, tipo e local.",
    parameters: obj({
      date: { type: "string", description: "Dia inicial AAAA-MM-DD (padrão: hoje em São Paulo)." },
      days: { type: "integer", minimum: 1, maximum: 7, description: "Quantos dias a partir da data (1 a 7, padrão 1)." },
    }),
  },
  {
    type: "function", name: "get_financial_summary",
    description: "Resumo financeiro do mês: recebido no mês e no total, despesas, saldo, repasses a professores (pagos e a pagar), aluguéis, aulas avulsas sem pagamento e taxas de pagamento.",
    parameters: obj({ month: { type: "string", description: "Mês AAAA-MM (padrão: mês atual)." } }),
  },
  {
    type: "function", name: "get_teacher_payments",
    description: "Quanto cada professor tem a receber e já recebeu, com as aulas de cada um. Use all=true para tudo em aberto (qualquer mês).",
    parameters: obj({
      month: { type: "string", description: "Mês AAAA-MM (padrão: mês atual). Ignorado se all=true." },
      all: { type: "boolean", description: "true = tudo que ainda está em aberto, de qualquer mês." },
    }),
  },
  {
    type: "function", name: "get_package_alerts",
    description: "Pacotes de aulas (Escolinha) com poucos créditos livres (3 ou menos).",
    parameters: obj({}),
  },
  {
    type: "function", name: "get_expiring_packages",
    description: "Pacotes ativos que vencem nos próximos dias, com aulas restantes.",
    parameters: obj({ days: { type: "integer", minimum: 1, maximum: 120, description: "Janela em dias (padrão 30)." } }),
  },
  {
    type: "function", name: "get_available_slots",
    description: "Horários livres para aula avulsa num dia, pelas regras do agendamento online da escola.",
    parameters: obj({
      date: { type: "string", description: "Dia AAAA-MM-DD." },
      audience: { type: "string", enum: ["adulto", "crianca"], description: "Aula de adulto ou criança (padrão adulto)." },
    }, ["date"]),
  },
  {
    type: "function", name: "get_student_history",
    description: "Histórico de um aluno pelo nome: aulas (últimas 25), pacotes e situação.",
    parameters: obj({ student_name: { type: "string", description: "Nome ou parte do nome do aluno." } }, ["student_name"]),
  },
  {
    type: "function", name: "get_school_performance",
    description: "Compara os últimos meses: recebido, despesas, aluguéis, aulas realizadas e marcadas por mês.",
    parameters: obj({ months: { type: "integer", minimum: 2, maximum: 6, description: "Quantos meses (2 a 6, padrão 3), terminando no mês atual." } }),
  },
  {
    type: "function", name: "get_pending_bookings",
    description: "Pedidos que esperam resposta: pedidos de alunos pelo app e reservas do agendamento online aguardando pagamento.",
    parameters: obj({}),
  },
  {
    type: "function", name: "get_rentals",
    description: "Aluguéis de prancha/SUP num período: em aberto, devolvidos, recebido e a receber.",
    parameters: obj({
      from: { type: "string", description: "Data inicial AAAA-MM-DD (padrão hoje)." },
      to: { type: "string", description: "Data final AAAA-MM-DD (padrão igual à inicial)." },
    }),
  },
  {
    type: "function", name: "create_report",
    description: "Mostra ao dono um cartão de relatório (e gráfico opcional) com números que você JÁ obteve das outras ferramentas. Use quando a resposta tiver 3 ou mais números para comparar.",
    parameters: obj({
      title: { type: "string" },
      summary: { type: "string", description: "Uma frase de conclusão." },
      items: { type: "array", maxItems: 12, items: obj({ label: { type: "string" }, value: { type: "string" } }, ["label", "value"]) },
      chart: obj({
        type: { type: "string", enum: ["bar", "line"] },
        labels: { type: "array", maxItems: 12, items: { type: "string" } },
        values: { type: "array", maxItems: 12, items: { type: "number" } },
        unit: { type: "string", description: "Ex.: R$ ou aulas." },
      }, ["type", "labels", "values"]),
    }, ["title"]),
  },
];

// ------------------------------------------------------------------ implementações
type Args = Record<string, unknown>;

async function lessonsBetween(ctx: ToolContext, fromDay: string, toDayExclusive: string, limit = 120) {
  const rows = await ctx.db.query("lessons", {
    select: "id,starts_at,ends_at,status,students(name),teachers(name),lesson_types(name,kind,duration_minutes),school_locations(location_name)",
    eq: { school_id: ctx.schoolId },
    gte: { starts_at: fromDay + "T00:00:00" + SP_OFFSET },
    lt: { starts_at: toDayExclusive + "T00:00:00" + SP_OFFSET },
    order: { column: "starts_at", ascending: true },
    limit,
  });
  const groupIds = rows.filter(r => (r.lesson_types as { kind?: string } | null)?.kind === "grupo").map(r => r.id);
  const extra: Record<string, string[]> = {};
  if (groupIds.length) {
    // a tabela de turma não é aberta para leitura direta: sem acesso, a turma aparece só com o 1º aluno
    const g = await ctx.db.query("lesson_group_students", {
      select: "lesson_id,position,students(name)", eq: { school_id: ctx.schoolId }, in: { lesson_id: groupIds },
      order: { column: "position", ascending: true },
    }).catch(() => [] as Record<string, unknown>[]);
    for (const r of g) (extra[String(r.lesson_id)] ||= []).push(name(r.students) || "?");
  }
  return rows.map(r => {
    const lt = r.lesson_types as { name?: string; kind?: string; duration_minutes?: number } | null;
    const main = name(r.students);
    const others = (extra[String(r.id)] || []).filter(n => n !== main);
    return {
      inicio: spTime(r.starts_at), fim: spTime(r.ends_at).slice(11),
      status: STATUS_PT[String(r.status)] || r.status,
      alunos: [main, ...others].filter(Boolean),
      professor: name(r.teachers),
      tipo: lt?.name ?? null, modalidade: lt?.kind ?? null, minutos: lt?.duration_minutes ?? null,
      local: (r.school_locations as { location_name?: string } | null)?.location_name ?? null,
    };
  });
}

async function dashboard(ctx: ToolContext, month: string) {
  return await ctx.db.rpc("get_owner_dashboard", { p_reference: month }) as Record<string, unknown> | null;
}

export const TOOLS: Record<string, (ctx: ToolContext, args: Args) => Promise<unknown>> = {
  async get_daily_schedule(ctx, a) {
    const from = isIsoDate(a.date) ? a.date : spDate(ctx.now);
    const days = clampInt(a.days, 1, 7, 1);
    const aulas = await lessonsBetween(ctx, from, addDays(from, days));
    const ativas = aulas.filter(x => x.status !== "cancelada");
    return { de: from, ate: addDays(from, days - 1), total: aulas.length, marcadas_ou_feitas: ativas.length, aulas };
  },

  async get_financial_summary(ctx, a) {
    const month = monthStart(a.month, ctx.now);
    const [d, fees] = await Promise.all([
      dashboard(ctx, month),
      ctx.db.rpc("get_payment_fee_summary", { p_reference: month }).catch(() => null),
    ]);
    if (!d) throw new ToolError("Sem dados financeiros para este mês.");
    return {
      mes: month.slice(0, 7),
      recebido_no_mes: d.received_month, recebido_total: d.received_total,
      despesas_no_mes: d.expenses_month, despesas_total: d.expenses_total,
      saldo_total: d.balance,
      repasses_professores_pagos: d.teacher_paid, repasses_professores_a_pagar: d.teacher_due,
      alugueis_no_mes: d.rentals_month ?? null, alugueis_em_aberto: d.rentals_open ?? null,
      aulas_realizadas_total: d.lessons_done ?? null, aulas_futuras: d.lessons_upcoming ?? null,
      aulas_avulsas_sem_pagamento: d.private_unpaid_count ?? null,
      maiores_despesas: trimList(d.expenses as unknown[], 8),
      taxas_de_pagamento: fees,
      observacao: "Valores em reais. 'Saldo' = recebido − repasses pagos − despesas, desde o início.",
    };
  },

  async get_teacher_payments(ctx, a) {
    const all = a.all === true;
    const month = monthStart(a.month, ctx.now);
    const r = await ctx.db.rpc("get_teacher_payout_report", { p_month: all ? null : month, p_all: all }) as Record<string, unknown> | null;
    if (!r) throw new ToolError("Relatório de professores indisponível.");
    const teachers = (r.teachers as Record<string, unknown>[] | undefined) || [];
    return {
      periodo: all ? "tudo em aberto" : month.slice(0, 7),
      aulas: r.lessons, total: r.total, ja_pago: r.paid, a_pagar: r.due,
      professores: teachers.map(t => ({
        professor: t.name, aulas: t.lessons, aulas_pagas: t.lessons_paid, total: t.total, ja_pago: t.paid, a_pagar: t.due,
        aulas_marcadas_futuras: t.scheduled, ultimo_pagamento: spTime(t.last_paid_at) || null,
        aulas_detalhe: trimList(t.items as Record<string, unknown>[], 12).map(i => ({
          dia: spTime(i.starts_at), aluno: i.student, tipo: i.kind, valor: i.amount, pago: i.paid,
        })),
      })),
    };
  },

  async get_package_alerts(ctx) {
    const d = await dashboard(ctx, monthStart(null, ctx.now));
    return { pacotes_com_poucos_creditos: d?.package_alerts ?? [] };
  },

  async get_expiring_packages(ctx, a) {
    const days = clampInt(a.days, 1, 120, 30);
    const today = spDate(ctx.now);
    const rows = await ctx.db.query("student_packages", {
      select: "lessons_purchased,lessons_used,contracted_amount,expires_at,status,students(name)",
      eq: { school_id: ctx.schoolId, status: "active" },
      notNull: ["expires_at"],
      lte: { expires_at: addDays(today, days) + "T23:59:59" + SP_OFFSET },
      order: { column: "expires_at", ascending: true }, limit: 50,
    });
    return {
      janela_dias: days,
      pacotes: rows.map(p => ({
        aluno: name(p.students), vence_em: spTime(p.expires_at).slice(0, 10),
        aulas_restantes: Number(p.lessons_purchased) - Number(p.lessons_used),
        aulas_compradas: p.lessons_purchased, valor: p.contracted_amount,
        ja_vencido: typeof p.expires_at === "string" && new Date(p.expires_at) < ctx.now,
      })),
    };
  },

  async get_available_slots(ctx, a) {
    if (!isIsoDate(a.date)) throw new ToolError("Informe a data no formato AAAA-MM-DD.");
    const audience = a.audience === "crianca" ? "crianca" : "adulto";
    const settings = await ctx.db.rpc("get_booking_settings") as Record<string, unknown> | null;
    if (!settings?.slug || settings.enabled === false) {
      return { disponivel: false, motivo: "O agendamento online não está ligado. Ligue em Ajustes → Agendamento online para eu calcular horários livres." };
    }
    const types = await ctx.db.query("lesson_types", {
      select: "id,duration_minutes,price", eq: { school_id: ctx.schoolId, kind: "avulsa", audience, active: true },
      order: { column: "duration_minutes", ascending: false }, limit: 5,
    });
    if (!types.length) return { disponivel: false, motivo: "Não há preço de aula avulsa para " + audience + " (Ajustes → Preços das aulas)." };
    const t = types.find(x => x.duration_minutes === 60) || types[0];
    const slots = await ctx.db.rpc("public_booking_slots", { p_slug: settings.slug, p_date: a.date, p_lesson_type_id: t.id }) as { label?: string }[] | null;
    return {
      dia: a.date, publico: audience, duracao_min: t.duration_minutes, preco: t.price,
      horarios_livres: (slots || []).map(s => s.label), regras: { abre: settings.open_time, fecha: settings.close_time, antecedencia_horas: settings.min_notice_hours },
    };
  },

  async get_student_history(ctx, a) {
    const q = String(a.student_name ?? "").replace(/[%_,()]/g, " ").trim().slice(0, 60);
    if (q.length < 2) throw new ToolError("Informe pelo menos 2 letras do nome do aluno.");
    const found = await ctx.db.query("students", {
      select: "id,name,created_at", eq: { school_id: ctx.schoolId }, ilike: { name: "%" + q + "%" }, isNull: ["removed_at"],
      order: { column: "name", ascending: true }, limit: 6,
    });
    if (!found.length) return { encontrado: false, busca: q };
    const exact = found.find(s => String(s.name).toLowerCase() === q.toLowerCase());
    const s = exact || found[0];
    const [lessons, groupRows, packages] = await Promise.all([
      ctx.db.query("lessons", {
        select: "starts_at,status,teachers(name),lesson_types(name,kind)", eq: { school_id: ctx.schoolId, student_id: s.id },
        order: { column: "starts_at", ascending: false }, limit: 25,
      }),
      ctx.db.query("lesson_group_students", {
        select: "lessons(starts_at,status,teachers(name),lesson_types(name,kind))", eq: { school_id: ctx.schoolId, student_id: s.id }, limit: 25,
      }).catch(() => [] as Record<string, unknown>[]),
      ctx.db.query("student_packages", {
        select: "lessons_purchased,lessons_used,contracted_amount,purchased_at,expires_at,status", eq: { school_id: ctx.schoolId, student_id: s.id },
        order: { column: "purchased_at", ascending: false }, limit: 10,
      }),
    ]);
    const asLesson = (l: Record<string, unknown> | null) => l && ({
      dia: spTime(l.starts_at), status: STATUS_PT[String(l.status)] || l.status, professor: name(l.teachers),
      tipo: (l.lesson_types as { name?: string } | null)?.name ?? null,
    });
    const seen = new Set<string>();
    const aulas = [...lessons.map(asLesson), ...groupRows.map(g => asLesson(g.lessons as Record<string, unknown>))]
      .filter((x): x is NonNullable<typeof x> => !!x && !seen.has(x.dia + x.professor) && !!seen.add(x.dia + x.professor))
      .sort((x, y) => (x.dia < y.dia ? 1 : -1)).slice(0, 25);
    return {
      encontrado: true, aluno: s.name, aluno_desde: spTime(s.created_at).slice(0, 10),
      outros_nomes_parecidos: found.filter(x => x.id !== s.id).map(x => x.name),
      aulas_realizadas: aulas.filter(x => x.status === "realizada").length,
      aulas_futuras: aulas.filter(x => x.status === "agendada" && x.dia >= spTime(ctx.now.toISOString())).length,
      ultimas_aulas: aulas,
      pacotes: packages.map(p => ({
        comprado_em: spTime(p.purchased_at).slice(0, 10), status: p.status, aulas_compradas: p.lessons_purchased,
        aulas_usadas: p.lessons_used, valor: p.contracted_amount, vence_em: spTime(p.expires_at).slice(0, 10) || null,
      })),
    };
  },

  async get_school_performance(ctx, a) {
    const months = clampInt(a.months, 2, 6, 3);
    const current = monthStart(null, ctx.now);
    const list = Array.from({ length: months }, (_, i) => prevMonth(current, months - 1 - i));
    const out = [];
    for (const m of list) {
      const next = prevMonth(m, -1);
      const [d, lessons] = await Promise.all([dashboard(ctx, m), lessonsBetween(ctx, m, next, 400)]);
      out.push({
        mes: m.slice(0, 7), recebido: d?.received_month ?? null, despesas: d?.expenses_month ?? null,
        alugueis: d?.rentals_month ?? null,
        aulas_realizadas: lessons.filter(l => l.status === "realizada").length,
        aulas_agendadas: lessons.filter(l => l.status === "agendada").length,
        aulas_canceladas: lessons.filter(l => l.status === "cancelada").length,
      });
    }
    return { meses: out, observacao: "O mês atual ainda está em andamento." };
  },

  async get_pending_bookings(ctx) {
    const [requests, online] = await Promise.all([
      ctx.db.query("booking_requests", {
        select: "starts_at,note,created_at,students(name),teachers(name)", eq: { school_id: ctx.schoolId, status: "pending" },
        order: { column: "starts_at", ascending: true }, limit: 30,
      }),
      ctx.db.rpc("list_public_bookings", { p_limit: 40 }).catch(() => []) as Promise<Record<string, unknown>[] | null>,
    ]);
    const waiting = (online || []).filter(b => b.status === "awaiting_payment");
    return {
      pedidos_de_alunos: requests.map(r => ({ aluno: name(r.students), professor: name(r.teachers), dia: spTime(r.starts_at), pedido_em: spTime(r.created_at) })),
      reservas_online_aguardando_pagamento: waiting.map(b => ({
        aluno: b.student_name, dia: spTime(b.starts_at), valor: b.price, expira: spTime(b.expires_at),
      })),
    };
  },

  async get_rentals(ctx, a) {
    const from = isIsoDate(a.from) ? a.from : spDate(ctx.now);
    const to = isIsoDate(a.to) ? a.to : from;
    const r = await ctx.db.rpc("list_rentals", { p_from: from, p_to: to }) as Record<string, unknown> | null;
    if (!r) throw new ToolError("Aluguéis indisponíveis.");
    const strip = (x: Record<string, unknown>) => ({
      item: x.item, cliente: x.customer_name, quantidade: x.quantity, modo: x.pricing_mode === "day" ? "diária" : "hora",
      inicio: spTime(x.starts_at), devolver_ate: spTime(x.due_at), situacao: x.status, atrasado: x.overdue, total: x.total, pago: x.paid,
    });
    return {
      de: from, ate: to, quantidade: r.count, recebido: r.received, a_receber: r.unpaid, por_item: r.by_item,
      em_aberto: trimList(r.open as Record<string, unknown>[], 20).map(strip),
      todos: trimList(r.rentals as Record<string, unknown>[], 30).map(strip),
    };
  },

  async create_report(ctx, a) {
    const s = (v: unknown, max: number) => String(v ?? "").slice(0, max);
    const card: Card = { title: s(a.title, 80) || "Relatório" };
    if (a.summary) card.summary = s(a.summary, 300);
    if (Array.isArray(a.items)) card.items = a.items.slice(0, 12).map(i => ({ label: s((i as Args).label, 60), value: s((i as Args).value, 60) }));
    const c = a.chart as Args | undefined;
    if (c && Array.isArray(c.labels) && Array.isArray(c.values)) {
      const n = Math.min(c.labels.length, c.values.length, 12);
      const values = c.values.slice(0, n).map(Number);
      if (n >= 2 && values.every(Number.isFinite)) {
        card.chart = { type: c.type === "line" ? "line" : "bar", labels: c.labels.slice(0, n).map(l => s(l, 20)), values, unit: c.unit ? s(c.unit, 10) : undefined };
      }
    }
    if (ctx.cards.length >= 4) throw new ToolError("Já mostrei cartões demais nesta resposta.");
    ctx.cards.push(card);
    return { ok: true, mostrado_ao_dono: true };
  },
};

export async function runTool(ctx: ToolContext, toolName: string, rawArgs: string, maxChars: number, timeoutMs: number): Promise<{ output: string; ok: boolean }> {
  const fn = TOOLS[toolName];
  if (!fn) return { output: JSON.stringify({ erro: "Ferramenta desconhecida: " + toolName }), ok: false };
  let args: Args = {};
  try { args = rawArgs ? JSON.parse(rawArgs) : {}; } catch { return { output: JSON.stringify({ erro: "Argumentos inválidos (JSON)." }), ok: false }; }
  if (!args || typeof args !== "object" || Array.isArray(args)) args = {};
  try {
    let timer: ReturnType<typeof setTimeout> | undefined;
    const result = await Promise.race([
      fn(ctx, args),
      new Promise((_, rej) => { timer = setTimeout(() => rej(new ToolError("A consulta demorou demais.")), timeoutMs); }),
    ]).finally(() => clearTimeout(timer));
    let text = JSON.stringify(result ?? null);
    if (text.length > maxChars) text = text.slice(0, maxChars) + "…(cortado: peça um período menor)";
    return { output: text, ok: true };
  } catch (e) {
    const msg = e instanceof ToolError ? e.message : friendlyDbError(e);
    return { output: JSON.stringify({ erro: msg }), ok: false };
  }
}

export function friendlyDbError(e: unknown): string {
  const m = e && typeof e === "object" && "message" in e ? String((e as { message: unknown }).message) : String(e);
  if (/permission denied|not allowed|42501/i.test(m)) return "Sem permissão para esta consulta.";
  if (/fetch|network|timeout|ECONN/i.test(m)) return "O banco não respondeu agora.";
  return m.slice(0, 200) || "Falha na consulta.";
}
