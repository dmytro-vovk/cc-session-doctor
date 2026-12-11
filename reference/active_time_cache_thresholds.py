#!/usr/bin/env python3
"""Throwaway analysis script from the 3 Dec 2026 research, not production code.
Run from inside ~/.claude/projects (it globs ./*/*.jsonl, last 14 days).
"""
import json,os,glob,time,re,collections
from datetime import datetime
P=lambda s: datetime.fromisoformat(s.replace('Z','+00:00')).timestamp()
t_start=time.time();nbytes=0
now=time.time();cut=now-14*86400;S=[];ctx_turn=[];rebuild=[];tot=collections.Counter()
for f in glob.glob('./*/*.jsonl'):
  if os.stat(f).st_mtime<cut: continue
  nbytes+=os.path.getsize(f)
  ts=[];msgs={};comp=0
  with open(f,'rb') as fh:
    for raw in fh:
      if b'"timestamp"' not in raw: continue
      l=raw.decode('utf-8','ignore')
      m=re.search(r'"timestamp":"([^"]+)"',l)
      if m:
        try: ts.append(P(m.group(1)))
        except: pass
      if 'compact_boundary' in l: comp+=1
      if '"usage"' in l and '"assistant"' in l:
        try:d=json.loads(l);mm=d['message'];msgs[mm.get('id')]=(mm['usage'],mm.get('model'))
        except: pass
  if not msgs or not ts: continue
  ts.sort();active=sum(min(b-a,1800) for a,b in zip(ts,ts[1:]) if b-a<1800)
  cw=sum(u.get('cache_creation_input_tokens',0) for u,_ in msgs.values())
  for u,_ in msgs.values():
    c=u.get('input_tokens',0)+u.get('cache_read_input_tokens',0)+u.get('cache_creation_input_tokens',0);ctx_turn.append(c)
    if u.get('cache_creation_input_tokens',0)>200000: rebuild.append(u['cache_creation_input_tokens'])
    for k in('input_tokens','cache_read_input_tokens','cache_creation_input_tokens','output_tokens'): tot[k]+=u.get(k,0)
  S.append(dict(p=re.sub(r'^-Users-[^-]+-Projects-','',f.split('/')[1])[:40],span=(ts[-1]-ts[0])/3600,active=active/3600,turns=len(msgs),comp=comp,cw=cw,
    rb=sum(1 for u,_ in msgs.values() if u.get('cache_creation_input_tokens',0)>200000)))
el=time.time()-t_start
def q(v,ps=(50,90,95,99)):
  v=sorted(v);return {p:round(v[min(len(v)-1,int(len(v)*p/100))],1) for p in ps}
print(f'READ COST: full parse of {nbytes/2**30:.2f} GB (14d) in {el:.0f}s over the VM mount = {nbytes/2**20/el:.0f} MB/s')
print('SPAN vs ACTIVE hours, top 8 by span:')
for x in sorted(S,key=lambda x:-x['span'])[:8]: print(f"  {x['p']}: span {x['span']:.0f}h active {x['active']:.1f}h turns {x['turns']}")
print('active hours pct',q([x['active'] for x in S]),' span pct',q([x['span'] for x in S]))
print('context per turn pct (K)',{k:round(v/1000) for k,v in q(ctx_turn).items()})
print('compactions per session pct',q([x['comp'] for x in S]))
print('TOKENS by kind (14d, main threads):',{k:f'{v/1e9:.2f}B' for k,v in tot.items()})
print('cache rebuilds >200K in one request:',len(rebuild),'total',round(sum(rebuild)/1e9,2),'B tokens; median',round(sorted(rebuild)[len(rebuild)//2]/1000),'K')
print('top sessions by cache writes:')
for x in sorted(S,key=lambda x:-x['cw'])[:8]: print(f"  {x['p']}: cache writes {x['cw']/1e6:.0f}M, rebuilds>200K {x['rb']}, active {x['active']:.0f}h")
