#!/bin/sh
# bsdtar (libarchive), with static zlib, liblzma and libzstd: it unpacks the release tarball
# wherever the system's own extractor is too old for its xz filters, so it's also a release
# asset; with zstd, it also reads and writes .tar.zst and .zip files that use it
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="libarchive zlib xz zstd"

build() {
  src zlib
  rm -rf "$B/zlib"
  mkdir -p "$B/zlib"
  cd "$B/zlib"
  "$SRC/zlib/configure" --static --prefix="$D"
  make install

  autotools xz --prefix="$D" --disable-shared --disable-nls --disable-doc --disable-scripts \
    --disable-xz --disable-xzdec --disable-lzmadec --disable-lzmainfo --disable-lzma-links

  # zstd's x86 assembly builds to an object without symbols under cosmo, which cosmocc rejects
  # (as in tools/llvm.sh)
  src zstd
  cd "$SRC/zstd/lib"
  make ZSTD_NO_ASM=1 PREFIX="$D" install-static install-includes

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
