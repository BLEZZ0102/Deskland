"""Render a silent demo from the actual shaders using synthetic desktop entries."""
from grid import Gtk,GLib,Gdk,cairo,Path
import grid,tempfile,subprocess,math,sys,types
from render_check import read,Ocean

def export(ffmpeg,name):
    tmp=tempfile.TemporaryDirectory()
    grid.DESK=Path(tmp.name)/'Desktop'
    grid.DESK.mkdir()
    grid.STATE=Path(tmp.name)/'layout.json'
    sample={'Studio':(120,112),'Photos':(120,216),'Research':(8,112),'Archive':(8,216),'Travel':(680,216),'Music':(792,216),'Ocean':(1128,112),'Notes':(232,424)}
    for n in sample:(grid.DESK/n).mkdir()
    grid.write(grid.STATE,grid.json.dumps(dict(positions=sample,snap=True,native_menu=True)))
    obj=grid.Grid()
    obj.win.hide()
    w=Gtk.Window()
    a=Gtk.GLArea()
    a.set_required_version(3,3)
    a.set_size_request(1280,720)
    w.add(a)
    success=[]
    def draw(*_):
        if success:return True
        obj.size=(1280,720)
        obj.refresh()
        o=Ocean()
        assert a.get_allocated_width()>=1280 and a.get_allocated_height()>=720
        print(o.gpu,flush=True)
        cmd=[ffmpeg,'-loglevel','error','-n','-f','rawvideo','-pixel_format','bgra','-video_size','1280x720','-framerate','20','-i','pipe:0','-an','-c:v','libx264','-preset','veryfast','-crf','16','-pix_fmt','yuv420p','-movflags','+faststart',name]
        def move(x,y):
            return types.SimpleNamespace(button=1,x=x,y=y,type=Gdk.EventType.BUTTON_PRESS)
        with subprocess.Popen(cmd,stdin=subprocess.PIPE) as proc:
            for i in range(240):
                t=i/20
                if i==40:obj.press(obj.win,move(736,248))
                if 40<=i<=96:
                    d=(1-math.cos(math.pi*(i-40)/56))/2
                    obj.move(obj.win,move(736-336*d,248+208*d-42*math.sin(d*math.pi)))
                if i==96:obj.release(obj.win,move(400,456))
                if i==120:obj.press(obj.win,move(265,320))
                if 120<=i<=145:
                    d=(i-120)/25
                    obj.move(obj.win,move(265-251*d,320-207*d))
                if i==146:obj.release(obj.win,move(14,113))
                if i==150:obj.press(obj.win,move(64,146))
                if 150<=i<=204:
                    d=(1-math.cos(math.pi*(i-150)/54))/2
                    obj.move(obj.win,move(64+448*d,146+104*d))
                if i==204:obj.release(obj.win,move(512,250))
                if i==216:
                    obj.press(obj.win,move(10,10));obj.release(obj.win,move(10,10))
                from antarctica import anchors
                o.frame(1280,720,1,t,anchors(obj,1280,720))
                frame=read(1280,720)
                ctx=cairo.Context(frame)
                ctx.push_group()
                obj.draw(obj.win,ctx)
                ctx.pop_group_to_source()
                ctx.paint()
                proc.stdin.write(frame.get_data())
            proc.stdin.close()
            assert proc.wait()==0
        o.close()
        success.append(True)
        GLib.idle_add(Gtk.main_quit)
        return True
    a.connect('render',draw)
    w.show_all()
    GLib.timeout_add_seconds(60,Gtk.main_quit)
    Gtk.main()
    assert success
if __name__=='__main__':export(*sys.argv[1:])
