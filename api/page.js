// KWMT — entrega a vitrine (/e/<endereço>) e o agendamento (/a/<endereço>) com título, descrição e
// foto prontos para a prévia do link no WhatsApp e redes sociais. O resto da página funciona igual.
// Usa só a chave pública (publishable) do Supabase, a mesma do site.

const esc = v => String(v == null ? "" : v).replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
const money = v => "R$ " + Number(v || 0).toFixed(2).replace(".", ",");

async function readConfig(origin) {
  const js = await (await fetch(origin + "/supabase-config.js")).text();
  const url = (js.match(/url:\s*"([^"]+)"/) || [])[1];
  const key = (js.match(/publishableKey:\s*"([^"]+)"/) || [])[1];
  return url && key ? { url, key } : null;
}
async function rpc(cfg, name, args) {
  const r = await fetch(cfg.url + "/rest/v1/rpc/" + name, {
    method: "POST",
    headers: { apikey: cfg.key, Authorization: "Bearer " + cfg.key, "Content-Type": "application/json" },
    body: JSON.stringify(args)
  });
  if (!r.ok) return null;
  return r.json();
}
const photoUrl = (cfg, path) => cfg.url + "/storage/v1/object/public/school-media/" + String(path).split("/").map(encodeURIComponent).join("/");

module.exports = async (req, res) => {
  const q = req.query || {};
  const kind = q.kind === "agendar" ? "agendar" : "escola";
  const slug = String(q.slug || "").toLowerCase().replace(/[^a-z0-9-]/g, "").slice(0, 40);
  const host = req.headers["x-forwarded-host"] || req.headers.host;
  const origin = "https://" + host;
  let html;
  try {
    html = await (await fetch(origin + "/" + kind + ".html")).text();
  } catch (_) {
    res.statusCode = 302; res.setHeader("Location", "/" + kind + ".html?escola=" + encodeURIComponent(slug)); return res.end();
  }

  let title = kind === "agendar" ? "Agendar aula de surf" : "Escola de surf";
  let description = kind === "agendar" ? "Agende sua aula de surf online, sem cadastro." : "Aulas de surf para todas as idades.";
  let image = origin + "/og-default.jpg";
  try {
    const cfg = slug ? await readConfig(origin) : null;
    if (cfg) {
      const [school, booking] = await Promise.all([
        rpc(cfg, "public_school_page", { p_slug: slug }),
        kind === "agendar" ? rpc(cfg, "public_booking_page", { p_slug: slug }) : Promise.resolve(null)
      ]);
      const c = (school && school.content) || {};
      const name = (school && school.school) || (booking && booking.school);
      if (c.hero_photo) image = photoUrl(cfg, c.hero_photo);
      if (kind === "agendar" && booking) {
        title = "Agendar aula · " + booking.school;
        const prices = (booking.prices || []).map(p => (p.audience === "crianca" ? "criança " : "adulto ") + money(p.price));
        description = "Escolha o horário livre e pague com Pix, sem cadastro." + (prices.length ? " Aula: " + prices.join(", ") + "." : "");
      } else if (name) {
        title = name + (c.headline ? " · " + c.headline : "");
        description = c.intro || description;
      }
    }
  } catch (_) { /* página segue sem a prévia personalizada */ }

  const url = origin + "/" + (kind === "agendar" ? "a" : "e") + "/" + slug;
  const meta = '<base href="/">' +
    '<meta property="og:type" content="website"><meta property="og:site_name" content="KWMT">' +
    '<meta property="og:title" content="' + esc(title) + '"><meta property="og:description" content="' + esc(description) + '">' +
    '<meta property="og:image" content="' + esc(image) + '"><meta property="og:url" content="' + esc(url) + '">' +
    '<meta name="twitter:card" content="summary_large_image"><meta name="description" content="' + esc(description) + '">';
  html = html.replace(/<meta name="description"[^>]*>/i, "").replace(/<head>/i, "<head>" + meta)
    .replace(/<title>[^<]*<\/title>/i, "<title>" + esc(title) + "</title>");
  res.statusCode = 200;
  res.setHeader("Content-Type", "text/html; charset=utf-8");
  res.setHeader("Cache-Control", "public, s-maxage=300, stale-while-revalidate=600");
  res.end(html);
};
