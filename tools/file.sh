#!/bin/sh
# file, with the compiled libmagic database built into the executable
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="file"

build() {
  src file
  configure_ file "$SRC/file" --disable-shared --disable-libseccomp \
    --disable-zlib --disable-bzlib --disable-xzlib --disable-zstdlib \
    --datadir=/zip/usr/share
  make -C src
  make -C magic magic.mgc
  "$SEED/bin/zipobj" -a "$ARCH" -N usr/share/misc/magic.mgc -o "$D/magic.o" magic/magic.mgc
  rm src/file
  make -C src file file_LDADD="libmagic.la -lm $D/magic.o"
  install -Dm755 -t "$P/posix/bin" src/file
}

tool
