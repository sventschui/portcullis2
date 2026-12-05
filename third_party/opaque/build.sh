#!/bin/sh
# Build libopaque (with the needed parts of liboprf compiled in) as one shared library.
# Usage: build.sh PREFIX [SRC]
#   PREFIX  receives lib/libopaque.so.0 + libopaque.so (Linux) or lib/libopaque.dylib (macOS)
#   SRC     directory holding libopaque/ and liboprf/ checkouts (default: fetched into PREFIX/src)
# Needs a C compiler, libsodium (headers + library) and git. HKDF comes from libsodium >= 1.0.19,
# or from libopaque's bundled fallback for older libsodium (Debian trixie ships 1.0.18).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
PREFIX=${1:?usage: build.sh PREFIX [SRC]}
SRC=${2:-$PREFIX/src}
CC=${CC:-cc}
sh "$HERE/fetch.sh" "$SRC"
mkdir -p "$PREFIX/lib" "$SRC/include"
# libopaque includes <oprf/toprf.h>.
ln -sfn "$SRC/liboprf/src" "$SRC/include/oprf"

CFLAGS="-std=c99 -O2 -fPIC -Wall -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fasynchronous-unwind-tables"
. "$HERE/sodium.sh"
CFLAGS="$CFLAGS $SODIUM_CFLAGS $HKDF_CFLAGS"
LIBS="$SODIUM_LIBS"
EXTRA="$HKDF_SOURCES"

SOURCES="$SRC/libopaque/src/opaque.c $SRC/libopaque/src/common.c $SRC/liboprf/src/oprf.c $SRC/liboprf/src/toprf.c $SRC/liboprf/src/utils.c $EXTRA"
case $(uname -s) in
    Darwin)
        # shellcheck disable=SC2086
        $CC $CFLAGS -I"$SRC/include" -I"$SRC/libopaque/src" -shared \
            -Wl,-install_name,@rpath/libopaque.dylib -o "$PREFIX/lib/libopaque.dylib" $SOURCES $LIBS
        echo "$PREFIX/lib/libopaque.dylib"
        ;;
    *)
        # shellcheck disable=SC2086
        $CC $CFLAGS -I"$SRC/include" -I"$SRC/libopaque/src" -shared \
            -Wl,-soname,libopaque.so.0 -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack \
            -o "$PREFIX/lib/libopaque.so.0" $SOURCES $LIBS
        ln -sf libopaque.so.0 "$PREFIX/lib/libopaque.so"
        echo "$PREFIX/lib/libopaque.so.0"
        ;;
esac
