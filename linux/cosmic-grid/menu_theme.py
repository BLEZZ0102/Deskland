"""COSMIC v2 theme colors and optional compositor-backed menu blur."""
import ctypes as ct
import re
from pathlib import Path
from gi.repository import Gtk,Gdk

try:
    effects=ct.CDLL(str(Path(__file__).parent/'effects/blur.so'))
    effects.attach.argtypes=[ct.c_void_p]+[ct.c_int]*5
    effects.attach.restype=ct.c_void_p
    effects.detach.argtypes=[ct.c_void_p]
    effects.detach.restype=None
    pointer=ct.pythonapi.PyCapsule_GetPointer
    pointer.argtypes=[ct.py_object,ct.c_char_p]
    pointer.restype=ct.c_void_p
except (OSError,AttributeError):
    effects=None

def style(menu,root):
    try:
        mode='Dark' if (root/'com.system76.CosmicTheme.Mode/v1/is_dark').read_text().strip()=='true' else 'Light'
        location=root/f'com.system76.CosmicTheme.{mode}/v2'
        def read(name):return (location/name).read_text().strip()
        def palette(name):
            text=read(name).split('component: (',1)[1].split(')',1)[0]
            return dict(re.findall(r'([a-z_]+): "(#[a-fA-F0-9]{8})"',text))
        solid=palette('background')
        radius=int(float(re.search(r'radius_s: \(([0-9.]+)',read('corner_radii'))[1]))
        blur=effects and read('frosted_system_interface')=='true' and effects.supported()
        glass=palette('transparent_background') if blur else solid
        def rgba(key,colors=solid):
            r,g,b,a=bytes.fromhex(colors[key][1:])
            return f'rgba({r},{g},{b},{a/255:.4f})'
        provider=Gtk.CssProvider()
        motion=Gtk.Settings.get_default().props.gtk_enable_animations
        css=f"""
        menu {{min-width:240px; padding:0; margin:0; border-radius:{radius}px;
          background-image:none; background-color:{rgba('base')}; color:{rgba('on')};
          border:1px solid {rgba('divider')};}}
        menu.glass {{background-color:{rgba('base',glass)};}}
        menuitem {{min-height:28px; padding:4px 16px; color:{rgba('on')};
          border:0; border-radius:0; background-image:none; background-color:transparent;
          transition:background-color {85 if motion else 0}ms ease-out;}}
        menuitem:first-child {{border-radius:{radius}px {radius}px 0 0;}}
        menuitem:last-child {{border-radius:0 0 {radius}px {radius}px;}}
        menuitem:hover {{background-color:{rgba('hover')}; color:{rgba('on')};}}
        menuitem:active {{background-color:{rgba('pressed')};}}
        menuitem:disabled {{color:{rgba('on_disabled')};}}
        menuitem label {{font-family:"Open Sans"; font-size:14px; font-weight:400;
          text-shadow:none; color:inherit;}}
        menuitem label.dim-label {{opacity:0.72;}}
        separator {{background-image:none;background-color:{rgba('divider')};
          min-height:1px; margin:0; padding:0; border:none;}}
        """
        provider.load_from_data(css.encode())
    except (OSError,ValueError,IndexError,KeyError,AttributeError):return
    def apply(widget):
        widget.get_style_context().add_provider(provider,Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION+1)
        if isinstance(widget,Gtk.Container):
            for child in widget.get_children():apply(child)
    menu.set_size_request(242,-1)
    apply(menu)
    if motion:
        def fade_in(m):
            m.set_opacity(.80)
            def step(widget,clock):
                if not widget.get_mapped():return False
                elapsed=(clock.get_frame_time()-start)/90000
                widget.set_opacity(1-.2*(1-max(0,min(1,elapsed)))**2)
                return elapsed<1
            start=m.get_frame_clock().get_frame_time()
            m.add_tick_callback(step)
        menu.connect_after('map',fade_in)
    window=menu.get_toplevel()
    if not isinstance(window,Gtk.Window):return
    window.set_visual(window.get_screen().get_rgba_visual())
    popup=Gtk.CssProvider()
    popup.load_from_data(b"""
        window,window.background {background:none;box-shadow:none;}
        decoration {border-radius:8px;box-shadow:0 4px 13px rgba(0,0,0,0.24);}
    """)
    window.get_style_context().add_provider(popup,Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION+1)
    if not blur:return
    def mapped(m):
        if getattr(m,'fx',None):return
        top=m.get_toplevel()
        win=top.get_window()
        if not win or not hasattr(win,'__gpointer__'):return
        xy=m.translate_coordinates(top,0,0)
        if not xy:return
        m.fx=effects.attach(pointer(win.__gpointer__,None),*xy,m.get_allocated_width(),m.get_allocated_height(),radius)
        if m.fx:
            m.get_style_context().add_class('glass')
            m.queue_draw()
    def unmapped(m):
        if getattr(m,'fx',None):
            effects.detach(m.fx)
            m.fx=None
            m.get_style_context().remove_class('glass')
    menu.connect_after('map',mapped)
    menu.connect('unmap',unmapped)
    menu.connect('destroy',unmapped)
