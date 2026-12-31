/* KWMT — vitrine pública da escola (migration 019).  escola.html?escola=<endereço> */
(() => {
  "use strict";
  const $ = id => document.getElementById(id);
  const esc = v => String(v ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
  const money = v => new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(Number(v) || 0);
  const DOW_LONG = ["Domingo", "Segunda", "Terça", "Quarta", "Quinta", "Sexta", "Sábado"];
  const MON = ["jan", "fev", "mar", "abr", "mai", "jun", "jul", "ago", "set", "out", "nov", "dez"];
  const AUD = { adulto: ["Adulto", "a partir de 14 anos"], crianca: ["Criança", "até 13 anos"] };
  const pathSlug = (location.pathname.match(/^\/[ae]\/([a-z0-9-]+)/i) || [])[1];
  const slug = (pathSlug || new URLSearchParams(location.search).get("escola") || "").trim().toLowerCase();
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  const client = cfg.url && cfg.publishableKey && window.supabase?.createClient
    ? window.supabase.createClient(cfg.url, cfg.publishableKey, { auth: { persistSession: false, autoRefreshToken: false } }) : null;
  const photoUrl = path => cfg.url + "/storage/v1/object/public/school-media/" + String(path).split("/").map(encodeURIComponent).join("/");
  const paragraphs = text => String(text || "").split(/\n{2,}/).map(p => "<p>" + esc(p).replace(/\n/g, "<br>") + "</p>").join("");
  const show = (id, on) => { const el = $(id); if (el) el.hidden = !on; };

  function hoursText(p) {
    const days = (p.weekdays || []).map(Number).sort();
    const label = days.length === 7 ? "Segunda a domingo" : days.map(d => DOW_LONG[d]).join(", ");
    return label + " · " + String(p.open_time).replace(":00", "h") + " às " + String(p.close_time).replace(":00", "h");
  }
  function whatsLink(p, text) { return p.whatsapp ? "https://wa.me/" + p.whatsapp + "?text=" + encodeURIComponent(text) : null; }

  function render(p) {
    const c = p.content || {};
    const book = p.booking_enabled ? "agendar.html?escola=" + encodeURIComponent(p.slug) : null;
    document.title = p.school + (c.headline ? " · " + c.headline : "");
    $("scName").textContent = p.school; $("scFootName").textContent = p.school;
    if (c.logo) { $("scLogo").src = photoUrl(c.logo); $("scLogo").hidden = false; $("scSeal").hidden = true; }
    ["scTopCta", "scHeroCta", "scFinalCta"].forEach(id => { if (book) { $(id).href = book; $(id).hidden = false; } else $(id).hidden = true; });

    // abertura
    $("scRegion").textContent = (p.region || "Escola de surf").toUpperCase();
    $("scFootRegion").textContent = p.region || "";
    $("scHeadline").textContent = c.headline || p.school;
    $("scIntro").textContent = c.intro || "";
    $("scHours").textContent = "◷ " + hoursText(p);
    if (c.hero_photo) $("scHeroBg").style.backgroundImage = "url('" + photoUrl(c.hero_photo) + "')";
    else $("scHeroBg").classList.add("sc-hero-default");

    // destaques
    const hl = c.highlights || [];
    $("scHighlights").innerHTML = hl.map(h => "<div><strong>" + esc(h.value) + "</strong><span>" + esc(h.label || "") + "</span></div>").join("");
    show("scHighlights", hl.length);

    // fotos
    const photos = c.photos || [];
    $("scPhotos").innerHTML = photos.map((ph, i) => '<button type="button" class="sc-photo" data-photo="' + i + '" aria-label="' + esc(ph.caption || "Foto da aula") + '"><img loading="lazy" src="' + esc(photoUrl(ph.path)) + '" alt="' + esc(ph.caption || "Foto da aula") + '"></button>').join("");
    show("scPhotosSec", photos.length);

    // sobre + método
    $("scAboutTitle").textContent = c.about_title || "Quem somos";
    $("scAboutText").innerHTML = paragraphs(c.about_text);
    if (c.about_photo) { $("scAboutPhoto").src = photoUrl(c.about_photo); $("scAboutPhoto").alt = c.about_title || ""; $("scAboutPhoto").hidden = false; }
    const method = c.method || [];
    $("scMethod").innerHTML = method.map((m, i) => "<li><span>" + (i + 1) + "</span><div><b>" + esc(m.title) + "</b>" + (m.text ? "<p>" + esc(m.text) + "</p>" : "") + "</div></li>").join("");
    if (c.instagram) { $("scInsta").href = "https://instagram.com/" + encodeURIComponent(c.instagram); $("scInsta").textContent = "@" + c.instagram; $("scInsta").hidden = false; }
    show("scAbout", c.about_text || method.length);
    $("scKnow").hidden = !(c.about_text || method.length);

    // conquistas
    const people = c.people || [];
    $("scPeople").innerHTML = people.map(pe => '<article class="sc-person">' +
      (pe.photo ? '<img loading="lazy" src="' + esc(photoUrl(pe.photo)) + '" alt="' + esc(pe.name) + '">' : "") +
      '<div class="sc-person-in">' + (pe.role ? '<small>' + esc(pe.role) + "</small>" : "") + "<h3>" + esc(pe.name) + "</h3>" +
      (pe.instagram ? '<a href="https://instagram.com/' + encodeURIComponent(pe.instagram) + '" target="_blank" rel="noopener">@' + esc(pe.instagram) + "</a>" : "") +
      "<ul>" + (pe.items || []).map(it => "<li><b>" + esc(it.title) + "</b>" + (it.detail || it.url ? "<span>" + esc(it.detail || "") +
        (it.url ? (it.detail ? " · " : "") + '<a href="' + esc(it.url) + '" target="_blank" rel="noopener">ver resultado</a>' : "") + "</span>" : "") + "</li>").join("") + "</ul></div></article>").join("");
    show("scPeopleSec", people.length);

    // equipe (professores marcados na aba Professores)
    const team = p.teachers || [];
    $("scTeamTitle").textContent = c.team_title || "Nossa equipe";
    if (c.team_text) { $("scTeamText").textContent = c.team_text; $("scTeamText").hidden = false; }
    const initials = n => String(n || "?").trim().split(/\s+/).slice(0, 2).map(w => w[0] || "").join("").toUpperCase();
    $("scTeam").innerHTML = team.map(t => {
      const facts = [t.age != null ? t.age + " anos" : "", t.surf_years != null ? t.surf_years + (Number(t.surf_years) === 1 ? " ano" : " anos") + " de surf" : ""].filter(Boolean).join(" · ");
      return '<article class="sc-teacher">' +
        '<div class="sc-teacher-top">' + (t.photo ? '<img loading="lazy" src="' + esc(photoUrl(t.photo)) + '" alt="' + esc(t.name) + '">' : '<span class="sc-teacher-ini" aria-hidden="true">' + esc(initials(t.name)) + "</span>") +
        "<div>" + (t.role ? "<small>" + esc(String(t.role).replace(/\*\*|__/g, "").trim()) + "</small>" : "") + "<h3>" + esc(t.name) + "</h3>" + (facts ? '<span class="sc-teacher-facts">' + esc(facts) + "</span>" : "") + "</div></div>" +
        ((t.specialties || []).length ? '<ul class="sc-brands sc-tags">' + t.specialties.map(x => "<li>" + esc(x) + "</li>").join("") + "</ul>" : "") +
        (t.bio ? '<div class="sc-teacher-bio">' + paragraphs(String(t.bio).replace(/\*\*|__/g, "")) + "</div>" : "") +
        ((t.achievements || []).length ? '<ul class="sc-teacher-ach">' + t.achievements.map(a => "<li>" + esc(a) + "</li>").join("") + "</ul>" : "") +
        (t.instagram ? '<a class="sc-insta" href="https://instagram.com/' + encodeURIComponent(t.instagram) + '" target="_blank" rel="noopener">@' + esc(t.instagram) + "</a>" : "") +
        "</article>";
    }).join("");
    show("scTeamSec", team.length);

    // como funciona o site
    const steps = c.site_steps || [];
    $("scSiteTitle").textContent = c.site_title || "Como funciona";
    $("scSiteSteps").innerHTML = steps.map((m, i) => "<li><span>" + (i + 1) + "</span><div><b>" + esc(m.title) + "</b>" + (m.text ? "<p>" + esc(m.text) + "</p>" : "") + "</div></li>").join("");
    show("scSiteSec", steps.length);

    // como é a aula + política
    const lesson = c.lesson_info || [];
    $("scLesson").innerHTML = lesson.map(l => '<div class="sc-card"><b>' + esc(l.title) + "</b>" + (l.text ? "<p>" + esc(l.text) + "</p>" : "") + "</div>").join("");
    if (p.policy) { $("scPolicy").innerHTML = "<b>Cancelamento e remarcação</b><p>" + esc(p.policy) + "</p>"; $("scPolicy").hidden = false; }
    show("scLessonSec", lesson.length || p.policy);

    // pranchas e marcas
    const shop = c.shop || {};
    const brands = shop.brands || [];
    $("scShopTitle").textContent = shop.title || "Pranchas";
    $("scShopText").innerHTML = paragraphs(shop.text);
    $("scBrands").innerHTML = brands.map(b => "<li>" + esc(b.name || b) + "</li>").join("");
    const shopLink = whatsLink(p, "Oi! Vi na página da escola e quero saber sobre pranchas. 🤙");
    if (shopLink) { $("scShopCta").href = shopLink; $("scShopCta").hidden = false; }
    show("scShopSec", shop.text || brands.length);

    // preços
    /* Aulas de 30 min: só o proprietário marca (no painel da escola). Aluno e público não veem essa opção. */
    const prices = (p.prices || []).filter(x => Number(x.duration_minutes) > 30).slice().sort((x, y) => (x.audience === y.audience ? 0 : x.audience === "adulto" ? -1 : 1) || Number(x.duration_minutes) - Number(y.duration_minutes));
    $("scPrices").innerHTML = prices.map(pr => '<div class="sc-price"><b>' + esc((AUD[pr.audience] || [pr.audience])[0]) + "</b><small>" + esc((AUD[pr.audience] || ["", ""])[1]) +
      "</small><strong>" + money(pr.price) + "</strong><small>aula de " + esc(pr.duration_minutes) + " min, com prancha e lycra</small>" +
      (book ? '<a class="sc-btn" href="' + esc(book) + '">Agendar</a>' : "") + "</div>").join("");
    show("scPricesSec", prices.length);

    // viagens
    const trips = c.trips || [];
    $("scTripsText").textContent = c.trips_text || "Viagens em grupo para surfar outras ondas com a escola.";
    $("scTrips").innerHTML = trips.map(t => {
      const d = t.date ? String(t.date).split("-") : null;
      const link = whatsLink(p, "Oi! Vi na página da escola e quero ir na surf trip para " + t.place + (t.date ? " (saída " + d[2] + "/" + d[1] + "/" + d[0] + ")" : "") + ". Pode me passar os detalhes? 🤙");
      return "<li>" + (link ? '<a href="' + esc(link) + '" target="_blank" rel="noopener">' : "<div>") +
        '<span class="sc-date">' + (d ? "<b>" + d[2] + "</b><small>" + MON[Number(d[1]) - 1] + "</small>" : "<b>—</b>") + "</span>" +
        '<span class="sc-trip"><b>' + esc(t.place) + "</b>" + (t.note ? "<small>" + esc(t.note) + "</small>" : "") + "</span>" +
        (link ? '<span class="sc-go">Quero ir</span></a>' : "</div>") + "</li>";
    }).join("");
    show("scTripsSec", trips.length);

    // serviços
    const services = c.services || [];
    $("scServices").innerHTML = services.map(s => {
      const href = s.action === "agendar" ? book : s.action === "whatsapp" ? whatsLink(p, "Oi! Vi na página da escola e quero saber sobre " + s.title + ". 🤙") : null;
      return '<div class="sc-card"><b>' + esc(s.title) + "</b>" + (s.text ? "<p>" + esc(s.text) + "</p>" : "") +
        (href ? '<a class="sc-link" href="' + esc(href) + '"' + (s.action === "whatsapp" ? ' target="_blank" rel="noopener"' : "") + ">" + (s.action === "agendar" ? "Agendar agora →" : "Falar no WhatsApp →") + "</a>" : "") + "</div>";
    }).join("");
    show("scServicesSec", services.length);

    show("scHowSec", !!book);

    // rodapé
    const links = [];
    if (p.whatsapp) links.push('<a href="https://wa.me/' + esc(p.whatsapp) + '" target="_blank" rel="noopener">WhatsApp</a>');
    if (c.instagram) links.push('<a href="https://instagram.com/' + encodeURIComponent(c.instagram) + '" target="_blank" rel="noopener">Instagram</a>');
    if (book) links.push('<a href="' + esc(book) + '">Agendar aula</a>');
    links.push('<a href="privacidade.html?escola=' + encodeURIComponent(p.slug) + '">Privacidade</a>');
    $("scFootLinks").innerHTML = links.join("");

    $("scMain").hidden = false;
    window.__scPhotos = photos;
  }

  // fotos ampliadas
  document.addEventListener("click", e => {
    const b = e.target.closest("[data-photo]");
    if (b) {
      const ph = (window.__scPhotos || [])[Number(b.dataset.photo)];
      if (!ph) return;
      $("scLbImg").src = photoUrl(ph.path); $("scLbImg").alt = ph.caption || ""; $("scLbCap").textContent = ph.caption || "";
      $("scLightbox").hidden = false; return;
    }
    if (e.target.id === "scLightbox" || e.target.id === "scLbClose") $("scLightbox").hidden = true;
  });
  document.addEventListener("keydown", e => { if (e.key === "Escape") $("scLightbox").hidden = true; });
  window.addEventListener("scroll", () => $("scTop").classList.toggle("solid", window.scrollY > 40), { passive: true });

  (async () => {
    const fail = msg => { $("scFatal").textContent = msg; $("scFatal").hidden = false; };
    if (!client) return fail("A conexão com o sistema não está disponível.");
    if (!slug) return fail("Link incompleto. Peça à escola o link da página.");
    try {
      const { data, error } = await client.rpc("public_school_page", { p_slug: slug });
      if (error) throw error;
      render(data);
    } catch (e) { fail(String(e?.message || "Não foi possível abrir a página.")); }
  })();
})();
