"""An input-transparent animated wallpaper below COSMIC Grid."""
from pathlib import Path
import math,time,traceback
import cairo
from gi.repository import Gtk, Gdk, Gio, GLib, GtkLayerShell as Layer
from .renderer import Ocean

def anchors(grid,w,h):
    # Grid is in desktop work-area coordinates. The wallpaper covers the panel too.
    extra=max(0,h-grid.size[1])
    y0=min(extra,36) if grid.size[1] else 0
    result={}
    for name,(x,y) in grid.positions.items():
        if grid.ghost and name in grid.selected:
            x+=grid.ghost[0]
            y+=grid.ghost[1]
        result[name]=(x+56,y+48+y0)
    return result

class Wallpaper:
    def __init__(self,grid):
        self.grid=grid
        self.ocean=None
        self.timer=0
        self.t=0
        self.last=None
        self.frames=0
        self.error=None
        self.battery=False
        self.dead=False
        self.bus=None
        self.power_watch=None
        self.hidden=False
        self.window=w=Gtk.Window()
        Layer.init_for_window(w)
        Layer.set_namespace(w,'cosmic-grid-antarctica')
        Layer.set_layer(w,Layer.Layer.BACKGROUND)
        Layer.set_keyboard_mode(w,Layer.KeyboardMode.NONE)
        Layer.set_monitor(w,Gdk.Display.get_default().get_monitor(0))
        Layer.set_exclusive_zone(w,-1)
        for edge in (Layer.Edge.BOTTOM,Layer.Edge.LEFT,Layer.Edge.TOP,Layer.Edge.RIGHT):
            Layer.set_anchor(w,edge,True)
        w.connect('realize',lambda *_:w.input_shape_combine_region(cairo.Region()))
        self.area=a=Gtk.GLArea()
        a.set_required_version(3,3)
        a.set_auto_render(False)
        a.connect('render',self.render)
        a.connect('unrealize',self.cleanup)
        a.connect('realize',self.init_gl)
        w.add(a)
        try:
            self.bus=Gio.DBusProxy.new_for_bus_sync(Gio.BusType.SYSTEM,Gio.DBusProxyFlags.NONE,None,
                     'org.freedesktop.UPower','/org/freedesktop/UPower','org.freedesktop.UPower',None)
            self.power_watch=self.bus.connect('g-properties-changed',self.power_changed)
        except GLib.Error:pass
        self.power_changed()
        w.show_all()
    def init_gl(self,a):
        a.make_current()
        if a.get_error():self.fail(str(a.get_error()))
    def power_changed(self,*_):
        v=self.bus.get_cached_property('OnBattery') if self.bus else None
        self.battery=v.get_boolean() if v is not None else any(
            p.read_text().strip()=='Discharging' for p in Path('/sys/class/power_supply').glob('BAT*/status'))
        self.schedule()
    def animated(self):
        return not (self.dead or self.error or self.hidden or self.grid.data.get('ice_paused',False)
            or (self.battery and self.grid.data.get('ice_save_power',True))
            or (self.ocean and 'llvmpipe' in self.ocean.gpu.lower()))
    def schedule(self):
        if self.timer:GLib.source_remove(self.timer)
        self.timer=0
        self.last=None
        if self.animated():self.timer=GLib.timeout_add(50,self.request)
        self.request()
    def request(self):
        if self.dead:return False
        self.area.queue_render()
        return True
    def render(self,a,context):
        if self.dead or self.error:return True
        try:
            if not self.ocean:
                self.ocean=Ocean()
                print('Antarctica renderer:',self.ocean.gpu,flush=True)
                if not self.animated() and self.timer:self.schedule()
            now=time.monotonic()
            if self.animated() and self.last is not None:self.t+=min(.15,now-self.last)
            self.last=now
            w,h=a.get_allocated_width(),a.get_allocated_height()
            self.points=anchors(self.grid,w,h)
            self.ocean.frame(w,h,a.get_scale_factor(),self.t,self.points)
            self.frames+=1
        except Exception as exc:
            traceback.print_exc()
            self.fail(str(exc))
        return True
    def fail(self,message):
        self.error=message
        print('Wallpaper unavailable:',message,flush=True)
        GLib.idle_add(self.close)
    def cleanup(self,a):
        if self.ocean:
            a.make_current()
            if not a.get_error():self.ocean.close()
            self.ocean=None
    def close(self):
        if self.dead:return
        self.dead=True
        if self.timer:GLib.source_remove(self.timer)
        self.timer=0
        if self.power_watch:self.bus.disconnect(self.power_watch)
        self.window.destroy()
