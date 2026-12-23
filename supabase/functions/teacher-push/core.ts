// KWMT · teacher-push — lógica do envio (sem rede própria: recebe rpc e send prontos, para testar com falsos).
import { generateVapidKeys, type Subscription, type VapidKeys } from "./webpush.ts";

export type Rpc = (name: string, args?: Record<string, unknown>) => Promise<unknown>;
export type Send = (sub: Subscription, payload: unknown, keys: VapidKeys) => Promise<number>;
type Pending = { id: string; user_id: string; kind: string; title: string; body: string | null; data: Record<string, unknown>; created_at: string };
type Target = { user_id: string; endpoint: string; p256dh: string; auth: string };

/** Chaves VAPID: lê do banco; se ainda não existem, gera e guarda (vale a primeira gravada). */
export async function ensureKeys(rpc: Rpc): Promise<VapidKeys> {
  const cur = await rpc("push_vapid_keys", {}) as { public_key: string; private_jwk: JsonWebKey } | null;
  if (cur?.public_key) return { publicKey: cur.public_key, privateJwk: cur.private_jwk };
  const k = await generateVapidKeys();
  const saved = await rpc("push_vapid_keys", { p_public: k.publicKey, p_private: k.privateJwk }) as { public_key: string; private_jwk: JsonWebKey };
  return { publicKey: saved.public_key, privateJwk: saved.private_jwk };
}

const URL_BY_KIND: Record<string, string> = { payment: "teacher.html#financeiro", request: "teacher.html#pedidos" };

/** Monta as mensagens de cada pessoa: até 3 avisos saem separados; mais que isso vira um resumo. */
export function buildMessages(items: Pending[]): { user_id: string; payload: Record<string, unknown> }[] {
  const byUser = new Map<string, Pending[]>();
  for (const it of items) { if (!byUser.has(it.user_id)) byUser.set(it.user_id, []); byUser.get(it.user_id)!.push(it); }
  const out: { user_id: string; payload: Record<string, unknown> }[] = [];
  for (const [user, list] of byUser) {
    if (list.length > 3) {
      const counts = new Map<string, number>();
      list.forEach(i => counts.set(i.title, (counts.get(i.title) || 0) + 1));
      out.push({ user_id: user, payload: {
        title: list.length + " avisos novos",
        body: [...counts].map(([t, n]) => (n > 1 ? n + "× " : "") + t).join(" · ").slice(0, 300),
        url: "teacher.html#avisos", tag: "kwmt-resumo",
      } });
    } else {
      for (const i of list) out.push({ user_id: user, payload: {
        title: i.title, body: (i.body || "").slice(0, 300), url: URL_BY_KIND[i.kind] || "teacher.html#avisos", tag: "kwmt-" + i.id,
      } });
    }
  }
  return out;
}

/** Envia o que estiver pendente. Celulares que não existem mais (404/410) são apagados. */
export async function flush(rpc: Rpc, send: Send): Promise<{ notifications: number; pushes: number; ok: number; gone: number; failed: number }> {
  const pending = (await rpc("push_take_pending", { p_limit: 200 }) as Pending[] | null) || [];
  const result = { notifications: pending.length, pushes: 0, ok: 0, gone: 0, failed: 0 };
  if (!pending.length) return result;
  const users = [...new Set(pending.map(p => p.user_id))];
  const targets = (await rpc("push_targets", { p_user_ids: users }) as Target[] | null) || [];
  if (!targets.length) return result;
  const keys = await ensureKeys(rpc);
  const ok: string[] = [], gone: string[] = [];
  for (const m of buildMessages(pending)) {
    for (const t of targets.filter(x => x.user_id === m.user_id)) {
      result.pushes++;
      try {
        const status = await send({ endpoint: t.endpoint, p256dh: t.p256dh, auth: t.auth }, m.payload, keys);
        if (status >= 200 && status < 300) { result.ok++; ok.push(t.endpoint); }
        else if (status === 404 || status === 410) { result.gone++; gone.push(t.endpoint); }
        else result.failed++;
      } catch (_) { result.failed++; }
    }
  }
  if (ok.length || gone.length) await rpc("push_result", { p_ok: [...new Set(ok)], p_gone: [...new Set(gone)] });
  return result;
}
