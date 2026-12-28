#!/bin/sh
set -eu
cd "$(dirname "$0")"
inc="$HOME/.local/share/cosmic-show-desktop/native/deps/usr/include"
gcc -I"$inc" -O2 -Wall -fPIC -shared -Wl,-z,defs -o blur.so blur.c effect.c -l:libgdk-3.so.0 -l:libwayland-client.so.0 -lm
