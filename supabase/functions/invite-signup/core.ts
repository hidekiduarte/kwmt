// KWMT · invite-signup — regra pura (sem rede), testada em test/core_test.ts.
// Recebe { code, email, password, name? } de quem abriu o link do convite.
// 1) confere o convite no banco (invite_signup_check, só com a chave de serviço);
// 2) sem conta com esse e-mail: cria a conta JÁ CONFIRMADA (não precisa abrir e-mail);
//    conta que ficou presa esperando o e-mail de confirmação: confirma e grava a senha nova;
//    conta já confirmada: não mexe — a pessoa entra com a senha dela (ou "Esqueci minha senha").
// O vínculo com a escola é feito depois, no navegador, pelas funções de sempre (claim_*_access).

export type Check = { ok: boolean; message?: string; kind?: "teacher" | "student" | "owner"; email?: string; user_id?: string | null; confirmed?: boolean };
export type Deps = {
  check(code: string, email: string): Promise<Check>;
  createUser(u: { email: string; password: string; email_confirm: true; user_metadata: Record<string, unknown> }): Promise<void>;
  confirmUser(id: string, password: string): Promise<void>;
};
export type Result = { status: number; body: Record<string, unknown> };

const ROLE_META: Record<string, string> = { teacher: "teacher", student: "student", owner: "owner_invite" };

export async function handle(input: unknown, deps: Deps): Promise<Result> {
  const b = (input && typeof input === "object" ? input : {}) as Record<string, unknown>;
  const code = String(b.code ?? "").replace(/[^0-9a-fA-F]/g, "").toUpperCase();
  const email = String(b.email ?? "").trim().toLowerCase();
  const password = String(b.password ?? "");
  const name = String(b.name ?? "").trim().slice(0, 80);
  if (code.length !== 12) return bad("Confira o código do convite: ele tem 12 letras e números.");
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || email.length > 254) return bad("Digite um e-mail válido.");
  if (password.length < 8) return bad("Use uma senha com pelo menos 8 caracteres.");
  if (password.length > 72) return bad("A senha pode ter no máximo 72 caracteres.");

  const c = await deps.check(code, email);
  if (!c || !c.ok) return bad(c?.message || "Este convite não vale mais. Peça um convite novo à escola.");
  const kind = c.kind ?? "student";

  if (!c.user_id) {
    const meta: Record<string, unknown> = { kwmt_role: ROLE_META[kind] ?? kind, kwmt_invite_code: code };
    if (name) meta.full_name = name;
    await deps.createUser({ email, password, email_confirm: true, user_metadata: meta });
    return ok({ status: "created", kind });
  }
  if (!c.confirmed) {
    await deps.confirmUser(c.user_id, password);
    return ok({ status: "confirmed", kind });
  }
  return ok({ status: "exists", kind });
}

const bad = (message: string): Result => ({ status: 400, body: { error: message } });
const ok = (body: Record<string, unknown>): Result => ({ status: 200, body });
