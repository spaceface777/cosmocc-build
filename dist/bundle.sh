#!/bin/sh
# bundle.sh <tree> [flavor] [cpus]: add the compiler drivers, the installer and activation files
# to a package tree, then replace its links with the alias manifest (layout.sh). package.sh runs
# it before the archive, for its flavor: full (the default) or gcc, which have GCC, or clang;
# and its CPUs: "x86_64 aarch64" (the default) for the fat package, one for a native one.
set -eu
DIST=$(cd "$(dirname "$0")" && pwd)
T=$(cd "$1" && pwd)
flavor=${2:-full}
cpus=${3:-x86_64 aarch64}

# The programs below are built with the tree's own compilers while its aliases still exist, -Os
# with the normal libc, as the tools (lib.sh): the flavor's default compiler,
# <arch>-unknown-cosmo-cc, for each of the package's CPUs, and apelink joins them. Like every
# other program in the package, they run as those CPUs: a native package's on another CPU only
# under emulation, where its compilers' generic names (cc) target the CPU they run as, the
# package's, whose libraries it has.
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT

# program <output> <source>: <source> built for the package's CPUs, as one APE
program() {
  local a out
  set -- "$1" "$2" -V linux+mac+windows -l "$T/bin/ape.macho"
  for a in $cpus; do
    "$T/bin/$a-unknown-cosmo-cc" -Os -Wall -Werror -o "$t/program.$a" "$2"
    set -- "$@" -l "$T/bin/ape-$a.elf"
    [ "$a" = x86_64 ] || set -- "$@" -W "$T/bin/ape-arm64.exe"
  done
  for a in $cpus; do
    set -- "$@" "$t/program.$a"
  done
  out=$1
  shift 2
  "$T/bin/apelink" -0 -o "$out" "$@"  # options first: they end at the first input
}

# GCC's per-architecture drivers, <arch>-unknown-cosmo-cc and -c++ (dist/cosmocross.c), built by
# GCC through the libc's cosmocross script, which those names run until they are replaced.
if [ "$flavor" != clang ]; then
  program "$t/cosmocross" "$DIST/cosmocross.c"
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
program "$T/bin/fatcosmocc" "$DIST/fatcosmocc.c"
rm -f "$T/bin/cosmocc" "$T/bin/cosmoc++" "$T/bin/unknown-unknown-cosmo-cc" \
  "$T/bin/unknown-unknown-cosmo-c++"
ln -s fatcosmocc "$T/bin/fatcosmoc++"
# its archiver, cosmoar and cosmoranlib: ours, in place of the libc's copies of upstream's scripts
rm -f "$T/bin/cosmoar" "$T/bin/cosmoranlib"
cp "$DIST/cosmoar" "$T/bin/cosmoar"
chmod 755 "$T/bin/cosmoar"
ln -s cosmoar "$T/bin/cosmoranlib"

# The installer program.
program "$T/bin/cosmocc-env.exe" "$DIST/cosmocc-env.c"

cp "$DIST/activate" "$DIST/activate.fish" "$DIST/activate.ps1" "$T/"
awk '{ sub(/\r$/, ""); printf "%s\r\n", $0 }' "$DIST/activate.bat" >"$T/activate.bat"
mkdir -p "$T/share/cosmocc"
cp "$DIST/install.sh" "$DIST/install.ps1" "$DIST/toolchain.cmake" "$DIST/recompress.c" \
  "$DIST/binfmt.sh" "$T/share/cosmocc/"

# The generic names, as a native toolchain has them, for the CPU that each runs on (the drivers
# and the binutils multicall choose their target by the CPU when the name has none, and so does
# clang), so that one installation of a fat package serves either: GCC's driver (also as gcc-ar,
# gcc-nm, gcc-ranlib and the gcov tools, which it runs for the CPU) and binutils, or without
# GCC, clang and the llvm tools; and tar, bsdtar.
if [ "$flavor" != clang ]; then
  for n in cc c++ gcc g++ gcc-ar gcc-nm gcc-ranlib gcov gcov-dump gcov-tool; do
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
