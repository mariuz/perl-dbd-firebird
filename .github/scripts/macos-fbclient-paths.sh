#!/bin/bash
# The libraries of the Firebird macOS package load each other as
# @rpath/lib/<name>, but libfbclient.dylib sets no rpath, so a program that
# does not set one (perl) cannot load the plugins (libChaCha for wire
# encryption, libEngine13 for the embedded engine). There is no room in
# their headers to add an rpath; replace the @rpath dependencies with
# absolute paths of the same length instead, through the symlink /opt/fb.
#
# The server also looks for zlib (zip backups, wire compression) as
# libz.dylib.1.dylib; with Homebrew, link its zlib under that name next to
# the server's binaries. (The client library in another program still finds
# no zlib: no wire compression.)
set -euo pipefail

FB=/Library/Frameworks/Firebird.framework/Resources
sudo mkdir -p /opt
sudo ln -sfn "$FB" /opt/fb

for f in "$FB"/lib/*.dylib "$FB"/plugins/*.dylib; do
    [ -L "$f" ] && continue
    changed=0
    for dep in $(otool -L "$f" | awk 'NR > 1 && $1 ~ /^@rpath\/lib\// { print $1 }'); do
        sudo install_name_tool -change "$dep" "/opt/fb/${dep#@rpath/}" "$f"
        changed=1
    done
    if [ $changed = 1 ]; then
        sudo codesign --force --sign - "$f"
        echo "$f:"
        otool -L "$f" | sed -n '2,$p' | grep /opt/fb || true
    fi
done

if command -v brew >/dev/null; then
    brew list zlib >/dev/null 2>&1 || brew install zlib
    sudo ln -sf "$(brew --prefix zlib)/lib/libz.1.dylib" "$FB/libz.dylib.1.dylib"
    ls -l "$FB/libz.dylib.1.dylib"
else
    echo "no Homebrew: zip backups stay unavailable"
fi
