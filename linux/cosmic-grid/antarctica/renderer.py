"""OpenGL 3.3 renderer. Two draw calls, static texture atlas, no external assets."""
import ctypes as c
from pathlib import Path
import math,random,zlib
from .art import atlas

GL=c.CDLL('libGL.so.1')
I,F,P,S=c.c_int,c.c_float,c.c_void_p,c.c_char_p
def gl(name,ret,*args):
    fn=getattr(GL,'gl'+name)
    fn.argtypes=args
    fn.restype=ret
    return fn

def ident(name):
    value=c.c_uint()
    gl('Gen'+name,None,I,P)(1,c.byref(value))
    return value.value

def program(vertex,fragment):
    prog=gl('CreateProgram',I)()
    def check(kind,obj,flag):
        status=I()
        gl('Get'+kind+'iv',None,I,I,P)(obj,flag,c.byref(status))
        if not status.value:
            msg=c.create_string_buffer(4096)
            gl('Get'+kind+'InfoLog',None,I,I,P,P)(obj,len(msg),None,msg)
            raise RuntimeError(msg.value.decode())
    for kind,src in [(0x8B31,vertex),(0x8B30,fragment)]:
        shader=gl('CreateShader',I,I)(kind)
        gl('ShaderSource',None,I,I,P,P)(shader,1,c.byref(S(src.encode())),None)
        gl('CompileShader',None,I)(shader)
        check('Shader',shader,0x8B81)
        gl('AttachShader',None,I,I)(prog,shader)
        gl('DeleteShader',None,I)(shader)
    gl('LinkProgram',None,I)(prog)
    check('Program',prog,0x8B82)
    return prog

def texture(size,data,rgba):
    tex=ident('Textures')
    gl('BindTexture',None,I,I)(3553,tex)
    gl('TexImage2D',None,I,I,I,I,I,I,I,I,P)(3553,0,0x8058 if rgba else 0x8229,size,size,0,0x80E1 if rgba else 0x1903,0x1401,data)
    if rgba:gl('GenerateMipmap',None,I)(3553)
    for key,value in [(10241,9987 if rgba else 9729),(10240,9729)]:
        gl('TexParameteri',None,I,I,I)(3553,key,value)
    return tex

class Ocean:
    def __init__(self):
        self.gpu=gl('GetString',S,I)(0x1F01).decode()
        self.sea=program("""#version 330 core
        void main(){vec2 a=vec2((gl_VertexID<<1)&2,gl_VertexID&2);gl_Position=vec4(a*2.-1.,0.,1.);}
        """,Path(__file__).with_name('sea.frag').read_text())
        self.ice=program("""#version 330 core
        layout(location=0) in vec4 vertex;
        out vec2 uv;
        void main(){gl_Position=vec4(vertex.xy,0.,1.);uv=vertex.zw;}
        ""","""#version 330 core
        in vec2 uv;
        uniform sampler2D sprite;
        out vec4 frag;
        void main(){frag=texture(sprite,uv);}
        """)
        self.vao=ident('VertexArrays')
        self.vbo=ident('Buffers')
        gl('BindVertexArray',None,I)(self.vao)
        gl('BindBuffer',None,I,I)(34962,self.vbo)
        gl('EnableVertexAttribArray',None,I)(0)
        gl('VertexAttribPointer',None,I,I,I,I,I,P)(0,4,5126,0,16,None)
        gl('ActiveTexture',None,I)(33984)
        self.noise=texture(256,random.Random(146).randbytes(65536),False)
        sheet=atlas()
        self.tex=texture(sheet.get_width(),bytes(sheet.get_data()),True)
        self.res=gl('GetUniformLocation',I,I,S)(self.sea,b'resolution')
        self.clock=gl('GetUniformLocation',I,I,S)(self.sea,b't')
        rng=random.Random(427)
        self.drift=[(rng.uniform(0,1),rng.uniform(0,1),rng.uniform(20,72),rng.randrange(8)) for _ in range(41)]
        self.drift += [(.28,.12,286,8),(.78,.68,336,9),(.43,.87,224,11),(.67,.15,153,12),
                       (.155,.65,145,12),(.80,.24,173,11),(.15,.94,250,10),(.6,.96,128,13)]
    def frame(self,w,h,scale,t,items):
        gl('Viewport',None,I,I,I,I)(0,0,w*scale,h*scale)
        disable=gl('Disable',None,I)
        for test in (2929,3042,3089,2884):disable(test)
        gl('BindVertexArray',None,I)(self.vao)
        use=gl('UseProgram',None,I)
        bind=gl('BindTexture',None,I,I)
        draw=gl('DrawArrays',None,I,I,I)
        gl('ActiveTexture',None,I)(33984)
        use(self.sea)
        bind(3553,self.noise)
        gl('Uniform2f',None,I,F,F)(self.res,w,h)
        gl('Uniform1f',None,I,F)(self.clock,t)
        draw(4,0,3)
        vertices=[]
        def sprite(x,y,size,i,angle):
            ca,sa=size*math.cos(angle),size*math.sin(angle)
            for u,v in ((0,0),(0,1),(1,1),(0,0),(1,1),(1,0)):
                a,b=u-.5,v-.5
                vertices.extend((2*(x+a*ca-b*sa)/w-1,1-2*(y+b*ca+a*sa)/h,
                                 (i%4+.01+.98*u)/4,(i//4+.01+.98*v)/4))
        # Cross below the ice, fully off screen at the wrap point.
        lane=((t+39)%112)/112
        sprite(w+210-(w+420)*lane,h*(.72-.35*lane+.035*math.sin(t*.12)),
               min(w*.24,420),15,.15+.13*math.cos(t*.12))
        taken=[(x,y,67) for x,y in items.values()]
        for j,(u,v,size,i) in reversed(list(enumerate(self.drift))):
            x=u*w+math.sin(t*.081+j*9)*19
            y=v*h+math.cos(t*.113+j)*9+math.sin(t*.76+j)*2
            side=size*min(w/1680,h/960,1.2)
            # Scale distant pack ice down near the user's files, keeping labels clear.
            for a,b,r in taken:
                side=min(side,max(0,(math.hypot(x-a,(y-b)*1.32)-r)*2.3))
            if side>12:
                sprite(x,y,side,i,.045*math.sin(t*.35+j))
                taken.append((x,y,side*.38))
        for name,(x,y) in items.items():
            seed=zlib.crc32(name.encode(errors='replace'))
            phase=seed%991
            sprite(x+1.6*math.cos(.57*t+phase),y+1.9*math.sin(.96*t+phase),153,
                   seed%8,.036*math.sin(.75*t+phase))
        if vertices:
            use(self.ice)
            bind(3553,self.tex)
            gl('BindBuffer',None,I,I)(34962,self.vbo)
            gl('BufferData',None,I,c.c_ssize_t,P,I)(34962,4*len(vertices),(F*len(vertices))(*vertices),35040)
            gl('Enable',None,I)(3042)
            gl('BlendFunc',None,I,I)(1,771)
            draw(4,0,len(vertices)//4)
            disable(3042)
        gl('BindVertexArray',None,I)(0)
        use(0)
    def close(self):
        for p in [self.sea,self.ice]:gl('DeleteProgram',None,I)(p)
        for kind,val in [('Textures',self.noise),('Textures',self.tex),('Buffers',self.vbo),('VertexArrays',self.vao)]:
            gl('Delete'+kind,None,I,P)(1,c.byref(I(val)))
