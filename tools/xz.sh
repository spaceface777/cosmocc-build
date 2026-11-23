#!/bin/sh
# XZ Utils
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="xz"
cli_patch=$ROOT/patches/xz/cli/0001-recognize-windows-alias-names.patch
KEY_FILES=$cli_patch

build() {
  src xz

  # Patch the CLI in a private source tree. bsdtar shares the upstream xz pin.
  cp -a "$SRC/xz" "$D/xz"
  patch -d "$D/xz" -p1 <"$cli_patch"
  configure_ xz "$D/xz" --disable-shared --disable-nls --disable-sandbox \
    --disable-doc --disable-scripts
  make
  install -Dm755 -t "$P/posix/bin" src/xz/xz src/xzdec/xzdec src/xzdec/lzmadec src/lzmainfo/lzmainfo
  for name in unxz xzcat lzma unlzma lzcat; do
    ln -s xz "$P/posix/bin/$name"
  done
}

tool
