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

# The fat compiler driver, bin/fatcosmocc and fatcosmoc++: upstream's cosmocc, under a name that
# says what it does, so that the generic names (below) come first. Upstream's names for it go:
# cosmocc and cosmoc++ (the libc's copy of its script), unknown-unknown-cosmo-cc and -c++.
for a in x86_64 aarch64; do
  "$T/bin/$a-unknown-cosmo-cc" -Os -mftrace -Wall -Werror -o "$t/fatcosmocc.$a" "$DIST/fatcosmocc.c"
done
"$T/bin/apelink" -0 -V linux+mac+windows -l "$T/bin/ape-x86_64.elf" -l "$T/bin/ape-aarch64.elf" \
  -l "$T/bin/ape.macho" -W "$T/bin/ape-arm64.exe" -o "$T/bin/fatcosmocc" "$t/fatcosmocc.x86_64" \
  "$t/fatcosmocc.aarch64"
rm -f "$T/bin/cosmocc" "$T/bin/cosmoc++" "$T/bin/unknown-unknown-cosmo-cc" \
  "$T/bin/unknown-unknown-cosmo-c++"
ln -s fatcosmocc "$T/bin/fatcosmoc++"

# The installer program.
"$T/bin/fatcosmocc" -Os -mftrace -Wall -o "$t/cosmocc-env.exe" "$DIST/cosmocc-env.c"
cp "$t/cosmocc-env.exe" "$T/bin/cosmocc-env.exe"

cp "$DIST/activate" "$DIST/activate.fish" "$DIST/activate.ps1" "$T/"
awk '{ sub(/\r$/, ""); printf "%s\r\n", $0 }' "$DIST/activate.bat" >"$T/activate.bat"
mkdir -p "$T/share/cosmocc"
cp "$DIST/install.sh" "$DIST/install.ps1" "$DIST/toolchain.cmake" "$T/share/cosmocc/"

# The generic names, as a native toolchain has them, for the CPU that each runs on (the drivers
# and the binutils multicall choose their target by the CPU when the name has none, and so does
# clang), so that one installation of a fat package serves either: GCC's driver and binutils,
# or without GCC, clang and the llvm tools; and tar, bsdtar.
if [ "$flavor" != clang ]; then
  for n in cc c++ gcc g++; do
    ln -sf x86_64-unknown-cosmo-cc "$T/bin/$n"
  done
  for n in ar ranlib nm objcopy objdump readelf strip addr2line c++filt size strings as ld; do
    ln -sf cosmo-binutils "$T/bin/$n"
  done
else
  for n in cc c++ ar ranlib nm objcopy objdump readelf strip addr2line c++filt size ld; do
    ln -sf llvm "$T/bin/$n"
  done
fi
ln -sf bsdtar "$T/bin/tar"

sh "$DIST/layout.sh" "$T"
