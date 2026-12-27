import subprocess, os, csv, io
N='/var/lib/postgresql/kwmtsim'; S='/tmp/claude-0/s/057342850416/scratchpad'
M='/home/user/kwmt/supabase/migrations'
FP=open(S+'/aud/fp_query.sql').read()
def psql(db, sql=None, f=None):
    cmd=['psql','-h',N,'-U','postgres','-d',db,'-q','-v','ON_ERROR_STOP=1','-X']
    cmd+= ['-f',f] if f else ['-c',sql]
    r=subprocess.run(cmd,capture_output=True,text=True)
    if r.returncode: raise SystemExit(r.stderr)
    return r.stdout
def snap(db):
    out=psql(db, "set search_path=public,extensions; copy ("+FP+" select tipo,nome,md5(def) from fp) to stdout with csv")
    return {(r[0],r[1]):r[2] for r in csv.reader(io.StringIO(out))}
SUPA="""grant usage on schema public to anon, authenticated, service_role;
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
alter default privileges in schema public grant all on functions to anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to anon, authenticated, service_role;"""
def fresh(db):
    psql('postgres',f'drop database if exists {db}'); psql('postgres',f'create database {db}')
    psql(db,f=S+'/aud/stub_noroles.sql'); psql(db,SUPA)
rows=[]  # (mig, tipo, nome, md5 or 'REMOVIDO')
def run(db, steps, label_main=False):
    fresh(db); prev=snap(db)
    for tag,path in steps:
        psql(db,f=path); cur=snap(db)
        for k,v in cur.items():
            if prev.get(k)!=v: rows.append((tag,k[0],k[1],v))
        for k in prev:
            if k not in cur: rows.append((tag,k[0],k[1],'REMOVIDO'))
        prev=cur
    return prev
steps=[(f'{i:03d}',f'{M}/{f}') for i,f in enumerate(sorted(x for x in os.listdir(M) if x[:3]<'010'),1)]
final=run('fp_feature',steps)
rows_feature=list(rows)
# versão do main para a 001 (alternativa)
rows=[]; run('fp_main',[('001-main',S+'/producao/main_001.sql')])
alt=[r for r in rows]
with open(S+'/aud/hist.csv','w',newline='') as f:
    w=csv.writer(f)
    for r in rows_feature+alt: w.writerow(r)
print(len(rows_feature),'versões (feature)',len(alt),'(001 main)',len(final),'objetos finais')
from collections import Counter
print(Counter(r[0] for r in rows_feature))
