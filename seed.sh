#!/bin/sh
# Seed job: bootstrap a GCC 16 cosmocc toolchain for this architecture into $SEED, which then
# builds the other library modes (libc.sh) and every tool (tools/*.sh). cosmocc 4.0.2 builds
# cosmopolitan master's libc ("tc0"), tc0 builds binutils + GCC 16 (stage1), and stage1
# rebuilds the libc.
ROOT=$(cd "$(dirname "$0")" && pwd)
. "$ROOT/lib.sh"

USES="cosmocc cosmopolitan tzcode tzdata gcc gmp mpfr mpc binutils"

# cosmopolitan's host tools, installed into bin/ as in its tool/cosmocc/package.sh, and our
# compiled per-architecture driver (patches/cosmopolitan/cosmocross.c), which replaces the
# cosmocross script behind <arch>-unknown-cosmo-cc and -c++
COSMO_TOOLS="apelink assimilate cosmocross fixupobj mkdeps mktemper march-native objbincopy
  pecheck resymbol tlscc zipcopy zipobj cocmd ar chmod compile cp echo gzip mkdir package rm
  sha256sum touch"

# gcc16_intrinsics: cosmopolitan vendors GCC's intrinsics headers, which are tied to the compiler
# version: regenerate them from GCC 16's (as third_party/*/upgrade.sh does), except cosmo's own
# mm_malloc. They're installed with the other headers, which is where libc.sh gets them.
gcc16_intrinsics() {
  g=$SRC/gcc/gcc/config
  for f in $g/aarch64/arm_*.h $g/i386/*intrin.h $g/i386/cpuid.h $g/i386/mm3dnow.h; do
    case $f in
      */aarch64/*) d=aarch64 a=__aarch64__ ;;
      *) d=intel a=__x86_64__ ;;
    esac
    {
      echo "#if defined($a) && !(__ASSEMBLER__ + __LINKER__ + 0)"
      echo "#pragma GCC system_header"
      sed -e 's/#  *include/#include/' -e '/#include .std/d' \
        -e '/#include/s!\.h[>"]$!.internal.h"!' -e "s!#include [<\"]!#include \"third_party/$d/!" "$f"
      echo "#endif"
    } >"$SRC/cosmopolitan/third_party/$d/$(basename "$f" .h).internal.h"
  done
}

# install_cosmo <toolchain> <mode>: everything cosmocc has besides compilers and libraries:
# headers, wrapper scripts, APE loaders, cosmo's own tools, and stub libraries. The tools are
# built in cosmo's <mode>: optlinux for stage 0, which no package ships and only Linux runs, for
# speed; the default mode for the seed, whose tools ship, so that they have --strace and --ftrace
# (NOTES.md, "Tools with --strace and --ftrace"). The default mode builds with -g; package.sh's
# apelink takes only the loadable segments, the zip and the symbol tables into the package, so the
# debug information stays out of it. (objcopy --strip-debug moved the zip's end record too far
# from the end of the file for apelink to find it.)
install_cosmo() {
  t=$1
  d=$ARCH
  m=$2
  cp -f "$ROOT/patches/cosmopolitan/cosmocross.c" "$SRC/cosmopolitan/tool/build/"
  cosmo "$t" m=$d o/cosmocc.h.txt o/$d/ape/ape.elf $([ $ARCH != x86_64 ] || echo o/$d/ape/ape.macho)
  cosmo "$t" m=$m o/$m/third_party/ctags/ctags.dbg \
    $(for x in $COSMO_TOOLS; do echo o/$m/tool/build/$x.dbg; done)
  cd "$SRC/cosmopolitan"

  # headers
  rm -rf "$t/include"
  mkdir -p "$t/include/libc/integral"
  cp -R libc/isystem/* "$t/include/"
  cp libc/integral/* "$t/include/libc/integral/"
  for x in $(cat o/cosmocc.h.txt); do
    mkdir -p "$t/include/${x%/*}"
    cp -f $x "$t/include/${x%/*}/"
  done

  # wrapper scripts, loaders and tools (the compiled cosmocross replaces the script)
  mkdir -p "$t/bin"
  cp tool/cosmocc/README.md tool/cosmocc/LICENSE.* "$t/"
  cp -af tool/cosmocc/bin/* ape/ape-m1.c "$t/bin/"
  cp -f o/$d/ape/ape.elf "$t/bin/ape-$ARCH.elf"
  [ $ARCH != x86_64 ] || cp -f o/$d/ape/ape.macho "$t/bin/ape-x86_64.macho"
  for x in $COSMO_TOOLS; do
    case $x in
      ar|chmod|compile|cp|echo|gzip|mkdir|package|rm|sha256sum|touch) y=$x.ape ;;
      *) y=$x ;;
    esac
    cp -f o/$m/tool/build/$x.dbg "$t/bin/$y"
  done
  cp -f o/$m/third_party/ctags/ctags.dbg "$t/bin/ctags"
  for a in aarch64 x86_64; do
    for x in addr2line ar as c++filt nm objcopy objdump readelf strip; do
      ln -sf $a-linux-cosmo-$x "$t/bin/$a-unknown-cosmo-$x"
    done
  done

  # empty stand-ins for libraries that build systems commonly ask for
  for x in c dl gcc_s m crypt pthread resolv rt unwind gomp stdc++; do
    printf '!<arch>\n' >"$t/$ARCH-linux-cosmo/lib/lib$x.a"
  done
  mkdir -p "$t/lib/gcc"
  touch "$t/lib/gcc/libgomp.spec"
}

build() {
  src cosmocc gcc gmp mpfr mpc binutils
  for p in gmp mpfr mpc; do
    ln -sfn ../$p "$SRC/gcc/$p"
  done

  # cosmocc 4.0.2's libc has bugs that break GCC 16 (e.g. its fscanf misreads lto1's linker
  # resolution file), so stage1 links against cosmopolitan master's libc, built first by the GCC
  # 14 that master expects ("tc0" = cosmocc 4.0.2 compilers + new libc). Its optlinux mode: the
  # stage1 compilers compile every tool, and only CI's Linux hosts run them; no package ships
  # them (package.sh checks, with .stage1)
  TC0=$O/$ARCH/tc0
  rm -rf "$TC0"
  cp -a "$BOOT" "$TC0"
  rm -rf "$TC0"/*-linux-cosmo/lib  # so nothing can link 4.0.2's libc by accident
  libc_src
  # 4.0.2's fixupobj rewrites x86-64 %fs TLS accesses to %gs. The new Linux
  # libc sets up %fs, which the source tree's bootstrap fixupobj preserves.
  libc_mode "$TC0" "$TC0" optlinux build/bootstrap/fixupobj
  install_cosmo "$TC0" $ARCH-optlinux

  # the mode is part of the compiler command, so that it also applies to the programs that GCC,
  # GMP & co. build and run during the build (they use CC_FOR_BUILD without CFLAGS)
  toolchain "$TC0"
  export CC="$CC $STAGE1" CXX="$CXX $STAGE1" CFLAGS="-O3" CXXFLAGS="-O3"
  log "stage1 binutils ($ARCH)"
  build_binutils "$SEED" $ARCH-linux-cosmo
  log "stage1 gcc ($ARCH)"
  build_gcc "$SEED" $ARCH-linux-cosmo
  # stage1's programs, which only Linux runs and no package ships: package.sh removes them
  (cd "$SEED" && find . -type f -perm -u+x | sort) >"$SEED/.stage1"
  # stage 0's fixupobj, built from our patched source, for the libc below (libc_mode);
  # install_cosmo then replaces it with the seed's
  cp -f "$TC0/bin/fixupobj" "$SEED/bin/fixupobj"

  libc_src
  gcc16_intrinsics
  libc_mode "$SEED" "$SEED" ""
  libc_mode "$SEED" "$SEED" tiny
  install_cosmo "$SEED" $ARCH

  # the profiling runtime, so that tool jobs can build with PGO
  log "stage1 libgcov ($ARCH)"
  build_libgcov "$SEED" $ARCH-linux-cosmo "$SEED/bin/$ARCH-unknown-cosmo-cc"
}

job "$SEED"
