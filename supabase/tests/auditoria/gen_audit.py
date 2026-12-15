import csv
S='/tmp/claude-0/s/057342850416/scratchpad'
FP=open(S+'/aud/fp_query.sql').read().split('\n',1)[1]  # sem o comentário inicial
rows=list(csv.reader(open(S+'/aud/hist.csv')))
q=lambda s:"'"+s.replace("'","''")+"'"
vals=',\n'.join(f"({q(m)},{q(t)},{q(n)},{q(h)})" for m,t,n,h in rows)
sql=f"""-- =====================================================================
-- KWMT · AUDITORIA COMPLETA DO BANCO OFICIAL (kwmt-sistema-staging)
-- SOMENTE LEITURA. A primeira linha coloca a execução em modo "read only":
-- se qualquer trecho tentasse gravar, o próprio Postgres recusaria com erro.
-- Não cria, não altera e não apaga nada. Não chama funções do KWMT.
-- Como usar: SQL Editor > New query > colar TUDO > Run.
-- Se aparecer um limite de linhas (ex.: "100 rows"), escolha "No limit".
-- Depois: "Export" > "Download CSV" e envie o arquivo (ou um print).
-- A longa lista "hist(...)" no meio são só impressões digitais (hashes md5)
-- das migrations 001–009, usadas para comparação. Não são dados.
-- =====================================================================
set transaction read only;
set local search_path = public, extensions;

{FP.rstrip()},
hist(mig, tipo, nome, h) as (values
{vals}
),
fe as (select tipo, nome, (array_agg(h order by mig desc))[1] as h_final,
              (array_agg(mig order by mig desc))[1] as mig_final
       from hist where mig <> '001-main' group by tipo, nome),
vivo as (select tipo, nome, md5(def) as h, def from fp),
cmp as (
  select coalesce(e.tipo, v.tipo) as tipo, coalesce(e.nome, v.nome) as nome, e.mig_final, e.h_final, v.h as h_vivo, v.def,
    case
      when e.tipo is null and v.h is not null then
        case when exists(select 1 from hist x where x.tipo=v.tipo and x.nome=v.nome) then 'DEVERIA TER SIDO REMOVIDO'
             else 'EXTRA (fora das migrations)' end
      when e.h_final = 'REMOVIDO' and v.h is null then 'OK'
      when e.h_final = 'REMOVIDO' then 'DEVERIA TER SIDO REMOVIDO'
      when v.h is null then 'AUSENTE'
      when v.h = e.h_final then 'OK'
      when exists(select 1 from hist x where x.tipo=e.tipo and x.nome=e.nome and x.h=v.h) then
        'VERSÃO ANTIGA (' || (select string_agg(x.mig, '/' order by x.mig) from hist x where x.tipo=e.tipo and x.nome=e.nome and x.h=v.h) || ')'
      else 'DIFERENTE'
    end as status
  from fe e full join vivo v on v.tipo=e.tipo and v.nome=e.nome
),
por_mig as (
  select h.mig,
    count(*) as itens,
    count(*) filter (where
        (h.h = 'REMOVIDO' and not exists(select 1 from vivo v where v.tipo=h.tipo and v.nome=h.nome))
     or (h.h <> 'REMOVIDO' and not exists(select 1 from vivo v where v.tipo=h.tipo and v.nome=h.nome)
         and exists(select 1 from hist l where l.tipo=h.tipo and l.nome=h.nome and l.mig > h.mig and l.mig<>'001-main' and l.h='REMOVIDO'))
     or (h.h <> 'REMOVIDO' and exists(select 1 from vivo v where v.tipo=h.tipo and v.nome=h.nome and
          (v.h = h.h or exists(select 1 from hist l where l.tipo=h.tipo and l.nome=h.nome and l.mig > h.mig and l.mig<>'001-main' and l.h=v.h))))
    ) as presentes
  from hist h where h.mig <> '001-main' group by h.mig
),
saida(ordem, secao, item, status, detalhe) as (
  -- A · ambiente
  select 1, 'A ambiente', 'PostgreSQL', 'INFO', version()
  union all select 1, 'A ambiente', 'extensão '||e.n,
    case when x.extname is null then 'AUSENTE' else 'OK' end, coalesce('versão '||x.extversion||' no schema '||x.extnamespace::regnamespace::text,'não instalada')
    from (values ('pgcrypto'),('btree_gist')) e(n) left join pg_extension x on x.extname=e.n
  -- B · resumo por migration
  union all select 2, 'B migrations', 'migration '||mig,
    case when presentes = itens then 'APLICADA' when presentes = 0 then 'PENDENTE' else 'PARCIAL' end,
    presentes||' de '||itens||' itens conferem'
    from por_mig
  union all select 2, 'B migrations', 'versão da 001 em uso', 'INFO',
    case when (select count(*) from cmp where status like 'VERSÃO ANTIGA (001-main%') > 0 then 'há objetos na versão da main'
         else 'versão da branch feature (com proteção de presença)' end
  -- C · objetos que não conferem
  union all select 3, 'C divergências', tipo||' · '||nome, status,
    'esperado da migration '||coalesce(mig_final,'—')||coalesce(' · atual: '||left(def,300),'')
    from cmp where status <> 'OK'
  union all select 3, 'C divergências', 'total de objetos conferidos', 'INFO',
    (select count(*) filter (where status='OK')||' OK de '||count(*) from cmp)
  -- D · conta original do proprietário (o e-mail não é exibido; só se confere)
  union all select 4, 'D proprietário', 'conta 64bd8b52-63e2-4fca-a1f5-783ce6cd8b6c',
    case when u.id is null then 'AUSENTE' else 'EXISTE' end,
    case when u.id is null then 'conta não encontrada'
         else 'e-mail confere com hidekiduarte@icloud.com=' || (lower(u.email) = 'hidekiduarte@icloud.com')
           ||' · confirmada='||(u.email_confirmed_at is not null)||' · criada em '||u.created_at::date
           ||' · último acesso '||coalesce(u.last_sign_in_at::date::text,'nunca') end
    from (values ('64bd8b52-63e2-4fca-a1f5-783ce6cd8b6c'::uuid)) k(id) left join auth.users u on u.id = k.id
  union all select 4, 'D proprietário', 'vínculo '||m.role||' · '||s.name, case when m.active then 'OK' else 'INATIVO' end,
    'escola '||s.id||' · criada pela conta='||(s.created_by = m.user_id)
    from public.school_members m join public.schools s on s.id=m.school_id
    where m.user_id = '64bd8b52-63e2-4fca-a1f5-783ce6cd8b6c'
  -- E · escolas
  union all select 5, 'E escolas', s.name, case when s.name like '[TESTE-CLAUDE]%' then 'TESTE' else 'REAL' end,
    s.id||' · vínculos '||(select count(*) from public.school_members x where x.school_id=s.id)
    ||' · professores '||(select count(*) from public.teachers x where x.school_id=s.id)
    ||' · alunos '||(select count(*) from public.students x where x.school_id=s.id)
    ||' · aulas '||(select count(*) from public.lessons x where x.school_id=s.id)
    ||' · pacotes '||(select count(*) from public.student_packages x where x.school_id=s.id)
    from public.schools s
  -- F · linhas por tabela
  union all select 6, 'F tabelas', 'linhas por tabela', 'INFO',
    (select string_agg(c.relname||'='||(xpath('/row/n/text()', query_to_xml(format('select count(*) as n from public.%I', c.relname), false, true, '')))[1]::text, ' · ' order by c.relname)
     from pg_class c where c.relnamespace='public'::regnamespace and c.relkind in ('r','p'))
  -- G · contas de acesso: só o total geral e as 4 contas de TESTE conhecidas
  union all select 7, 'G contas', 'total de contas', 'INFO',
    count(*)||' contas · '||count(*) filter (where email_confirmed_at is null)||' sem confirmação' from auth.users
  union all select 7, 'G contas', 'teste '||k.papel||' · '||k.id,
    case when u.id is not null then 'EXISTE' when o.id is not null then 'EXISTE COM OUTRO ID' else 'NÃO EXISTE' end,
    case when coalesce(u.id,o.id) is null then 'nem o ID nem o e-mail de teste foram encontrados'
         else 'id '||coalesce(u.id,o.id)||' · e-mail de teste confere='||(lower(coalesce(u.email,o.email))=k.email)
           ||' · confirmada='||(coalesce(u.email_confirmed_at,o.email_confirmed_at) is not null)
           ||' · registro atualizado em '||coalesce(coalesce(u.updated_at,o.updated_at)::timestamp(0)::text,'?')
           ||' · último acesso '||coalesce(coalesce(u.last_sign_in_at,o.last_sign_in_at)::timestamp(0)::text,'nunca')
           ||' · bloqueada='||coalesce(((to_jsonb(coalesce(u,o))->>'banned_until')::timestamptz > now())::text,'false')
           ||' · excluída='||((to_jsonb(coalesce(u,o))->>'deleted_at') is not null) end
    from (values
      ('dono',    '5750db17-04b3-47bf-bcc6-975a470e8ce4'::uuid, 'kwmt.teste.dono+t1213@example.com'),
      ('prof A',  '7b3e7b68-e27b-4ad2-b053-4bab36210a17'::uuid, 'kwmt.teste.prof.a+t1213@example.com'),
      ('aluno A', '04cb15e9-85ec-4395-ab78-2a7b28b3c8b8'::uuid, 'kwmt.teste.aluno.a+t1213@example.com'),
      ('aluno B', '246a892a-1748-446a-adb8-08ba279dbe3b'::uuid, 'kwmt.teste.aluno.b+t1213@example.com')) k(papel, id, email)
    left join auth.users u on u.id = k.id
    left join auth.users o on u.id is null and lower(o.email) = k.email
  -- H · pontos de atenção para a migration 010 (consultas só rodam se as tabelas existirem)
  union all select 8, 'H atenção', c.item, 'INFO',
    case when c.req is not null and not c.ok then 'não se aplica (estrutura ausente: '||c.req||')'
         else (xpath('/row/v/text()', query_to_xml(c.q, false, true, '')))[1]::text end
  from (values
    ('aulas agendadas sobrepostas do mesmo professor', null, true,
     $q$select count(*)::text as v from public.lessons a join public.lessons b on a.teacher_id=b.teacher_id and a.id<b.id and a.status='scheduled' and b.status='scheduled' and tstzrange(a.starts_at,a.ends_at,'[)') && tstzrange(b.starts_at,b.ends_at,'[)')$q$),
    ('aulas agendadas sobrepostas do mesmo aluno', null, true,
     $q$select count(*)::text as v from public.lessons a join public.lessons b on a.student_id=b.student_id and a.id<b.id and a.status='scheduled' and b.status='scheduled' and tstzrange(a.starts_at,a.ends_at,'[)') && tstzrange(b.starts_at,b.ends_at,'[)')$q$),
    ('tipos de aula (nome · duração · preço)', null, true,
     $q$select coalesce(string_agg(name||' '||duration_minutes||'min R$'||price||case when active then '' else ' (inativo)' end, ' · '),'nenhum') as v from public.lesson_types$q$),
    ('status de aulas em uso', null, true,
     $q$select coalesce(string_agg(status||'='||n, ' · '),'nenhuma aula') as v from (select status, count(*) n from public.lessons group by 1) z$q$),
    ('pacotes com mais aulas reservadas que compradas', 'lessons.student_package_id',
     exists(select 1 from information_schema.columns where table_schema='public' and table_name='lessons' and column_name='student_package_id'),
     $q$select count(*)::text as v from public.student_packages p where p.lessons_purchased < coalesce(p.lessons_used,0) + (select count(*) from public.lessons l where l.student_package_id=p.id and l.status='scheduled')$q$),
    ('solicitações de agendamento pendentes', 'booking_requests', to_regclass('public.booking_requests') is not null,
     $q$select count(*)::text as v from public.booking_requests where status='pending'$q$),
    ('aulas sem tipo / sem local', 'lessons.location_id',
     exists(select 1 from information_schema.columns where table_schema='public' and table_name='lessons' and column_name='location_id'),
     $q$select count(*) filter (where lesson_type_id is null)||' sem tipo · '||count(*) filter (where location_id is null)||' sem local' as v from public.lessons$q$)
  ) c(item, req, ok, q)
)
select secao, item, status, detalhe from saida order by ordem, secao, status <> 'AUSENTE', item;
"""
open('/home/user/kwmt/supabase/ops/03_auditoria_completa.sql','w').write(sql)
print(len(sql))
