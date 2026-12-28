"""Switch COSMIC's folder rendering without touching other desktop settings."""
import os,signal,subprocess,time
from pathlib import Path
def applet():
    for d in Path('/proc').glob('[0-9]*'):
        try:
            if d.stat().st_uid==os.getuid() and (d/'exe').readlink()==Path('/usr/bin/cosmic-files-applet'):
                return int(d.name)
        except OSError:pass
def switch(native,show):
    changed=native(show)
    old=applet()
    if changed and old:
        # On this build the existing desktop tab caches show_content.
        os.kill(old,signal.SIGTERM)
        for _ in range(40):
            time.sleep(.1)
            pid=applet()
            if pid and pid!=old:break
        if not applet():
            subprocess.run(['systemd-run','--user','--collect','--unit=cosmic-grid-files-applet','/usr/bin/cosmic-files-applet'],check=True)
    if not show:
        for _ in range(100):
            if applet():break
            time.sleep(.1)
        time.sleep(.7)
