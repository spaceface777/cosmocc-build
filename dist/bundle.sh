#!/bin/sh
# bundle.sh <tree> [flavor]: add the compiler drivers, the installer and activation files to a
# package tree, then replace its links with the alias manifest (layout.sh). package.sh runs it
# before the archive, for its flavor: full (the default) or gcc, which have GCC, or clang.
set -eu
DIST=$(cd "$(dirname "$0")" && pwd)
T=$(cd "$1" && pwd)
flavor=${2:-full}

# The programs below are built with the tree's own compilers while its aliases still exist, -Os
# with the normal libc and --ftrace's patchable function entries, as the tools (lib.sh): the
# flavor's default compiler, <arch>-unknown-cosmo-cc, for each target, and apelink joins them.
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT

# GCC's per-architecture drivers, <arch>-unknown-cosmo-cc and -c++ (dist/cosmocross.c), built by
# GCC through the libc's cosmocross script, which those names run until they are replaced.
if [ "$flavor" != clang ]; then
  # (the script knows no -mftrace: its patchable function entries, as lib.sh's TOOLFLAGS)
  for a in x86_64 aarch64; do
    case $a in
      x86_64) e=18,16 ;;
      *) e=7,6 ;;
    esac
    "$T/bin/$a-unknown-cosmo-cc" -Os -fpatchable-function-entry=$e -Wall -Werror \
      -o "$t/cosmocross.$a" "$DIST/cosmocross.c"
  done
  "$T/bin/apelink" -0 -V linux+mac+windows -l "$T/bin/ape-x86_64.elf" \
    -l "$T/bin/ape-aarch64.elf" -l "$T/bin/ape.macho" -W "$T/bin/ape-arm64.exe" -o "$t/cosmocross" \
    "$t/cosmocross.x86_64" "$t/cosmocross.aarch64"
  for a in x86_64 aarch64; do
    for n in cc c++; do
      rm -f "$T/bin/$a-unknown-cosmo-$n"
      cp "$t/cosmocross" "$T/bin/$a-unknown-cosmo-$n"
    done
  done
fi

# The fat compiler driver, bin/cosmocc.
for a in x86_64 aarch64; do
  "$T/bin/$a-unknown-cosmo-cc" -Os -mftrace -Wall -Werror -o "$t/cosmocc.$a" "$DIST/fatcosmocc.c"
done
"$T/bin/apelink" -0 -V linux+mac+windows -l "$T/bin/ape-x86_64.elf" -l "$T/bin/ape-aarch64.elf" \
  -l "$T/bin/ape.macho" -W "$T/bin/ape-arm64.exe" -o "$T/bin/cosmocc" "$t/cosmocc.x86_64" \
  "$t/cosmocc.aarch64"

# The installer program.
"$T/bin/cosmocc" -Os -mftrace -Wall -o "$t/cosmocc-env.exe" "$DIST/cosmocc-env.c"
cp "$t/cosmocc-env.exe" "$T/bin/cosmocc-env.exe"

cp "$DIST/activate" "$DIST/activate.fish" "$DIST/activate.ps1" "$T/"
awk '{ sub(/\r$/, ""); printf "%s\r\n", $0 }' "$DIST/activate.bat" >"$T/activate.bat"
mkdir -p "$T/share/cosmocc"
cp "$DIST/install.sh" "$DIST/install.ps1" "$DIST/toolchain.cmake" "$T/share/cosmocc/"

sh "$DIST/layout.sh" "$T"
