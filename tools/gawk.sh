#!/bin/sh
# GNU awk
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="gawk"

build() {
  src gawk
  configure_ gawk "$SRC/gawk" --disable-nls --disable-extensions --disable-mpfr
  make
  install -Dm755 -t "$P/posix/bin" gawk
  ln -s gawk "$P/posix/bin/awk"
}

tool
