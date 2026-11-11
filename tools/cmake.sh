#!/bin/sh
# CMake, with a static OpenSSL for https downloads (libuv port: patches/cmake.patch)
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="cmake openssl"

build() {
  dep_openssl

  src cmake
  cmake_ "$SRC/cmake" -DBUILD_TESTING=OFF -DCMAKE_USE_OPENSSL=ON -DOPENSSL_ROOT_DIR="$D"
  make install
}

tool
