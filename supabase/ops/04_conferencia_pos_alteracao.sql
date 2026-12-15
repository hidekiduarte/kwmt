-- KWMT · Conferência DEPOIS de qualquer alteração no banco oficial (SOMENTE LEITURA)
-- Compara o banco atual com o backup kwmt_backup_antes_010 (criado pelo 01).
-- Resultado esperado depois de uma migration aditiva:
--   · DADOS: nenhuma tabela com MENOS linhas do que no backup;
--   · PROPRIETÁRIO: vínculo original presente e ativo;
--   · ESTRUTURA: só itens NOVO ou ALTERADO previstos no plano; nenhum REMOVIDO inesperado.
set search_path = public, extensions;

with ext as (select objid, classid from pg_depend where deptype='e'),
pub as (select oid from pg_namespace where nspname='public'),
rels as (select c.* from pg_class c where c.relnamespace=(select oid from pub) and c.relkind in ('r','p','v','m')
         and not exists(select 1 from ext where ext.objid=c.oid)),
fp(tipo, nome, def) as (
  select (case when relkind in ('v','m') then 'view' else 'tabela' end)::text, relname::text,
         case when relkind in ('v','m') then pg_get_viewdef(oid)
              else 'rls='||relrowsecurity||' force='||relforcerowsecurity end
  from rels
  union all
  select 'permissão tabela', r.relname,
         (select string_agg(ro||':'||array_to_string(array(select p from unnest(array['SELECT','INSERT','UPDATE','DELETE']) p
                 where has_table_privilege(ro, r.oid, p)),','),' ' order by ro) from unnest(array['anon','authenticated']) ro)
  from rels r
  union all
  select 'coluna', r.relname||'.'||a.attname,
         format_type(a.atttypid,a.atttypmod)||' notnull='||a.attnotnull||' default='||coalesce(pg_get_expr(d.adbin,d.adrelid),'')
           ||coalesce(' acl='||(select string_agg(x::text,',' order by x::text) from unnest(a.attacl) x),'')
  from rels r join pg_attribute a on a.attrelid=r.oid and a.attnum>0 and not a.attisdropped
  left join pg_attrdef d on d.adrelid=r.oid and d.adnum=a.attnum
  where r.relkind in ('r','p')
  union all
  select 'restrição', r.relname||'.'||co.conname, pg_get_constraintdef(co.oid)
  from rels r join pg_constraint co on co.conrelid=r.oid
  union all
  select 'índice', i.relname, pg_get_indexdef(i.oid)
  from rels r join pg_index x on x.indrelid=r.oid join pg_class i on i.oid=x.indexrelid
  union all
  select 'política', r.relname||'.'||p.polname,
         'cmd='||p.polcmd::text||' perm='||p.polpermissive||' roles='||
         coalesce((select string_agg(case when ro=0 then 'public' else ro::regrole::text end,',' order by 1) from unnest(p.polroles) ro),'')
         ||' using='||coalesce(pg_get_expr(p.polqual,p.polrelid),'')||' check='||coalesce(pg_get_expr(p.polwithcheck,p.polrelid),'')
  from rels r join pg_policy p on p.polrelid=r.oid
  union all
  select 'gatilho', t.tgrelid::regclass::text||'.'||t.tgname, pg_get_triggerdef(t.oid)
  from pg_trigger t where not t.tgisinternal
    and (t.tgrelid in (select oid from rels) or t.tgrelid='auth.users'::regclass)
  union all
  select 'função', p.proname||'('||pg_get_function_identity_arguments(p.oid)||')',
         'src='||md5(p.prosrc)||' secdef='||p.prosecdef||' vol='||p.provolatile::text||' lang='||l.lanname
         ||' ret='||pg_get_function_result(p.oid)||' cfg='||coalesce(array_to_string(p.proconfig,','),'')
  from pg_proc p join pg_language l on l.oid=p.prolang
  where p.pronamespace=(select oid from pub) and not exists(select 1 from ext where ext.objid=p.oid)
  union all
  select 'permissão função', p.proname||'('||pg_get_function_identity_arguments(p.oid)||')',
         'anon='||has_function_privilege('anon',p.oid,'EXECUTE')||' authenticated='||has_function_privilege('authenticated',p.oid,'EXECUTE')
  from pg_proc p
  where p.pronamespace=(select oid from pub) and not exists(select 1 from ext where ext.objid=p.oid)
),
atual as (select tipo, nome, def from fp),
saida(ordem, secao, item, status, detalhe) as (
  select 1, 'DADOS', m.tabela,
    case when n.v is null then 'TABELA SUMIU' when n.v < m.linhas then 'MENOS LINHAS'
         when n.v > m.linhas then 'MAIS LINHAS' else 'IGUAL' end,
    'backup '||m.linhas||' · agora '||coalesce(n.v::text,'—')
  from kwmt_backup_antes_010._manifesto m
  left join lateral (select (xpath('/row/n/text()', query_to_xml(format('select count(*) as n from public.%I', m.tabela), false, true, '')))[1]::text::bigint as v
                     where to_regclass('public.'||quote_ident(m.tabela)) is not null) n on true
  union all
  select 2, 'PROPRIETÁRIO', b.escola||' · '||b.role,
    case when m.id is null then 'VÍNCULO SUMIU' when m.role<>b.role or m.active<>b.active then 'VÍNCULO ALTERADO' else 'IGUAL' end,
    'usuário '||b.user_id||' · escola '||b.school_id
  from kwmt_backup_antes_010._proprietario b left join public.school_members m on m.id=b.id
  union all
  select 3, 'ESTRUTURA', coalesce(a.tipo,b.tipo)||' · '||coalesce(a.nome,b.nome),
    case when b.nome is null then 'NOVO' when a.nome is null then 'REMOVIDO' else 'ALTERADO' end,
    left(coalesce(a.def,b.definicao),200)
  from atual a full join kwmt_backup_antes_010._estrutura b on b.tipo=a.tipo and b.nome=a.nome
  where a.def is distinct from b.definicao
)
select secao, item, status, detalhe from saida
order by ordem, (status in ('IGUAL','NOVO','MAIS LINHAS')), secao, item;
