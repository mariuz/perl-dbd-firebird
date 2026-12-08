#!/bin/bash
# Install the Firebird client library and headers of a given major version
# (3, 4, 5, ...) from the official FirebirdSQL/firebird GitHub release
# tarball into a directory usable as FIREBIRD_HOME.
#
# A version with a "-snapshot" suffix (e.g. "6-snapshot", matching the
# firebirdsql/firebird docker tag) takes the latest development snapshot
# of the master branch from FirebirdSQL/snapshots instead.
#
# usage: install-fbclient.sh <major>[-snapshot] <dest-dir>
# needs: gh (authenticated, e.g. GH_TOKEN), tar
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
[ -n "$ASSET" ] || { echo "no Firebird $MAJOR linux x64 tarball in $REPO $TAG" >&2; exit 1; }

echo "Firebird $VER: using $REPO $TAG / $ASSET"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
gh release download "$TAG" -R "$REPO" -p "$ASSET" -D "$WORK"
tar -xzf "$WORK/$ASSET" -C "$WORK"
BUILDROOT=$(find "$WORK" -name buildroot.tar.gz | head -1)
mkdir -p "$WORK/root"
tar -xzf "$BUILDROOT" -C "$WORK/root"

# Take the whole tree (not only lib/ and include/): with Firebird 3+ the
# client library can also run the engine in embedded mode, which
# DBD::FirebirdEmbedded tests use, and that needs plugins/, firebird.msg etc.
mkdir -p "$DEST"
cp -a "$WORK"/root/opt/firebird/. "$DEST/"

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
