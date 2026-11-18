#!/bin/sh
# bundle.sh <tree>: add the installer and activation files to a package tree, then replace
# its links with the alias manifest (layout.sh). package.sh runs it before the archive.
set -eu
DIST=$(cd "$(dirname "$0")" && pwd)
T=$(cd "$1" && pwd)

# The installer program, built with the tree's own compiler while its aliases still exist.
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
# With the normal libc and patchable function entries, as the tools (lib.sh, TOOLFLAGS).
"$T/bin/cosmocc" -Os -Wall -Xx86_64-fpatchable-function-entry=18,16 \
  -Xaarch64-fpatchable-function-entry=7,6 -o "$t/cosmocc-env.exe" "$DIST/cosmocc-env.c"
cp "$t/cosmocc-env.exe" "$T/bin/cosmocc-env.exe"

# The Apple Silicon loader is prebuilt (CI has no Mac): it must come from the shipped source.
if [ -f "$T/bin/ape-m1.c" ]; then
  if command -v sha256sum >/dev/null 2>&1; then
    sum=$(sha256sum "$T/bin/ape-m1.c" | cut -d' ' -f1)
  else
    sum=$(shasum -a 256 "$T/bin/ape-m1.c" | cut -d' ' -f1)
  fi
  if [ "$sum" != "$(cat "$DIST/ape-m1.c.sha256")" ]; then
    echo "bundle: bin/ape-m1.c changed: rebuild dist/ape-arm64.macho on a Mac" \
      "(dist/ape-arm64.sh --update)" >&2
    exit 1
  fi
  cp "$DIST/ape-arm64.macho" "$T/bin/ape-arm64.macho"
  chmod 755 "$T/bin/ape-arm64.macho"
fi

cp "$DIST/activate" "$DIST/activate.fish" "$DIST/activate.ps1" "$T/"
awk '{ sub(/\r$/, ""); printf "%s\r\n", $0 }' "$DIST/activate.bat" >"$T/activate.bat"
mkdir -p "$T/share/cosmocc"
cp "$DIST/install.sh" "$DIST/install.ps1" "$T/share/cosmocc/"

sh "$DIST/layout.sh" "$T"
