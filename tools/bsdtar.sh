#!/bin/sh
# bsdtar (libarchive), with the deps job's static zlib, liblzma and libzstd: it unpacks the release tarball
# wherever the system's own extractor is too old for its xz filters, so it's also a release
# asset; with zstd, it also reads and writes .tar.zst and .zip files that use it
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="libarchive"
NEEDS="deps"

build() {
  deps_use

  src libarchive
  cmake_ "$SRC/libarchive" -DENABLE_TEST=OFF -DENABLE_CPIO=OFF -DENABLE_CAT=OFF \
    -DENABLE_UNZIP=OFF -DENABLE_ACL=OFF -DENABLE_XATTR=OFF -DENABLE_OPENSSL=OFF \
    -DENABLE_LIBB2=OFF -DENABLE_LZ4=OFF -DENABLE_ZSTD=ON -DENABLE_BZip2=OFF \
    -DENABLE_LIBXML2=OFF -DENABLE_EXPAT=OFF -DENABLE_PCREPOSIX=OFF -DENABLE_PCRE2POSIX=OFF
  make bsdtar
  mkdir -p "$P/bin"
  cp bin/bsdtar "$P/bin/"
}

tool
