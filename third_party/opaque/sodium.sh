# Sourced by build.sh and rfc9807-vectors.sh: finds libsodium and decides whether libopaque needs its
# bundled HKDF fallback (libsodium < 1.0.19, e.g. Debian's 1.0.18). Sets:
#   SODIUM_CFLAGS  SODIUM_LIBS  HKDF_CFLAGS  HKDF_SOURCES (given SRC=<dir with libopaque/ and liboprf/>)
# Override with LIBSODIUM_PREFIX=<dir with include/ and lib/> (for a libsodium that is not installed system-wide).
if [ -n "${LIBSODIUM_PREFIX:-}" ]; then
    SODIUM_CFLAGS="-I$LIBSODIUM_PREFIX/include"
    SODIUM_LIBS="-L$LIBSODIUM_PREFIX/lib -lsodium"
    SODIUM_VERSION=$(sed -n 's/^#define SODIUM_VERSION_STRING "\(.*\)"/\1/p' "$LIBSODIUM_PREFIX/include/sodium/version.h")
elif command -v pkgconf >/dev/null 2>&1 && pkgconf --exists libsodium; then
    SODIUM_CFLAGS=$(pkgconf --cflags libsodium)
    SODIUM_LIBS=$(pkgconf --libs libsodium)
    SODIUM_VERSION=$(pkgconf --modversion libsodium)
elif command -v pkg-config >/dev/null 2>&1 && pkg-config --exists libsodium; then
    SODIUM_CFLAGS=$(pkg-config --cflags libsodium)
    SODIUM_LIBS=$(pkg-config --libs libsodium)
    SODIUM_VERSION=$(pkg-config --modversion libsodium)
elif [ -f /opt/homebrew/include/sodium/version.h ]; then
    SODIUM_CFLAGS="-I/opt/homebrew/include"
    SODIUM_LIBS="-L/opt/homebrew/lib -lsodium"
    SODIUM_VERSION=$(sed -n 's/^#define SODIUM_VERSION_STRING "\(.*\)"/\1/p' /opt/homebrew/include/sodium/version.h)
else
    echo "libsodium not found (apt install libsodium-dev | brew install libsodium pkgconf | set LIBSODIUM_PREFIX)" >&2
    exit 1
fi
# HKDF arrived in libsodium 1.0.19.
if [ "$(printf '%s\n1.0.19\n' "$SODIUM_VERSION" | sort -V | head -n 1)" = "1.0.19" ]; then
    HKDF_CFLAGS="-DHAVE_SODIUM_HKDF=1"
    HKDF_SOURCES=""
else
    HKDF_CFLAGS="-I$SRC/libopaque/src/aux_"
    HKDF_SOURCES="$SRC/libopaque/src/aux_/kdf_hkdf_sha512.c"
fi
