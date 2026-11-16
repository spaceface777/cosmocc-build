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
  build_binutils "$P" "$t"
  build_gcc "$P" "$t"

  # Build just the profiling runtime. Compile it with the target's compiler and the
  # seed's Cosmopolitan headers and compiler helpers.
  target_arch=${t%-linux-cosmo}
  profile_cc=$SEED/bin/$target_arch-unknown-cosmo-cc
  if [ "$target_arch" != "$ARCH" ]; then
    tc=$D/libgcov-toolchain
    mkdir -p "$tc/bin"
    ln -s "$P/lib" "$P/libexec" "$P/$t" "$SEED/include" "$tc/"
    ln -s "$P/bin/$t-"* "$tc/bin/"
    ln -s "$SEED/bin/cosmocross" "$SEED/bin/tlscc" "$SEED/bin/fixupobj" "$tc/bin/"
    profile_cc=$tc/bin/$target_arch-unknown-cosmo-cc
    ln -s cosmocross "$profile_cc"
  fi
  PATH="$P/bin:$PATH" make configure-target-libgcc
  # GCC's headers need C23. This flag overrides the wrapper's default.
  make -C "$t/libgcc" libgcov.a CC="$profile_cc -std=gnu23" INHIBIT_LIBC_CFLAGS= \
    AR="$P/bin/$t-ar" RANLIB="$P/bin/$t-ranlib"
  cp "$t/libgcc/libgcov.a" "$P/$t/lib/"
}

case $0 in
  *gcc-*.sh) ;;
  *) echo "run this as tools/gcc-<target>.sh" >&2; exit 1 ;;
esac

tool
