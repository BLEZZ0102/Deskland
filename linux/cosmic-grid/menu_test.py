import grid as g,tempfile
from grid import Gtk,GLib,Path
temp=tempfile.TemporaryDirectory()
g.DESK=Path(temp.name)/'Desktop'
g.DESK.mkdir()
g.STATE=Path(temp.name)/'state.json'
for n in ('Alpha','Beta'):(g.DESK/n).mkdir()
(g.DESK/'File').touch()
grid=g.Grid()
passed=[]
def check():
    try:
        m=grid.desktop_menu((350,450))
        rows=m.get_children()
        assert len(rows)==16,len(rows)
        for n in ('Alpha','File'):
            grid.selected={n}
            menu=grid.item_menu(n)
            labels=[i.get_child().get_text() for i in menu.get_children() if i.get_child()]
            print(n,labels)
            assert ('Set folder image…' in labels)==(n=='Alpha')
            assert ('Snap to grid' in labels)==(n=='Alpha')
        assert grid.input_region() is None
        menu=grid.item_menu('Alpha')
        toggle=next(i for i in menu.get_children() if isinstance(i,Gtk.CheckMenuItem) and i.get_label()=='Use COSMIC desktop menu')
        toggle.activate()
        region=grid.input_region()
        assert not region.contains_point(500,400)
        assert all(region.contains_point(x+25,y+25) for x,y in grid.positions.values())
        assert g.json.loads(g.STATE.read_text())['native_menu']
        toggle.activate()
        assert grid.input_region() is None
        print('PASS: native menu hit region, folder clicks, restore drag selection')
        rows[4].activate()
        assert grid.selected==set(grid.positions)
        old=grid.positions.copy()
        rows[11].activate()
        rows[11].activate()
        assert grid.positions!=old
        grid.restore_order()
        assert grid.positions==old
        rows[-1].get_submenu().get_children()[0].activate()
        assert grid.data['icon_size']==36
        print('PASS: menu separation, select all, sort/undo and icon size')
        for index,name in enumerate(('CreatedFolder','CreatedFile')):
            def enter():
                dialog=next(d for d in Gtk.Window.list_toplevels() if isinstance(d,Gtk.Dialog) and d.get_visible())
                entry=next(i for i in dialog.get_content_area().get_children() if isinstance(i,Gtk.Entry))
                entry.set_text(name)
                dialog.response(Gtk.ResponseType.OK)
            GLib.timeout_add(100,enter)
            rows[index].activate()
        assert (g.DESK/'CreatedFolder').is_dir() and (g.DESK/'CreatedFile').is_file()
        print('PASS: New folder and New file')
        src=Path(temp.name)/'Sample'
        src.write_text('test')
        grid.paste_files([src.as_uri()])
        passed.append(True)
    finally:GLib.timeout_add(450,Gtk.main_quit)
GLib.timeout_add(400,check)
Gtk.main()
assert passed and (g.DESK/'Sample').read_text()=='test'
print('PASS: local paste')
