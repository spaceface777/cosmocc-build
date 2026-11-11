#!/bin/sh
# GCC + binutils for both targets, i.e. the toolchain itself, built by the seed with LTO.
# (gcc's configure needs its target's as/ld, so the two can't be separate jobs.)
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="gcc gmp mpfr mpc binutils"

build() {
  src gcc gmp mpfr mpc binutils
  for p in gmp mpfr mpc; do
    ln -sfn ../$p "$SRC/gcc/$p"
  done

  for t in aarch64 x86_64; do
    build_binutils "$P" $t-linux-cosmo
    build_gcc "$P" $t-linux-cosmo
  done
}

tool
