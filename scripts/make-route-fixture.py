# Expected answers for a search along a route, found by brute force and not by the packages' own way.
# python3 scripts/make-route-fixture.py Tests/OpenCampingDBPlacesTests/Fixtures/along.json
import json, math, random, sys
random.seed(1)
R=6371.0088
def hav(a,b):
    la,lo,lb,mo=map(math.radians,(*a,*b))
    s=math.sin((lb-la)/2)**2+math.cos(la)*math.cos(lb)*math.sin((mo-lo)/2)**2
    return 2*R*math.asin(min(1,math.sqrt(s)))
def vec(p):
    a,o=map(math.radians,p); return (math.cos(a)*math.cos(o),math.cos(a)*math.sin(o),math.sin(a))
def slerp(a,b,t):
    w=hav(a,b)/R
    if w<1e-12: return a
    u,v=vec(a),vec(b); s=math.sin(w); f,g=math.sin((1-t)*w)/s,math.sin(t*w)/s
    x,y,z=(f*i+g*j for i,j in zip(u,v))
    return (math.degrees(math.atan2(z,math.hypot(x,y))),math.degrees(math.atan2(y,x)))
def nearest(route,p):
    best=(1e99,0); at=0
    if len(route)==1: return (hav(route[0],p),0)
    for a,b in zip(route,route[1:]):
        L=hav(a,b); n=max(4,min(400,int(L/5)+4))
        ds=[hav(slerp(a,b,i/n),p) for i in range(n+1)]
        i=min(range(n+1),key=ds.__getitem__)
        lo,hi=max(0,i-1)/n,min(n,i+1)/n
        for _ in range(80):
            m1,m2=lo+(hi-lo)/3,hi-(hi-lo)/3
            if hav(slerp(a,b,m1),p)<=hav(slerp(a,b,m2),p): hi=m2
            else: lo=m1
        for t in ((lo+hi)/2,0,1):
            d=hav(slerp(a,b,t),p)
            if d<best[0]-1e-5: best=(d,at+t*L)
        at+=L
    return best
def rest(route,start):
    at=0
    for i,(a,b) in enumerate(zip(route,route[1:])):
        L=hav(a,b)
        if at+L>=start: return [slerp(a,b,(start-at)/L if L else 0)]+route[i+1:]
        at+=L
    return []
def near(p,km): 
    b=random.uniform(0,2*math.pi); d=km*math.sqrt(random.random())/R
    la=math.radians(p[0]); lb=math.asin(math.sin(la)*math.cos(d)+math.cos(la)*math.sin(d)*math.cos(b))
    lo=math.radians(p[1])+math.atan2(math.sin(b)*math.sin(d)*math.cos(la),math.cos(d)-math.sin(la)*math.sin(lb))
    lo=math.degrees(lo); lo=(lo+180)%360-180
    return (round(math.degrees(lb),6),round(lo,6))
def walk(p,n,step):
    out=[p]; b=random.uniform(0,6.28)
    for _ in range(n):
        b+=random.uniform(-.6,.6); d=random.uniform(.2,1)*step/111
        p=(round(p[0]+d*math.cos(b),6),round(p[1]+d*math.sin(b)/math.cos(math.radians(p[0])),6)); out.append(p)
    return out
wind=walk((-33.9,150.9),60,8)
routes={
 'winding':wind, 'winding, there and back':wind+wind[::-1][1:], 'long legs':[(-33.87,151.21),(-31.95,141.47),(-31.95,115.86)],
 'across longitude 180':[(-17.5,178.9),(-17.0,179.8),(-16.6,-179.5),(-16.4,-178.6)], 'one point':[(-25.0,133.0)],
 'points repeated and close':[(-25.0,133.0),(-25.0,133.0),(-25.0000001,133.0000001),(-25.0,133.05),(-25.0,133.05),(-25.1,133.05)],
 'over the south pole':[(-89.7,10.0),(-89.7,-170.0)],
 'a loop':[(-20.0,146.0),(-20.0,146.3),(-20.2,146.3),(-20.2,146.0),(-20.0,146.0)]}
pts=[]
for name,r in routes.items():
    for _ in range(9):
        i=random.randrange(max(1,len(r)-1)); q=slerp(r[i],r[min(i+1,len(r)-1)],random.random()); pts.append(near(q,14))
    pts.append(r[0]); pts.append(r[-1])
pts=list(dict.fromkeys(pts))
# A search leaves out the closed ones unless asked for them.
statuses=['open','closed','open','open','temporarily_closed','open','reported_closed']
kinds=[('campground','overnight'),('rest_area','utility'),('dump_point','utility')]
places=[{"id":"ocdb_01J00000000000000000000%03d"%(200+i),"name":None,"kind":kinds[i%3][0],"group":kinds[i%3][1],"location":{"lat":p[0],"lon":p[1]},"status":statuses[i%7],"updated":"2026-12-01T00:00:00Z","osm":None,"rating":None,"facts":{},"fact_sources":{},"fact_dates":{}} for i,p in enumerate(pts)]
cases=[]
def case(name,within=None,start=None,kinds=None,groups=None,limit=None,closed=None):
    r=routes[name]; w=5 if within is None else within; out=[]
    if start: r=rest(r,start)
    for p in places if r else []:
        if p['status']=='closed' and not closed: continue
        d,a=nearest(r,(p['location']['lat'],p['location']['lon']))
        if abs(d-w)<1e-3 and w: raise SystemExit('too near the edge')
        a+=start or 0
        if d>w+1e-6 or (kinds is not None and p['kind'] not in kinds) or (groups is not None and p['group'] not in groups): continue
        out.append((round(a,3),round(d,3),p['id']))
    out.sort()
    c={"route":name}
    for k,v in (("withinKm",within),("fromKm",start),("kinds",kinds),("groups",groups),("limit",limit),("includeClosed",closed)):
        if v is not None:c[k]=v
    c["found"]=[{"id":i,"distanceKm":d,"alongKm":a} for a,d,i in out[:100 if limit is None else limit]]
    cases.append(c)
for n in routes:
    case(n); case(n,12)
case('winding',0); case('winding',12,100); case('winding',12,100,None,None,3); case('winding, there and back',12,300); case('a loop',12,60); case('long legs',12,900); case('one point',12,1); case('winding',12,100000); case('winding',12,None,['campground']); case('winding',12,None,None,['utility']); case('winding',12,None,[]); case('winding',12,None,None,[]); case('winding',12,None,None,None,0); case('long legs',300); case('one point',25000)
case('winding',12,closed=False); case('winding',12,closed=True); case('winding',12,100,limit=4,closed=True); case('one point',25000,closed=True)
print([len(c['found']) for c in cases])
def dump(o): return json.dumps(o,separators=(',',':'))
with open(sys.argv[1],'w') as f:
    f.write('{"routes":{\n'+',\n'.join(dump(k)+':'+dump([{"lat":a,"lon":b} for a,b in v]) for k,v in routes.items())+'\n},"places":[\n'+',\n'.join(map(dump,places))+'\n],"cases":[\n'+',\n'.join(map(dump,cases))+'\n]}\n')
