#!/bin/sh
# Seed job: bootstrap a GCC 16 cosmocc toolchain for this architecture into $SEED, which then
# builds every tool (tools/*.sh). cosmocc 4.0.2 builds cosmopolitan master's libc ("tc0"), tc0
# builds binutils + GCC 16 (stage1), and stage1 rebuilds the libc in all modes.
ROOT=$(cd "$(dirname "$0")" && pwd)
. "$ROOT/lib.sh"

USES="cosmocc cosmopolitan gcc gmp mpfr mpc binutils"

# cosmopolitan's host tools, installed into bin/ as in its tool/cosmocc/package.sh
COSMO_TOOLS="apelink assimilate fixupobj mkdeps mktemper march-native objbincopy pecheck
  resymbol tlscc zipcopy zipobj cocmd ar chmod compile cp echo gzip mkdir package rm sha256sum
  touch"

# libc <toolchain> <mode>...: build cosmopolitan with <toolchain>'s compiler, install into it
libc() {
  T=$1
  shift
  rm -rf "$SRC/cosmopolitan"
  src cosmopolitan
  cd "$SRC/cosmopolitan"

  # cosmopolitan vendors GCC's intrinsics headers, which must match the compiler version:
  # regenerate them from GCC 16 like third_party/*/upgrade.sh does (except cosmo's mm_malloc)
  if [ "$T" != "$TC0" ]; then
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
      } >third_party/$d/$(basename "$f" .h).internal.h
    done
  fi

  # cosmo's make imports these from the environment, overriding its own per-file flags
  unset CFLAGS CXXFLAGS CPPFLAGS LDFLAGS

  # the libraries, once per mode
  L=$T/$ARCH-linux-cosmo/lib
  f="libc/crt/crt.o libc/crt/crtfastmath.o third_party/libcxx/libcxx.a"
  if [ $ARCH = x86_64 ]; then
    f="$f ape/ape.lds ape/ape.o ape/ape-no-modify-self.o ape/ape-copy-self.o"
  else
    f="$f ape/aarch64.lds"
  fi
  for v; do
    m=$ARCH${v:+-$v}
    "$BOOT/bin/make" COSMOCC="$BOOT" TOOLCHAIN="$T/bin/$ARCH-linux-cosmo-" CONFIG_TARGET_ARCH= \
      CCFLAGS=-Wno-error m=$m o/$m/cosmopolitan.a $(for x in $f; do echo o/$m/$x; done)
    mkdir -p "$L/$v"
    cp -f o/$m/cosmopolitan.a "$L/$v/libcosmo.a"
    for x in $f; do
      cp -f o/$m/$x "$L/$v/"
    done
  done

  # the default mode's loader, tools and header list
  m=$ARCH
  "$BOOT/bin/make" COSMOCC="$BOOT" TOOLCHAIN="$T/bin/$ARCH-linux-cosmo-" CONFIG_TARGET_ARCH= \
    CCFLAGS=-Wno-error m=$m o/cosmocc.h.txt o/$m/ape/ape.elf o/$m/third_party/ctags/ctags.dbg \
    $(for x in $COSMO_TOOLS; do echo o/$m/tool/build/$x.dbg; done) \
    $([ $ARCH != x86_64 ] || echo o/$m/ape/ape.macho)

  # headers
  rm -rf "$T/include"
  mkdir -p "$T/include/libc/integral"
  cp -R libc/isystem/* "$T/include/"
  cp libc/integral/* "$T/include/libc/integral/"
  for x in $(cat o/cosmocc.h.txt); do
    mkdir -p "$T/include/${x%/*}"
    cp -f $x "$T/include/${x%/*}/"
  done

  # wrapper scripts, loaders and tools
  mkdir -p "$T/bin"
  cp tool/cosmocc/README.md tool/cosmocc/LICENSE.* "$T/"
  cp -af tool/cosmocc/bin/* ape/ape-m1.c "$T/bin/"
  cp -f o/$m/ape/ape.elf "$T/bin/ape-$ARCH.elf"
  [ $ARCH != x86_64 ] || cp -f o/$m/ape/ape.macho "$T/bin/ape-x86_64.macho"
  for x in $COSMO_TOOLS; do
    case $x in
      ar|chmod|compile|cp|echo|gzip|mkdir|package|rm|sha256sum|touch) y=$x.ape ;;
      *) y=$x ;;
    esac
    cp -f o/$m/tool/build/$x.dbg "$T/bin/$y"
  done
  cp -f o/$m/third_party/ctags/ctags.dbg "$T/bin/ctags"
  for a in aarch64 x86_64; do
    for x in addr2line ar as c++filt nm objcopy objdump readelf strip; do
      ln -sf $a-linux-cosmo-$x "$T/bin/$a-unknown-cosmo-$x"
    done
  done

  # empty stand-ins for libraries that build systems commonly ask for
  for x in c dl gcc_s m crypt pthread resolv rt unwind gomp stdc++; do
    printf '!<arch>\n' >"$L/lib$x.a"
  done
  mkdir -p "$T/lib/gcc"
  touch "$T/lib/gcc/libgomp.spec"
}

K=$(key "$0")
if fresh "$SEED" "$K"; then
  exit
fi

src cosmocc cosmopolitan gcc gmp mpfr mpc binutils
for p in gmp mpfr mpc; do
  ln -sfn ../$p "$SRC/gcc/$p"
done

# cosmocc 4.0.2's libc has bugs that break GCC 16 (e.g. its fscanf misreads lto1's linker
# resolution file), so stage1 links against cosmopolitan master's libc, built first by the
# GCC 14 that master expects ("tc0" = cosmocc 4.0.2 compilers + new libc)
TC0=$O/$ARCH/tc0
rm -rf "$TC0" "$SEED"
mkdir -p "$O/$ARCH"
cp -a "$BOOT" "$TC0"
log "cosmopolitan libc, built by cosmocc 4.0.2 ($ARCH)"
libc "$TC0" ""

toolchain "$TC0"
export CFLAGS="-Os" CXXFLAGS="-Os"
log "stage1 binutils ($ARCH)"
build_binutils "$SEED" $ARCH-linux-cosmo
log "stage1 gcc ($ARCH)"
build_gcc "$SEED" $ARCH-linux-cosmo

log "cosmopolitan libc, built by gcc 16 ($ARCH)"
libc "$SEED" "" tiny sysv dbg optlinux tinylinux

shrink "$SEED"
echo "$K" >"$SEED/.key"
