#!/bin/sh
# GCC + binutils for one target, i.e. half of the toolchain, built by the seed's clang with LTO and
# linked with this pipeline's libc. Run it as
# gcc-aarch64.sh or gcc-x86_64.sh (symlinks to this file), so that the two targets are separate,
# parallel jobs. (gcc's configure needs its target's as/ld, so those two can't be split.)
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="gcc gmp mpfr mpc binutils"
# compiled by the seed's clang, not this pipeline's LLVM: the gcc stage builds it right after the
# libc, beside the LLVM chain (ci.sh)
COMPILER=${COMPILER-}

build() {
  # -O2, after the tool flags' -Os, as for LLVM: a compiler's speed matters more than its size.
  # (GCC's configure would use -O2 itself, but takes CFLAGS and CXXFLAGS in its place)
  export CFLAGS="$CFLAGS -O2" CXXFLAGS="$CXXFLAGS -O2"
  src gcc gmp mpfr mpc binutils
  for p in gmp mpfr mpc; do
    ln -sfn ../$p "$SRC/gcc/$p"
  done

  t=${T#gcc-}-linux-cosmo
  build_binutils "$P" "$t"
  build_gcc "$P" "$t"

  # GCC's profiling runtime (-fprofile-generate), compiled by this GCC with this pipeline's libc
  # headers, through upstream's driver (cosmocross: tlscc, then fixupobj), as cosmocc compiles
  tc=$D/libgcov-toolchain
  rm -rf "$tc"
  mkdir -p "$tc/bin"
  ln -s "$P/lib" "$P/libexec" "$P/$t" "$LIBC/include" "$tc/"
  ln -s "$P/bin/$t-"* "$tc/bin/"
  for x in cosmocross tlscc fixupobj; do
    cp "$LIBC/bin/$x" "$tc/bin/"
  done
  profile_cc=$tc/bin/${t%-linux-cosmo}-unknown-cosmo-cc
  ln -s cosmocross "$profile_cc"
  build_libgcov "$P" "$t" "$profile_cc"
}

case $0 in
  *gcc-*.sh) ;;
  *) echo "run this as tools/gcc-<target>.sh" >&2; exit 1 ;;
esac

tool
