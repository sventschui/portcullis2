#!/bin/sh
# Fetch libopaque and liboprf at the commits pinned in PINS.
# Usage: fetch.sh DEST   (creates DEST/libopaque and DEST/liboprf; reuses an existing checkout)
# Uses git when available. Without git (e.g. a bare Raspberry Pi) it downloads the GitHub archive of
# the same commit with curl; the commit id in the URL is the pin.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/PINS"
DEST=${1:?usage: fetch.sh DEST}
mkdir -p "$DEST"

fetch() {
    name=$1 repo=$2 commit=$3
    dir="$DEST/$name"
    if [ -f "$dir/.pinned-commit" ] && [ "$(cat "$dir/.pinned-commit")" = "$commit" ]; then
        return 0
    fi
    rm -rf "$dir"
    if command -v git >/dev/null 2>&1; then
        git init -q "$dir"
        git -C "$dir" remote add origin "$repo"
        git -C "$dir" fetch -q --depth 1 origin "$commit"
        git -C "$dir" checkout -q --detach FETCH_HEAD
        actual=$(git -C "$dir" rev-parse HEAD)
        [ "$actual" = "$commit" ] || { echo "fetch.sh: $name is at $actual, expected $commit" >&2; exit 1; }
    else
        mkdir -p "$dir"
        curl -fsSL "$repo/archive/$commit.tar.gz" | tar -xz -C "$dir" --strip-components 1
    fi
    printf '%s\n' "$commit" >"$dir/.pinned-commit"
}

fetch libopaque "$LIBOPAQUE_REPO" "$LIBOPAQUE_COMMIT"
fetch liboprf "$LIBOPRF_REPO" "$LIBOPRF_COMMIT"
