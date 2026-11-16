#!/bin/sh
# GNU patch
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="patch"

build() {
  src patch
  configure_ patch "$SRC/patch" --disable-xattr
  make
  install -Dm755 -t "$P/posix/bin" src/patch
}

tool
