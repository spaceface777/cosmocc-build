#!/bin/sh
# GNU diffutils
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="diffutils"

build() {
  src diffutils
  configure_ diffutils "$SRC/diffutils" --disable-nls
  make
  install -Dm755 -t "$P/posix/bin" src/cmp src/diff src/diff3 src/sdiff
}

tool
