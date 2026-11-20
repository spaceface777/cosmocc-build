#!/bin/sh
# Rebuild the prebuilt Apple Silicon APE loader from ape-m1.c and compare it with the
# checked-in dist/ape-arm64.macho (macOS only). With --update, replace the checked-in file
# and its source hash.
#
#   dist/ape-arm64.sh [--update] [ape-m1.c]
#
# The default source is the pinned Cosmopolitan's, as the libc job unpacked and patched it.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
update=false
if [ "${1:-}" = --update ]; then
  update=true
  shift
fi
src=${1:-${O:-$ROOT/o}/src/cosmopolitan/ape/ape-m1.c}
[ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ] || {
  echo "$0: needs an Apple Silicon Mac" >&2
  exit 1
}

sum=$(shasum -a 256 "$src" | cut -d' ' -f1)
if ! $update && [ "$sum" != "$(cat "$ROOT/dist/ape-m1.c.sha256")" ]; then
  echo "$0: $src is not the source of dist/ape-arm64.macho; use --update" >&2
  exit 1
fi

# The same file name and directory every time: the output depends on them.
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
cp "$src" "$t/ape-m1.c"
(cd "$t" && /usr/bin/cc -w -O -mmacosx-version-min=11.0 -o ape-arm64.macho ape-m1.c)
codesign -v "$t/ape-arm64.macho"

if $update; then
  cp "$t/ape-arm64.macho" "$ROOT/dist/ape-arm64.macho"
  echo "$sum" >"$ROOT/dist/ape-m1.c.sha256"
  /usr/bin/cc --version | head -1
elif cmp "$t/ape-arm64.macho" "$ROOT/dist/ape-arm64.macho"; then
  echo "dist/ape-arm64.macho is reproducible"
else
  echo "$0: the rebuilt loader differs (another compiler version?)" >&2
  exit 1
fi
