#!/bin/sh
# bundle.sh <tree>: add the installer and activation files to a package tree, then replace
# its links with the alias manifest (layout.sh). package.sh runs it before the archive.
set -eu
DIST=$(cd "$(dirname "$0")" && pwd)
T=$(cd "$1" && pwd)

# The programs below are built with the tree's own compilers while its aliases still exist, -Os
# with the normal libc and --ftrace's patchable function entries, as the tools (lib.sh).
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT

# The fat compiler driver, bin/cosmocc: clang builds it for each target, apelink joins them.
for a in x86_64 aarch64; do
  "$T/bin/$a-unknown-cosmo-cc" -Os -mftrace -Wall -Werror -o "$t/cosmocc.$a" "$DIST/fatcosmocc.c"
done
"$T/bin/apelink" -0 -V linux+mac+windows -l "$T/bin/ape-x86_64.elf" -l "$T/bin/ape-aarch64.elf" \
  -M "$T/bin/ape-m1.c" -o "$T/bin/cosmocc" "$t/cosmocc.x86_64" "$t/cosmocc.aarch64"

# The installer program.
"$T/bin/cosmocc" -Os -mftrace -Wall -o "$t/cosmocc-env.exe" "$DIST/cosmocc-env.c"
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
