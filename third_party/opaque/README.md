# OPAQUE (RFC 9807) sources

The Pi (Python `opaque` binding) and the iOS app (vendored C, Swift wrapper) run the **same C code**:
[libopaque](https://github.com/stef/libopaque) on [liboprf](https://github.com/stef/liboprf) and libsodium. No Rust
library is used and no OPAQUE crypto is hand-written. Both libraries are LGPL-3.0-or-later (the app links them
statically: review that before distributing through the App Store) and have no published audit.

| Pin (`PINS`) | Value |
| --- | --- |
| libopaque | `6e9ac92f9a2289679e04b0b0c5fdc307bb3de54e` (v1.0.1 + 4) |
| liboprf | `ba45204806daeb5b1b249d7b35ca0035cba3d641` (v0.9.4) |
| Clibsodium | swift-sodium `cfd195c76882aa9b997560ca7cb95d72fbf5db00` (libsodium 1.0.22) |
| Python | `opaque==1.0.0`, `pysodium==0.7.18` (in `server/uv.lock`) |

Scripts: `fetch.sh` (clone or archive at the pins), `build.sh PREFIX` (one shared library for the host, used by
`make opaque` and the `.deb`), `vendor-ios.sh` (copy sources and the xcframework into the app module),
`rfc9807-vectors.sh` (RFC 9807 test vector check), `sodium.sh` (libsodium discovery; libopaque's HKDF fallback is used
below libsodium 1.0.19, as on Debian trixie).

## Phase 0 results

- Builds: macOS arm64 and Linux aarch64 (Raspberry Pi 5, Debian trixie, libsodium 1.0.18 with libopaque's HKDF fallback),
  the iOS Simulator and iOS device (through the CocoaPods spec).
- Python <-> C/Swift interop: `server/tests/interop/test_swift_interop.py` registers in Python (one-step), logs in from
  the Swift client code (same C sources) and verifies KE3 and the session key on the server. A mismatched CA fingerprint
  or device ID fails on the Swift side before KE3; wrong password and unknown user also fail. Python <-> Python,
  including the same mismatch checks, runs in `server/tests` on macOS and on the Pi.
- RFC 9807: the library reproduces Appendix C.1.1 (Real Test Vector 1, ristretto255-SHA512, Identity KSF): all 29 values
  the harness checks, including KE1, KE2, KE3, export key and session key, are identical to the RFC. Vectors 2 to 6
  (custom identities, other suites) were not run; production uses Argon2id (libsodium `crypto_pwhash` INTERACTIVE) as
  the key stretching function, which the vectors (Identity KSF) do not cover.
