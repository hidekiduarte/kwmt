// Testes do invite-signup sem rede. Rodar: deno test supabase/functions/invite-signup/test
import { handle, type Check, type Deps } from "../core.ts";

function eq(a: unknown, b: unknown, msg = "") { const sa = JSON.stringify(a), sb = JSON.stringify(b); if (sa !== sb) throw new Error((msg ? msg + ": " : "") + "esperado " + sb + ", veio " + sa); }
function fake(check: Check) {
  const calls: { kind: string; args: unknown }[] = [];
  const deps: Deps = {
    async check(code, email) { calls.push({ kind: "check", args: { code, email } }); return check; },
    async createUser(u) { calls.push({ kind: "create", args: u }); },
    async confirmUser(id, password) { calls.push({ kind: "confirm", args: { id, password } }); },
  };
  return { deps, calls };
}
const okCheck: Check = { ok: true, kind: "teacher", email: "prof@x.com", user_id: null, confirmed: false };

Deno.test("cria a conta já confirmada, com o papel e o código do convite", async () => {
  const f = fake(okCheck);
  const r = await handle({ code: "a3f0-9c77 b21e", email: " Prof@X.com ", password: "segredo123", name: "Bruno" }, f.deps);
  eq(r.status, 200); eq(r.body, { status: "created", kind: "teacher" });
  eq(f.calls[0], { kind: "check", args: { code: "A3F09C77B21E", email: "prof@x.com" } });
  eq(f.calls[1], { kind: "create", args: { email: "prof@x.com", password: "segredo123", email_confirm: true, user_metadata: { kwmt_role: "teacher", kwmt_invite_code: "A3F09C77B21E", full_name: "Bruno" } } });
});
Deno.test("convite de sócio vira owner_invite", async () => {
  const f = fake({ ...okCheck, kind: "owner" });
  await handle({ code: "A3F09C77B21E", email: "s@x.com", password: "segredo123" }, f.deps);
  eq((f.calls[1].args as { user_metadata: { kwmt_role: string } }).user_metadata.kwmt_role, "owner_invite");
});
Deno.test("conta presa esperando e-mail: confirma e grava a senha nova", async () => {
  const f = fake({ ...okCheck, user_id: "u1", confirmed: false });
  const r = await handle({ code: "A3F09C77B21E", email: "prof@x.com", password: "novasenha1" }, f.deps);
  eq(r.body, { status: "confirmed", kind: "teacher" }); eq(f.calls[1], { kind: "confirm", args: { id: "u1", password: "novasenha1" } });
});
Deno.test("conta já confirmada: não mexe em nada", async () => {
  const f = fake({ ...okCheck, user_id: "u1", confirmed: true });
  const r = await handle({ code: "A3F09C77B21E", email: "prof@x.com", password: "qualquer123" }, f.deps);
  eq(r.body, { status: "exists", kind: "teacher" }); eq(f.calls.length, 1);
});
Deno.test("convite que não vale: devolve a mensagem do banco e não cria nada", async () => {
  const f = fake({ ok: false, message: "Este convite passou da validade. Peça um convite novo à escola." });
  const r = await handle({ code: "A3F09C77B21E", email: "prof@x.com", password: "segredo123" }, f.deps);
  eq(r.status, 400); eq(r.body.error, "Este convite passou da validade. Peça um convite novo à escola."); eq(f.calls.length, 1);
});
Deno.test("dados ruins nem chegam ao banco", async () => {
  for (const [input, msg] of [
    [{ code: "123", email: "a@b.com", password: "segredo123" }, "12 letras"],
    [{ code: "A3F09C77B21E", email: "sem-arroba", password: "segredo123" }, "e-mail válido"],
    [{ code: "A3F09C77B21E", email: "a@b.com", password: "curta" }, "8 caracteres"],
    [null, "12 letras"],
  ] as const) {
    const f = fake(okCheck);
    const r = await handle(input, f.deps);
    if (r.status !== 400 || !String(r.body.error).includes(msg)) throw new Error("esperava 400 com '" + msg + "': " + JSON.stringify(r));
    eq(f.calls.length, 0);
  }
});
