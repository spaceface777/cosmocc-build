#!/bin/sh
# libc job: this architecture's Cosmopolitan libc, in all of its library modes, with its headers,
# time zone data, APE loaders and cosmo's own tools, into $LIBC (cosmocc layout, no compilers).
# cosmocc 4.0.2's GCC 14 builds it: the compiler that cosmopolitan master expects (it pins
# .cosmocc/3.9.2, also GCC 14). The tool jobs then build with the pinned seed release's clang
# against this libc (lib.sh, seed_toolchain).
ROOT=$(cd "$(dirname "$0")" && pwd)
. "$ROOT/lib.sh"

USES="cosmocc cosmopolitan tzcode tzdata"
LICENSES="cosmopolitan tzdata"  # what the output holds: not the compiler, nor tzcode's zic

# The shipped library modes. The empty mode is the default.
MODES=" tiny sysv optlinux tinylinux"

# cosmopolitan's host tools, installed into bin/ as in its tool/cosmocc/package.sh
COSMO_TOOLS="apelink assimilate fixupobj mkdeps mktemper march-native objbincopy pecheck resymbol
  zipcopy zipobj cocmd tlscc ar chmod compile cp echo gzip mkdir package rm sha256sum touch"

# Install headers, wrappers, loaders, and tools. Use the default mode for
# shipped tools so they support tracing. apelink leaves DWARF in the build tree.
install_cosmo() {
  local t dest m d x y
  t=$1 dest=$2 m=$3
  d=$ARCH
  cosmo "$t" m=$d o/cosmocc.h.txt o/$d/ape/ape.elf
  # macOS's loaders, for either architecture's libc: the arm64 clang driver links bin/ape.macho
  # into its APEs (patches/llvm/0006), as the tool jobs' toolchain does on AArch64 too
  (ARCH=x86_64; cosmo "$t" m=x86_64 o/x86_64/ape/ape.macho o/x86_64/ape/ape.universal)
  # Windows on ARM64's loader, for either architecture's libc: apelink -W makes it the PE image of
  # an AArch64 APE, and stores it in a fat one for the x86-64 program to start it with
  (ARCH=aarch64; cosmo "$t" m=aarch64 o/aarch64/ape/ape-arm64.exe)
  cosmo "$t" m=$m o/$m/third_party/ctags/ctags.dbg \
    $(for x in $COSMO_TOOLS; do echo o/$m/tool/build/$x.dbg; done)
  cd "$SRC/cosmopolitan"

  # headers
  rm -rf "$dest/include"
  mkdir -p "$dest/include/libc/integral"
  cp -R libc/isystem/* "$dest/include/"
  cp libc/integral/* "$dest/include/libc/integral/"
  for x in $(cat o/cosmocc.h.txt); do
    mkdir -p "$dest/include/${x%/*}"
    cp -f $x "$dest/include/${x%/*}/"
  done

  # wrapper scripts, loaders and tools
  mkdir -p "$dest/bin"
  cp tool/cosmocc/README.md tool/cosmocc/LICENSE.* "$dest/"
  cp -af tool/cosmocc/bin/* ape/ape-m1.c "$dest/bin/"
  cp -f o/$d/ape/ape.elf "$dest/bin/ape-$ARCH.elf"
  # macOS: the x86_64 loader, the prebuilt Apple Silicon one, and both in the universal loader
  # that ape.S embeds (ape/ape-universal.S), which the packages install as bin/ape.macho
  if [ "$(sha256sum ape/ape-m1.c | cut -d' ' -f1)" != \
      "$(cat build/bootstrap/ape-arm64.macho.sha256)" ]; then
    echo "libc: ape/ape-m1.c changed: rebuild build/bootstrap/ape-arm64.macho on a Mac" \
      "(build/bootstrap/ape-arm64.sh --update in the fork)" >&2
    exit 1
  fi
  cp -f o/x86_64/ape/ape.macho "$dest/bin/ape-x86_64.macho"
  cp -f build/bootstrap/ape-arm64.macho "$dest/bin/ape-arm64.macho"
  cp -f o/x86_64/ape/ape.universal "$dest/bin/ape.macho"
  cp -f o/aarch64/ape/ape-arm64.exe "$dest/bin/ape-arm64.exe"
  for x in $COSMO_TOOLS; do
    case $x in
      ar|chmod|compile|cp|echo|gzip|mkdir|package|rm|sha256sum|touch) y=$x.ape ;;
      *) y=$x ;;
    esac
    cp -f o/$m/tool/build/$x.dbg "$dest/bin/$y"
  done
  cp -f o/$m/third_party/ctags/ctags.dbg "$dest/bin/ctags"
  # upstream's cosmoar, cosmoranlib and cosmoaddr2line run binutils' <arch>-linux-cosmo-*; the
  # packages have llvm's tools under the <arch>-unknown-cosmo-* names
  sed -i -E 's/-linux-cosmo-(ar|ranlib|addr2line)\b/-unknown-cosmo-\1/g' \
    "$dest/bin/cosmoar" "$dest/bin/cosmoranlib" "$dest/bin/cosmoaddr2line"

  # empty stand-ins for libraries that build systems commonly ask for
  for x in c dl gcc_s m crypt pthread resolv rt unwind gomp stdc++; do
    printf '!<arch>\n' >"$dest/$ARCH-linux-cosmo/lib/lib$x.a"
  done
}

build() {
  local mode
  # 4.0.2's compilers without 4.0.2's libc, so that nothing can link it by accident
  TC=$B/gcc
  src cosmocc
  rm -rf "$TC"
  mkdir -p "$B"
  cp -a "$BOOT" "$TC"
  rm -rf "$TC"/*-linux-cosmo/lib

  # Our fixupobj first, which then post-processes every library mode: the source tree's
  # bootstrap fixupobj still writes x86-64 ifunc code and hides the IRELATIVE relocations that
  # the libc now applies (cosmopolitan change 0115). Ours is built with the bootstrap fixupobj,
  # not 4.0.2's, which rewrites x86-64 %fs TLS accesses to %gs: the new Linux libc sets up %fs.
  # A fresh source tree afterwards, so that no object that the bootstrap fixupobj processed ends
  # up in a library.
  libc_src
  cosmo "$TC" m=$ARCH-optlinux FIXUPOBJ=build/bootstrap/fixupobj o/$ARCH-optlinux/tool/build/fixupobj.dbg
  cp -f "$SRC/cosmopolitan/o/$ARCH-optlinux/tool/build/fixupobj.dbg" "$TC/bin/fixupobj"

  libc_src
  for mode in "" $MODES; do
    libc_mode "$TC" "$P" "$mode"
  done
  install_cosmo "$TC" "$P" $ARCH
}

job "$LIBC"
