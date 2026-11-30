#!/bin/sh
# XZ Utils
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="xz"
cli_patch=$ROOT/patches/xz/cli/0001-recognize-windows-alias-names.patch
KEY_FILES=$cli_patch

build() {
  local name
  src xz

  # Patch the CLI in a private source tree. bsdtar shares the upstream xz pin.
  cp -a "$SRC/xz" "$D/xz"
  patch -d "$D/xz" -p1 <"$cli_patch"
  tool_pgo xz_train xz_build
  install -Dm755 -t "$P/posix/bin" src/xz/xz src/xzdec/xzdec src/xzdec/lzmadec src/lzmainfo/lzmainfo
  for name in unxz xzcat lzma unlzma lzcat; do
    ln -s xz "$P/posix/bin/$name"
  done
}

xz_build() {
  configure_ xz "$D/xz" --disable-shared --disable-nls --disable-sandbox \
    --disable-doc --disable-scripts
  make
}

# the release archives' settings (package.sh: both BCJ filters, preset 9, a 256 MiB dictionary, one
# thread), the default preset, and decompressing both
xz_train() {
  local c x f o
  c=$B/pgo-xz/corpus
  pgo_corpus "$c"
  x=$B/xz/src/xz/xz
  for f in "$c/code" "$c/text"; do
    for o in "--x86 --lzma2=preset=9,dict=256MiB" "--arm64 --lzma2=preset=9,dict=256MiB" -6; do
      run_built "$x" -T1 $o -c "$f" >"$f.xz"
      run_built "$x" -d -c "$f.xz" | cmp - "$f"
    done
  done
}

tool
