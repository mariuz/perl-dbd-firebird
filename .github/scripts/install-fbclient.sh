#!/bin/bash
# Install the Firebird client library and headers of a given major version
# (3, 4, 5, ...) from the official FirebirdSQL/firebird GitHub release
# tarball into a directory usable as FIREBIRD_HOME.
#
# A version with a "-snapshot" suffix (e.g. "6-snapshot", matching the
# firebirdsql/firebird docker tag) takes the latest development snapshot
# of the master branch from FirebirdSQL/snapshots instead.
#
# The snapshots of the server image and of the client tarball are not built
# at the same time, and a client newer than the server may fail with it (a
# 6.0.0.2625 client could not log in users other than SYSDBA on a 2619
# server). With FB_CONTAINER naming the running server's container, a
# snapshot's client library, plugins and messages come from the server's
# image, and only the headers (which the image does not have) from the
# tarball. When the snapshots have no Linux tarball (its build failed, say),
# the headers come from their macOS package: they are the same.
#
# usage: [FB_CONTAINER=name] install-fbclient.sh <major>[-snapshot] <dest-dir>
# needs: gh (authenticated, e.g. GH_TOKEN), tar; docker with FB_CONTAINER;
# python3 and cpio for the macOS package
set -euo pipefail

VER=${1:?major version}
DEST=${2:?destination directory}
MAJOR=${VER%%-*}

if [ "$VER" != "$MAJOR" ]; then
    # development snapshot; "snapshot-master" carries the next major version
    REPO=FirebirdSQL/snapshots
    TAG=snapshot-master
else
    REPO=FirebirdSQL/firebird
    TAG=$(gh release list -R "$REPO" -L 100 --exclude-drafts --exclude-pre-releases \
            --json tagName --jq '.[].tagName' | grep -E "^v${MAJOR}\.[0-9]+\.[0-9]+$" \
            | sort -V | tail -1 || true)
fi
[ -n "$TAG" ] || { echo "no release found for Firebird $VER" >&2; exit 1; }

ASSET=$(gh release view "$TAG" -R "$REPO" --json assets --jq '.assets[].name' \
        | grep -E "^Firebird-${MAJOR}\..*(amd64|linux-x64)\.tar\.gz$" | grep -v -i debug | head -1 || true)
HEADERS_ONLY=
if [ -z "$ASSET" ] && [ "$VER" != "$MAJOR" ] && [ -n "${FB_CONTAINER:-}" ]; then
    ASSET=$(gh release view "$TAG" -R "$REPO" --json assets --jq '.assets[].name' \
            | grep -E "^Firebird-${MAJOR}\..*macos-(arm64|x64)\.pkg$" | head -1 || true)
    HEADERS_ONLY=1
fi
[ -n "$ASSET" ] || { echo "no Firebird $MAJOR linux x64 tarball in $REPO $TAG" >&2; exit 1; }

echo "Firebird $VER: using $REPO $TAG / $ASSET"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
gh release download "$TAG" -R "$REPO" -p "$ASSET" -D "$WORK"
mkdir -p "$DEST"
if [ -n "$HEADERS_ONLY" ]; then
    echo "Firebird $VER: no linux x64 tarball, only the headers of $ASSET"
    # a xar archive: a compressed table of contents, then the files; Payload
    # is the installed tree, as a compressed cpio archive
    python3 -I - "$WORK/$ASSET" > "$WORK/payload.cpio" <<'EOPY'
import struct, sys, zlib
import xml.etree.ElementTree as ET
data = open(sys.argv[1], "rb").read()
header, toc = struct.unpack(">H", data[4:6])[0], struct.unpack(">Q", data[8:16])[0]
for f in ET.fromstring(zlib.decompress(data[header:header + toc])).iter("file"):
    if f.findtext("name") == "Payload":
        at = header + toc + int(f.findtext("data/offset"))
        payload = data[at:at + int(f.findtext("data/length"))]
        sys.stdout.buffer.write(zlib.decompress(payload, 47))
        break
else:
    sys.exit("no Payload in the package")
EOPY
    mkdir -p "$WORK/pkg"
    (cd "$WORK/pkg" && cpio -id --quiet --no-absolute-filenames '*/Headers/*' < "$WORK/payload.cpio")
    mkdir -p "$DEST/include"
    cp -a "$WORK"/pkg/Versions/A/Headers/. "$DEST/include/"
    [ -f "$DEST/include/ibase.h" ] || { echo "no headers in $ASSET" >&2; exit 1; }
else
    tar -xzf "$WORK/$ASSET" -C "$WORK"
    BUILDROOT=$(find "$WORK" -name buildroot.tar.gz | head -1)
    mkdir -p "$WORK/root"
    tar -xzf "$BUILDROOT" -C "$WORK/root"

    # Take the whole tree (not only lib/ and include/): with Firebird 3+ the
    # client library can also run the engine in embedded mode, which
    # DBD::FirebirdEmbedded tests use, and that needs plugins/, firebird.msg etc.
    cp -a "$WORK"/root/opt/firebird/. "$DEST/"
fi

if [ "$VER" != "$MAJOR" ] && [ -n "${FB_CONTAINER:-}" ]; then
    mkdir -p "$WORK/server"
    docker cp "$FB_CONTAINER":/opt/firebird/. "$WORK/server/"
    cp -a --remove-destination "$WORK/server/." "$DEST/"
    echo "Firebird $VER: the client library of the server in $FB_CONTAINER:" \
        "$(readlink -f "$DEST/lib/libfbclient.so" | xargs basename)" \
        "$(strings "$DEST/lib/libfbclient.so" | grep -o -m1 -E 'LI-[A-Z]?[0-9]+(\.[0-9]+){3}' || true)"
fi

# Older client builds link against sonames that current distributions no
# longer ship (libncurses.so.5 for Firebird 3, libtommath.so.0 for Firebird 4).
# Point them at the current versions, which are compatible for libfbclient.
LIBDIR=$(dirname "$(ldconfig -p | grep -m1 -E 'libc\.so\.6 .*x86-64' | sed 's/.*=> //')")
for need in $(readelf -d "$DEST/lib/libfbclient.so" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p'); do
    [ -e "$DEST/lib/$need" ] && continue
    ldconfig -p | grep -q "^[[:space:]]*$need " && continue
    base=${need%%.so*}
    # pick the newest major soname (libfoo.so.N, not libfoo.so.N.M.K)
    repl=$(ls "$LIBDIR/$base".so.* 2>/dev/null | grep -E '\.so\.[0-9]+$' | sort -V | tail -1 || true)
    if [ -n "$repl" ]; then
        echo "compat: $need -> $repl"
        ln -sf "$repl" "$DEST/lib/$need"
    else
        echo "WARNING: $need not found; install it (e.g. libtommath1 / libncurses6)" >&2
    fi
done
ls -l "$DEST" "$DEST/lib"
