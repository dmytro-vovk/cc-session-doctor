#!/usr/bin/env python3
"""Throwaway analysis script from the 3 Dec 2026 research, not production code.
Run from inside ~/.claude/projects (it globs ./*/*.jsonl, last 14 days).
"""
import json,os,glob,time,collections,re
from datetime import datetime
now=time.time();cut=now-14*86400;out=[]
def ts(s):
  try: return datetime.fromisoformat(s.replace('Z','+00:00')).timestamp()
  except: return None
for f in glob.glob('./*/*.jsonl'):
  if os.stat(f).st_mtime<cut: continue
  sid=os.path.basename(f)[:-6]
  t0=t1=None;msgs={};tools=collections.Counter();reads=collections.Counter();comp=0;big=0;prompts=0;maxctx=0;models=collections.Counter()
  for line in open(f,errors='ignore'):
    try:d=json.loads(line)
    except:continue
    t=ts(d.get('timestamp','') or '')
    if t: t0=t if t0 is None else min(t0,t); t1=t if t1 is None else max(t1,t)
    if d.get('subtype')=='compact_boundary': comp+=1
    m=d.get('message') if isinstance(d.get('message'),dict) else {}
    if d.get('type')=='user' and isinstance(m.get('content'),str): prompts+=1
    if d.get('type')=='assistant' and m.get('usage'):
      u=m['usage'];msgs[m.get('id')]=u;models[m.get('model','?')]+=1
      maxctx=max(maxctx,u.get('input_tokens',0)+u.get('cache_read_input_tokens',0)+u.get('cache_creation_input_tokens',0))
      for c in m.get('content') or []:
        if isinstance(c,dict) and c.get('type')=='tool_use':
          tools[c['name']]+=1
          if c['name']=='Read': reads[c['input'].get('file_path','')]+=1
    if d.get('type')=='user' and isinstance(m.get('content'),list):
      for c in m['content']:
        if isinstance(c,dict) and c.get('type')=='tool_result':
          s=len(json.dumps(c.get('content','')))
          if s>40000: big+=1
  sub=glob.glob(f[:-6]+'/subagents/*.jsonl');subtok=0
  for sf in sub:
    seen={}
    for line in open(sf,errors='ignore'):
      if '"usage"' not in line: continue
      try:m=json.loads(line).get('message',{})
      except:continue
      if isinstance(m,dict) and m.get('usage'): seen[m.get('id')]=m['usage']
    subtok+=sum(u.get('input_tokens',0)+u.get('cache_read_input_tokens',0)+u.get('cache_creation_input_tokens',0)+u.get('output_tokens',0) for u in seen.values())
  inp=sum(u.get('input_tokens',0) for u in msgs.values());cr=sum(u.get('cache_read_input_tokens',0) for u in msgs.values());cc=sum(u.get('cache_creation_input_tokens',0) for u in msgs.values());o=sum(u.get('output_tokens',0) for u in msgs.values())
  if not msgs: continue
  out.append(dict(proj=re.sub(r'^-Users-[^-]+-Projects-','',f.split('/')[1])[:45],sid=sid[:8],hours=round(((t1 or 0)-(t0 or 0))/3600,1),turns=len(msgs),prompts=prompts,tok=inp+cr+cc+o,cache_write=cc,cache_read=cr,out=o,comp=comp,maxctx=maxctx,big=big,rereads=sum(v-1 for v in reads.values() if v>2),subagents=len(sub),subtok=subtok,top=tools.most_common(3),model=models.most_common(1)[0][0]))
json.dump(out,open(os.path.expanduser('~/sess.json'),'w'))
