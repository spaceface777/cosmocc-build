#!/bin/sh
# GCC + binutils for one target, i.e. half of the toolchain, built by the seed with LTO. Run it as
# gcc-aarch64.sh or gcc-x86_64.sh (symlinks to this file), so that the two targets are separate,
# parallel jobs. (gcc's configure needs its target's as/ld, so those two can't be split.)
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="gcc gmp mpfr mpc binutils"

build() {
  src gcc gmp mpfr mpc binutils
  for p in gmp mpfr mpc; do
    ln -sfn ../$p "$SRC/gcc/$p"
  done

  t=${T#gcc-}-linux-cosmo
  build_binutils "$P" $t
  build_gcc "$P" $t

  # libgcov, the runtime of -fprofile-generate and --coverage. It's a target library like the libc,
  # so the runner of its own architecture builds it, with the seed's cosmocc and cosmo's headers.
  # (We need none of the rest of libgcc: cosmopolitan has its own runtime.) GCC's headers need C23
  # (bool), which overrides the wrapper's -std=gnu17.
  if [ $t = $ARCH-linux-cosmo ]; then
    make configure-target-libgcc
    make -C $t/libgcc libgcov.a CC="$SEED/bin/$ARCH-unknown-cosmo-cc -std=gnu23" INHIBIT_LIBC_CFLAGS=
    cp $t/libgcc/libgcov.a "$P/$t/lib/"
  fi
}

case $0 in
  *gcc-*.sh) ;;
  *) echo "run this as tools/gcc-<target>.sh" >&2; exit 1 ;;
esac

tool
