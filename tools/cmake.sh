#!/bin/sh
# CMake, with a static OpenSSL for https downloads (libuv port: patches/cmake/)
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="cmake openssl cacert"

build() {
  dep_openssl
  dep_cacert

  # Use an absolute FILEPATH for the embedded CA file. CMake resolves relative
  # cache paths against the build directory. Install CTest and CPack as aliases.
  src cmake
  cmake_ "$SRC/cmake" -DBUILD_TESTING=OFF -DCMAKE_USE_OPENSSL=ON -DOPENSSL_ROOT_DIR="$D" \
    -DCURL_CA_BUNDLE:FILEPATH=/zip/usr/share/ssl/cert.pem \
    -DCMAKE_EXE_LINKER_FLAGS="$LDFLAGS $D/cacert.o" -DCMake_MULTICALL=ON
  make install
  ln -s cmake "$P/bin/ctest"
  ln -s cmake "$P/bin/cpack"
}

tool
