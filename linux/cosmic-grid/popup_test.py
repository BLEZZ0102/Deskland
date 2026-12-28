import grid as g,tempfile
from grid import Gtk,Gdk,GLib,Path,cairo
tmp=tempfile.TemporaryDirectory()
g.DESK=Path(tmp.name)/'Desktop'
(g.DESK/'Sample').mkdir(parents=True)
g.STATE=Path(tmp.name)/'state.json'
grid=g.Grid()
completed=[]
def show():
    ev=Gdk.Event.new(Gdk.EventType.BUTTON_PRESS)
    ev.window=grid.win.get_window()
    ev.set_device(Gdk.Display.get_default().get_default_seat().get_pointer())
    ev.button=3
    ev.time=Gdk.CURRENT_TIME
    ev.x=ev.y=150
    grid.selected={"Sample"}
    grid.menu("Sample" if completed else None,ev)
    GLib.timeout_add(400,render)
def render():
    m=grid.popup
    w,h=m.get_allocated_width(),m.get_allocated_height()
    print('popup',w,h,'blur',bool(getattr(m,'fx',None)),m.get_mapped(),m.get_toplevel().get_mapped(),m.get_children()[0].get_allocated_height())
    image=cairo.ImageSurface(cairo.FORMAT_ARGB32,w,h)
    c=cairo.Context(image)
    c.set_source_rgb(.15,.18,.10)
    c.paint()
    m.draw(c)
    assert w>=242 and m.get_children()[0].get_allocated_height()==36
    assert m.fx and m.get_opacity()>.99
    name='folder' if completed else 'menu'
    image.write_to_png(str(Path(tmp.name)/(name+'.png')))
    completed.append(name)
    m.popdown()
    m.destroy()
    if len(completed)==1:GLib.timeout_add(100,show)
    else:Gtk.main_quit()
GLib.timeout_add(300,show)
GLib.timeout_add(2500,Gtk.main_quit)
Gtk.main()

assert completed==['menu','folder']
