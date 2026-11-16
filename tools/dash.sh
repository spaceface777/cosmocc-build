#!/bin/sh
# dash, installed as sh
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="dash"

build() {
  src dash
  configure_ dash "$SRC/dash" --disable-lineno --disable-fnmatch --without-libedit
  make
  install -Dm755 src/dash "$P/posix/bin/sh"
}

tool
