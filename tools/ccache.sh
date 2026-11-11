#!/bin/sh
# ccache, with a static zstd (ccache downloads xxhash itself, verifying its hash)
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="ccache zstd"

build() {
  # zstd's x86 assembly builds to an object without symbols under cosmo, which cosmocc rejects
  src zstd
  cd "$SRC/zstd/lib"
  make ZSTD_NO_ASM=1 PREFIX="$D" install-static install-includes

  # ccache's dev mode (-Werror) switches on whenever $CI is set, and cosmo has a (x86-only)
  # cpuid.h on every architecture
  src ccache
  cmake_ "$SRC/ccache" -DENABLE_TESTING=OFF -DENABLE_DOCUMENTATION=OFF -DCCACHE_DEV_MODE=OFF \
    -DREDIS_STORAGE_BACKEND=OFF -DHTTP_STORAGE_BACKEND=OFF \
    $([ $ARCH = x86_64 ] || echo -DHAVE_CPUID_H=0)
  make install
}

tool
