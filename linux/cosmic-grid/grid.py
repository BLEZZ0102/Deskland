import base64
import os,sys,json,re,signal,subprocess,math,time
from pathlib import Path
BASE=Path(__file__).resolve().parent
HOME=Path.home()
CFG=HOME/'.config/cosmic/com.system76.CosmicFiles/v1/desktop'
STATE=BASE/'layout.json'
def write(path,data):
    tmp=path.with_suffix('.new')
    tmp.write_text(data)
    tmp.replace(path)

def native(on):
    old=CFG.read_text()
    new,n=re.subn(r'(show_content:\s*)(true|false)',lambda m:m[1]+('true' if on else 'false'),old)
    if n!=1: raise RuntimeError('Unexpected COSMIC desktop configuration')
    if new!=old:
        write(CFG,new)
        CFG.chmod((BASE/'backup/desktop').stat().st_mode & 0o777)
        return True
    return False

from desktop import switch
if sys.argv[1:]==['restore']:
    switch(native,True)
    sys.exit()

import gi
for root in (BASE,HOME/".local/share/cosmic-grid"):
    gi.__path__.append(str(root/"deps/usr/lib/python3/dist-packages/gi"))
gi.require_version('Gtk','3.0')
gi.require_version('GtkLayerShell','0.1')
gi.require_version('PangoCairo','1.0')
gi.require_version("GdkPixbuf","2.0")
gi.require_foreign('cairo')
from gi.repository import Gtk,Gdk,GdkPixbuf,GtkLayerShell as Layer,Gio,GLib,GLibUnix,Pango,PangoCairo
import cairo
DESK=Path(GLib.get_user_special_dir(GLib.UserDirectory.DIRECTORY_DESKTOP) or HOME/'Desktop')
W,H=112,104
def place(x,y,width,height,used,snap=True):
    xmax,ymax=max(8,width-W-8),max(8,height-H-68)
    x,y=min(max(8,x),xmax),min(max(8,y),ymax)
    def clear(a,b):return all(abs(a-i)>=W or abs(b-j)>=H for i,j in used)
    if not snap and clear(x,y):return (x,y)
    cells=((a,b) for a in range(8,xmax+1,W) for b in range(8,ymax+1,H) if clear(a,b))
    return min(cells,key=lambda p:(p[0]-x)**2+(p[1]-y)**2,default=None)

