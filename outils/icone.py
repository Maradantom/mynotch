import cairocffi as c,struct,io,math
def h(s): return [int(s[i:i+2],16) for i in(0,2,4)]
def rr(x,l,t,w,hh,r):
    x.new_sub_path()
    for a,b,q in((l+w-r,t+r,-1),(l+w-r,t+hh-r,0),(l+r,t+hh-r,1),(l+r,t+r,2)): x.arc(a,b,r,q*math.pi/2,(q+1)*math.pi/2)
    x.close_path()
def lin(a,b,*st):
    g=c.LinearGradient(0,a,0,b)
    for i,s in enumerate(st): g.add_color_stop_rgb(i/(len(st)-1),*[v/255 for v in h(s)])
    return g
def notch(x,l,t,w,hh,r,f):
    x.new_path();x.move_to(l-f,t);x.curve_to(l-f*.3,t,l,t+f*.3,l,t+f);x.line_to(l,t+hh-r)
    x.arc_negative(l+r,t+hh-r,r,math.pi,math.pi/2);x.arc_negative(l+w-r,t+hh-r,r,math.pi/2,0)
    x.line_to(l+w,t+f);x.curve_to(l+w,t+f*.3,l+w+f*.3,t,l+w+f,t);x.close_path()
def draw(n):
    S=c.ImageSurface(c.FORMAT_ARGB32,n,n);x=c.Context(S);x.scale(n/1024,n/1024)
    for k in range(24): d=24-k;rr(x,100-d,112-d,824,0+824,185) if 0 else rr(x,100-d,100-d+10,824+2*d,824+2*d,185+d);x.set_source_rgba(0,0,0,.012);x.fill()
    rr(x,100,100,824,824,185);x.set_source(lin(100,924,'FBFAF9','EFEEEB','D9D6D1'));x.fill()
    # l'encoche ouverte, accrochee en haut de la plaque
    L,T,W,H=212,100,600,462
    x.save();rr(x,100,100,824,824,185);x.clip()
    for k in range(26): d=26-k;notch(x,L-d,T,W+2*d,H+d+10,112+d,34);x.set_source_rgba(0,0,0,.014);x.fill()
    notch(x,L,T,W,H,112,34);x.set_source(lin(T,T+H,'1B1B20','2B2B31','43444B'));x.fill()
    x.restore()
    # widget musique orange, meme famille que l'horloge de MyDock
    base=T+H-72
    for l,w,hh,a,b,r in((254,122,122,'3FD0B4','109080',34),(648,122,122,'FFCB47','F29F14',34),(396,232,216,'FF7D4E','E23A16',52)):
        t=base-hh
        for k in range(16): d=16-k;rr(x,l-d,t-d+8,w+2*d,hh+2*d-8,r+d);x.set_source_rgba(0,0,0,.016);x.fill()
        rr(x,l,t,w,hh,r);x.set_source(lin(t,t+hh,a,b));x.fill()
        rr(x,l+2,t+2,w-4,hh-4,r-2);x.set_source_rgba(1,1,1,.3);x.set_line_width(4);x.stroke()
    cy=base-108
    for i,v in enumerate((56,112,76,132,64)):
        rr(x,432+i*34,cy-v/2,24,v,12);x.set_source_rgba(1,1,1,1 if i!=4 else .7);x.fill()
    rr(x,103,103,818,818,182);x.set_source_rgba(1,1,1,.85);x.set_line_width(5);x.stroke()
    o=io.BytesIO();S.write_to_png(o);return o.getvalue()
d=b''
for t,n in((b'icp4',16),(b'icp5',32),(b'ic11',32),(b'ic12',64),(b'ic07',128),(b'ic13',256),(b'ic08',256),(b'ic14',512),(b'ic09',512),(b'ic10',1024)):
    p=draw(n);d+=t+struct.pack('>I',len(p)+8)+p
open('MyNotch.icns','wb').write(b'icns'+struct.pack('>I',len(d)+8)+d)
open('icone.png','wb').write(draw(1024))
