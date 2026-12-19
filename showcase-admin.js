/* KWMT — editor da vitrine da escola (migration 019).
 * Textos, listas e fotos (enviadas do celular, reduzidas antes de subir).
 */
(() => {
  "use strict";
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  if (!cfg.url || !cfg.publishableKey || !window.supabase?.createClient) return;
  const client = window.supabase.createClient(cfg.url, cfg.publishableKey, {
    auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
  });
  const $ = id => document.getElementById(id);
  const esc = v => String(v ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
  const toast = message => {
    const el = $("toast"); if (!el) return;
    el.textContent = message; el.style.display = "block";
    clearTimeout(toast.timer); toast.timer = setTimeout(() => { el.style.display = "none"; }, 3800);
  };
  const BUCKET = "school-media";
  const photoUrl = path => cfg.url + "/storage/v1/object/public/" + BUCKET + "/" + String(path).split("/").map(encodeURIComponent).join("/");
  const publicLink = slug => new URL("escola.html?escola=" + encodeURIComponent(slug), window.location.href).href;

  // Listas simples: [campo, rótulo, limite, tipo/placeholder]
  const LISTS = {
    highlights: { max: 4, title: "Destaques", note: "Números que chamam atenção, na faixa logo abaixo da abertura.", add: "＋ Destaque",
      fields: [["value", "Destaque", 14, "Ex.: 12 anos"], ["label", "Texto", 70, "Ex.: ensinando surf"]] },
    method: { max: 4, title: null, add: "＋ Pilar do método",
      fields: [["title", "Título", 60, "Ex.: Análise de vídeo"], ["text", "Texto", 220, "textarea"]] },
    lesson_info: { max: 6, title: "Como é a aula", note: "O que o aluno precisa saber antes da primeira aula.", add: "＋ Item",
      fields: [["title", "Título", 50, "Ex.: O que vestir"], ["text", "Texto", 240, "textarea"]] },
    trips: { max: 12, title: null, add: "＋ Viagem",
      fields: [["date", "Data de saída", 10, "date"], ["place", "Destino", 50, "Ex.: Maldivas"], ["note", "Observação", 90, "Ex.: 10 dias de barco"]] },
    services: { max: 6, title: "Serviços", note: "O que a escola oferece. O botão leva para o agendamento ou para o WhatsApp.", add: "＋ Serviço",
      fields: [["title", "Título", 50, "Ex.: Treino de performance"], ["text", "Texto", 240, "textarea"],
        ["action", "Botão", 0, "select:agendar=Agendar aula|whatsapp=Falar no WhatsApp|nenhum=Sem botão"]] }
  };
  const EMPTY = { highlights: { value: "", label: "" }, method: { title: "", text: "" }, lesson_info: { title: "", text: "" },
    trips: { date: "", place: "", note: "" }, services: { title: "", text: "", action: "agendar" } };

  let state = null; // { school_id, slug, enabled, booking_enabled, content }
  let loaded = false;

  // ---------------------------------------------------------------- caminho "a.0.b"
  function getPath(obj, path) { return path.split(".").reduce((o, k) => (o == null ? undefined : o[k]), obj); }
  function setPath(obj, path, value) {
    const keys = path.split("."); let o = obj;
    keys.slice(0, -1).forEach((k, i) => { if (o[k] == null) o[k] = /^\d+$/.test(keys[i + 1]) ? [] : {}; o = o[k]; });
    o[keys[keys.length - 1]] = value;
  }

  // ---------------------------------------------------------------- montagem
  function input(path, label, max, kind) {
    const value = getPath(state.content, path) ?? "";
    if (kind === "textarea") return "<label>" + esc(label) + '<textarea rows="3" maxlength="' + max + '" data-path="' + path + '">' + esc(value) + "</textarea></label>";
    if (kind === "date") return "<label>" + esc(label) + '<input type="date" data-path="' + path + '" value="' + esc(value) + '"></label>';
    if (String(kind).startsWith("select:")) {
      const opts = kind.slice(7).split("|").map(o => o.split("="));
      return "<label>" + esc(label) + '<select data-path="' + path + '">' + opts.map(([v, t]) => '<option value="' + v + '"' + (v === value ? " selected" : "") + ">" + esc(t) + "</option>").join("") + "</select></label>";
    }
    return "<label>" + esc(label) + '<input maxlength="' + max + '" data-path="' + path + '" value="' + esc(value) + '" placeholder="' + esc(kind || "") + '"></label>';
  }
  function photoSlot(path, label) {
    const value = getPath(state.content, path);
    return '<div class="sc-slot"><span class="sc-slot-label">' + esc(label) + "</span>" +
      (value ? '<img src="' + esc(photoUrl(value)) + '" alt="">' : '<div class="sc-slot-empty">Sem foto</div>') +
      '<div class="sc-slot-actions"><label class="secondary sc-file">' + (value ? "Trocar" : "Enviar foto") +
      '<input type="file" accept="image/*" data-upload="' + path + '" hidden></label>' +
      (value ? '<button class="secondary" type="button" data-clear="' + path + '">Tirar</button>' : "") + "</div></div>";
  }
  function listBlock(key) {
    const L = LISTS[key];
    const rows = state.content[key] || [];
    return '<div class="sc-list" data-list="' + key + '">' + rows.map((_, i) => '<div class="sc-row">' +
      L.fields.map(([f, label, max, kind]) => input(key + "." + i + "." + f, label, max, kind)).join("") +
      '<button class="sc-remove" type="button" data-remove="' + key + "." + i + '" aria-label="Remover">Remover</button></div>').join("") +
      (rows.length < L.max ? '<button class="secondary sc-add" type="button" data-add="' + key + '">' + esc(L.add) + "</button>" : '<p class="note">Limite de ' + L.max + " itens.</p>") + "</div>";
  }
  function panel(title, note, body, eyebrow) {
    return '<div class="panel">' + (eyebrow ? '<p class="eyebrow">' + eyebrow + "</p>" : "") + "<h2>" + esc(title) + "</h2>" + (note ? '<p class="note">' + esc(note) + "</p>" : "") + body + "</div>";
  }
  function render() {
    const c = state.content;
    ["highlights", "photos", "method", "people", "lesson_info", "trips", "services"].forEach(k => { if (!Array.isArray(c[k])) c[k] = []; });
    const link = publicLink(state.slug);
    const people = c.people.map((p, i) => {
      if (!Array.isArray(p.items)) p.items = [];
      return '<div class="sc-person-edit"><div class="sc-row-head"><b>' + esc(p.name || "Atleta " + (i + 1)) + '</b><button class="sc-remove" type="button" data-remove="people.' + i + '">Remover</button></div>' +
        input("people." + i + ".name", "Nome", 60, "Ex.: Ana Lima") + input("people." + i + ".role", "Descrição", 80, "Ex.: Sub-12 · Praia da Baleia") +
        input("people." + i + ".instagram", "Instagram (só o nome)", 30, "Ex.: analima") + photoSlot("people." + i + ".photo", "Foto") +
        '<p class="sub-title">Conquistas</p>' + p.items.map((_, j) => '<div class="sc-row">' +
          input("people." + i + ".items." + j + ".title", "Conquista", 90, "Ex.: Campeã sub-12") +
          input("people." + i + ".items." + j + ".detail", "Detalhe", 120, "Ex.: 1ª etapa · jul/2026") +
          input("people." + i + ".items." + j + ".url", "Link do resultado (opcional)", 300, "https://") +
          '<button class="sc-remove" type="button" data-remove="people.' + i + ".items." + j + '">Remover</button></div>').join("") +
        (p.items.length < 4 ? '<button class="secondary sc-add" type="button" data-add-item="' + i + '">＋ Conquista</button>' : "") + "</div>";
    }).join("");
    const photos = '<div class="sc-thumbs">' + c.photos.map((ph, i) => '<div class="sc-thumb"><img src="' + esc(photoUrl(ph.path)) + '" alt="">' +
      input("photos." + i + ".caption", "Legenda", 90, "Ex.: Aluna na primeira onda") +
      '<button class="sc-remove" type="button" data-remove="photos.' + i + '">Remover</button></div>').join("") + "</div>" +
      (c.photos.length < 12 ? '<label class="secondary sc-file sc-add">＋ Adicionar fotos<input type="file" accept="image/*" multiple data-upload="photos" hidden></label>' : '<p class="note">Limite de 12 fotos.</p>');

    $("showcaseEditor").className = "";
    $("showcaseEditor").innerHTML =
      panel("Vitrine da escola", "A vitrine usa o mesmo endereço do agendamento online.",
        '<label class="check-row bk-toggle"><input id="scEnabled" type="checkbox"' + (state.enabled ? " checked" : "") + "> Vitrine ligada (aparece para o público)</label>" +
        '<label>Endereço da página<input id="scSlug" maxlength="40" value="' + esc(state.slug) + '"></label>' +
        (state.enabled ? '<div class="invite-result"><p class="eyebrow">LINK DA VITRINE</p><input id="scLink" readonly value="' + esc(link) + '"><div class="invite-actions"><button id="scCopy" class="secondary" type="button">Copiar link</button><a class="secondary bk-open" href="' + esc(link) + '" target="_blank" rel="noopener">Abrir</a></div>' +
          '<a class="primary invite-whatsapp" target="_blank" rel="noopener" href="https://wa.me/?text=' + encodeURIComponent("Conheça a " + state.school + ": " + link + " 🤙") + '">Divulgar pelo WhatsApp</a></div>' : "") +
        (state.booking_enabled ? "" : '<p class="note">O agendamento online está desligado: a vitrine aparece sem botões de agendar e sem preços. Ligue em Ajustes → Página de agendamento.</p>'), "PÁGINA DA ESCOLA") +
      panel("Abertura", "O topo da página: a primeira coisa que o aluno vê.",
        input("headline", "Frase de destaque", 70, "Ex.: Do primeiro drop ao primeiro campeonato") + input("intro", "Apresentação curta", 320, "textarea") +
        '<div class="sc-slots">' + photoSlot("hero_photo", "Foto de capa") + photoSlot("logo", "Logo") + "</div>") +
      panel(LISTS.highlights.title, LISTS.highlights.note, listBlock("highlights")) +
      panel("Fotos", "Fotos das aulas. Tocando, o aluno vê a foto grande. As fotos são reduzidas antes de enviar.", photos) +
      panel("Quem somos", "A história da escola e o jeito de ensinar.",
        input("about_title", "Título", 60, "Ex.: Quem é a escola de HD") + input("about_text", "Texto", 1500, "textarea") +
        '<p class="sub-title">Pilares do método</p>' + listBlock("method") + input("instagram", "Instagram da escola (só o nome)", 30, "Ex.: escoladehd")) +
      panel("Conquistas", "Atletas e alunos com resultados, com link para a notícia.", people +
        (c.people.length < 6 ? '<button class="secondary sc-add" type="button" data-add-person>＋ Atleta</button>' : "")) +
      panel(LISTS.lesson_info.title, LISTS.lesson_info.note, listBlock("lesson_info")) +
      panel("Viagens", "Próximas surf trips. Viagens com data passada somem sozinhas. O botão “Quero ir” abre o WhatsApp da escola.",
        input("trips_text", "Texto da seção", 300, "textarea") + listBlock("trips")) +
      panel(LISTS.services.title, LISTS.services.note, listBlock("services"));
    $("scPreviewLink").href = link; $("scPreviewLink").hidden = !state.enabled;
  }

  async function load() {
    try {
      const { data, error } = await client.rpc("get_showcase");
      if (error) throw error;
      state = data; loaded = true;
      state.content = state.content || {};
      render();
    } catch (error) {
      $("showcaseEditor").className = "empty";
      $("showcaseEditor").textContent = "Não foi possível carregar a vitrine: " + (error?.message || "");
    }
  }

  // ---------------------------------------------------------------- fotos
  function resizeImage(file, max = 1600) {
    return new Promise((resolve, reject) => {
      if (typeof document.createElement("canvas").toBlob !== "function" || !window.URL?.createObjectURL) return reject(new Error("sem canvas"));
      const img = new Image();
      img.onload = () => {
        const scale = Math.min(1, max / Math.max(img.width, img.height));
        const canvas = document.createElement("canvas");
        canvas.width = Math.round(img.width * scale); canvas.height = Math.round(img.height * scale);
        const ctx = canvas.getContext("2d");
        if (!ctx) return reject(new Error("sem canvas"));
        ctx.drawImage(img, 0, 0, canvas.width, canvas.height);
        canvas.toBlob(b => b ? resolve(b) : reject(new Error("falhou")), "image/jpeg", 0.82);
        URL.revokeObjectURL(img.src);
      };
      img.onerror = () => reject(new Error("imagem inválida"));
      img.src = URL.createObjectURL(file);
    });
  }
  async function uploadOne(file) {
    if (!/^image\//.test(file.type)) throw new Error("Escolha um arquivo de imagem.");
    let blob = file, type = file.type;
    try { blob = await resizeImage(file); type = "image/jpeg"; } catch (_) { /* envia o original */ }
    if (!["image/jpeg", "image/png", "image/webp"].includes(type)) throw new Error("Use foto em JPG, PNG ou WEBP.");
    if (blob.size > 5 * 1024 * 1024) throw new Error("Foto muito grande (máximo 5 MB).");
    const ext = type === "image/png" ? "png" : type === "image/webp" ? "webp" : "jpg";
    const path = state.school_id + "/" + Date.now().toString(36) + "-" + Math.random().toString(36).slice(2, 8) + "." + ext;
    const { error } = await client.storage.from(BUCKET).upload(path, blob, { contentType: type, upsert: false, cacheControl: "31536000" });
    if (error) throw error;
    return path;
  }
  function removeFile(path) {
    if (path && String(path).startsWith(state.school_id + "/")) client.storage.from(BUCKET).remove([path]).catch(() => {});
  }

  // ---------------------------------------------------------------- eventos
  const editor = $("showcaseEditor");
  editor?.addEventListener("input", e => {
    const path = e.target.dataset.path;
    if (path) setPath(state.content, path, e.target.value);
    if (e.target.id === "scSlug") {
      const clean = e.target.value.toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "").replace(/[^a-z0-9-]+/g, "-").replace(/-{2,}/g, "-");
      if (clean !== e.target.value) e.target.value = clean;
      state.slug = clean;
    }
  });
  editor?.addEventListener("change", async e => {
    if (e.target.id === "scEnabled") { state.enabled = e.target.checked; return; }
    if (e.target.dataset.path && e.target.tagName === "SELECT") { setPath(state.content, e.target.dataset.path, e.target.value); return; }
    const target = e.target.dataset.upload;
    if (!target || !e.target.files?.length) return;
    const files = [...e.target.files];
    toast(files.length > 1 ? "Enviando " + files.length + " fotos…" : "Enviando foto…");
    try {
      if (target === "photos") {
        const room = 12 - state.content.photos.length;
        for (const f of files.slice(0, room)) state.content.photos.push({ path: await uploadOne(f), caption: "" });
        if (files.length > room) toast("Só cabem 12 fotos; as demais ficaram de fora.");
      } else {
        const old = getPath(state.content, target);
        setPath(state.content, target, await uploadOne(files[0]));
        removeFile(old);
      }
      render();
      toast("Foto enviada. Toque em Salvar vitrine para publicar.");
    } catch (error) { toast(error?.message || "Não foi possível enviar a foto."); }
  });
  editor?.addEventListener("click", async e => {
    const t = e.target;
    if (t.id === "scCopy") {
      try { await navigator.clipboard.writeText($("scLink").value); toast("Link copiado."); } catch (_) { window.prompt("Copie o link:", $("scLink").value); }
      return;
    }
    if (t.dataset.add) { state.content[t.dataset.add].push({ ...EMPTY[t.dataset.add] }); render(); return; }
    if (t.dataset.addPerson !== undefined) { state.content.people.push({ name: "", role: "", instagram: "", items: [] }); render(); return; }
    if (t.dataset.addItem !== undefined) { state.content.people[Number(t.dataset.addItem)].items.push({ title: "", detail: "", url: "" }); render(); return; }
    if (t.dataset.remove) {
      const keys = t.dataset.remove.split("."); const idx = Number(keys.pop());
      const list = getPath(state.content, keys.join("."));
      const [gone] = list.splice(idx, 1);
      if (keys.join(".") === "photos") removeFile(gone?.path);
      if (keys.length === 1 && keys[0] === "people") removeFile(gone?.photo);
      render(); return;
    }
    if (t.dataset.clear) { removeFile(getPath(state.content, t.dataset.clear)); setPath(state.content, t.dataset.clear, null); render(); }
  });
  $("showcaseForm")?.addEventListener("submit", async e => {
    e.preventDefault();
    if (!state) return;
    const button = e.currentTarget.querySelector('button[type="submit"]');
    button.disabled = true;
    try {
      const { data, error } = await client.rpc("save_showcase", { p: { enabled: state.enabled, slug: (state.slug || "").replace(/^-+|-+$/g, ""), content: state.content } });
      if (error) throw error;
      state = data; render();
      toast(state.enabled ? "Vitrine publicada. Abra o link para ver." : "Vitrine salva (desligada).");
    } catch (error) { toast(error?.message || "Não foi possível salvar."); }
    finally { button.disabled = false; }
  });

  document.addEventListener("kwmt:tab", e => { if (e.detail === "showcase" && !loaded) load(); });
  window.KWMTShowcase = Object.freeze({ load });
})();
