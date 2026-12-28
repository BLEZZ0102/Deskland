"""Real Wayland / GL integration test with disposable folders."""
import os,tempfile,types,time,json
from pathlib import Path
import grid as g
from grid import Gdk,GLib,Gtk,cairo
from render_check import read
from antarctica.renderer import gl,I

def check():
    tmp=tempfile.TemporaryDirectory()
    g.DESK=Path(tmp.name)/'Desktop'
    g.DESK.mkdir()
    g.STATE=Path(tmp.name)/'state.json'
    coords=[(8,8),(8,112),(120,112),(344,216)]
    layout=os.environ.get('TEST_COORDINATES')
    if layout:coords=list(json.loads(Path(layout).read_text())['positions'].values())
    pos={f'Island {i+1}':xy for i,xy in enumerate(coords)}
    for n in pos:(g.DESK/n).mkdir()
    g.STATE.write_text(json.dumps({'positions':pos,'snap':True,'native_menu':True}))
    obj=g.Grid(live=True)
    sea=obj.ice
    events=[]
    def do_drag():
        assert sea.frames and not sea.error
        print('Surface',sea.area.get_allocated_width(),sea.area.get_allocated_height(),'points',len(sea.points),'frames',sea.frames)
        assert len(sea.points)==len(pos)
        sea.area.make_current()
        sea.area.attach_buffers()
        assert not gl('GetError',I)()
        w,h=sea.area.get_allocated_width(),sea.area.get_allocated_height()
        sea.ocean.frame(w,h,1,4,sea.points)
        shot=read(w,h)
        if 'OUT' in os.environ:
            ctx=cairo.Context(shot)
            ctx.translate(0,min(36,h-obj.size[1]))
            ctx.push_group()
            obj.draw(obj.win,ctx)
            ctx.pop_group_to_source()
            ctx.paint()
            shot.write_to_png(os.environ['OUT'])
        sea.battery=True
        sea.schedule()
        assert sea.timer==0
        obj.selected={'Island 1','Island 2'}
        events.append((sea.t,sea.points.copy()))
        ev=types.SimpleNamespace(x=60,y=36,button=1,type=Gdk.EventType.BUTTON_PRESS)
        obj.press(obj.win,ev)
        ev.x+=273
        obj.move(obj.win,ev)
        events.append(ev)
        GLib.timeout_add(220,drop)
    def drop():
        t,prior=events[0]
        assert sea.t==t
        for n in prior:
            assert sea.points[n][0]-prior[n][0]==(273 if n in obj.selected else 0)
        obj.release(obj.win,events[1])
        sea.battery=False
        sea.schedule()
        GLib.timeout_add(450,finish)
    def finish():
        assert sea.t>events[0][0] and not sea.error
        for n,(x,y) in obj.positions.items():assert sea.points[n][0]==x+56
        print('PASS group drag, snap, battery pause, resume, GPU animation')
        menu=obj.desktop_menu((0,0))
        options=menu.get_children()[-1].get_submenu()
        controls=options.get_children()
        controls[-2].activate()
        assert sea.timer==0
        controls[-3].activate()
        assert sea.dead and obj.ice is None
        events.append('complete')
        Gtk.main_quit()
    GLib.timeout_add(1250,do_drag)
    GLib.timeout_add(5000,Gtk.main_quit)
    Gtk.main()
    assert events[-1:] == ['complete']
if __name__=='__main__':check()
