#!/bin/sh
# CMake, with the deps job's static OpenSSL for https downloads (libuv port: patches/cmake/)
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="cmake cacert"
NEEDS="deps"

build() {
  deps_use
  dep_cacert

  # its precompiled headers (CMake_BUILD_PCH) without clang's build time stamp, which CMake leaves
  # in: ccache would otherwise miss every compile that uses one (lib.sh, warm_compiler)
  export CXXFLAGS="$CXXFLAGS -Xclang -fno-pch-timestamp"
  # Use an absolute FILEPATH for the embedded CA file. CMake resolves relative
  # cache paths against the build directory. Install CTest and CPack as aliases.
  src cmake
  cmake_ "$SRC/cmake" -DBUILD_TESTING=OFF -DCMAKE_USE_OPENSSL=ON -DOPENSSL_ROOT_DIR="$D" \
    -DCURL_CA_BUNDLE:FILEPATH=/zip/usr/share/ssl/cert.pem \
    -DCMAKE_EXE_LINKER_FLAGS="$LDFLAGS $D/cacert.o" -DCMake_MULTICALL=ON \
    -DCMake_BUILD_PCH=ON
  make install
  ln -s cmake "$P/bin/ctest"
  ln -s cmake "$P/bin/cpack"
}

tool
