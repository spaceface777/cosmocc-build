#!/bin/sh
# GNU findutils
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/lib.sh"

USES="findutils"

build() {
  src findutils
  configure_ findutils "$SRC/findutils" --disable-nls
  make
  install -Dm755 -t "$P/posix/bin" find/find locate/locate xargs/xargs
}

tool
