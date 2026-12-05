#!/bin/sh
# Lints the native app and PortcullisKit with the SwiftLint version pinned in PortcullisKit/Package.swift.
# Extra arguments go to SwiftLint, e.g. `ios/scripts/lint.sh --fix`.
set -eu

cd "$(dirname "$0")/.."

swiftlint=PortcullisKit/.build/artifacts/swiftlintplugins/SwiftLintBinary/SwiftLintBinary.artifactbundle/macos/swiftlint
if [ ! -x "$swiftlint" ]; then
  swift package --package-path PortcullisKit resolve
fi

exec "$swiftlint" lint --strict "$@"
