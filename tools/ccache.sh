#!/bin/sh
# ccache, with the deps job's static zstd (ccache downloads xxhash itself, verifying its hash)
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="ccache"
NEEDS="deps"

build() {
  deps_use

  # ccache's dev mode (-Werror) switches on whenever $CI is set, and cosmo has a (x86-only)
  # cpuid.h on every architecture
  #
  # ccache reads its system configuration from a path that its build compiles in, by default
  # under the job's install prefix: a build-machine path, which a user's machine may happen to
  # have. /zip/etc/ccache.conf is in ccache's own zip, which holds none, so ccache uses its
  # defaults and then the user's configuration.
  src ccache
  cmake_ "$SRC/ccache" -DENABLE_TESTING=OFF -DENABLE_DOCUMENTATION=OFF -DCCACHE_DEV_MODE=OFF \
    -DREDIS_STORAGE_BACKEND=OFF -DHTTP_STORAGE_BACKEND=OFF -DCMAKE_INSTALL_SYSCONFDIR=/zip/etc \
    $([ $ARCH = x86_64 ] || echo -DHAVE_CPUID_H=0)
  make install
  # the xxhash that ccache downloaded (CMake's FetchContent), which it links
  mkdir -p "$P/share/licenses/xxhash"
  cp "$B/$T/_deps/xxhash-src/LICENSE" "$P/share/licenses/xxhash/"
}

tool
