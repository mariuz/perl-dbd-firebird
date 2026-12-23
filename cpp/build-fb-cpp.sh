#!/bin/sh
#
#   Compile fb-cpp (https://github.com/asfernandes/fb-cpp) into a static
#   library for DBD::FirebirdCpp, without Boost and without CMake:
#
#     sh build-fb-cpp.sh FB_CPP_CHECKOUT FIREBIRD_INCLUDE_DIR
#
#   The library is FB_CPP_CHECKOUT/libfb-cpp.a, the headers are in
#   FB_CPP_CHECKOUT/src; give FB_CPP_CHECKOUT to Makefile.PL as FBCPP_DIR.
#
set -e
src=${1:?the fb-cpp checkout}
fbinc=${2:?the directory with firebird/Interface.h}
cxx=${CXX:-g++}

# what CMake would generate (GenerateExportHeader): a static library exports all
cat > "$src/src/fb-cpp/fb-cpp-export.generated.h" <<'H'
#ifndef FB_CPP_EXPORT_H
#define FB_CPP_EXPORT_H
#define FB_CPP_EXPORT
#define FB_CPP_NO_EXPORT
#define FB_CPP_DEPRECATED
#define FB_CPP_DEPRECATED_EXPORT
#define FB_CPP_DEPRECATED_NO_EXPORT
#endif
H

obj="$src/obj"
mkdir -p "$obj"
for f in "$src"/src/fb-cpp/*.cpp "$src"/src/fb-cpp/request/*.cpp; do
    [ -f "$f" ] || continue
    o="$obj/$(basename "$(dirname "$f")")-$(basename "$f" .cpp).o"
    "$cxx" -std=c++20 -O2 -fPIC -I"$src/src" -I"$src/src/fb-cpp" -I"$fbinc" \
        -DFB_CPP_USE_BOOST_DLL=0 -DFB_CPP_USE_BOOST_MULTIPRECISION=0 -DFB_CPP_USE_BOOST_DECIMAL=0 \
        -c "$f" -o "$o" &
done
wait
rm -f "$src/libfb-cpp.a"
ar rcs "$src/libfb-cpp.a" "$obj"/*.o
echo "$src/libfb-cpp.a"
