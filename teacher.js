(() => {
  "use strict";
  const $ = id => document.getElementById(id);
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  if (!cfg.url || !cfg.publishableKey || !window.supabase?.createClient) return showFatal("A conexão com o sistema não está disponível.");
  const client = window.supabase.createClient(cfg.url, cfg.publishableKey, {auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}});
  let teacher = null;
  const esc = v => String(v ?? "").replace(/[&<>"']/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
  const fmtDate = v => new Date(v).toLocaleString("pt-BR",{dateStyle:"full",timeStyle:"short"});
  const statusName = {scheduled:"Agendada",completed:"Realizada",cancelled:"Cancelada"};
  function showFatal(msg){ const s=$("teacherStatus"); if(s)s.textContent=msg; document.body.style.visibility="visible"; }
  function message(msg){$("teacherStatus").textContent=msg;}
  async function getTeacher(){
    const {data:{session},error}=await client.auth.getSession(); if(error)throw error;
    if(!session?.user){location.replace("./login.html");return null;}
    const {data,error:queryError}=await client.from("teachers").select("id,school_id,name").eq("user_id",session.user.id).eq("active",true).maybeSingle();
    if(queryError)throw queryError;
    if(!data){await client.auth.signOut();location.replace("./login.html");return null;}
    return data;
  }
  function itemMarkup(row, isRequest=false){
    const start=fmtDate(row.starts_at);
    const student=row.students?.name || "Aluno";
    const type=row.lesson_types?.name || "Aula";
    const locationName=row.school_locations?.location_name || "Local a confirmar";
    if(isRequest){
      return '<article class="item portal-item"><strong>'+esc(student)+' · Solicitação pendente</strong><div class="portal-meta">'+esc(start)+'<br>'+esc(type)+' · '+esc(locationName)+'</div>'+(row.note?'<p>'+esc(row.note)+'</p>':'')+'<div class="request-actions"><button class="primary" data-review="approve" data-id="'+esc(row.id)+'" type="button">Aceitar horário</button><button class="secondary" data-review="reject" data-id="'+esc(row.id)+'" type="button">Recusar</button></div></article>';
    }
    const status=row.status || "scheduled";
    const canConfirm=status==="scheduled" && new Date(row.ends_at).getTime()<=Date.now();
    return '<article class="item portal-item"><strong>'+esc(student)+' <span class="pill '+(status==="completed"?"good":status==="cancelled"?"bad":"warn")+'">'+esc(statusName[status]||status)+'</span></strong><div class="portal-meta">'+esc(start)+'<br>'+esc(type)+' · '+esc(locationName)+'</div>'+(canConfirm?'<button class="secondary" data-confirm="'+esc(row.id)+'" type="button">Confirmar presença</button>':'')+'</article>';
  }
  async function loadRequests(){
    const target=$("teacherRequests"); target.className="empty";target.textContent="Carregando solicitações...";
    const {data,error}=await client.from("booking_requests").select("id,starts_at,ends_at,note,status,students(name),lesson_types(name),school_locations(location_name)").eq("school_id",teacher.school_id).eq("teacher_id",teacher.id).eq("status","pending").order("starts_at");
    if(error)throw error;
    target.className="";target.innerHTML=data?.length?data.map(x=>itemMarkup(x,true)).join(""):'<div class="empty">Nenhuma solicitação pendente.</div>';
  }
  async function loadLessons(){
    const {data,error}=await client.from("lessons").select("id,starts_at,ends_at,status,students(name),lesson_types(name),school_locations(location_name)").eq("school_id",teacher.school_id).eq("teacher_id",teacher.id).order("starts_at",{ascending:true});
    if(error)throw error;
    const now=Date.now(), future=(data||[]).filter(x=>x.status==="scheduled" && new Date(x.ends_at).getTime()>=now), history=(data||[]).filter(x=>!future.includes(x));
    $("teacherUpcoming").className="";$("teacherUpcoming").innerHTML=future.length?future.map(x=>itemMarkup(x)).join(""):'<div class="empty">Você não tem próximas aulas agendadas.</div>';
    $("teacherHistory").className="";$("teacherHistory").innerHTML=history.length?history.slice().reverse().map(x=>itemMarkup(x)).join(""):'<div class="empty">Nenhuma aula no histórico.</div>';
  }
  async function refresh(){
    try{await Promise.all([loadRequests(),loadLessons()]);message("Agenda atualizada.");}
    catch(e){console.error("[KWMT professor]",e);message("Não foi possível atualizar: "+(e.message||"erro desconhecido"));}
  }
  document.querySelectorAll("[data-portal-tab]").forEach(btn=>btn.addEventListener("click",()=>{
    document.querySelectorAll(".portal-section").forEach(s=>s.classList.toggle("active",s.id===btn.dataset.portalTab));
    document.querySelectorAll("[data-portal-tab]").forEach(b=>{b.classList.toggle("primary",b===btn);b.classList.toggle("secondary",b!==btn);});
  }));
  document.addEventListener("click",async e=>{
    const review=e.target.closest("[data-review]");
    if(review){review.disabled=true;try{const {error}=await client.rpc("review_student_booking_request",{p_request_id:review.dataset.id,p_approve:review.dataset.review==="approve",p_note:null});if(error)throw error;message(review.dataset.review==="approve"?"Horário confirmado e adicionado à sua agenda.":"Solicitação recusada.");await refresh();}catch(err){message("Não foi possível responder: "+(err.message||"erro"));review.disabled=false;}}
    const confirm=e.target.closest("[data-confirm]");
    if(confirm){confirm.disabled=true;try{const {error}=await client.rpc("confirm_lesson_attendance",{target_lesson:confirm.dataset.confirm});if(error)throw error;message("Presença confirmada.");await refresh();}catch(err){message("Não foi possível confirmar: "+(err.message||"erro"));confirm.disabled=false;}}
  });
  $("refreshTeacherRequests").addEventListener("click",refresh);
  $("refreshTeacherLessons").addEventListener("click",refresh);
  $("teacherSignOut").addEventListener("click",async()=>{await client.auth.signOut();location.replace("./login.html");});
  (async()=>{try{teacher=await getTeacher();if(!teacher)return;$("teacherGreeting").textContent="Olá, "+teacher.name+"!";await refresh();document.body.style.visibility="visible";}catch(e){console.error(e);showFatal("Não foi possível validar seu acesso de professor: "+(e.message||"erro"));}})();
})();