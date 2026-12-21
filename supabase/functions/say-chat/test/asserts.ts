// Asserções mínimas (sem baixar pacotes de fora).
export function assert(cond: unknown, msg = "condição falsa"): asserts cond {
  if (!cond) throw new Error(msg);
}
export function assertEquals(a: unknown, b: unknown, msg = "") {
  const sa = JSON.stringify(a), sb = JSON.stringify(b);
  if (sa !== sb) throw new Error((msg ? msg + ": " : "") + "esperado " + sb + ", veio " + sa);
}
export function assertStringIncludes(s: string, part: string) {
  if (!String(s).includes(part)) throw new Error("esperava encontrar " + JSON.stringify(part) + " em " + JSON.stringify(String(s).slice(0, 300)));
}
export function assertMatch(s: string, re: RegExp) {
  if (!re.test(String(s))) throw new Error("esperava " + re + " em " + JSON.stringify(s));
}
