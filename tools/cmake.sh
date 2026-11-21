#!/bin/sh
# CMake, with a static OpenSSL for https downloads (libuv port: patches/cmake/)
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="cmake openssl cacert"

build() {
  dep_openssl
  dep_cacert

  # CA certificates: $SSL_CERT_FILE, then $SSL_CERT_DIR (cmCurlSetCAInfo), then curl's default:
  # the bundle that cacert.o embeds. CMake declares CURL_CA_BUNDLE as a FILEPATH cache entry
  # and makes a relative value absolute against the current directory, so give the absolute
  # path, with its type. cmcurl's "none" and CURL_CA_FALLBACK are inside an if(0) in CMake's
  # build: they do nothing (NOTES.md, "CMake's CA bundle").
  # One cmake program that is also ctest and cpack, by the name it runs as
  # (patches/cmake/0004): ctest and cpack are links to it, aliases in the package (layout.sh).
  src cmake
  cmake_ "$SRC/cmake" -DBUILD_TESTING=OFF -DCMAKE_USE_OPENSSL=ON -DOPENSSL_ROOT_DIR="$D" \
    -DCURL_CA_BUNDLE:FILEPATH=/zip/usr/share/ssl/cert.pem \
    -DCMAKE_EXE_LINKER_FLAGS="$LDFLAGS $D/cacert.o" -DCMake_MULTICALL=ON
  make install
  ln -s cmake "$P/bin/ctest"
  ln -s cmake "$P/bin/cpack"
}

tool
