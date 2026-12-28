import grid as g
from grid import Gtk,GLib,Gdk,cairo
from antarctica.renderer import Ocean,gl,I,P,c
import time,os
from pathlib import Path

def read(w,h):
    buf=bytearray(w*h*4)
    gl("ReadPixels",None,I,I,I,I,I,I,P)(0,0,w,h,0x80E1,0x1401,(c.c_ubyte*len(buf)).from_buffer(buf))
    raw=cairo.ImageSurface.create_for_data(buf,cairo.FORMAT_RGB24,w,h)
    out=cairo.ImageSurface(cairo.FORMAT_RGB24,w,h)
    ctx=cairo.Context(out)
    ctx.translate(0,h)
    ctx.scale(1,-1)
    ctx.set_source_surface(raw)
    ctx.paint()
    return out

def run():
    w=Gtk.Window()
    a=Gtk.GLArea()
    a.set_required_version(3,3)
    a.set_size_request(1280,720)
    w.add(a)
    passed=[]
    def render(*args):
        if passed:return True
        o=Ocean()
        width,height=a.get_allocated_width(),a.get_allocated_height()
        print(o.gpu,width,height)
        items={str(j):(x+56,y+49) for j,(x,y) in enumerate([(8,8),(8,112),(120,8),(680,320),(904,216),(904,320),(680,424),(1160,8)])}
        for n in range(2):
            o.frame(width,height,1,n*4,items)
            assert gl('GetError',I)()==0
            out=read(width,height)
            if n==0:out.write_to_png(os.environ.get("OUT",os.devnull))
            else:assert bytes(out.get_data())!=first
            first=bytes(out.get_data())
        o.close()
        passed.append(True)
        GLib.idle_add(Gtk.main_quit)
        return True
    a.connect('render',render)
    w.show_all()
    GLib.timeout_add(3500,Gtk.main_quit)
    Gtk.main()
    assert passed
if __name__=='__main__':run()
