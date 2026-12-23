// Testes do envio para o celular, sem rede: o "celular" é simulado e decifra a mensagem.
import { assert, assertEquals } from "./asserts.ts";
import { b64u, encryptPayload, generateVapidKeys, vapidAuthorization, type Bytes } from "../webpush.ts";
import { buildMessages, flush } from "../core.ts";

const dec = new TextDecoder();

async function fakeBrowser() {
  const pair = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"]) as CryptoKeyPair;
  const pub = new Uint8Array(await crypto.subtle.exportKey("raw", pair.publicKey));
  const auth = crypto.getRandomValues(new Uint8Array(16));
  return { pair, sub: { endpoint: "https://push.example.com/send/abc", p256dh: b64u.encode(pub), auth: b64u.encode(auth) }, pub, auth };
}
async function hkdf(salt: Bytes, ikm: Bytes, info: Bytes, n: number) {
  const k = await crypto.subtle.importKey("raw", ikm, "HKDF", false, ["deriveBits"]);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info }, k, n * 8));
}
const cat = (...p: Bytes[]) => { const o = new Uint8Array(p.reduce((a, b) => a + b.length, 0)); let i = 0; for (const x of p) { o.set(x, i); i += x.length; } return o; };
const te = { encode: (t: string) => new TextEncoder().encode(t) as Bytes };
// O que o navegador faz ao receber (RFC 8291), para provar que a mensagem chega legível.
async function browserDecrypt(b: Awaited<ReturnType<typeof fakeBrowser>>, body: Bytes) {
  const salt = body.slice(0, 16), rs = new DataView(body.buffer, body.byteOffset + 16, 4).getUint32(0), idlen = body[20];
  const asPub = body.slice(21, 21 + idlen), cipher = body.slice(21 + idlen);
  const asKey = await crypto.subtle.importKey("raw", asPub, { name: "ECDH", namedCurve: "P-256" }, false, []);
  const ecdh = new Uint8Array(await crypto.subtle.deriveBits({ name: "ECDH", public: asKey }, b.pair.privateKey, 256));
  const ikm = await hkdf(b.auth, ecdh, cat(te.encode("WebPush: info\0"), b.pub, asPub), 32);
  const cek = await hkdf(salt, ikm, te.encode("Content-Encoding: aes128gcm\0"), 16);
  const nonce = await hkdf(salt, ikm, te.encode("Content-Encoding: nonce\0"), 12);
  const aes = await crypto.subtle.importKey("raw", cek, "AES-GCM", false, ["decrypt"]);
  const plain = new Uint8Array(await crypto.subtle.decrypt({ name: "AES-GCM", iv: nonce }, aes, cipher));
  assertEquals(plain[plain.length - 1], 2, "delimitador do último registro");
  return { rs, idlen, text: dec.decode(plain.slice(0, -1)) };
}

Deno.test("cifra a mensagem e o celular consegue ler (aes128gcm)", async () => {
  const b = await fakeBrowser();
  const msg = JSON.stringify({ title: "Pagamento recebido", body: "R$ 70,00 por 1 aula" });
  const body = await encryptPayload(b.sub, te.encode(msg));
  const r = await browserDecrypt(b, body);
  assertEquals(r.text, msg);
  assertEquals(r.rs, 4096);
  assertEquals(r.idlen, 65);
});

Deno.test("cabeçalho VAPID: JWT ES256 válido para o endereço do serviço", async () => {
  const keys = await generateVapidKeys();
  assertEquals(b64u.decode(keys.publicKey).length, 65);
  const h = await vapidAuthorization("https://fcm.googleapis.com/fcm/send/xyz", keys, "mailto:a@b.c", 1_800_000_000);
  const m = h.match(/^vapid t=([^.]+)\.([^.]+)\.([^,]+), k=(.+)$/);
  assert(!!m, "formato vapid t=..., k=...");
  const payload = JSON.parse(dec.decode(b64u.decode(m![2])));
  assertEquals(payload.aud, "https://fcm.googleapis.com");
  assertEquals(payload.exp, 1_800_000_000 + 43200);
  assertEquals(m![4], keys.publicKey);
  const pub = await crypto.subtle.importKey("raw", b64u.decode(keys.publicKey), { name: "ECDSA", namedCurve: "P-256" }, false, ["verify"]);
  const ok = await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, pub, b64u.decode(m![3]), te.encode(m![1] + "." + m![2]));
  assert(ok, "assinatura confere com a chave pública");
});

Deno.test("até 3 avisos saem separados; mais vira resumo", () => {
  const mk = (i: number, u: string, title = "Aula marcada") => ({ id: "n" + i, user_id: u, kind: "lesson_new", title, body: "b" + i, data: {}, created_at: "" });
  const few = buildMessages([mk(1, "u1"), mk(2, "u1", "Pagamento recebido")]);
  assertEquals(few.length, 2);
  const many = buildMessages([mk(1, "u1"), mk(2, "u1"), mk(3, "u1"), mk(4, "u1"), mk(5, "u1", "Aula cancelada"), mk(6, "u2")]);
  assertEquals(many.length, 2);
  const s = many.find(m => m.user_id === "u1")!.payload as Record<string, string>;
  assertEquals(s.title, "5 avisos novos");
  assertEquals(s.body, "4× Aula marcada · Aula cancelada");
});

Deno.test("flush: envia para cada celular, apaga o que saiu do ar e gera as chaves só uma vez", async () => {
  const calls: { name: string; args?: Record<string, unknown> }[] = [];
  let stored: Record<string, unknown> | null = null;
  const rpc = async (name: string, args?: Record<string, unknown>) => {
    calls.push({ name, args });
    if (name === "push_take_pending") return [{ id: "n1", user_id: "u1", kind: "payment", title: "Pagamento recebido", body: "R$ 70", data: {}, created_at: "" }];
    if (name === "push_targets") return [{ user_id: "u1", endpoint: "https://a.example/1", p256dh: "x", auth: "y" }, { user_id: "u1", endpoint: "https://a.example/2", p256dh: "x", auth: "y" }];
    if (name === "push_vapid_keys") { if (args?.p_public && !stored) stored = { public_key: args.p_public, private_jwk: args.p_private }; return stored; }
    return null;
  };
  const sent: unknown[] = [];
  const r = await flush(rpc, async (sub, payload) => { sent.push(payload); return sub.endpoint.endsWith("/1") ? 201 : 410; });
  assertEquals(r, { notifications: 1, pushes: 2, ok: 1, gone: 1, failed: 0 });
  assertEquals((sent[0] as Record<string, string>).url, "teacher.html#financeiro");
  const res = calls.find(c => c.name === "push_result")!;
  assertEquals(res.args, { p_ok: ["https://a.example/1"], p_gone: ["https://a.example/2"] });
  assertEquals(calls.filter(c => c.name === "push_vapid_keys" && c.args?.p_public).length, 1);
  // segunda vez: usa as chaves guardadas
  await flush(rpc, async () => 201);
  assertEquals(calls.filter(c => c.name === "push_vapid_keys" && c.args?.p_public).length, 1);
});

Deno.test("flush sem avisos ou sem celulares não gera chaves nem envia", async () => {
  const names: string[] = [];
  const rpc = async (name: string) => { names.push(name); return name === "push_take_pending" ? [{ id: "n", user_id: "u", kind: "x", title: "t", body: null, data: {}, created_at: "" }] : []; };
  const r = await flush(rpc, async () => { throw new Error("não devia enviar"); });
  assertEquals(r.pushes, 0);
  assertEquals(names.includes("push_vapid_keys"), false);
});
