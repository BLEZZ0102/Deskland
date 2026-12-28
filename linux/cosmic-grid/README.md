# COSMIC Grid · Antarctica

Independent Linux companion for an existing COSMIC Grid installation. It runs separately from Deskland Preview and does not modify the Windows theme catalog.

An original animated wallpaper for COSMIC Grid on Pop!_OS. Water reflects the light over submerged ice. Every desktop item gets its own floating platform. Penguins, a passing whale and low-poly peaks fill open water without covering file labels.

## Try the branch

This branch extends an existing user-level COSMIC Grid installation. It uses Python 3 with GTK 3, PyGObject, Pycairo, GI Cairo integration, GTK Layer Shell, libGL and OpenGL 3.3 on Wayland. The launcher also finds local GTK bindings in the existing installation.

* Run `./run preview 60` in your COSMIC session for a temporary read-only wallpaper. It tracks saved icon positions after dropping. It leaves the running manager in place and exits automatically.
* Run `./run test` for the GPU and grid checks. Temporary sample icons may appear briefly. The tests use disposable folders.
* Run `./apply-branch` to upgrade the installed manager for live group dragging, automatic startup and menu controls. The script saves a backup first. Use `./apply-branch rollback` to revert the code while retaining your latest folder positions and images.

Right-click empty desktop space and open **Desktop view options** to switch Antarctica off or pause it. Pause on battery is enabled by default. The original COSMIC wallpaper stays configured. If you previously enabled the native desktop menu, turn it off in the folder context menu to access these controls.

## Scope

The wallpaper uses the first monitor. Coordinate alignment assumes the current top panel, up to 36 logical pixels tall. It draws at up to 20 fps on AC. The scene remains still on battery or with llvmpipe, with position updates on demand. The branch renders original artwork locally without downloading textures or videos.

The repository excludes personal layout data, images, backups, binaries and private runtime dependencies. To generate a 12-second silent demonstration, run `/usr/bin/python3 movie.py /path/to/ffmpeg preview.mp4` with the same environment variables as the launcher.
