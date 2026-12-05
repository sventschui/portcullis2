# Vendored OPAQUE sources

Unmodified copies of the files below, at the commits pinned in `third_party/opaque/PINS`
(refresh with `sh third_party/opaque/vendor-ios.sh`). Both libraries are LGPL-3.0-or-later;
see LICENSE.libopaque and LICENSE.liboprf.

| Here | From |
| --- | --- |
| `opaque.c`, `opaque.h`, `common.c`, `common.h` | https://github.com/stef/libopaque `src/` @ 6e9ac92f9a2289679e04b0b0c5fdc307bb3de54e |
| `oprf/{oprf,toprf,utils}.{c,h}` | https://github.com/stef/liboprf `src/` @ ba45204806daeb5b1b249d7b35ca0035cba3d641 |

Only the files libopaque needs are included (no threshold DKG code). libsodium comes from
`../Clibsodium.xcframework` (https://github.com/jedisct1/swift-sodium @ cfd195c76882aa9b997560ca7cb95d72fbf5db00); its HKDF is used
(`HAVE_SODIUM_HKDF=1`).
