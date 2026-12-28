"""Try the branch behind an existing COSMIC Grid without changing it."""
from grid import Gtk,GLib,GLibUnix,Gio,HOME,Gdk
from antarctica import Wallpaper
import json,signal,sys

class Existing:
    ghost=None
    selected=set()
    def __init__(self):
        self.path=HOME/'.local/share/cosmic-grid/layout.json'
        self.load()
        self.scene=Wallpaper(self)
        self.monitor=Gio.File.new_for_path(str(self.path)).monitor_file(Gio.FileMonitorFlags.NONE,None)
        self.monitor.connect('changed',self.changed)
    def load(self):
        self.data=json.loads(self.path.read_text())
        monitor=Gdk.Display.get_default().get_monitor(0).get_geometry()
        self.size=monitor.width,monitor.height-36
        self.positions={name:xy for name,xy in self.data['positions'].items()
            if (HOME/'Desktop'/name).exists()}
    def changed(self,*args):
        try:self.load()
        except (FileNotFoundError,ValueError):return
        self.scene.request()

if __name__=='__main__':
    app=Existing()
    GLibUnix.signal_add(GLib.PRIORITY_DEFAULT,signal.SIGTERM,Gtk.main_quit)
    def status():
        s=app.scene
        print('Preview:',s.frames,'frames,',len(s.points) if hasattr(s,'points') else 0,'anchors',flush=True)
        if s.dead:Gtk.main_quit()
        return not s.dead
    GLib.timeout_add_seconds(5,status)
    if len(sys.argv)>1:GLib.timeout_add_seconds(int(sys.argv[1]),Gtk.main_quit)
    Gtk.main()
    app.scene.close()
    if app.scene.error or not app.scene.frames:sys.exit(1)
