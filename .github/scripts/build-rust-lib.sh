#!/bin/bash
# Build the prebuilt library of DBD::FirebirdRust for this machine:
#
#   build-rust-lib.sh OUTDIR
#
# makes OUTDIR/libfbrust-VERSION-PLATFORM.tar.gz (the library, the licenses of
# what is in it) and its .sha256, for "perl Makefile.PL --rust-lib=FILE".
# Linux: built in the manylinux2014 image, so that it runs with glibc 2.17 or
# later; needs docker and a Rust toolchain. macOS: a universal library
# (arm64 and x86_64) for macOS 11 or later.
set -euo pipefail

mkdir -p "$1"
OUT=$(cd "$1" && pwd)
cd "$(dirname "$0")/../.."
VERSION=$(perl -ne 'print $1 if /^\$VERSION\s*=\s*.([0-9._]+)./' Firebird.pm)
[ -n "$VERSION" ] || { echo "no \$VERSION in Firebird.pm"; exit 1; }
CARGO_HOME=${CARGO_HOME:-$HOME/.cargo}
export DBD_FIREBIRD_RELEASE=$VERSION
rustc --version
cargo fetch --locked --manifest-path rust/Cargo.toml

case $(uname -s) in
Linux)
  ARCH=$(uname -m)
  PLATFORM=linux-$ARCH LIB=libfbrust.so
  # only the crates of ~/.cargo, not what else is there (credentials)
  docker run --rm -u "$(id -u):$(id -g)" \
    -v "$PWD/rust:/src" -w /src \
    -v "$CARGO_HOME/registry:/cargo/registry" -v "$(rustc --print sysroot):/rust:ro" \
    -e HOME=/tmp -e CARGO_HOME=/cargo -e DBD_FIREBIRD_RELEASE \
    "quay.io/pypa/manylinux2014_$ARCH" \
    bash -c 'PATH=/rust/bin:$PATH cargo build --release --locked --offline --target-dir target/prebuilt'
  BUILT=rust/target/prebuilt/release/$LIB
  NEEDS=$(objdump -T $BUILT | grep -o 'GLIBC_[0-9.]*' | sort -uV | tail -1)
  echo "needs $NEEDS"
  [ "$(printf '%s\n' "$NEEDS" GLIBC_2.17 | sort -V | tail -1)" = GLIBC_2.17 ] \
    || { echo "ERROR: it needs more than glibc 2.17"; exit 1; }
  ;;
Darwin)
  PLATFORM=macos-universal LIB=libfbrust.dylib
  export MACOSX_DEPLOYMENT_TARGET=11.0
  BUILT=rust/target/prebuilt/$LIB
  SLICES=
  for T in aarch64-apple-darwin x86_64-apple-darwin; do
    rustup target add $T
    cargo build --release --locked --manifest-path rust/Cargo.toml --target $T --target-dir rust/target/prebuilt
    SLICES="$SLICES rust/target/prebuilt/$T/release/$LIB"
  done
  lipo -create $SLICES -output $BUILT
  lipo -info $BUILT
  ;;
*)
  echo "not on $(uname -s)"; exit 1 ;;
esac

NAME=libfbrust-$VERSION-$PLATFORM
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/$NAME"
cp $BUILT "$WORK/$NAME/$LIB"

# the licenses of the crates in it, from their sources
{
  echo "$LIB, the library of DBD::FirebirdRust $VERSION"
  echo "(https://github.com/mariuz/perl-dbd-firebird), under the terms of Perl"
  echo "itself: the GNU General Public License or the Artistic License."
  echo
  echo "It contains the standard library of Rust (https://www.rust-lang.org,"
  echo "copyright The Rust Project Contributors, MIT or Apache-2.0) and these"
  echo "crates, each with its license:"
  # (into a file: a failure of cargo is one of the script)
  cargo tree --locked --offline --manifest-path rust/Cargo.toml -e normal --target all \
    --prefix none -f '{p}|{l}' > "$WORK/crates"
  sed 's/ (\*)$//' "$WORK/crates" | sort -u | while IFS='|' read -r CRATE LICENSE; do
    set -- $CRATE
    case $1 in
      fbrust) continue ;;
      rsfbclient-rust) DIR=rust/vendor/rsfbclient-rust ;;
      *) DIR=$(ls -d "$CARGO_HOME"/registry/src/*/"$1-${2#v}" | head -1) ;;
    esac
    echo
    echo "==== $1 ${2#v}: $LICENSE"
    find "$DIR" -maxdepth 1 -type f \( -iname 'LICEN[SC]E*' -o -iname 'COPYING*' -o -iname 'COPYRIGHT*' \
      -o -iname 'UNLICENSE*' -o -iname 'NOTICE*' \) | sort | while read -r FILE; do
        echo; echo "-- $(basename "$FILE")"; echo; cat "$FILE"; echo
    done
  done
} > "$WORK/$NAME/LICENSES"

tar -czf "$OUT/$NAME.tar.gz" -C "$WORK" "$NAME"
cd "$OUT"
if command -v sha256sum >/dev/null; then sha256sum "$NAME.tar.gz"; else shasum -a 256 "$NAME.tar.gz"; fi \
  > "$NAME.tar.gz.sha256"
cat "$NAME.tar.gz.sha256"
ls -l "$NAME.tar.gz"
