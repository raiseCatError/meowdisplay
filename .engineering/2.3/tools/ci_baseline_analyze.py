import json,glob,statistics as st,collections,datetime as dt
def t(s): return dt.datetime.fromisoformat(s.replace('Z','+00:00')) if s else None
runs={r['databaseId']:r for r in json.load(open('runs.json'))}
jobs=collections.defaultdict(list); steps=collections.defaultdict(list)
mac_min=collections.Counter(); ubu_min=collections.Counter()
runwall=[]
for f in glob.glob('jobs/*.json'):
    rid=int(f.split('/')[-1][:-5]); r=runs[rid]
    js=json.load(open(f))['jobs']
    starts=[];ends=[]
    for j in js:
        if not j.get('started_at') or not j.get('completed_at'): continue
        s,e,c=t(j['started_at']),t(j['completed_at']),t(j['created_at'])
        d=(e-s).total_seconds()/60; q=(s-c).total_seconds()/60
        name=j['name'].split(' (')[0]
        macos=any('xcode' in l or 'macos' in l for l in j['labels'])
        (mac_min if macos else ubu_min)[r['conclusion'] or 'none']+=d
        if j['conclusion']=='skipped' or d<0.05: continue
        jobs[name].append((d,q,j['conclusion'],r['event'],rid,j['run_attempt']))
        starts.append(c);ends.append(e)
        if j['conclusion']=='success':
            for stp in j['steps']:
                if stp.get('started_at') and stp.get('completed_at') and stp['conclusion']=='success':
                    sd=(t(stp['completed_at'])-t(stp['started_at'])).total_seconds()/60
                    steps[(name,stp['name'])].append(sd)
    if r['conclusion']=='success' and starts and r['attempt']==1:
        runwall.append(((max(ends)-t(r['createdAt'])).total_seconds()/60, r['event'], rid))
def p(v,q): v=sorted(v); return v[min(len(v)-1,int(q*len(v)))]
print("JOB durations (min), all non-skipped attempts")
for n,v in sorted(jobs.items()):
    d=[x[0] for x in v]; q=[x[1] for x in v]; c=collections.Counter(x[2] for x in v)
    ds=[x[0] for x in v if x[2]=='success']
    print(f"{n:32s} n={len(v):3d} succ_med={st.median(ds) if ds else 0:5.1f} succ_p90={p(ds,.9) if ds else 0:5.1f} max={max(d):5.1f} queue_med={st.median(q):4.1f} queue_p90={p(q,.9):5.1f} {dict(c)}")
print("\nRunner minutes by run conclusion: macOS",{k:round(v) for k,v in mac_min.items()},"ubuntu",{k:round(v) for k,v in ubu_min.items()})
print("\nSuccessful first-attempt run wall clock (created->last job end):")
for ev in ('pull_request','push','workflow_dispatch'):
    w=[x[0] for x in runwall if x[1]==ev]
    if w: print(ev,len(w),'median',round(st.median(w),1),'p90',round(p(w,.9),1),'max',round(max(w),1))
print("\nSTEP durations (successful jobs), median/p90/n, >0.5 min")
for (jn,sn),v in sorted(steps.items(), key=lambda kv:-st.median(kv[1])):
    if st.median(v)>0.3: print(f"{jn:12s} {sn[:60]:60s} med={st.median(v):5.1f} p90={p(v,.9):5.1f} n={len(v)}")
