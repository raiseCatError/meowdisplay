import re,sys
rows=[]
for l in open(sys.argv[1]):
    if l.startswith('QUALITY') and rows:
        m=re.search(r'live edge-Y mean ([\d.na]+) dB \(after stillness ([\d.na]+)',l); rows[-1]['q']=f"{m[1]}/{m[2]}"; continue
    if not l.startswith('RESULT') or ' alone#' in l or ' together#' in l: continue
    m=re.match(r'RESULT (\S+)/(\S+) cap=(\d) (\S+) (\S+) link=(\d+)kbps (\S+) refine=\d captured=\d+ (?:skipped=\d+ )?live=\d+ \(([\d.]+) fps\) held=(\d+) netDrops=(\d+) encDrops=(\d+) refine=(\d+) \((\d+) KB, deferred (\d+)\) collisions=(\d+) liveKB=(\d+).*?p50 ([\d.]+) p95 ([\d.]+) max ([\d.]+) ms; admission wait p95 ([\d.]+) max ([\d.]+);.*first frame after stillness \(n=(\d+)\) p50 ([\d.na]+) p95 ([\d.na]+) max ([\d.na]+) ms; queue wait p95 ([\d.]+) max ([\d.]+)',l)
    if not m: print("??",l[:100]); continue
    g=m.groups()
    rows.append(dict(case=g[0],var=g[1],cap=g[2],br=g[4],link=g[5],pat=g[6],fps=g[7],held=g[8],net=g[9],rn=g[11],rkb=g[12],dfr=g[13],col=g[14],lkb=g[15],lat=f"{g[16]}/{g[17]}/{g[18]}",still=f"{g[22]}/{g[23]}/{g[24]}",n=g[21],qw=f"{g[25]}/{g[26]}",q=''))
print(f"{'case':16} {'variant':18} cap link  pattern        fps  held net col refines/KB  liveKB | still p50/p95/max | queue p95/max | edgeY live/still")
for r in rows:
    print(f"{r['case']:16} {r['var']:18} {r['cap']}  {r['link']:5} {r['pat']:14} {r['fps']:4} {r['held']:4} {r['net']:3} {r['col']:3} {r['rn']:>4}/{r['rkb']:<5} {r['lkb']:5} | {r['still']} (n={r['n']}) | {r['qw']} | {r['q']}")
