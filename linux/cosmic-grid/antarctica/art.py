"""Paint a premultiplied ice atlas once. All coordinates are local to each floe."""
import cairo
import math
import random

TILE=320
def color(c,hexcode,alpha=1):
    c.set_source_rgba(*(v/255 for v in bytes.fromhex(hexcode)),alpha)

def poly(c,points,paint,alpha=1):
    c.new_path()
    for p in points:c.line_to(*p)
    c.close_path()
    if isinstance(paint,str):color(c,paint,alpha)
    else:c.set_source(paint)
    c.fill()

def oval(c,x,y,w,h,paint,alpha=1,angle=0):
    c.save()
    c.translate(x,y)
    c.rotate(angle)
    c.scale(w,h)
    c.arc(0,0,1,0,math.tau)
    color(c,paint,alpha)
    c.fill()
    c.restore()

def gradient(x,y,u,v,*colors):
    g=cairo.LinearGradient(x,y,u,v)
    for i,col in enumerate(colors):
        g.add_color_stop_rgb(i/(len(colors)-1),*(v/255 for v in bytes.fromhex(col)))
    return g

def penguin(c,x,y,s,flip):
    c.save()
    c.translate(x,y)
    oval(c,5*s,3*s,12*s,3.4*s,'4368a6',.32,.38)
    c.scale(flip*s,s)
    for i in (-1,1):
        oval(c,3*i+1,0,3,1.3,'ffac43')
        oval(c,i*6,-10,1.8,6,'102844',1,-i*.44)
    oval(c,0,-10,6.7,10.7,'10253d')
    oval(c,2,-9,4.6,8,'faffff')
    oval(c,.2,-18,5.1,5.4,'091b30')
    oval(c,3,-16,1.6,2.6,'ffb847')
    poly(c,[(4,-19),(10,-17),(4,-16)],'fc8130')
    oval(c,2,-19,.65,.65,'ffffff')
    c.restore()

def whale(c):
    # A distant humpback glimpsed through the surface.
    c.save()
    c.scale(1,.82)
    color(c,'03162b',.46)
    c.move_to(-82,0)
    c.curve_to(-85,-17,-55,-23,-24,-22)
    c.curve_to(12,-22,41,-6,78,-3)
    c.curve_to(85,-15,84,-29,105,-38)
    c.curve_to(96,-21,105,-11,97,0)
    c.curve_to(105,12,96,21,105,38)
    c.curve_to(84,29,85,15,78,3)
    c.curve_to(41,6,12,22,-24,22)
    c.curve_to(-55,23,-85,17,-82,0)
    c.fill()
    for k in (1,-1):
        c.move_to(-30,18*k)
        c.curve_to(-19,35*k,9,56*k,22,54*k)
        c.curve_to(2,42*k,1,33*k,-6,19*k)
        c.fill()
    oval(c,-35,-9,32,4,'90f5ff',.075,-.1)
    c.restore()

def floe(c,i):
    if i==15:
        whale(c)
        return
    rng=random.Random(941+i)
    special=i in (8,9,10)
    r=96 if special else 90
    N=rng.randint(11,16)
    top=[]
    for j in range(N):
        a=(j+rng.uniform(-.21,.21))*math.tau/N
        k=r*rng.uniform(.79,1.09)
        top.append((math.cos(a)*k,math.sin(a)*k*.54))
    # Deep shadow, translucent submerged ledge and waterline.
    for j in range(12):
        poly(c,[(x*(1+j*.035)+8,y*(1+j*.043)+24) for x,y in top],'021638',.044)
    for j in range(3):
        poly(c,[(x*(1.18-.05*j),y*(1.28-.08*j)+18) for x,y in top],'49e6e9',.14)
    bottom=[(x*.99,y+15+rng.uniform(0,7)) for x,y in top]
    poly(c,[(x,y+2) for x,y in bottom],'8dfafa',.7)
    poly(c,bottom,'169ac0')
    for j,p in enumerate(top):
        q=top[(j+1)%N]
        if q[0]>=p[0]:continue
        b,d=bottom[j],bottom[(j+1)%N]
        shade=('40c6dd','21aacd','61dbef','198cbb','349bc4')[rng.randrange(5)]
        poly(c,[p,q,d,b],shade)
        poly(c,[p,q,d],'bcfffc',.26)
        poly(c,[p,b,(b[0]-2,b[1])],'ffffff',.42)
    poly(c,top,gradient(-48,-45,40,52,'ffffff','def8ff','91d5fa'))
    inner=[(x*.92,y*.91-2) for x,y in top]
    poly(c,inner,gradient(-60,-45,56,70,'faffff','e9fbff','bbe4ff'))
    for j,(x,y) in enumerate(inner):
        q=inner[j-1]
        poly(c,[(x,y),q,(x*.62,y*.61)],rng.choice(['9acbf7','ffffff','8fc7e4']),.25)
        if rng.random()<.25:
            poly(c,[(x,y),(x*.77,y*.8),(x*.78+8,y*.77),(x*.55,y*.61),(x*.81+4,y*.71),(x*.8,y*.8)],'7fbddd',.65)
    for j in range(22):
        oval(c,rng.uniform(-53,53),rng.uniform(-25,25),rng.uniform(.6,2.5),.8,'ffffff',.85)
    if i<8:
        for j in range(8):oval(c,1,2,25+j*2,7+j,'326997',.053)
    if special:
        for x,y,h in [(-34,0,47),(2,-6,81),(34,4,46)]:
            a=(x-h*.38,y); b=(x-h*.04,y-h); d=(x+h*.46,y+4); e=(x+.08*h,y+10)
            poly(c,[a,b,d,e],gradient(x-15,y-h,x+20,y,'f7ffff','86d3ff'))
            poly(c,[a,b,e],'fbffff')
            poly(c,[e,b,d],'559de1')
            poly(c,[e,(x+h*.1,y-h*.57),d],'98e5fe')
            poly(c,[a,b,(x-8,y-h*.25)],'b8e5fb')
            poly(c,[e,d,(x+54,y+13)],'548ece',.35)
    if i in (8,10,11):
        penguin(c,-20,23,1.12,1)
        penguin(c,-3,29,.72,-1)
        if i==11:penguin(c,14,20,1.28,-1)
    if i==12:penguin(c,2,9,1.35,1)

def atlas():
    s=cairo.ImageSurface(cairo.FORMAT_ARGB32,TILE*4,TILE*4)
    c=cairo.Context(s)
    for i in range(16):
        c.save()
        c.translate((i%4+.5)*TILE,(i//4+.5)*TILE)
        c.scale(1.12,1.12)
        floe(c,i)
        c.restore()
    s.flush()
    return s
