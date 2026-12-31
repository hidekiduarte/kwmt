(() => {
  "use strict";
  const $ = id => document.getElementById(id);
  const cfg = window.KWMT_SUPABASE_CONFIG || {};
  if (!cfg.url || !cfg.publishableKey || !window.supabase?.createClient) return showFatal("A conexão com o sistema não está disponível.");
  const client = window.supabase.createClient(cfg.url,cfg.publishableKey,{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}});
  let account=null;
  const esc=v=>String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
  const dateLabel=v=>new Date(v).toLocaleString("pt-BR",{dateStyle:"full",timeStyle:"short"});
  const statusLabel={pending:"Aguardando confirmação",approved:"Horário confirmado",rejected:"Solicitação recusada",cancelled:"Cancelada"};
  const statusTone={pending:"warn",approved:"good",rejected:"bad",cancelled:"bad"};
  function showFatal(msg){const s=$("studentStatus");if(s)s.textContent=msg;document.body.style.visibility="visible";}
  function message(msg){$("studentStatus").textContent=msg;}
  const option=(select,placeholder,rows,label)=>{
    select.replaceChildren(new Option(placeholder,""));
    (rows||[]).forEach(row=>select.add(new Option(label(row),row.id)));
  };
  async function requireStudent(){
    const {data:{session},error}=await client.auth.getSession();if(error)throw error;
    if(!session?.user){location.replace("./login.html");return null;}
    const {data,error:accountError}=await client.from("student_accounts").select("school_id,student_id").eq("user_id",session.user.id).eq("active",true).maybeSingle();
    if(accountError)throw accountError;
    if(!data){await client.auth.signOut();location.replace("./login.html");return null;}
    return data;
  }
  async function loadSelectors(){
    const [teachers,types,locations,packages,reservedLessons,pendingRequests]=await Promise.all([
      client.from("teachers").select("id,name").eq("school_id",account.school_id).eq("active",true).order("name"),
      client.from("lesson_types").select("id,name,duration_minutes").eq("school_id",account.school_id).eq("active",true).order("name"),
      client.from("school_locations").select("id,location_name,city,state").eq("school_id",account.school_id).eq("active",true).order("location_name"),
      client.from("student_packages").select("id,lessons_purchased,lessons_used,expires_at,status,package_offers(name)").eq("school_id",account.school_id).eq("student_id",account.student_id).eq("status","active").order("purchased_at",{ascending:false}),
      // Créditos reservados: aulas agendadas e pedidos pendentes já contam contra o pacote (mesma regra do banco).
      client.from("lessons").select("student_package_id").eq("school_id",account.school_id).eq("student_id",account.student_id).eq("status","scheduled").not("student_package_id","is",null),
      client.from("booking_requests").select("student_package_id").eq("school_id",account.school_id).eq("student_id",account.student_id).eq("status","pending").not("student_package_id","is",null)
    ]);
    for(const r of [teachers,types,locations,packages,reservedLessons,pendingRequests])if(r.error)throw r.error;
    const reserved={},pending={};
    (reservedLessons.data||[]).forEach(x=>{reserved[x.student_package_id]=(reserved[x.student_package_id]||0)+1;});
    (pendingRequests.data||[]).forEach(x=>{pending[x.student_package_id]=(pending[x.student_package_id]||0)+1;});
    const credits=p=>({used:Number(p.lessons_used||0),scheduled:reserved[p.id]||0,pending:pending[p.id]||0,
      left:Math.max(0,Number(p.lessons_purchased)-Number(p.lessons_used||0)-(reserved[p.id]||0)-(pending[p.id]||0))});
    option($("studentTeacher"),"Escolha o professor",teachers.data,x=>x.name);
    /* Aulas de 30 min: só o proprietário marca (no painel da escola). Aluno e público não veem essa opção. */
    option($("studentLessonType"),"Escolha a modalidade",(types.data||[]).filter(x=>Number(x.duration_minutes)>30),x=>x.name+" · "+x.duration_minutes+" min");
    option($("studentLocation"),"Escolha o local",locations.data,x=>x.location_name+" · "+x.city+"/"+x.state);
    const activePackages=(packages.data||[]).filter(p=>credits(p).left>0&&(!p.expires_at||new Date(p.expires_at)>new Date()));
    $("studentPackage").replaceChildren(new Option("Aula avulsa / sem pacote",""));
    activePackages.forEach(p=>{$("studentPackage").add(new Option((p.package_offers?.name||"Pacote")+" · "+credits(p).left+" crédito(s) disponível(is)",p.id));});
    renderPackages(packages.data||[],credits);
  }
  function renderPackages(rows,credits){
    const target=$("studentPackages");
    const data=rows||[];
    target.className="";
    target.innerHTML=data.length?data.map(p=>{
      const c=credits(p);
      const reservedText=(c.scheduled?' · '+c.scheduled+' agendada(s)':'')+(c.pending?' · '+c.pending+' aguardando confirmação':'');
      return '<article class="item portal-item"><strong>'+esc(p.package_offers?.name||"Pacote")+' <span class="pill '+(c.left<=1?"bad":c.left<=5?"warn":"good")+'">'+c.left+' disponível(is)</span></strong><div class="portal-meta">'+c.used+' de '+Number(p.lessons_purchased)+' aulas utilizadas'+esc(reservedText)+' · '+esc(p.status)+'</div></article>';
    }).join(""):'<div class="empty">Você ainda não tem pacotes cadastrados.</div>';
  }
  async function loadRequests(){
    const {data,error}=await client.from("booking_requests").select("id,starts_at,ends_at,status,note,review_note,teachers(name),lesson_types(name),school_locations(location_name)").eq("school_id",account.school_id).eq("student_id",account.student_id).order("created_at",{ascending:false});
    if(error)throw error;
    const target=$("studentRequests");target.className="";
    target.innerHTML=data?.length?data.map(r=>'<article class="item portal-item"><strong>'+esc(statusLabel[r.status]||r.status)+' <span class="pill '+(statusTone[r.status]||"warn")+'">'+esc(r.status)+'</span></strong><div class="portal-meta">'+esc(dateLabel(r.starts_at))+'<br>Professor: '+esc(r.teachers?.name||"A definir")+'<br>'+esc(r.lesson_types?.name||"Aula")+' · '+esc(r.school_locations?.location_name||"Local")+'</div>'+(r.review_note?'<p>'+esc(r.review_note)+'</p>':'')+'</article>').join(""):'<div class="empty">Você ainda não enviou solicitações.</div>';
  }
  async function loadLessons(){
    const {data,error}=await client.from("lessons").select("id,starts_at,ends_at,status,teachers(name),lesson_types(name),school_locations(location_name)").eq("school_id",account.school_id).order("starts_at",{ascending:true}); // RLS: só as aulas do aluno (sozinho ou na turma)
    if(error)throw error;
    const rows=data||[], now=Date.now();
    const upcoming=rows.filter(x=>x.status==="scheduled"&&new Date(x.ends_at).getTime()>=now);
    const history=rows.filter(x=>!upcoming.includes(x)).reverse();
    const markup=x=>'<article class="item portal-item"><strong>'+esc(x.lesson_types?.name||"Aula")+' <span class="pill '+(x.status==="completed"?"good":x.status==="cancelled"?"bad":"warn")+'">'+esc(x.status==="completed"?"Realizada":x.status==="cancelled"?"Cancelada":"Confirmada")+'</span></strong><div class="portal-meta">'+esc(dateLabel(x.starts_at))+'<br>Professor: '+esc(x.teachers?.name||"A definir")+' · '+esc(x.school_locations?.location_name||"Local")+'</div></article>';
    $("studentLessons").className="";
    $("studentLessons").innerHTML=upcoming.length?upcoming.map(markup).join(""):'<div class="empty">Você não tem aulas confirmadas no momento.</div>';
    if(history.length)$("studentLessons").innerHTML+='<h3>Histórico</h3>'+history.map(markup).join("");
  }
  async function refresh(){
    try{await Promise.all([loadRequests(),loadLessons()]);message("Suas informações estão atualizadas.");}
    catch(e){console.error("[KWMT aluno]",e);message("Não foi possível atualizar: "+(e.message||"erro desconhecido"));}
  }
  $("studentBookingForm").addEventListener("submit",async e=>{
    e.preventDefault();
    const button=$("studentBookingForm").querySelector('button[type="submit"]');
    button.disabled=true;button.textContent="Enviando...";
    try{
      const date=$("studentDate").value,time=$("studentTime").value;
      if(!date||!time)throw new Error("Informe a data e o horário desejados.");
      const startsAt=new Date(date+"T"+time+":00");
      if(Number.isNaN(startsAt.getTime()))throw new Error("Data ou horário inválido.");
      const {data,error}=await client.rpc("request_student_booking",{
        p_teacher_id:$("studentTeacher").value,
        p_lesson_type_id:$("studentLessonType").value,
        p_location_id:$("studentLocation").value,
        p_starts_at:startsAt.toISOString(),
        p_student_package_id:$("studentPackage").value||null,
        p_note:$("studentBookingNote").value.trim()||null
      });
      if(error)throw error;
      $("studentBookingStatus").textContent="Solicitação enviada. Aguarde a confirmação da escola ou do professor.";
      $("studentBookingForm").reset();
      $("studentDate").min=new Date().toLocaleDateString("en-CA");
      await loadSelectors();await refresh();
    }catch(err){$("studentBookingStatus").textContent="Não foi possível enviar: "+(err.message||"erro");}
    finally{button.disabled=false;button.textContent="Enviar solicitação";}
  });
  document.querySelectorAll("[data-portal-tab]").forEach(btn=>btn.addEventListener("click",()=>{
    document.querySelectorAll(".portal-section").forEach(s=>s.classList.toggle("active",s.id===btn.dataset.portalTab));
    document.querySelectorAll("[data-portal-tab]").forEach(b=>{b.classList.toggle("primary",b===btn);b.classList.toggle("secondary",b!==btn);});
  }));
  $("refreshStudentSchedule").addEventListener("click",refresh);
  $("studentSignOut").addEventListener("click",async()=>{await client.auth.signOut({ scope: "local" });location.replace("./login.html");});
  (async()=>{
    try{
      account=await requireStudent();if(!account)return;
      const {data:student,error}=await client.from("students").select("name").eq("school_id",account.school_id).eq("id",account.student_id).maybeSingle();
      if(error)throw error;
      $("studentGreeting").textContent="Olá, "+(student?.name||"aluno")+"!";
      $("studentDate").min=new Date().toLocaleDateString("en-CA");
      await loadSelectors();await refresh();document.body.style.visibility="visible";
    }catch(e){console.error("[KWMT aluno]",e);showFatal("Não foi possível validar seu acesso de aluno: "+(e.message||"erro"));}
  })();
})();