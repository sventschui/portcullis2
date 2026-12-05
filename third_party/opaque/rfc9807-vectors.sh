#!/bin/sh
# Phase 0 check: does the pinned libopaque reproduce RFC 9807 Appendix C.1.1 (Real Test Vector 1)?
# 1. Build and run libopaque's own vector harness (it asserts every intermediate value, KE1/KE2/KE3,
#    export key and session key against the compiled-in vector and prints "all ok").
# 2. Assert that the compiled-in vector is value-for-value the RFC 9807 vector.
# Usage: rfc9807-vectors.sh [WORKDIR]
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=${1:-$(mktemp -d)}
CC=${CC:-cc}
sh "$HERE/fetch.sh" "$WORK/src"
SRC="$WORK/src"
mkdir -p "$SRC/include"
ln -sfn "$SRC/liboprf/src" "$SRC/include/oprf"
. "$HERE/sodium.sh"
FLAGS="-std=c99 -g -O1 -w -DCFRG_TEST_VEC $SODIUM_CFLAGS $HKDF_CFLAGS -I$SRC/include -I$SRC/libopaque/src -I$SRC/liboprf/src"
LIBS="$SODIUM_LIBS"
# Both libraries define `dump` in their trace helpers; rename libopaque's.
# shellcheck disable=SC2086
for unit in oprf toprf utils; do
    $CC $FLAGS -c "$SRC/liboprf/src/$unit.c" -o "$WORK/oprf-$unit.o"
done
# shellcheck disable=SC2086
$CC $FLAGS -Ddump=opaque_dump -o "$WORK/opaque-tv1" \
    "$SRC/libopaque/src/tests/opaque-testvectors.c" "$SRC/libopaque/src/common.c" "$SRC/libopaque/src/opaque.c" \
    "$WORK/oprf-oprf.o" "$WORK/oprf-toprf.o" "$WORK/oprf-utils.o" ${HKDF_SOURCES:+"$HKDF_SOURCES"} $LIBS
"$WORK/opaque-tv1" >"$WORK/opaque-tv1.log" 2>&1
tail -n 1 "$WORK/opaque-tv1.log"
python3 "$HERE/compare_vectors.py" "$SRC/libopaque/src/tests/cfrg_test_vectors.h" "$HERE/rfc9807-vector1.json"
