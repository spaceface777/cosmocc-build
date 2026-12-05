#!/bin/sh
# pkgconf, as pkg-config, and as <arch>-unknown-cosmo-pkg-config, autoconf's name for a cross
# pkg-config: .pc files under $COSMOS, where the drivers find libraries, and those of the libraries
# that the toolchain comes with (patches/pkgconf), never the host's
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="pkgconf"
# the seed's clang, or the bootstrap's (as deps.sh), in the deps stage, which python's job comes
# after (ci.sh)
COMPILER=${COMPILER-${LLVM_BUILDER:-}}

build() {
  local n
  src pkgconf
  configure_ pkgconf "$SRC/pkgconf" --prefix="$P" --disable-shared --enable-static
  make pkgconf
  install -Dm755 pkgconf "$P/bin/pkgconf"
  for n in pkg-config x86_64-unknown-cosmo-pkg-config aarch64-unknown-cosmo-pkg-config; do
    ln -sf pkgconf "$P/bin/$n"
  done
}

tool