class Grid:
    def __init__(self,live=False):
        self.ice=None
        self.live=live
        self.data=json.loads(STATE.read_text()) if STATE.exists() else {'snap':True,'positions':{}}
        self.win=w=Gtk.Window()
        Layer.init_for_window(w)
        Layer.set_namespace(w,'cosmic-grid')
        Layer.set_layer(w,Layer.Layer.BOTTOM)
        Layer.set_monitor(w,Gdk.Display.get_default().get_monitor(0))
        for edge in [Layer.Edge.TOP,Layer.Edge.BOTTOM,Layer.Edge.LEFT,Layer.Edge.RIGHT]:
            Layer.set_anchor(w,edge,True)
        Layer.set_exclusive_zone(w,0)
        Layer.set_keyboard_mode(w,Layer.KeyboardMode.ON_DEMAND)
        w.set_app_paintable(True)
        w.set_visual(w.get_screen().get_rgba_visual())
        w.add_events(Gdk.EventMask.BUTTON_PRESS_MASK|Gdk.EventMask.BUTTON_RELEASE_MASK|Gdk.EventMask.POINTER_MOTION_MASK|Gdk.EventMask.LEAVE_NOTIFY_MASK)
        self.size=(0,0)
        self.drag=self.ghost=self.hover=self.band=None
        self.selected=set()
        self.positions={}
        self.icons={}
        self.pending=0
        self.monitor=Gio.File.new_for_path(str(DESK)).monitor_directory(Gio.FileMonitorFlags.WATCH_MOVES,None)
        self.monitor.connect('changed',self.changed)
        for event,fn in [('draw',self.draw),('size-allocate',self.resize),('button-press-event',self.press),('button-release-event',self.release),('motion-notify-event',self.move),('leave-notify-event',self.leave)]:
            w.connect(event,fn)
        w.connect('destroy',lambda *_:Gtk.main_quit())
        self.theme_root=HOME/'.config/cosmic'
        self.theme_monitors=[]
        for sub in ('Mode/v1','Dark/v2','Light/v2'):
            folder=self.theme_root/('com.system76.CosmicTheme.'+sub)
            if folder.is_dir():
                watch=Gio.File.new_for_path(str(folder)).monitor_directory(Gio.FileMonitorFlags.NONE,None)
                watch.connect('changed',self.theme_changed)
                self.theme_monitors.append(watch)
        self.read_colors()
        w.connect("key-press-event",self.menu_key)
        w.connect('map',lambda *_:self.update_input())
        w.show_all()
        if live:self.start_ice()
    def start_ice(self):
        if self.ice:
            self.ice.close()
            self.ice=None
        if self.data.get('ice_enabled',True):
            try:
                from antarctica import Wallpaper
                self.ice=Wallpaper(self)
            except Exception as exc:
                print('Continuing with static wallpaper:',exc)
    def ice_controls(self,menu):
        if not self.live:return
        menu.append(Gtk.SeparatorMenuItem())
        def change(item,key):
            self.data[key]=item.get_active()
            self.save()
            if key=='ice_enabled':self.start_ice()
            elif self.ice:self.ice.schedule()
        for label,key,default in [('Antarctica wallpaper','ice_enabled',True),
                ('Pause animation','ice_paused',False),('Pause on battery','ice_save_power',True)]:
            item=Gtk.CheckMenuItem.new_with_label(label)
            item.set_active(self.data.get(key,default))
            item.set_sensitive(key=='ice_enabled' or self.data.get('ice_enabled',True))
            item.connect('toggled',change,key)
            menu.append(item)
    def theme_changed(self,monitor,f,to,event):
        if any(path and path.get_basename() in ('is_dark','accent') for path in (f,to)):
            self.read_colors()
    def read_colors(self):
        ok,c=self.win.get_style_context().lookup_color('accent_bg_color')
        fallback=(c.red,c.green,c.blue) if ok else (104/255,140/255,82/255)
        try:
            dark=(self.theme_root/'com.system76.CosmicTheme.Mode/v1/is_dark').read_text().strip()=='true'
            variant='Dark' if dark else 'Light'
            config=(self.theme_root/f'com.system76.CosmicTheme.{variant}/v2/accent').read_text()
        except OSError:
            config=''
        def color(key,default):
            m=re.search(r'(?m)^\s*'+key+r':\s*"#([0-9a-fA-F]{6})(?:[0-9a-fA-F]{2})?"',config)
            return tuple(v/255 for v in bytes.fromhex(m[1])) if m else default
        self.accent=color('base',fallback)
        self.highlight=color('selected',self.accent)
        self.hover_color=color('hover',self.accent)
        self.win.queue_draw()
    def save(self):
        write(STATE,json.dumps(self.data,indent=2,sort_keys=True))
    def resize(self,w,a):
        if a.width>250 and a.height>H and self.size!=(a.width,a.height):
            self.size=a.width,a.height
            self.refresh()
    def changed(self,monitor,f,to,event):
        if event==Gio.FileMonitorEvent.RENAMED and to:
            saved=self.data['positions']
            if f.get_basename() in saved:
                saved[to.get_basename()]=saved.pop(f.get_basename())
            images=self.data.get('folder_images',{})
            if f.get_basename() in images:
                images[to.get_basename()]=images.pop(f.get_basename())
        if self.pending: GLib.source_remove(self.pending)
        self.pending=GLib.timeout_add(150,self.refresh)
    def refresh(self):
        self.pending=0
        files=sorted((p for p in DESK.iterdir() if not p.name.startswith('.')),key=lambda p:(not p.is_dir(),p.name.casefold()))
        self.drag=self.ghost=self.band=None
        self.positions={}
        saved=self.data['positions']
        self.icons={}
        theme=Gtk.IconTheme.get_default()
        for p in sorted(files,key=lambda f:f.name not in saved):
            name=p.name
            if name in saved:
                pos=place(*saved[name],*self.size,self.positions.values(),self.data['snap'])
            else:
                pos=next(((x,y) for x in range(8,self.size[0]-W-7,W) for y in range(8,self.size[1]-H-67,H)
                          if all(abs(x-i)>=W or abs(y-j)>=H for i,j in self.positions.values())),None)
            if pos is None:continue
            self.positions[name]=pos
            saved.setdefault(name,pos)
            custom=self.data.get('folder_images',{}).get(name)
            if custom and p.is_dir():
                try:
                    if p.lstat().st_ino==custom['inode']:
                        png=base64.b64decode(custom['png'],validate=True)
                        stream=Gio.MemoryInputStream.new_from_bytes(GLib.Bytes.new(png))
                        self.icons[name]=GdkPixbuf.Pixbuf.new_from_stream_at_scale(stream,54,54,True,None)
                        continue
                except (GLib.Error,OSError,ValueError,TypeError,KeyError):
                    pass  # A bad thumbnail should never hide the folder.
            try:
                icon=Gio.File.new_for_path(str(p)).query_info('standard::icon',Gio.FileQueryInfoFlags.NONE,None).get_icon()
                info=theme.lookup_by_gicon(icon,54,Gtk.IconLookupFlags.FORCE_SIZE)
                self.icons[name]=info.load_icon()
            except (GLib.Error,AttributeError):
                self.icons[name]=theme.load_icon('text-x-generic',54,Gtk.IconLookupFlags.FORCE_SIZE)
        self.save()
        if self.ice:self.ice.request()
        self.selected.intersection_update(self.positions)
        self.update_input()
        self.win.queue_draw()
        if len(self.positions)!=len(files):print('Grid full. Additional items available in Files.')
        print('Grid',self.size,len(self.positions),'of',len(files))
        return False
    def input_region(self):
        if not self.data.get('native_menu',False):return None
        region=cairo.Region()
        for x,y in self.positions.values():
            region.union(cairo.RectangleInt(x+5,y+3,W-10,H-8))
        return region
    def update_input(self):
        if self.win.get_realized():
            self.win.input_shape_combine_region(self.input_region())
    def native_menu_changed(self,check):
        self.data['native_menu']=check.get_active()
        self.drag=self.ghost=self.band=self.hover=None
        self.selected.clear()
        self.save()
        self.update_input()
        self.win.queue_draw()
    def hit(self,e):
        return next((n for n,(x,y) in self.positions.items()
                     if x+5<=e.x<x+W-5 and y+3<=e.y<y+H-5),None)
    def leave(self,*args):
        self.hover=None
        self.win.queue_draw()
    def press(self,w,e):
        n=self.hit(e)
        self.drag=self.ghost=self.band=None
        mods=getattr(e,'state',0)
        ctrl=bool(mods&Gdk.ModifierType.CONTROL_MASK)
        shift=bool(mods&Gdk.ModifierType.SHIFT_MASK)
        if e.button==3:
            if n not in self.selected:self.selected={n} if n else set()
            self.menu(n,e)
        elif e.button==1:
            if n is None:
                if not (ctrl or shift):self.selected.clear()
                self.band=(e.x,e.y,e.x,e.y,self.selected.copy(),ctrl)
                self.hover=None
            elif e.type==Gdk.EventType._2BUTTON_PRESS:
                self.selected={n}
                self.open(n)
            elif ctrl and n in self.selected:
                self.selected.remove(n)
            else:
                if not (shift or ctrl or n in self.selected):self.selected.clear()
                self.selected.add(n)
                self.drag=(n,e.x,e.y,not (shift or ctrl))
        w.queue_draw()
        return True
    def targets(self,n,dx,dy):
        # Translate the set rigidly, never displacing an unselected icon.
        fixed=[p for k,p in self.positions.items() if k not in self.selected]
        x,y=self.positions[n]
        if len(self.selected)==1:
            p=place(x+dx,y+dy,*self.size,fixed,self.data['snap'])
            return {n:p} if p else {}
        group={k:self.positions[k] for k in self.selected}
        left=8-min(i for i,j in group.values())
        top=8-min(j for i,j in group.values())
        right=self.size[0]-W-8-max(i for i,j in group.values())
        bottom=self.size[1]-H-68-max(j for i,j in group.values())
        def candidates():
            if not self.data['snap']:
                yield min(right,max(dx,left)),min(bottom,max(dy,top))
            cells=((a,b) for a in range(left,right+1,W) for b in range(top,bottom+1,H))
            yield from sorted(cells,key=lambda p:(p[0]-dx)**2+(p[1]-dy)**2)
        for a,b in candidates():
            if all(abs(i+a-u)>=W or abs(j+b-v)>=H for i,j in group.values() for u,v in fixed):
                return {k:(i+a,j+b) for k,(i,j) in group.items()}
        return group
    def move(self,w,e):
        if self.band:
            sx,sy,_,_,base,toggle=self.band
            self.band=(sx,sy,e.x,e.y,base,toggle)
            l,r=sorted((sx,e.x))
            t,b=sorted((sy,e.y))
            hits={n for n,(x,y) in self.positions.items()
                  if x+5<r and x+W-5>l and y+3<b and y+H-5>t}
            self.selected=base^hits if toggle else base|hits
        elif self.drag:
            n,sx,sy,_=self.drag
            dx,dy=int(e.x-sx),int(e.y-sy)
            if self.ghost or dx*dx+dy*dy>=36:
                self.ghost=(dx,dy,self.targets(n,dx,dy))
                if self.ice:self.ice.request()
        else:
            before=self.hover
            self.hover=self.hit(e)
            if before==self.hover:return True
        w.queue_draw()
        return True
    def release(self,w,e):
        if e.button!=1:return False
        if self.band or self.drag:self.move(w,e)
        if self.drag and self.ghost:
            targets=self.ghost[2]
            self.data.pop('sort',None)
            self.positions.update(targets)
            self.update_input()
            self.data['positions'].update(targets)
            self.save()
        elif self.drag and self.drag[3]:
            self.selected={self.drag[0]}
        self.drag=self.ghost=self.band=None
        if self.ice:self.ice.request()
        self.hover=self.hit(e)
        w.queue_draw()
        return True
    def open(self,n):
        subprocess.Popen(['xdg-open',str(DESK/n)],cwd=HOME)
    def set_image(self,n,source):
        if source is None:
            self.data.get('folder_images',{}).pop(n,None)
        else:
            folder=DESK/n
            if not folder.is_dir():raise ValueError("The folder is no longer on the desktop.")
            image=GdkPixbuf.Pixbuf.new_from_file_at_scale(str(source),216,216,True)
            image=image.apply_embedded_orientation()
            ok,png=image.save_to_bufferv('png',[],[])
            if not ok:raise ValueError("Could not create a thumbnail.")
            self.data.setdefault('folder_images',{})[n]={
                'inode':folder.lstat().st_ino,
                'png':base64.b64encode(png).decode('ascii')}
        self.save()
        self.refresh()
    def choose_image(self,n):
        # A regular toplevel dialog can take focus independently of the desktop layer.
        dialog=Gtk.FileChooserDialog(title=f'Set folder image — {n}',action=Gtk.FileChooserAction.OPEN)
        dialog.add_buttons('Cancel',Gtk.ResponseType.CANCEL,'Set image',Gtk.ResponseType.ACCEPT)
        dialog.set_default_response(Gtk.ResponseType.ACCEPT)
        dialog.set_local_only(True)
        images=Gtk.FileFilter()
        images.set_name('Images')
        images.add_pixbuf_formats()
        dialog.add_filter(images)
        pictures=GLib.get_user_special_dir(GLib.UserDirectory.DIRECTORY_PICTURES)
        if pictures and Path(pictures).is_dir():dialog.set_current_folder(pictures)
        preview=Gtk.Image()
        dialog.set_preview_widget(preview)
        def update_preview(d):
            path=d.get_preview_filename()
            try:
                if path and Path(path).is_file():
                    pix=GdkPixbuf.Pixbuf.new_from_file_at_scale(path,144,144,True)
                    preview.set_from_pixbuf(pix.apply_embedded_orientation())
                    d.set_preview_widget_active(True)
                    return
            except (GLib.Error,OSError):pass
            d.set_preview_widget_active(False)
        dialog.connect('update-preview',update_preview)
        try:
            path=dialog.get_filename() if dialog.run()==Gtk.ResponseType.ACCEPT else None
        finally:dialog.destroy()
        if path:
            try:self.set_image(n,path)
            except (GLib.Error,OSError,ValueError) as error:
                alert=Gtk.MessageDialog(message_type=Gtk.MessageType.ERROR,buttons=Gtk.ButtonsType.CLOSE,
                                        text="Could not set the folder image")
                alert.format_secondary_text(str(error))
                alert.run()
                alert.destroy()
    def notice(self,text):
        d=Gtk.MessageDialog(message_type=Gtk.MessageType.INFO,buttons=Gtk.ButtonsType.CLOSE,text=text)
        d.connect('response',lambda dialog,*_:dialog.destroy())
        d.show_all()
    def create_item(self,folder,point):
        d=Gtk.Dialog(title='New folder' if folder else 'New file')
        d.add_buttons('Cancel',Gtk.ResponseType.CANCEL,'Create',Gtk.ResponseType.OK)
        entry=Gtk.Entry()
        entry.set_width_chars(34)
        entry.set_activates_default(True)
        entry.set_placeholder_text('Folder name' if folder else 'File name')
        d.set_default_response(Gtk.ResponseType.OK)
        d.get_content_area().pack_start(entry,False,False,14)
        d.set_border_width(12)
        d.show_all()
        result=d.run()
        name=entry.get_text()
        d.destroy()
        if result!=Gtk.ResponseType.OK:return
        if not name.strip() or name in ('.','..') or '/' in name:
            self.notice('Choose a valid name without a slash.')
            return
        try:
            if folder:(DESK/name).mkdir()
            else:(DESK/name).touch(exist_ok=False)
        except OSError as error:
            self.notice(str(error))
            return
        pos=place(*point,*self.size,self.positions.values(),self.data['snap'])
        if pos:self.data['positions'][name]=pos
        self.refresh()
    def paste_files(self,uris):
        # Local copies only. Leave cut originals intact and never overwrite files.
        src=[Gio.File.new_for_uri(uri).get_path() for uri in uris]
        if not src or not all(src):
            self.notice('Use Files to paste remote items.')
            return
        if any(os.path.lexists(DESK/Path(p).name) or Path(p).resolve() in (DESK,*DESK.parents) for p in src):
            self.notice('A destination already exists or would contain itself. Use Files to choose another name.')
            return
        proc=Gio.Subprocess.new(['/usr/bin/cp','-R','--update=none-fail','--',*src,str(DESK)],Gio.SubprocessFlags.STDERR_PIPE)
        def done(p,result):
            try:
                _,out,err=p.communicate_utf8_finish(result)
                if not p.get_successful():self.notice(err[:350] or 'Some items could not be copied.')
            except GLib.Error as exc:self.notice(str(exc))
        proc.communicate_utf8_async(None,None,done)
    def arrange(self,field):
        previous=self.data.get('sort',[])
        reverse=not previous[1] if previous and previous[0]==field else field!='name'
        def key(n):
            if field=='name':return n.casefold()
            st=(DESK/n).lstat()
            return st.st_size if field=='size' else st.st_mtime_ns
        try:names=sorted(self.positions,key=key,reverse=reverse)
        except OSError:
            self.refresh()
            return
        slots=[(x,y) for x in range(8,self.size[0]-W-7,W) for y in range(8,self.size[1]-H-67,H)]
        if len(slots)<len(names):return
        self.data.setdefault('before_sort',dict(self.positions))
        self.data['sort']=[field,reverse]
        self.data['positions'].update(zip(names,slots))
        self.refresh()
    def restore_order(self):
        self.data['positions'].update(self.data.pop('before_sort',{}))
        self.data.pop('sort',None)
        self.refresh()
    def style_menu(self,menu):
        import menu_theme
        menu_theme.style(menu,self.theme_root)
    def menu_key(self,w,e):
        if self.data.get('native_menu'):return False
        if e.keyval==Gdk.KEY_Escape:
            self.drag=self.ghost=self.band=None
            self.selected.clear()
            if self.ice:self.ice.request()
            w.queue_draw()
            return True
        if not e.state&Gdk.ModifierType.CONTROL_MASK:return False
        key=Gdk.keyval_to_lower(e.keyval)
        if key==Gdk.KEY_n and e.state&Gdk.ModifierType.SHIFT_MASK:
            self.create_item(True,(8,8))
        elif key==Gdk.KEY_a:
            self.selected.update(self.positions)
            w.queue_draw()
        elif key==Gdk.KEY_v:
            Gtk.Clipboard.get(Gdk.SELECTION_CLIPBOARD).request_uris(lambda cb,uris,*_:self.paste_files(uris or []))
        else:return False
        return True
    def desktop_menu(self,point):
        m=Gtk.Menu()
        m.set_reserve_toggle_size(False)
        def add(label,action,icon=None):
            row=Gtk.MenuItem()
            box=Gtk.Box(spacing=4)
            mark=Gtk.Image()
            mark.set_size_request(14,18)
            if icon:
                mark.set_from_icon_name(icon,Gtk.IconSize.MENU)
                mark.set_pixel_size(14)
            if label.startswith("Sort by "):box.pack_start(mark,False,False,0)
            box.pack_start(Gtk.Label(label=label,xalign=0),True,True,0)
            shortcut={'New folder…':'Ctrl+Shift+N','Select all':'Ctrl+A','Paste':'Ctrl+V'}.get(label)
            if shortcut:
                hint=Gtk.Label(label=shortcut)
                hint.get_style_context().add_class('dim-label')
                box.pack_end(hint,False,False,0)
            row.add(box)
            row.connect('activate',lambda *_:action())
            m.append(row)
            return row
        def divider():m.append(Gtk.SeparatorMenuItem())
        def settings(page):subprocess.Popen(['cosmic-settings',page],cwd=HOME)
        add('New folder…',lambda:self.create_item(True,point))
        add('New file…',lambda:self.create_item(False,point))
        add('Open in terminal',lambda:subprocess.Popen(['cosmic-term','--working-directory',str(DESK)],cwd=DESK))
        divider()
        add('Select all',lambda:(self.selected.update(self.positions),self.win.queue_draw()))
        clipboard=Gtk.Clipboard.get(Gdk.SELECTION_CLIPBOARD)
        paste=add('Paste',lambda:clipboard.request_uris(lambda cb,uris,*_:self.paste_files(uris or [])))
        paste.set_sensitive(False)
        clipboard.request_contents(Gdk.Atom.intern('TARGETS',False),lambda cb,data,*_:paste.set_sensitive(data.get_length()>0 and data.targets_include_uri()))
        divider()
        add('Change wallpaper…',lambda:settings('wallpaper'))
        add('Desktop appearance…',lambda:settings('desktop'))
        add('Display settings…',lambda:settings('displays'))
        divider()
        current=self.data.get('sort',[])
        for field in ('name','modified','size'):
            icon=None
            if current and current[0]==field:
                icon='view-sort-descending-symbolic' if current[1] else 'view-sort-ascending-symbolic'
            add('Sort by '+field,lambda f=field:self.arrange(f),icon)
        if 'before_sort' in self.data:add('Restore previous layout',self.restore_order)
        divider()
        options=Gtk.Menu()
        for size,label in [(36,'Small icons'),(46,'Medium icons'),(54,'Large icons')]:
            item=Gtk.CheckMenuItem.new_with_label(label)
            item.set_draw_as_radio(True)
            item.set_active(self.data.get('icon_size',54)==size)
            def resize_icon(widget,value=size):
                self.data['icon_size']=value
                self.save()
                self.win.queue_draw()
            item.connect('activate',resize_icon)
            options.append(item)
        add('Desktop view options…',lambda:None).set_submenu(options)
        self.ice_controls(options)
        self.style_menu(options)
        self.style_menu(m)
        return m
    def menu(self,n,event):
        if n is None:
            m=self.desktop_menu((int(event.x),int(event.y)))
        else:
            m=self.item_menu(n)
            self.style_menu(m)
        if getattr(self,"popup",None):self.popup.destroy()
        self.popup=m
        m.show_all()
        m.popup_at_pointer(event)
    def item_menu(self,n):
        m=Gtk.Menu()
        def add(label,action):
            item=Gtk.MenuItem.new_with_label(label)
            item.connect('activate',lambda *_:action())
            m.append(item)
        if len(self.selected)==1:add('Open',lambda:self.open(n))
        folder=(DESK/n).is_dir()
        if len(self.selected)==1 and folder:
            add('Set folder image…',lambda:self.choose_image(n))
            if n in self.data.get('folder_images',{}):
                add('Reset folder image',lambda:self.set_image(n,None))
        paths=chr(10).join(str(DESK/k) for k in sorted(self.selected))
        add('Copy path' if len(self.selected)==1 else f'Copy {len(self.selected)} paths',
            lambda:Gtk.Clipboard.get(Gdk.SELECTION_CLIPBOARD).set_text(paths,-1))
        if not folder:return m
        add('Open Desktop in Files',lambda:self.open(''))
        m.append(Gtk.SeparatorMenuItem())
        check=Gtk.CheckMenuItem.new_with_label('Snap to grid')
        check.set_active(self.data['snap'])
        def toggle(item):
            self.data['snap']=item.get_active()
            if self.data['snap']:
                self.refresh()
                self.data['positions'].update(self.positions)
            self.save()
        check.connect('toggled',toggle)
        m.append(check)
        native_check=Gtk.CheckMenuItem.new_with_label('Use COSMIC desktop menu')
        native_check.set_active(self.data.get('native_menu',False))
        native_check.set_tooltip_text('Send empty-space clicks to COSMIC. Turn off for drag selection.')
        native_check.connect('toggled',self.native_menu_changed)
        m.append(native_check)
        add('Refresh icons',self.refresh)
        return m
    def draw(self,w,c):
        c.set_operator(cairo.OPERATOR_SOURCE)
        c.set_source_rgba(0,0,0,0)
        c.paint()
        c.set_operator(cairo.OPERATOR_OVER)
        def box(x,y,alpha,hover=False):
            c.new_sub_path()
            for i,(a,b) in enumerate([(W-12,11),(W-12,H-11),(12,H-11),(12,11)]):
                c.arc(x+a,y+b,9,(i-1)*math.pi/2,i*math.pi/2)
            c.close_path()
            c.set_source_rgba(*(self.hover_color if hover else self.highlight),alpha)
            c.fill_preserve()
            c.set_source_rgba(*self.accent,.52 if hover else .95)
            c.set_line_width(1)
            c.stroke()
        def icon(n,x,y):
            image=self.icons[n]
            side=self.data.get('icon_size',54)
            if side!=54:
                image=image.scale_simple(max(1,image.get_width()*side//54),max(1,image.get_height()*side//54),GdkPixbuf.InterpType.BILINEAR)
            Gdk.cairo_set_source_pixbuf(c,image,x+(W-image.get_width())//2,y+5+(54-image.get_height())//2)
            c.paint()
            label=w.create_pango_layout(n.encode('utf8','replace').decode())
            label.set_font_description(Pango.FontDescription('Sans Medium 10'))
            label.set_alignment(Pango.Alignment.CENTER)
            label.set_width((W-8)*Pango.SCALE)
            label.set_height(-2)
            label.set_wrap(Pango.WrapMode.WORD_CHAR)
            label.set_ellipsize(Pango.EllipsizeMode.END)
            c.move_to(x+4,y+63)
            PangoCairo.layout_path(c,label)
            c.set_line_join(cairo.LINE_JOIN_ROUND)
            c.set_line_width(2.7)
            c.set_source_rgba(0,0,0,.62)
            c.stroke_preserve()
            c.set_source_rgb(1,1,1)
            c.fill()
        for n,(x,y) in self.positions.items():
            if self.ghost and n in self.selected:continue
            if n in self.selected or n==self.hover:box(x,y,.49 if n in self.selected else .21,n not in self.selected)
            icon(n,x,y)
        if self.ghost:
            dx,dy,targets=self.ghost
            for x,y in targets.values():box(x,y,.32)
            for n in self.selected:
                x,y=self.positions[n]
                icon(n,x+dx,y+dy)
        if self.band:
            x,y,u,v,_,_=self.band
            c.rectangle(int(min(x,u))+.5,int(min(y,v))+.5,abs(int(x-u)),abs(int(y-v)))
            c.set_source_rgba(*self.accent,.25)
            c.fill_preserve()
            c.set_source_rgba(*self.accent,1)
            c.set_line_width(1)
            c.stroke()
        return True

if __name__=='__main__':
    if not Layer.is_supported():sys.exit('Wayland layer shell unavailable')
    if sys.argv[1:]==['test']:
        import tempfile,types
        tmp=tempfile.TemporaryDirectory()
        DESK=Path(tmp.name)
        STATE=DESK/'.positions'
        for n in ('Alpha','Beta','مشروع عربي'):(DESK/n).mkdir()
        g=Grid()
        passed=[]
        def test():
            try:
                assert len(g.positions)==3
                n='Alpha'
                original=g.icons[n].get_pixels()
                source=DESK/'.test-image.png'
                sample=GdkPixbuf.Pixbuf.new(GdkPixbuf.Colorspace.RGB,True,8,160,80)
                sample.fill(0xa85317ff)
                sample.savev(str(source),'png',[],[])
                g.set_image(n,source)
                source.unlink()
                g.data=json.loads(STATE.read_text())
                g.refresh()
                assert g.icons[n].get_pixels()[:4]==bytes.fromhex('a85317ff')
                assert (g.icons[n].get_width(),g.icons[n].get_height())==(54,27)
                try:g.set_image(n,STATE)
                except GLib.Error:pass
                else:raise AssertionError('Invalid image accepted')
                assert g.icons[n].get_pixels()[:4]==bytes.fromhex('a85317ff')
                g.set_image(n,None)
                assert g.icons[n].get_pixels()==original
                print('PASS: folder image, aspect ratio, persistence without source, invalid input, reset')
                def pointer(x,y,mods=0):
                    return types.SimpleNamespace(x=x,y=y,state=mods,button=1,type=Gdk.EventType.BUTTON_PRESS)
                pair={'Alpha','Beta'}
                for a,b in [((250,195),(40,30)),((2,2),(100,190))]:
                    g.press(g.win,pointer(*a))
                    g.move(g.win,pointer(*b))
                    assert g.selected==pair and g.band
                    surface=cairo.ImageSurface(cairo.FORMAT_ARGB32,*g.size)
                    g.draw(g.win,cairo.Context(surface))
                    surface.flush()
                    if a[0]==250:
                        i=120*surface.get_stride()+180*4
                        assert 40<surface.get_data()[i+3]<90
                        def verify_pixel(x,y,rgb):
                            offset=y*surface.get_stride()+x*4
                            b,gc,r,alpha=surface.get_data()[offset:offset+4]
                            assert alpha>0 and all(abs(actual-alpha*expected)<2 for actual,expected in zip((r,gc,b),rgb))
                        verify_pixel(180,120,g.accent)
                        verify_pixel(20,48,g.highlight)
                        print("PASS: marquee and selected folder colors",*[bytes(round(c*255) for c in rgb).hex() for rgb in (g.accent,g.highlight)])
                    g.release(g.win,pointer(*b))
                    assert g.selected==pair and not g.band
                def click(x,y,mods=0):
                    ev=pointer(x,y,mods)
                    g.press(g.win,ev);g.release(g.win,ev)
                click(50,40,Gdk.ModifierType.CONTROL_MASK)
                assert g.selected=={'Beta'}
                click(50,40,Gdk.ModifierType.SHIFT_MASK)
                assert g.selected==pair
                old=dict(g.positions)
                g.press(g.win,pointer(50,40))
                g.move(g.win,pointer(274,40))
                g.draw(g.win,cairo.Context(surface))
                g.release(g.win,pointer(274,40))
                assert g.positions=={k:(x+(224 if k in pair else 0),y) for k,(x,y) in old.items()}
                g.refresh()
                assert g.selected==pair and g.positions['Alpha']==(232,8)
                g.press(g.win,pointer(274,40))
                g.release(g.win,pointer(50,40))
                assert g.positions==old
                click(500,500)
                assert not g.selected
                print('PASS: two-way marquee, overlay pixels, modifiers, group translation, deselection')
                def drag(dx,dy):
                    x,y=g.positions[n]
                    ev=types.SimpleNamespace(x=x+45,y=y+30,button=1,type=Gdk.EventType.BUTTON_PRESS)
                    g.press(g.win,ev)
                    ev.x+=dx;ev.y+=dy
                    g.move(g.win,ev)
                    g.release(g.win,ev)
                drag(344,8)
                assert g.positions[n]==(344,8),g.positions
                g.refresh()
                assert tuple(json.loads(STATE.read_text())['positions'][n])==g.positions[n]
                drag(-336,104)
                assert len(set(g.positions.values()))==3
                g.data['snap']=False
                drag(521,117)
                assert g.positions[n][0]%112!=8
                g.refresh()
                assert g.positions[n]==tuple(g.data['positions'][n])
                g.win.set_tooltip_text(None)
                print('PASS: snap, collision, free placement, persistence')
                passed.append(True)
            finally:Gtk.main_quit()
        GLib.timeout_add(400,test)
        Gtk.main()
        sys.exit(0 if passed else 1)
    switch(native,False)
    g=Grid(live=True)
    GLibUnix.signal_add(GLib.PRIORITY_DEFAULT,signal.SIGTERM,Gtk.main_quit)
    Gtk.main()
