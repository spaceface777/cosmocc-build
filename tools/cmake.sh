#!/bin/sh
# CMake, with a static OpenSSL for https downloads (libuv port: patches/cmake.patch)
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="cmake openssl cacert"

build() {
  dep_openssl
  dep_cacert

  # CA certificates: $SSL_CERT_FILE/DIR, then the usual Linux system bundles, then the one
  # embedded by cacert.o (instead of whatever path the build host happens to have)
  src cmake
  cmake_ "$SRC/cmake" -DBUILD_TESTING=OFF -DCMAKE_USE_OPENSSL=ON -DOPENSSL_ROOT_DIR="$D" \
    -DCURL_CA_BUNDLE=none -DCURL_CA_PATH=none -DCURL_CA_FALLBACK=ON \
    -DCMAKE_EXE_LINKER_FLAGS="$LDFLAGS $D/cacert.o"
  make install
}

tool
