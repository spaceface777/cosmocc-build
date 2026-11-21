#!/bin/sh
# libc job: this architecture's Cosmopolitan libc, in all of its library modes, with its headers,
# time zone data, APE loaders and cosmo's own tools, into $LIBC (cosmocc layout, no compilers).
# cosmocc 4.0.2's GCC 14 builds it: the compiler that cosmopolitan master expects (it pins
# .cosmocc/3.9.2, also GCC 14). The tool jobs then build with the pinned seed release's clang
# against this libc (lib.sh, seed_toolchain).
ROOT=$(cd "$(dirname "$0")" && pwd)
. "$ROOT/lib.sh"

USES="cosmocc cosmopolitan tzcode tzdata"

# every library mode that the packages ship ("" = default); not dbg (NOTES.md, "Uncompressed
# debug information")
MODES=" tiny sysv optlinux tinylinux"

# cosmopolitan's host tools, installed into bin/ as in its tool/cosmocc/package.sh
COSMO_TOOLS="apelink assimilate fixupobj mkdeps mktemper march-native objbincopy pecheck resymbol
  zipcopy zipobj cocmd ar chmod compile cp echo gzip mkdir package rm sha256sum touch"

# install_cosmo <toolchain> <dest> <mode>: everything cosmocc has besides compilers and libraries:
# headers, wrapper scripts, APE loaders, cosmo's own tools, and stub libraries. The tools are
# built in cosmo's <mode>, the default one, as they ship: with --strace and --ftrace (NOTES.md,
# "Tools with --strace and --ftrace"). The default mode builds with -g; package.sh's apelink takes
# only the loadable segments, the zip and the symbol tables into the package, so the debug
# information stays out of it. (objcopy --strip-debug moved the zip's end record too far from the
# end of the file for apelink to find it.)
install_cosmo() {
  t=$1 dest=$2 m=$3
  d=$ARCH
  cosmo "$t" m=$d o/cosmocc.h.txt o/$d/ape/ape.elf $([ $ARCH != x86_64 ] || echo o/$d/ape/ape.macho)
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
  [ $ARCH != x86_64 ] || cp -f o/$d/ape/ape.macho "$dest/bin/ape-x86_64.macho"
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
  # 4.0.2's compilers without 4.0.2's libc, so that nothing can link it by accident
  TC=$B/gcc
  src cosmocc
  rm -rf "$TC"
  mkdir -p "$B"  # the first job on a fresh $O (the old seed job created it before)
  cp -a "$BOOT" "$TC"
  rm -rf "$TC"/*-linux-cosmo/lib

  # Our fixupobj first (patches/cosmopolitan/0027: x86-64 IFUNC relocations for lld), which then
  # post-processes every library mode. It's built with the source tree's bootstrap fixupobj,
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
